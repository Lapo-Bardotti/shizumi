import { and, desc, eq, gt } from "drizzle-orm";
import { db, schema } from "@/db";
import { ownerRoute, refuse } from "@/lib/owner-route";

export const dynamic = "force-dynamic";

/// The two logs, read apart: `log=access` is what visitors did, `log=admin` what the owner's API did.
export const GET = ownerRoute(async (request) => {
  const query = new URL(request.url).searchParams;
  const log = query.get("log");
  if (log !== "access" && log !== "admin") return refuse(422, "invalid_schema", "log must be access or admin.");
  const table = log === "access" ? schema.accessEvent : schema.adminEvent;
  const since = query.get("since");
  const sinceDate = since ? new Date(since) : null;
  if (sinceDate && Number.isNaN(sinceDate.getTime())) return refuse(422, "invalid_schema", "since must be an ISO date and time.");
  const limit = Math.min(Math.max(Number(query.get("limit")) || 200, 1), 1000);
  const clientId = query.get("clientId");
  const events = await db().select().from(table)
    .where(and(clientId ? eq(table.clientId, clientId) : undefined, sinceDate ? gt(table.at, sinceDate) : undefined))
    .orderBy(desc(table.at)).limit(limit);
  return Response.json({ log, events: events.map((event) => ({ ...event, at: event.at.toISOString() })) });
});
