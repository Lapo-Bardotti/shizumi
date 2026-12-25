import { and, eq, inArray, lt, notInArray, sql } from "drizzle-orm";
import { createHash } from "node:crypto";
import { z } from "zod";
import { db, schema, type Transaction } from "@/db";
import { logAccess, reportAttachment, viewerFor } from "./access";
import { fileStore } from "./files";
import { Refusal } from "./publish";
import { issues } from "./schemas";

// Report attachments: the Mac uploads an explicit copy of a
// file, the report lists it by id and hash, and every download checks the member's access again. There is
// no public link to a file and no URL that works without a session.

export const maxAttachmentBytes = 10 * 1024 * 1024;

/// The types accepted and the first bytes each must start with. The declared type alone is not trusted.
const signatures = {
  "application/pdf": [0x25, 0x50, 0x44, 0x46, 0x2d],
  "image/png": [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a],
  "image/jpeg": [0xff, 0xd8, 0xff],
} as const;
export type AttachmentType = keyof typeof signatures;

const id = z.string().regex(/^[A-Za-z0-9_-]{8,64}$/);
const upload = z.strictObject({
  id,
  clientId: id,
  reportId: id,
  // A name to show and to save as. No folders and no control characters.
  name: z.string().trim().min(1).max(200).refine((name) => !/[/\\\u0000-\u001f\u007f]/.test(name)),
  contentType: z.enum(Object.keys(signatures) as [AttachmentType, ...AttachmentType[]]),
  sha256: z.string().regex(/^[a-f0-9]{64}$/),
});
export type Upload = z.input<typeof upload>;

export const keyOf = (row: { clientId: string; id: string }) => `${row.clientId}/${row.id}`;
const hash = (bytes: Uint8Array) => createHash("sha256").update(bytes).digest("hex");

export type Stored = { id: string; sha256: string; size: number; replay: boolean };

/// Stores one uploaded copy. The same id with the same content is answered again without change; the same
/// id with anything different is refused, so a copy already listed by a report can never be swapped.
export async function storeAttachment(raw: Upload, bytes: Uint8Array): Promise<Stored> {
  const parsed = upload.safeParse(raw);
  if (!parsed.success) throw new Refusal(422, "invalid_schema", "The attachment does not match the schema.", { issues: issues(parsed.error) });
  const meta = parsed.data;
  try {
    if (bytes.length === 0) throw new Refusal(422, "empty_file", "The file is empty.");
    if (bytes.length > maxAttachmentBytes) throw new Refusal(413, "too_large", "The file is larger than 10 MB.");
    if (!signatures[meta.contentType].every((byte, index) => bytes[index] === byte)) {
      throw new Refusal(422, "type_mismatch", "The content does not match the declared type.");
    }
    if (hash(bytes) !== meta.sha256) throw new Refusal(422, "hash_mismatch", "The content does not match its hash.");

    return await db().transaction(async (tx) => {
      await tx.execute(sql`select pg_advisory_xact_lock(hashtext(${"attachment:" + meta.id}))`);
      const [owner] = await tx.select().from(schema.client).where(eq(schema.client.id, meta.clientId));
      if (!owner) throw new Refusal(404, "unknown_client", "The client of this attachment was never published.");
      if (owner.withdrawnAt) throw new Refusal(409, "client_withdrawn", "The client was withdrawn; nothing can be attached.");
      const [report] = await tx.select({ clientId: schema.entity.clientId }).from(schema.entity)
        .where(and(eq(schema.entity.kind, "report"), eq(schema.entity.id, meta.reportId)));
      if (report && report.clientId !== meta.clientId) throw new Refusal(422, "scope_mismatch", "This report belongs to another client.");

      const [existing] = await tx.select().from(schema.attachment).where(eq(schema.attachment.id, meta.id));
      if (existing) {
        const same = existing.clientId === meta.clientId && existing.reportId === meta.reportId && existing.sha256 === meta.sha256
          && existing.contentType === meta.contentType && existing.name === meta.name;
        if (!same) throw new Refusal(409, "attachment_conflict", "This attachment id was already used with different content.");
        // A copy lost by the store (restore, purge race) is written again from the same bytes.
        if (!(await fileStore().get(keyOf(existing)))) await fileStore().put(keyOf(existing), bytes);
        return { id: meta.id, sha256: meta.sha256, size: bytes.length, replay: true };
      }
      const now = new Date();
      await fileStore().put(keyOf(meta), bytes);
      await tx.insert(schema.attachment).values({ ...meta, size: bytes.length, createdAt: now });
      await tx.insert(schema.adminEvent).values({
        at: now, action: "upload:attachment", clientId: meta.clientId, resource: meta.id, result: "applied:stored",
      });
      return { id: meta.id, sha256: meta.sha256, size: bytes.length, replay: false };
    });
  } catch (error) {
    if (error instanceof Refusal) {
      await db().insert(schema.adminEvent).values({ action: "upload:attachment", clientId: null, resource: meta.id, result: `refused:${error.code}` });
    }
    throw error;
  }
}

/// Checks that every attachment a report lists was uploaded for that report with that hash.
export async function requireAttachments(tx: Transaction, clientId: string, reportId: string, listed: { id: string; sha256: string }[]) {
  if (listed.length === 0) return;
  const found = await tx.select().from(schema.attachment)
    .where(and(eq(schema.attachment.clientId, clientId), eq(schema.attachment.reportId, reportId), inArray(schema.attachment.id, listed.map((item) => item.id))));
  const ok = listed.every((item) => found.some((row) => row.id === item.id && row.sha256 === item.sha256));
  if (!ok) throw new Refusal(422, "unknown_attachment", "An attachment was not uploaded for this report, or its content differs.");
}

/// Deletes the rows of a client's attachments (of one report, except `keep`) and returns the keys whose
/// files must go once the transaction is committed.
export async function dropAttachments(tx: Transaction, clientId: string, reportId?: string, keep: string[] = []): Promise<string[]> {
  const gone = await tx.delete(schema.attachment).where(and(
    eq(schema.attachment.clientId, clientId),
    reportId ? eq(schema.attachment.reportId, reportId) : undefined,
    keep.length > 0 ? notInArray(schema.attachment.id, keep) : undefined,
  )).returning({ id: schema.attachment.id, clientId: schema.attachment.clientId });
  return gone.map(keyOf);
}

export async function removeFiles(keys: string[] = []): Promise<void> {
  for (const key of keys) await fileStore().remove(key).catch(() => undefined);
}

/// One download by a signed-in person. Access, the report's current listing and the file's hash are all
/// checked on this request; any failure is the same 404, logged as a refusal.
export async function downloadAttachment(userId: string, slug: string, reportId: string, attachmentId: string): Promise<Response> {
  const viewer = await viewerFor(userId, slug);
  const file = viewer ? await reportAttachment(viewer, reportId, attachmentId) : null;
  const bytes = file ? await fileStore().get(file.key) : null;
  if (!viewer || !file || !bytes || hash(bytes) !== file.sha256) {
    await logAccess({ viewer, userId, action: "denied", resource: `${slug}:anexo:${attachmentId}`, result: "denied" });
    return new Response("Não encontrado.", { status: 404, headers: { "Content-Type": "text/plain; charset=utf-8", "Cache-Control": "private, no-store" } });
  }
  await logAccess({ viewer, action: "view", resource: `anexo:${attachmentId}`, result: "ok" });
  return new Response(new Uint8Array(bytes), {
    headers: {
      "Content-Type": file.contentType,
      "Content-Length": String(bytes.length),
      // Always saved, never rendered inside the portal's origin.
      "Content-Disposition": `attachment; filename*=UTF-8''${encodeURIComponent(file.name)}`,
      "Content-Security-Policy": "default-src 'none'; sandbox",
      "X-Content-Type-Options": "nosniff",
      "X-Robots-Tag": "noindex, nofollow",
      "Cache-Control": "private, no-store",
    },
  });
}

/// Retention: copies never listed by a published report a day after upload, and files without a row an
/// hour after they were written (an interrupted upload). Returns how many of each went.
export async function sweepAttachments(now = new Date()): Promise<{ rows: number; files: number }> {
  const stale = await db().select().from(schema.attachment).where(lt(schema.attachment.createdAt, new Date(now.getTime() - 86_400_000)));
  let rows = 0;
  for (const row of stale) {
    const [report] = await db().select().from(schema.entity)
      .where(and(eq(schema.entity.kind, "report"), eq(schema.entity.id, row.reportId), eq(schema.entity.clientId, row.clientId)));
    const listed = !report?.withdrawnAt && ((report?.payload as { attachments?: { id: string }[] } | undefined)?.attachments ?? []).some((item) => item.id === row.id);
    if (listed) continue;
    await db().delete(schema.attachment).where(eq(schema.attachment.id, row.id));
    await removeFiles([keyOf(row)]);
    rows += 1;
  }
  const known = new Set((await db().select({ id: schema.attachment.id, clientId: schema.attachment.clientId }).from(schema.attachment)).map(keyOf));
  let files = 0;
  for (const file of await fileStore().list()) {
    if (known.has(file.key) || file.writtenAt.getTime() > now.getTime() - 3_600_000) continue;
    await removeFiles([file.key]);
    files += 1;
  }
  return { rows, files };
}
