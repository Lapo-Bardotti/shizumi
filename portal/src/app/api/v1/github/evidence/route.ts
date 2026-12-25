import { evidenceAfter } from "@/lib/github";
import { ownerRoute, refuse } from "@/lib/owner-route";

export const dynamic = "force-dynamic";

/// Evidence changed after `cursor`, for the Mac to link to tasks. See docs/portal/api.md.
export const GET = ownerRoute(async (request) => {
  const query = new URL(request.url).searchParams;
  const cursor = Number(query.get("cursor") ?? 0);
  if (!Number.isSafeInteger(cursor) || cursor < 0) return refuse(422, "invalid_schema", "cursor must be a non-negative integer.");
  const limit = Math.min(Math.max(Number(query.get("limit")) || 200, 1), 1000);
  return Response.json(await evidenceAfter(cursor, limit));
});
