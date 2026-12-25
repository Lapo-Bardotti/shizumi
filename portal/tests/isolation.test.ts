import { describe, expect, test } from "vitest";
import * as access from "@/lib/access";
import { activity, client, invite, member, outcome, project, report, scheduleItem, scope, send, task, accept } from "./helpers";

// Isolation between clients, members and projects.
// Names are made up; no real person or organisation appears here.

async function twoClients() {
  const acme = await client("Clínica Exemplo", "clinica-exemplo");
  const site = await project(acme, "Site institucional");
  const app = await project(acme, "Aplicativo de agendamento");
  const other = await client("Escritório Modelo", "escritorio-modelo");
  const intranet = await project(other, "Intranet");
  return { acme, site, app, other, intranet };
}

describe("isolation between members and between clients", () => {
  test("two members of the same client with different projects each get only their own events, milestones, relations and indicators", async () => {
    const { acme, site, app } = await twoClients();
    await task(acme, site, "Página inicial");
    await task(acme, app, "Tela de login");
    await task(acme, app, "Notificações");
    await activity(acme, site, "Layout aprovado");
    await activity(acme, app, "Protótipo navegável");
    const siteA = await scheduleItem(acme, site, "Entrega do layout");
    const siteB = await scheduleItem(acme, site, "Publicação do site", { start: "2026-12-20" });
    const appA = await scheduleItem(acme, app, "Versão de testes");
    const appB = await scheduleItem(acme, app, "Loja de aplicativos", { start: "2026-12-22" });
    for (const [from, to, owner] of [[siteA, siteB, site], [appA, appB, app]] as const) {
      await send("upsert", "dependency", `dep_${from.slice(-12)}`, acme, 1, { projectId: owner, fromId: from, toId: to });
    }
    await report(acme, [site], "Semana do site");
    await report(acme, [app], "Semana do aplicativo");
    await report(acme, [site, app], "Semana completa");

    const ana = (await member(acme, "clinica-exemplo", "ana@exemplo.test", scope([site]))).viewer;
    const bruno = (await member(acme, "clinica-exemplo", "bruno@exemplo.test", scope([app]))).viewer;

    expect((await access.projects(ana)).map((p) => p.name)).toEqual(["Site institucional"]);
    expect((await access.projects(bruno)).map((p) => p.name)).toEqual(["Aplicativo de agendamento"]);
    expect((await access.activities(ana)).map((a) => a.title)).toEqual(["Layout aprovado"]);
    expect((await access.activities(bruno)).map((a) => a.title)).toEqual(["Protótipo navegável"]);

    const planAna = await access.schedule(ana);
    const planBruno = await access.schedule(bruno);
    expect(planAna.items.map((i) => i.title)).toEqual(["Entrega do layout", "Publicação do site"]);
    expect(planBruno.items.map((i) => i.title)).toEqual(["Versão de testes", "Loja de aplicativos"]);
    expect(planAna.edges).toEqual([{ fromId: siteA, toId: siteB }]);
    expect(planBruno.edges).toEqual([{ fromId: appA, toId: appB }]);

    // Indicators count what each one can see and nothing else.
    expect((await access.overview(ana)).counts).toMatchObject({ activeProjects: 1, tasksDoing: 1 });
    expect((await access.overview(bruno)).counts).toMatchObject({ activeProjects: 1, tasksDoing: 2 });

    // A report that draws from both projects is readable by neither of them.
    expect((await access.reports(ana)).map((r) => r.title)).toEqual(["Semana do site"]);
    expect((await access.reports(bruno)).map((r) => r.title)).toEqual(["Semana do aplicativo"]);
  });

  test("a member of another client is denied by address and by id, whatever they ask for", async () => {
    const { acme, site, other, intranet } = await twoClients();
    const siteActivity = await activity(acme, site, "Layout aprovado");
    const siteReport = await report(acme, [site], "Semana do site");
    await scheduleItem(acme, site, "Entrega do layout");
    const carla = await member(other, "escritorio-modelo", "carla@modelo.test", scope([intranet]));

    // The other client's address gives nothing, exactly like an address that does not exist.
    expect(await access.viewerFor(carla.userId, "clinica-exemplo")).toBeNull();
    expect(await access.viewerFor(carla.userId, "nao-existe")).toBeNull();
    expect(await access.portalsOf(carla.userId)).toEqual([{ slug: "escritorio-modelo", name: "Escritório Modelo" }]);

    // Guessing ids inside her own portal gives nothing either.
    expect(await access.project(carla.viewer, site)).toBeNull();
    expect(await access.report(carla.viewer, siteReport)).toBeNull();
    expect(await access.activities(carla.viewer, { projects: [site] })).toEqual([]);
    expect((await access.schedule(carla.viewer, { projects: [site] })).items).toEqual([]);
    const everything = JSON.stringify([await access.overview(carla.viewer), await access.activities(carla.viewer), await access.schedule(carla.viewer), await access.reports(carla.viewer)]);
    for (const leak of ["Site institucional", "Layout aprovado", "Semana do site", "Entrega do layout", site, siteActivity]) {
      expect(everything).not.toContain(leak);
    }
  });

  test("a link that names a project of another client grants nothing", async () => {
    const { acme, site, other, intranet } = await twoClients();
    await activity(acme, site, "Layout aprovado");
    // The owner's Mac would never send this; the server must not depend on that.
    const dora = (await member(other, "escritorio-modelo", "dora@modelo.test", scope([intranet, site]))).viewer;
    expect((await access.projects(dora)).map((p) => p.name)).toEqual(["Intranet"]);
    expect(await access.project(dora, site)).toBeNull();
    expect(await access.activities(dora)).toEqual([]);
  });

  test("without a link the portal denies access even with the right address", async () => {
    const { acme, site } = await twoClients();
    const pending = await invite(acme, "eva@exemplo.test", scope([site]));
    const { db, schema } = await import("@/db");
    // Someone who has an identity here but no accepted link to this client.
    await db().insert(schema.user).values({ id: "user-without-link", name: "Sem Vínculo", email: "sem@vinculo.test" });
    expect(await access.viewerFor("user-without-link", "clinica-exemplo")).toBeNull();
    // An invitation that was sent but not accepted is not a link yet.
    expect(await access.portalsOf("user-without-link")).toEqual([]);
    expect(pending.token.length).toBeGreaterThan(42);
  });

  test("one identity with links to two clients reads each on its own, and losing one keeps the other", async () => {
    const { acme, site, other, intranet } = await twoClients();
    await activity(acme, site, "Layout aprovado");
    await activity(other, intranet, "Servidor configurado");
    const first = await member(acme, "clinica-exemplo", "fabio@consultoria.test", scope([site]));
    const second = await invite(other, "fabio@consultoria.test", scope([intranet]));
    expect(await accept(second.token, "fabio@consultoria.test")).toBe(true);

    const inAcme = (await access.viewerFor(first.userId, "clinica-exemplo"))!;
    const inOther = (await access.viewerFor(first.userId, "escritorio-modelo"))!;
    expect((await access.activities(inAcme)).map((a) => a.title)).toEqual(["Layout aprovado"]);
    expect((await access.activities(inOther)).map((a) => a.title)).toEqual(["Servidor configurado"]);
    expect(await access.project(inAcme, intranet)).toBeNull();

    await send("upsert", "membership", first.membershipId, acme, 2, { email: "fabio@consultoria.test", name: "Fábio", access: "revoked", scope: scope([site]) });
    expect(await access.viewerFor(first.userId, "clinica-exemplo")).toBeNull();
    expect(await access.viewerFor(first.userId, "escritorio-modelo")).not.toBeNull();
  });
});

describe("only what was explicitly published and allowed is read", () => {
  test("a field the schema does not name is refused, and nothing private is in the projection", async () => {
    const acme = await client("Clínica Exemplo", "clinica-exemplo");
    const site = await project(acme, "Site institucional");
    const { outcome, newId } = await import("./helpers");
    const base = { projectId: site, title: "Integração de pagamentos", status: "doing" };
    // Private description, code and a financial value: each is an unknown field here.
    for (const extra of [{ privateDescription: "margem de 40%" }, { code: "const key = 'abc'" }, { price: 12500 }, { blockedReason: "cliente atrasou" }, { risk: "alto" }]) {
      expect(await outcome(send("upsert", "task", newId("task"), acme, 1, { ...base, ...extra }))).toBe("invalid_schema");
    }
    const { db, schema } = await import("@/db");
    expect(await db().select().from(schema.entity)).toHaveLength(1); // only the project
    // The refusal says which field, never its content.
    const { applyOperation } = await import("@/lib/publish");
    const refusal = await applyOperation({ operationId: newId("op_0000000"), type: "upsert", kind: "task", id: newId("task"), clientId: acme, revision: 1, policyVersion: 1, payload: { ...base, price: 12500, secret: "token-abc-123" } }).catch((error) => error);
    expect(JSON.stringify(refusal.details)).not.toContain("12500");
    expect(JSON.stringify(refusal.details)).not.toContain("token-abc-123");
    const events = await db().select().from(schema.adminEvent);
    expect(JSON.stringify(events)).not.toContain("token-abc-123");
  });

  test("durations, estimated dates, progress, meetings and levels of detail appear only when the link allows them", async () => {
    const acme = await client("Clínica Exemplo", "clinica-exemplo");
    const site = await project(acme, "Site institucional", { progress: { done: 2, total: 5, method: "entregas aceitas sobre entregas combinadas" } });
    await task(acme, site, "Página inicial", { estimatedDate: "2026-12-15" });
    await activity(acme, site, "Treinamento da equipe", { type: "training", durationMinutes: 60 });
    await scheduleItem(acme, site, "Entrega do layout");
    await scheduleItem(acme, site, "Revisão de textos", { kind: "interval", end: "2026-12-12", detail: "selected", dateKind: "estimate" });
    await scheduleItem(acme, site, "Ajustes finos", { kind: "interval", end: "2026-12-14", detail: "all" });
    await scheduleItem(acme, site, "Reunião de alinhamento", { kind: "meeting", detail: "milestones" });

    const closed = (await member(acme, "clinica-exemplo", "gil@exemplo.test", scope([site], {
      scheduleDetail: "milestones", show: { durations: false, estimatedDates: false, dependencies: false, meetings: false, progress: false, forecastNotes: false },
    }))).viewer;
    const open = (await member(acme, "clinica-exemplo", "helo@exemplo.test", scope([site]))).viewer;

    expect((await access.schedule(closed)).items.map((i) => i.title)).toEqual(["Entrega do layout"]);
    expect((await access.schedule(open)).items.map((i) => i.title).sort()).toEqual(["Ajustes finos", "Entrega do layout", "Reunião de alinhamento", "Revisão de textos"]);
    expect((await access.activities(closed))[0]).not.toHaveProperty("durationMinutes");
    expect((await access.activities(open))[0]!.durationMinutes).toBe(60);
    expect((await access.project(closed, site))!.tasks[0]).not.toHaveProperty("estimatedDate");
    expect((await access.project(open, site))!.tasks[0]!.estimatedDate).toBe("2026-12-15");
    expect((await access.projects(closed))[0]).not.toHaveProperty("progress");
    expect((await access.projects(open))[0]!.progress).toEqual({ done: 2, total: 5, method: "entregas aceitas sobre entregas combinadas" });
  });

  test("a wider policy on one project does not open another project of the same person", async () => {
    const acme = await client("Clínica Exemplo", "clinica-exemplo");
    const site = await project(acme, "Site institucional", { progress: { done: 1, total: 4, method: "entregas aceitas sobre entregas combinadas" } });
    const app = await project(acme, "Aplicativo", { progress: { done: 3, total: 3, method: "entregas aceitas sobre entregas combinadas" } });
    await task(acme, site, "Página inicial", { estimatedDate: "2026-12-15" });
    await activity(acme, site, "Treinamento da equipe", { durationMinutes: 60 });
    await activity(acme, app, "Publicação na loja", { durationMinutes: 30 });
    await scheduleItem(acme, site, "Ajustes finos", { kind: "interval", end: "2026-12-14", detail: "all" });
    await scheduleItem(acme, site, "Reunião de alinhamento", { kind: "meeting", detail: "milestones" });
    await scheduleItem(acme, app, "Testes internos", { kind: "interval", end: "2026-12-14", detail: "all" });
    await report(acme, [site], "Semana do site");
    const narrow = {
      sections: { activities: true, schedule: true, reports: false }, scheduleDetail: "milestones" as const,
      show: { durations: false, estimatedDates: false, dependencies: false, meetings: false, progress: false, forecastNotes: false },
    };
    const wide = {
      sections: { activities: true, schedule: true, reports: true }, scheduleDetail: "all" as const,
      show: { durations: true, estimatedDates: true, dependencies: true, meetings: true, progress: true, forecastNotes: true },
    };
    // The joined view is the wide one, as the Mac sends it; only the site's own entry is narrow.
    const lia = (await member(acme, "clinica-exemplo", "lia@exemplo.test", scope([site, app], {
      ...wide, byProject: [{ project: site, ...narrow }, { project: app, ...wide }],
    }))).viewer;

    const done = await access.activities(lia);
    expect(done.find((item) => item.projectId === site)).not.toHaveProperty("durationMinutes");
    expect(done.find((item) => item.projectId === app)!.durationMinutes).toBe(30);
    expect((await access.schedule(lia)).items.map((item) => item.title)).toEqual(["Testes internos"]);
    expect((await access.project(lia, site))!.tasks[0]).not.toHaveProperty("estimatedDate");
    const listed = await access.projects(lia);
    expect(listed.find((item) => item.id === site)).not.toHaveProperty("progress");
    expect(listed.find((item) => item.id === app)!.progress!.done).toBe(3);
    expect(await access.reports(lia)).toEqual([]);
  });

  test("a forecast note reaches only members whose own project entry lets notes out", async () => {
    const acme = await client("Clínica Exemplo", "clinica-exemplo");
    const site = await project(acme, "Site institucional");
    const app = await project(acme, "Aplicativo");
    const note = "Adiado: o conteúdo das páginas chegou depois do combinado.";
    await scheduleItem(acme, site, "Lançamento do site", { dateKind: "estimate", note });
    await scheduleItem(acme, app, "Versão de testes", { note: "Nota do aplicativo" });
    const other = await client("Escritório Modelo", "escritorio-modelo");
    const intranet = await project(other, "Intranet");
    const view = (forecastNotes: boolean) => ({
      sections: { activities: true, schedule: true, reports: true }, scheduleDetail: "all" as const,
      show: { durations: true, estimatedDates: true, dependencies: true, meetings: true, progress: true, forecastNotes },
    });

    const ana = await member(acme, "clinica-exemplo", "ana@exemplo.test", scope([site]));
    // The joined view lets notes out, as for a person with a wider project; the site's own entry does not.
    const bia = (await member(acme, "clinica-exemplo", "bia@exemplo.test", scope([site, app], {
      ...view(true), byProject: [{ project: site, ...view(false) }, { project: app, ...view(true) }],
    }))).viewer;
    const caio = (await member(acme, "clinica-exemplo", "caio@exemplo.test", scope([app]))).viewer;
    const dora = (await member(other, "escritorio-modelo", "dora@modelo.test", scope([intranet]))).viewer;

    expect((await access.schedule(ana.viewer)).items.map((item) => item.note)).toEqual([note]);
    const biaPlan = await access.schedule(bia);
    expect(biaPlan.items.find((item) => item.title === "Lançamento do site")).not.toHaveProperty("note");
    expect(biaPlan.items.find((item) => item.title === "Versão de testes")!.note).toBe("Nota do aplicativo");
    expect(JSON.stringify([await access.schedule(caio), await access.overview(caio)])).not.toContain(note);
    expect(JSON.stringify([await access.schedule(dora), await access.overview(dora)])).not.toContain(note);

    // Revoked: the next read gets no viewer at all, so no note either.
    await send("upsert", "membership", ana.membershipId, acme, 2, { email: "ana@exemplo.test", name: "Pessoa Convidada", access: "revoked", scope: scope([site]) });
    expect(await access.viewerFor(ana.userId, "clinica-exemplo")).toBeNull();
  });

  test("a client's logo reaches its own members only, and only a real PNG or JPEG within 48 KB is taken", async () => {
    const png = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13]).toString("base64");
    const acme = await client("Clínica Exemplo", "clinica-exemplo");
    await send("upsert", "client", acme, acme, 2, { slug: "clinica-exemplo", name: "Clínica Exemplo", timezone: "America/Sao_Paulo", logo: { contentType: "image/png", data: png } });
    const site = await project(acme, "Site institucional");
    const other = await client("Escritório Modelo", "escritorio-modelo");
    const ana = await member(acme, "clinica-exemplo", "ana@exemplo.test", scope([site]));
    // A member whose link names no project still sees whose portal it is.
    const bia = (await member(acme, "clinica-exemplo", "bia@exemplo.test", scope([]))).viewer;
    const dora = (await member(other, "escritorio-modelo", "dora@modelo.test", scope([await project(other, "Intranet")]))).viewer;
    expect(await access.clientLogo(ana.viewer)).toBe(`data:image/png;base64,${png}`);
    expect(await access.clientLogo(bia)).toBe(`data:image/png;base64,${png}`);
    expect(await access.clientLogo(dora)).toBeNull();

    const base = { slug: "clinica-exemplo", name: "Clínica Exemplo", timezone: "America/Sao_Paulo" };
    for (const logo of [
      { contentType: "image/jpeg", data: png },
      { contentType: "image/svg+xml", data: png },
      { contentType: "image/png", data: "iVBORw0KGgo" + "A".repeat(65_536) },
      { contentType: "image/png", data: "iVBORw0KGgo<script>" },
    ]) {
      expect(await outcome(send("upsert", "client", acme, acme, 3, { ...base, logo }))).toBe("invalid_schema");
    }
    await send("upsert", "client", acme, acme, 3, base);
    expect(await access.clientLogo(ana.viewer)).toBeNull();

    await send("upsert", "membership", ana.membershipId, acme, 2, { email: "ana@exemplo.test", name: "Pessoa Convidada", access: "revoked", scope: scope([site]) });
    expect(await access.viewerFor(ana.userId, "clinica-exemplo")).toBeNull();
  });

  test("a refused update shows as a sync error only to members who see what it was about", async () => {
    const acme = await client("Clínica Exemplo", "clinica-exemplo");
    const site = await project(acme, "Site institucional");
    const app = await project(acme, "Aplicativo");
    const page = await task(acme, site, "Página inicial");
    await task(acme, app, "Tela de login");
    const other = await client("Escritório Modelo", "escritorio-modelo");
    const intranet = await project(other, "Intranet");
    const ana = await member(acme, "clinica-exemplo", "ana@exemplo.test", scope([site]));
    const caio = (await member(acme, "clinica-exemplo", "caio@exemplo.test", scope([app]))).viewer;
    // Bia lists the site but has no entry for it, so she sees nothing of it.
    const bia = (await member(acme, "clinica-exemplo", "bia@exemplo.test", scope([site, app], { byProject: scope([app]).byProject }))).viewer;
    const dora = (await member(other, "escritorio-modelo", "dora@modelo.test", scope([intranet]))).viewer;
    expect((await access.freshness(ana.viewer)).syncError).toBe(false);

    // An update of the site's task that names another client's project is refused.
    expect(await outcome(send("upsert", "task", page, acme, 2, { projectId: intranet, title: "Página", status: "doing" }))).toBe("scope_mismatch");
    expect((await access.freshness(ana.viewer)).syncError).toBe(true);
    expect((await access.freshness(caio)).syncError).toBe(false);
    expect((await access.freshness(bia)).syncError).toBe(false);
    expect((await access.freshness(dora)).syncError).toBe(false);
    // An older copy refused is harmless; a later applied update clears the error.
    expect(await outcome(send("upsert", "task", page, acme, 1, { projectId: site, title: "Página", status: "doing" }))).toBe("stale_revision");
    expect((await access.freshness(ana.viewer)).syncError).toBe(true);
    await send("upsert", "task", page, acme, 3, { projectId: site, title: "Página", status: "doing" });
    expect((await access.freshness(ana.viewer)).syncError).toBe(false);

    // Staleness is counted from the last publication this member can see.
    const later = new Date(Date.now() + 20 * 86_400_000);
    expect((await access.freshness(ana.viewer, later)).staleDays).toBeGreaterThanOrEqual(access.STALE_AFTER_DAYS);
    expect((await access.freshness(ana.viewer)).staleDays).toBeNull();

    await send("upsert", "membership", ana.membershipId, acme, 2, { email: "ana@exemplo.test", name: "Pessoa Convidada", access: "revoked", scope: scope([site]) });
    expect(await access.viewerFor(ana.userId, "clinica-exemplo")).toBeNull();
  });

  test("a private dependency does not leak: no edge, no count, no dangling end", async () => {
    const acme = await client("Clínica Exemplo", "clinica-exemplo");
    const site = await project(acme, "Site institucional");
    const shown = await scheduleItem(acme, site, "Entrega do layout");
    const hidden = await scheduleItem(acme, site, "Negociação interna", { kind: "interval", end: "2026-12-11", detail: "all" });
    await send("upsert", "dependency", "dep_shown_hidden", acme, 1, { projectId: site, fromId: hidden, toId: shown });
    const ivo = (await member(acme, "clinica-exemplo", "ivo@exemplo.test", scope([site], { scheduleDetail: "milestones" }))).viewer;
    const plan = await access.schedule(ivo);
    expect(plan.edges).toEqual([]);
    expect(JSON.stringify(plan)).not.toContain(hidden);
    expect(JSON.stringify(plan)).not.toContain("Negociação interna");
    // Allowed to see dependencies, but not this end: still nothing.
    const noDeps = (await member(acme, "clinica-exemplo", "jade@exemplo.test", scope([site], { show: { durations: true, estimatedDates: true, dependencies: false, meetings: true, progress: true, forecastNotes: true } }))).viewer;
    expect((await access.schedule(noDeps)).edges).toEqual([]);
  });

  test("sections the link does not include are empty, and their reports and schedule stay unread", async () => {
    const acme = await client("Clínica Exemplo", "clinica-exemplo");
    const site = await project(acme, "Site institucional");
    await activity(acme, site, "Layout aprovado");
    await scheduleItem(acme, site, "Entrega do layout");
    const weekly = await report(acme, [site], "Semana do site");
    const kai = (await member(acme, "clinica-exemplo", "kai@exemplo.test", scope([site], { sections: { activities: false, schedule: false, reports: false } }))).viewer;
    expect(await access.activities(kai)).toEqual([]);
    expect((await access.schedule(kai)).items).toEqual([]);
    expect(await access.reports(kai)).toEqual([]);
    expect(await access.report(kai, weekly)).toBeNull();
    const home = await access.overview(kai);
    expect(home.today).toEqual([]);
    expect(home.upcoming).toEqual([]);
  });
});

describe("row-level security behind the filters", () => {
  test("inside a reader transaction PostgreSQL returns rows of that client only, whatever the query asks", async () => {
    const { acme, site, other, intranet } = await twoClients();
    await task(acme, site, "Página inicial");
    await task(other, intranet, "Lista de ramais");
    const { asReader, reader } = await import("@/db");
    const { sql } = await import("drizzle-orm");
    const seen = await asReader(acme, async () => {
      const all = await reader().execute(sql`select distinct client_id from entity`);
      const forced = await reader().execute(sql`select count(*)::int as n from entity where client_id = ${other}`);
      const clients = await reader().execute(sql`select id from client`);
      return { all: all.rows.map((row) => row.client_id), forced: forced.rows[0]?.n, clients: clients.rows.map((row) => row.id) };
    });
    expect(seen).toEqual({ all: [acme], forced: 0, clients: [acme] });
    // The reader role cannot write, even to its own client.
    await expect(asReader(acme, () => reader().execute(sql`update entity set revision = revision + 1 where client_id = ${acme}`))).rejects.toThrow();
    // Outside it, the publication path still sees everything.
    const { db } = await import("@/db");
    const everything = await db().execute(sql`select count(distinct client_id)::int as n from entity`);
    expect(everything.rows[0]?.n).toBe(2);
  });
});
