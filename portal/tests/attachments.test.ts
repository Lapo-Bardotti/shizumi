import { createHash } from "node:crypto";
import { eq } from "drizzle-orm";
import { describe, expect, test } from "vitest";
import { asReader, db, reader, schema } from "@/db";
import * as access from "@/lib/access";
import { downloadAttachment, storeAttachment, sweepAttachments } from "@/lib/attachments";
import { fileStore } from "@/lib/files";
import { PUT } from "@/app/api/v1/attachments/[id]/route";
import { client, member, newId, outcome, project, report, scope, send } from "./helpers";

// Report attachments: an explicit copy, listed by the report, checked on every download.
// Names are made up; no real person or organisation appears here.

const pdf = (text: string) => Buffer.from(`%PDF-1.4\n${text}\n%%EOF\n`);
const sha = (bytes: Uint8Array) => createHash("sha256").update(bytes).digest("hex");

async function upload(clientId: string, reportId: string, bytes: Uint8Array, more: Partial<Parameters<typeof storeAttachment>[0]> = {}) {
  const id = more.id ?? newId("file");
  await storeAttachment({ id, clientId, reportId, name: "Ata da reunião.pdf", contentType: "application/pdf", sha256: sha(bytes), ...more }, bytes);
  return id;
}

/// A report with one attachment, published for a member who can read it.
async function world() {
  const acme = await client("Clínica Exemplo", "clinica-exemplo");
  const site = await project(acme, "Site institucional");
  const bytes = pdf("ata");
  const reportId = newId("report");
  const fileId = await upload(acme, reportId, bytes);
  await send("upsert", "report", reportId, acme, 1, reportBody([site], [{ id: fileId, sha256: sha(bytes) }]));
  const ana = await member(acme, "clinica-exemplo", "ana@exemplo.test", scope([site]));
  return { acme, site, reportId, fileId, bytes, ana };
}

const reportBody = (projectIds: string[], attachments?: { id: string; sha256: string }[]) => ({
  projectIds, title: "Semana do site", cadence: "weekly", period: { from: "2026-11-30", to: "2026-12-06" }, version: 1,
  cutoffAt: "2026-12-06T21:00:00-03:00", sections: [{ heading: "Realizado", items: ["Layout aprovado"] }],
  ...(attachments ? { attachments } : {}),
});

describe("report attachments", () => {
  test("a member who can read the report sees the attachment and downloads the exact bytes, never inline", async () => {
    const { reportId, fileId, bytes, ana } = await world();
    const view = await access.report(ana.viewer, reportId);
    expect(view?.attachments).toEqual([{ id: fileId, name: "Ata da reunião.pdf", contentType: "application/pdf", size: bytes.length }]);

    const response = await downloadAttachment(ana.userId, "clinica-exemplo", reportId, fileId);
    expect(response.status).toBe(200);
    expect(Buffer.from(await response.arrayBuffer())).toEqual(bytes);
    expect(response.headers.get("content-disposition")).toMatch(/^attachment; filename\*=UTF-8''Ata%20da%20reuni%C3%A3o\.pdf$/);
    expect(response.headers.get("cache-control")).toBe("private, no-store");
    expect(response.headers.get("x-content-type-options")).toBe("nosniff");
    const [logged] = await db().select().from(schema.accessEvent).where(eq(schema.accessEvent.resource, `anexo:${fileId}`));
    expect(logged?.result).toBe("ok");
  });

  test("a member of another client gets 404 by their own address and by the other client's", async () => {
    const { reportId, fileId } = await world();
    const other = await client("Escritório Modelo", "escritorio-modelo");
    const intranet = await project(other, "Intranet");
    const carla = await member(other, "escritorio-modelo", "carla@modelo.test", scope([intranet]));
    expect((await downloadAttachment(carla.userId, "clinica-exemplo", reportId, fileId)).status).toBe(404);
    expect((await downloadAttachment(carla.userId, "escritorio-modelo", reportId, fileId)).status).toBe(404);
    expect(await access.reportAttachment(carla.viewer, reportId, fileId)).toBeNull();
    // Row-level security: bound to the other client, not even a forgotten filter reaches the row.
    expect(await asReader(other, () => reader().select().from(schema.attachment))).toEqual([]);
  });

  test("a member of the same client without the report's project, or without reports, gets 404", async () => {
    const { acme, site, reportId, fileId } = await world();
    const app = await project(acme, "Aplicativo");
    const bruno = await member(acme, "clinica-exemplo", "bruno@exemplo.test", scope([app]));
    expect((await downloadAttachment(bruno.userId, "clinica-exemplo", reportId, fileId)).status).toBe(404);
    const noReports = scope([site], { sections: { activities: true, schedule: true, reports: false } });
    const dora = await member(acme, "clinica-exemplo", "dora@exemplo.test", noReports);
    expect((await downloadAttachment(dora.userId, "clinica-exemplo", reportId, fileId)).status).toBe(404);
  });

  test("a revoked or suspended member gets 404 on the very next download", async () => {
    const { acme, site, reportId, fileId, ana } = await world();
    expect((await downloadAttachment(ana.userId, "clinica-exemplo", reportId, fileId)).status).toBe(200);
    await send("upsert", "membership", ana.membershipId, acme, 2, { email: "ana@exemplo.test", name: "Ana", access: "suspended", scope: scope([site]) });
    expect((await downloadAttachment(ana.userId, "clinica-exemplo", reportId, fileId)).status).toBe(404);
    await send("upsert", "membership", ana.membershipId, acme, 3, { email: "ana@exemplo.test", name: "Ana", access: "revoked", scope: scope([site]) });
    expect((await downloadAttachment(ana.userId, "clinica-exemplo", reportId, fileId)).status).toBe(404);
    const denied = await db().select().from(schema.accessEvent).where(eq(schema.accessEvent.result, "denied"));
    expect(denied.length).toBe(2);
  });

  test("a copy uploaded but not listed by the report is never served", async () => {
    const { acme, reportId, ana } = await world();
    const extra = await upload(acme, reportId, pdf("rascunho"));
    expect((await downloadAttachment(ana.userId, "clinica-exemplo", reportId, extra)).status).toBe(404);
    expect((await access.report(ana.viewer, reportId))?.attachments.map((file) => file.id)).not.toContain(extra);
  });

  test("a report that lists a copy never uploaded, of another report, or with another hash is refused", async () => {
    const acme = await client("Clínica Exemplo", "clinica-exemplo");
    const site = await project(acme, "Site institucional");
    const bytes = pdf("ata");
    const first = newId("report");
    const fileId = await upload(acme, first, bytes);
    const second = newId("report");
    expect(await outcome(send("upsert", "report", second, acme, 1, reportBody([site], [{ id: fileId, sha256: sha(bytes) }])))).toBe("unknown_attachment");
    expect(await outcome(send("upsert", "report", first, acme, 1, reportBody([site], [{ id: fileId, sha256: sha(pdf("outro")) }])))).toBe("unknown_attachment");
    expect(await outcome(send("upsert", "report", first, acme, 1, reportBody([site], [{ id: newId("file"), sha256: sha(bytes) }])))).toBe("unknown_attachment");
    expect(await outcome(send("upsert", "report", first, acme, 1, reportBody([site], [{ id: fileId, sha256: sha(bytes) }])))).toBe("applied");
  });

  test("uploads are checked: type by content, hash, size, reuse of an id, and the report's client", async () => {
    const acme = await client("Clínica Exemplo", "clinica-exemplo");
    const site = await project(acme, "Site institucional");
    const reportId = await report(acme, [site], "Semana");
    const fake = Buffer.from("<html><script>alert(1)</script></html>");
    expect(await outcome(upload(acme, reportId, fake))).toBe("type_mismatch");
    expect(await outcome(upload(acme, reportId, pdf("a"), { sha256: sha(pdf("b")) }))).toBe("hash_mismatch");
    expect(await outcome(upload(acme, reportId, new Uint8Array()))).toBe("empty_file");
    expect(await outcome(upload(acme, reportId, Buffer.concat([pdf("x"), Buffer.alloc(10 * 1024 * 1024)])))).toBe("too_large");
    expect(await outcome(upload(acme, reportId, pdf("a"), { name: "../../etc/passwd" }))).toBe("invalid_schema");
    expect(await outcome(upload(acme, reportId, pdf("a"), { contentType: "text/html" as never }))).toBe("invalid_schema");

    const id = await upload(acme, reportId, pdf("a"));
    expect(await outcome(upload(acme, reportId, pdf("a"), { id }))).toBe("applied");
    expect(await outcome(upload(acme, reportId, pdf("b"), { id }))).toBe("attachment_conflict");

    const other = await client("Escritório Modelo", "escritorio-modelo");
    expect(await outcome(upload(other, reportId, pdf("c")))).toBe("scope_mismatch");
    expect(await outcome(upload(newId("client"), reportId, pdf("d")))).toBe("unknown_client");
    const refused = await db().select().from(schema.adminEvent).where(eq(schema.adminEvent.action, "upload:attachment"));
    expect(refused.filter((event) => event.result.startsWith("refused:")).length).toBeGreaterThanOrEqual(7);
  });

  test("withdrawing the report, dropping the copy in a correction, or withdrawing the client deletes the file", async () => {
    const { acme, site, reportId, fileId, bytes } = await world();
    const key = `${acme}/${fileId}`;
    expect(await fileStore().get(key)).toEqual(bytes);

    // A correction without the copy deletes it.
    await send("upsert", "report", reportId, acme, 2, reportBody([site]));
    expect(await fileStore().get(key)).toBeNull();
    expect(await db().select().from(schema.attachment).where(eq(schema.attachment.id, fileId))).toEqual([]);

    // Withdrawing a report deletes its copies.
    const again = await upload(acme, reportId, pdf("nova"));
    await send("upsert", "report", reportId, acme, 3, reportBody([site], [{ id: again, sha256: sha(pdf("nova")) }]));
    await send("withdraw", "report", reportId, acme, 4);
    expect(await fileStore().get(`${acme}/${again}`)).toBeNull();

    // Withdrawing the client deletes every copy of it.
    const later = newId("report");
    const last = await upload(acme, later, pdf("ultima"));
    await send("withdraw", "client", acme, acme, 2);
    expect(await fileStore().get(`${acme}/${last}`)).toBeNull();
  });

  test("the purge removes copies never published after a day and files without a row after an hour", async () => {
    const { acme, fileId } = await world();
    const unlisted = await upload(acme, newId("report"), pdf("solta"));
    await fileStore().put(`${acme}/orphan_0000000001`, pdf("orfao"));
    const tomorrow = new Date(Date.now() + 2 * 86_400_000);
    expect(await sweepAttachments(tomorrow)).toEqual({ rows: 1, files: 1 });
    expect(await fileStore().get(`${acme}/${unlisted}`)).toBeNull();
    expect(await fileStore().get(`${acme}/orphan_0000000001`)).toBeNull();
    // The published copy stays.
    expect(await fileStore().get(`${acme}/${fileId}`)).not.toBeNull();
  });

  test("the upload route needs the owner token and stops reading past 10 MB", async () => {
    const acme = await client("Clínica Exemplo", "clinica-exemplo");
    const reportId = newId("report");
    const bytes = pdf("rota");
    const id = newId("file");
    const request = (token: string, body: Uint8Array, headers: Record<string, string> = {}) =>
      new Request(`http://localhost/api/v1/attachments/${id}`, {
        method: "PUT",
        body: new Blob([new Uint8Array(body)]),
        headers: {
          authorization: `Bearer ${token}`, "content-type": "application/pdf", "x-client-id": acme, "x-report-id": reportId,
          "x-content-sha256": sha(bytes), "x-file-name": encodeURIComponent("Relatório final.pdf"), ...headers,
        },
      });
    expect((await PUT(request("wrong-token-wrong-token-wrong-token-wrong", bytes))).status).toBe(401);
    expect((await PUT(request(process.env.OWNER_API_TOKEN!, Buffer.alloc(10 * 1024 * 1024 + 1)))).status).toBe(413);
    const created = await PUT(request(process.env.OWNER_API_TOKEN!, bytes));
    expect(created.status).toBe(201);
    expect(await created.json()).toEqual({ id, sha256: sha(bytes), size: bytes.length });
    expect((await PUT(request(process.env.OWNER_API_TOKEN!, bytes))).status).toBe(200);
    const [row] = await db().select().from(schema.attachment).where(eq(schema.attachment.id, id));
    expect(row?.name).toBe("Relatório final.pdf");
  });
});
