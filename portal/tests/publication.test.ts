import { describe, expect, test } from "vitest";
import * as access from "@/lib/access";
import { db, schema } from "@/db";
import { applyOperation } from "@/lib/publish";
import { activity, client, member, newId, outbox, outcome, project, report, scheduleItem, scope, send } from "./helpers";

// Publication: revisions, retries and withdrawal.

async function world() {
  const acme = await client("Clínica Exemplo", "clinica-exemplo");
  const site = await project(acme, "Site institucional");
  const viewer = (await member(acme, "clinica-exemplo", "ana@exemplo.test", scope([site]))).viewer;
  return { acme, site, viewer };
}

const body = (acme: string, site: string, id: string, revision: number, title: string, operationId = newId("op_0000000")) => ({
  operationId, type: "upsert", kind: "activity", id, clientId: acme, revision, policyVersion: 1,
  payload: { projectId: site, title, type: "implementation", state: "done", occurredOn: "2026-12-01" },
});

describe("publication is idempotent and ordered", () => {
  test("a retry of the same operation returns the same acknowledgement and publishes once", async () => {
    const { acme, site, viewer } = await world();
    const operation = body(acme, site, newId("activity"), 1, "Cadastro de usuários");
    const first = await applyOperation(operation);
    const again = await applyOperation(structuredClone(operation));
    // Same fields in another order are the same operation.
    const reordered = await applyOperation(Object.fromEntries(Object.entries(operation).reverse()));
    expect(first.replay).toBe(false);
    expect(again).toEqual({ ack: first.ack, replay: true });
    expect(reordered).toEqual({ ack: first.ack, replay: true });
    expect((await access.activities(viewer)).map((a) => a.title)).toEqual(["Cadastro de usuários"]);
  });

  test("an operation id reused with other content is refused, not acknowledged", async () => {
    const { acme, site } = await world();
    const operation = body(acme, site, newId("activity"), 1, "Cadastro de usuários");
    await applyOperation(operation);
    expect(await outcome(applyOperation({ ...operation, payload: { ...operation.payload, title: "Outro texto" } }))).toBe("operation_conflict");
  });

  test("a confirmed publication replaces the same item without duplicating it, and an older message is refused", async () => {
    const { acme, site, viewer } = await world();
    const id = newId("activity");
    await applyOperation(body(acme, site, id, 1, "Permissões: implementação iniciada"));
    await applyOperation(body(acme, site, id, 3, "Permissões: concluídas"));
    expect(await outcome(applyOperation(body(acme, site, id, 2, "Permissões: em teste")))).toBe("stale_revision");
    expect(await outcome(applyOperation(body(acme, site, id, 3, "Permissões: de novo")))).toBe("stale_revision");
    expect((await access.activities(viewer)).map((a) => a.title)).toEqual(["Permissões: concluídas"]);
  });

  test("many retries racing each other still publish once", async () => {
    const { acme, site, viewer } = await world();
    const operation = body(acme, site, newId("activity"), 1, "Registro feito offline");
    const results = await Promise.all(Array.from({ length: 8 }, () => applyOperation(structuredClone(operation))));
    expect(results.filter((result) => !result.replay)).toHaveLength(1);
    for (const result of results) expect(result.ack).toEqual(results[0]!.ack);
    expect(await access.activities(viewer)).toHaveLength(1);
  });
});

describe("an archived project kept on the portal", () => {
  test("says it is archived, leaves the active count, and only `true` is accepted", async () => {
    const { acme, site, viewer } = await world();
    expect((await access.overview(viewer)).counts.activeProjects).toBe(1);
    await send("upsert", "project", site, acme, 2, { name: "Site institucional", status: "done", archived: true });
    expect((await access.projects(viewer))[0]).toMatchObject({ id: site, status: "done", archived: true });
    expect((await access.project(viewer, site))!.project.archived).toBe(true);
    expect((await access.overview(viewer)).counts.activeProjects).toBe(0);
    expect(await outcome(send("upsert", "project", site, acme, 3, { name: "Site", status: "doing", archived: false }))).toBe("invalid_schema");
    // Another client's member never sees it, archived or not.
    const other = await client("Escritório Modelo", "escritorio-modelo");
    const dora = (await member(other, "escritorio-modelo", "dora@modelo.test", scope([await project(other, "Intranet")]))).viewer;
    expect(JSON.stringify(await access.projects(dora))).not.toContain(site);
  });
});

describe("withdrawal and revocation take precedence", () => {
  test("a withdrawn item is gone, its content is erased, and a late message does not bring it back", async () => {
    const { acme, site, viewer } = await world();
    const id = newId("activity");
    await applyOperation(body(acme, site, id, 1, "Valor negociado com o fornecedor"));
    await send("withdraw", "activity", id, acme, 3);
    expect(await access.activities(viewer)).toEqual([]);
    const stored = await db().select().from(schema.entity);
    expect(JSON.stringify(stored)).not.toContain("Valor negociado");
    // The publication that was queued before the withdrawal arrives afterwards.
    expect(await outcome(applyOperation(body(acme, site, id, 2, "Valor negociado com o fornecedor")))).toBe("stale_revision");
    // A newer one without the explicit decision to publish again is refused as well.
    expect(await outcome(applyOperation(body(acme, site, id, 4, "Texto revisado")))).toBe("withdrawn");
    expect(await access.activities(viewer)).toEqual([]);
    // Publishing again is an explicit act.
    await applyOperation({ ...body(acme, site, id, 5, "Texto revisado"), republish: true });
    expect((await access.activities(viewer)).map((a) => a.title)).toEqual(["Texto revisado"]);
  });

  test("a withdrawal that arrives before its publication still wins", async () => {
    const { acme, site, viewer } = await world();
    const id = newId("activity");
    await send("withdraw", "activity", id, acme, 2);
    expect(await outcome(applyOperation(body(acme, site, id, 1, "Chegou atrasada")))).toBe("stale_revision");
    expect(await access.activities(viewer)).toEqual([]);
  });

  test("withdrawing an item takes the reports written from it, and withdrawing a project takes everything under it", async () => {
    const { acme, site, viewer } = await world();
    const done = await activity(acme, site, "Layout aprovado");
    const milestone = await scheduleItem(acme, site, "Entrega do layout");
    const weekly = await report(acme, [site], "Semana do site", { sources: [{ kind: "activity", id: done }, { kind: "scheduleItem", id: milestone }] });
    expect(await access.report(viewer, weekly)).not.toBeNull();

    await send("withdraw", "activity", done, acme, 2);
    expect(await access.report(viewer, weekly)).toBeNull();
    expect(await access.reports(viewer)).toEqual([]);

    await send("withdraw", "project", site, acme, 2);
    expect(await access.projects(viewer)).toEqual([]);
    expect((await access.schedule(viewer)).items).toEqual([]);
    expect((await access.overview(viewer)).counts.activeProjects).toBe(0);
  });

  test("withdrawing the client closes its portal for every member", async () => {
    const { acme, site, viewer } = await world();
    await activity(acme, site, "Layout aprovado");
    await send("withdraw", "client", acme, acme, 2);
    expect(await access.viewerFor(viewer.userId!, "clinica-exemplo")).toBeNull();
    expect(await access.portalsOf(viewer.userId!)).toEqual([]);
    expect(await outcome(applyOperation(body(acme, site, newId("activity"), 1, "Depois da retirada")))).toBe("client_withdrawn");
  });

  test("content prepared under an older policy is refused once the policy was tightened", async () => {
    const { acme, site, viewer } = await world();
    await send("upsert", "client", acme, acme, 2, { slug: "clinica-exemplo", name: "Clínica Exemplo", timezone: "America/Sao_Paulo" }, { policyVersion: 2 });
    expect(await outcome(applyOperation(body(acme, site, newId("activity"), 1, "Na fila desde antes")))).toBe("stale_policy");
    expect(await outcome(send("upsert", "client", acme, acme, 3, { slug: "clinica-exemplo", name: "Clínica Exemplo", timezone: "America/Sao_Paulo" }, { policyVersion: 1 }))).toBe("stale_policy");
    expect(await access.activities(viewer)).toEqual([]);
  });
});

describe("references are checked on the server", () => {
  test("an id never moves to another client, and items only hang from that client's published projects", async () => {
    const { acme, site } = await world();
    const other = await client("Escritório Modelo", "escritorio-modelo");
    const intranet = await project(other, "Intranet");
    const id = newId("activity");
    await applyOperation(body(acme, site, id, 1, "Layout aprovado"));
    // Same id, another client.
    expect(await outcome(applyOperation(body(other, intranet, id, 2, "Layout aprovado")))).toBe("scope_mismatch");
    expect(await outcome(send("withdraw", "activity", id, other, 2))).toBe("scope_mismatch");
    // An item of client A pointing at a project of client B.
    expect(await outcome(applyOperation(body(acme, intranet, newId("activity"), 1, "Projeto alheio")))).toBe("scope_mismatch");
    expect(await outcome(send("upsert", "report", newId("report"), acme, 1, {
      projectIds: [site, intranet], title: "Mistura", cadence: "weekly", period: { from: "2026-11-30", to: "2026-12-06" }, version: 1,
      cutoffAt: "2026-12-06T21:00:00-03:00", sections: [{ heading: "Realizado", items: ["x"] }],
    }))).toBe("scope_mismatch");
    expect(await outcome(applyOperation(body(newId("client"), site, newId("activity"), 1, "Cliente inexistente")))).toBe("unknown_client");
    expect(await outcome(send("upsert", "client", newId("client"), newId("client"), 1, { slug: "outro", name: "Outro", timezone: "America/Sao_Paulo" }))).toBe("invalid_schema");
    const third = newId("client");
    expect(await outcome(send("upsert", "client", third, third, 1, { slug: "clinica-exemplo", name: "Homônima", timezone: "America/Sao_Paulo" }))).toBe("slug_taken");
  });

  test("a date without a duration cannot be published as a bar, and a bar needs its end", async () => {
    const { acme, site } = await world();
    const item = { projectId: site, title: "Entrega", start: "2026-12-10", dateKind: "fixed", done: false, detail: "milestones" };
    expect(await outcome(send("upsert", "scheduleItem", newId("item"), acme, 1, { ...item, kind: "milestone", end: "2026-12-12" }))).toBe("invalid_schema");
    expect(await outcome(send("upsert", "scheduleItem", newId("item"), acme, 1, { ...item, kind: "interval" }))).toBe("invalid_schema");
    expect(await outcome(send("upsert", "scheduleItem", newId("item"), acme, 1, { ...item, kind: "interval", end: "2026-12-09" }))).toBe("invalid_schema");
    expect(await outcome(send("upsert", "scheduleItem", newId("item"), acme, 1, { ...item, kind: "interval", end: "2026-12-12" }))).toBe("applied");
  });
});

describe("report e-mails", () => {
  test("only members who opted in and can read the new report get a link, once, without its content", async () => {
    const { eq } = await import("drizzle-orm");
    const acme = await client("Clínica Exemplo", "clinica-exemplo");
    const site = await project(acme, "Site institucional");
    const app = await project(acme, "Aplicativo");
    const ana = await member(acme, "clinica-exemplo", "ana@exemplo.test", scope([site]));
    const bruno = await member(acme, "clinica-exemplo", "bruno@exemplo.test", scope([app]));
    const carla = await member(acme, "clinica-exemplo", "carla@exemplo.test", scope([site]));
    await access.setReportMail(ana.viewer, "new");
    await access.setReportMail(bruno.viewer, "new");
    outbox.length = 0;

    const id = await report(acme, [site], "Semana secreta");
    const mails = outbox.filter((mail) => mail.subject.startsWith("Novo relatório"));
    // Bruno cannot read a site report and Carla did not ask.
    expect(mails.map((mail) => mail.to)).toEqual(["ana@exemplo.test"]);
    expect(mails[0]?.text).toContain(`/c/clinica-exemplo/relatorios/${id}`);
    expect(mails[0]?.text).not.toContain("Semana secreta");
    expect(carla.viewer).toBeTruthy();

    // A correction is not news; a suspended link gets nothing next time.
    await send("upsert", "report", id, acme, 2, {
      projectIds: [site], title: "Semana", cadence: "weekly", period: { from: "2026-11-30", to: "2026-12-06" }, version: 2,
      cutoffAt: "2026-12-06T21:00:00-03:00", sections: [{ heading: "Realizado", items: ["Corrigido"] }],
    });
    await db().update(schema.membership).set({ state: "suspended" }).where(eq(schema.membership.id, ana.membershipId));
    await report(acme, [site], "Outra semana");
    expect(outbox.filter((mail) => mail.subject.startsWith("Novo relatório"))).toHaveLength(1);
  });

  const week = (items: string[], version: number) => ({
    title: "Semana", cadence: "weekly", period: { from: "2026-11-30", to: "2026-12-06" }, version,
    cutoffAt: "2026-12-06T21:00:00-03:00", sections: [{ heading: "Realizado", items }],
  });
  const to = (subject: string) => outbox.filter((mail) => mail.subject.startsWith(subject)).map((mail) => mail.to).sort();

  test("each member's own choice is enforced on the server: all, new reports only, or none", async () => {
    const acme = await client("Clínica Exemplo", "clinica-exemplo");
    const site = await project(acme, "Site institucional");
    const ana = await member(acme, "clinica-exemplo", "ana@exemplo.test", scope([site]));
    const bruno = await member(acme, "clinica-exemplo", "bruno@exemplo.test", scope([site]));
    const carla = await member(acme, "clinica-exemplo", "carla@exemplo.test", scope([site]));
    expect(await access.reportMailOf(carla.viewer)).toBe("none");
    await access.setReportMail(ana.viewer, "all");
    await access.setReportMail(bruno.viewer, "new");
    // Whatever the form sends that is not one of the choices changes nothing.
    await access.setReportMail(bruno.viewer, "everything");
    await access.setReportMail(carla.viewer, undefined);
    expect([await access.reportMailOf(bruno.viewer), await access.reportMailOf(carla.viewer)]).toEqual(["new", "none"]);
    outbox.length = 0;

    const id = newId("report");
    await send("upsert", "report", id, acme, 1, { projectIds: [site], ...week(["Cadastro"], 1) });
    expect(to("Novo relatório")).toEqual(["ana@exemplo.test", "bruno@exemplo.test"]);

    // A correction goes only to who asked for every change, with the link and nothing of the content.
    await send("upsert", "report", id, acme, 2, { projectIds: [site], ...week(["Cadastro corrigido"], 2) });
    expect(to("Relatório corrigido")).toEqual(["ana@exemplo.test"]);
    const correction = outbox.find((mail) => mail.subject.startsWith("Relatório corrigido"));
    expect(correction?.text).toContain(`/c/clinica-exemplo/relatorios/${id}`);
    expect(correction?.text).not.toContain("Cadastro");
    // The same content sent again under a newer revision is not a correction.
    await send("upsert", "report", id, acme, 3, { projectIds: [site], ...week(["Cadastro corrigido"], 2) });
    expect(to("Relatório corrigido")).toEqual(["ana@exemplo.test"]);
  });

  test("the audience is read again at each send: a member removed or narrowed since opting in gets nothing", async () => {
    const acme = await client("Clínica Exemplo", "clinica-exemplo");
    const site = await project(acme, "Site institucional");
    const app = await project(acme, "Aplicativo");
    const ana = await member(acme, "clinica-exemplo", "ana@exemplo.test", scope([site]));
    const bruno = await member(acme, "clinica-exemplo", "bruno@exemplo.test", scope([site]));
    const carla = await member(acme, "clinica-exemplo", "carla@exemplo.test", scope([site, app]));
    for (const person of [ana, bruno, carla]) await access.setReportMail(person.viewer, "all");

    // Since then: Ana's link is revoked, and Carla's own entry closes reports on the site while the app stays
    // open to her. Her joined view still lists reports; the per-project entry decides (intersection).
    await send("upsert", "membership", ana.membershipId, acme, 2, { email: "ana@exemplo.test", name: "Pessoa Convidada", access: "revoked", scope: scope([site]) });
    const wide = scope([site, app]);
    const narrowed = { ...wide, byProject: wide.byProject.map((entry) => (entry.project === site ? { ...entry, sections: { ...entry.sections, reports: false } } : entry)) };
    expect(narrowed.sections.reports).toBe(true);
    await send("upsert", "membership", carla.membershipId, acme, 2, { email: "carla@exemplo.test", name: "Pessoa Convidada", access: "enabled", scope: narrowed });
    outbox.length = 0;

    const id = newId("report");
    await send("upsert", "report", id, acme, 1, { projectIds: [site], ...week(["Cadastro"], 1) });
    expect(to("Novo relatório")).toEqual(["bruno@exemplo.test"]);
    await send("upsert", "report", id, acme, 2, { projectIds: [site], ...week(["Cadastro corrigido"], 2) });
    expect(to("Relatório corrigido")).toEqual(["bruno@exemplo.test"]);
    // Carla still hears about what she can read.
    await report(acme, [app], "App");
    expect(to("Novo relatório")).toEqual(["bruno@exemplo.test", "carla@exemplo.test"]);
  });
});
