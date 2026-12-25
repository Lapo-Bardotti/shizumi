import { ownerRoute, refuse } from "@/lib/owner-route";
import { applyOperation } from "@/lib/publish";

export const dynamic = "force-dynamic";
const maxBytes = 256 * 1024;

/// One operation of the owner per request. See docs/portal/api.md.
export const POST = ownerRoute(async (request) => {
  const text = await request.text();
  if (Buffer.byteLength(text) > maxBytes) return refuse(413, "too_large", "The operation is larger than 256 KB.");
  let body: unknown;
  try {
    body = JSON.parse(text);
  } catch {
    return refuse(400, "invalid_json", "The body is not valid JSON.");
  }
  const { ack, replay } = await applyOperation(body);
  return Response.json(ack, { status: replay ? 200 : 201, headers: replay ? { "Idempotent-Replay": "true" } : {} });
});
