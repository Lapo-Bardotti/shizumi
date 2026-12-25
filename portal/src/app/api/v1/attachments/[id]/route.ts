import { maxAttachmentBytes, storeAttachment } from "@/lib/attachments";
import { ownerRoute, refuse } from "@/lib/owner-route";

export const dynamic = "force-dynamic";

/// Reads the body up to the limit and stops there, whatever Content-Length claimed.
async function capped(request: Request): Promise<Uint8Array | null> {
  if (Number(request.headers.get("content-length") ?? 0) > maxAttachmentBytes) return null;
  const chunks: Uint8Array[] = [];
  let total = 0;
  const reader = request.body?.getReader();
  while (reader) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.length;
    if (total > maxAttachmentBytes) {
      await reader.cancel();
      return null;
    }
    chunks.push(value);
  }
  return Buffer.concat(chunks);
}

/// One copy of a file the owner attached to a report. See docs/portal/api.md, "Attachments".
export const PUT = ownerRoute(async (request) => {
  const id = decodeURIComponent(new URL(request.url).pathname.split("/").at(-1) ?? "");
  let name: string;
  try {
    name = decodeURIComponent(request.headers.get("x-file-name") ?? "");
  } catch {
    return refuse(422, "invalid_schema", "X-File-Name is not valid percent-encoding.");
  }
  const bytes = await capped(request);
  if (!bytes) return refuse(413, "too_large", "The file is larger than 10 MB.");
  const stored = await storeAttachment({
    id, name,
    clientId: request.headers.get("x-client-id") ?? "",
    reportId: request.headers.get("x-report-id") ?? "",
    contentType: (request.headers.get("content-type") ?? "").split(";")[0]!.trim() as never,
    sha256: request.headers.get("x-content-sha256") ?? "",
  }, bytes);
  return Response.json({ id: stored.id, sha256: stored.sha256, size: stored.size }, {
    status: stored.replay ? 200 : 201, headers: stored.replay ? { "Idempotent-Replay": "true" } : {},
  });
});
