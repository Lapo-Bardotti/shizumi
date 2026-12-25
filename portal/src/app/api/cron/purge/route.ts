import { and, inArray, lt } from "drizzle-orm";
import { db, schema } from "@/db";
import { sweepAttachments } from "@/lib/attachments";
import { env } from "@/lib/env";
import { bearer, sameSecret } from "@/lib/owner";
import { refuse } from "@/lib/owner-route";

export const dynamic = "force-dynamic";
const days = (count: number) => new Date(Date.now() - count * 86_400_000);

/// Retention: access events go after 90 days by default, administration events after a
/// longer, separate period. Called by a scheduled task with CRON_SECRET.
export async function POST(request: Request) {
  if (!sameSecret(bearer(request), env().CRON_SECRET)) return refuse(401, "unauthorized", "A valid cron secret is required.");
  const access = await db().delete(schema.accessEvent).where(lt(schema.accessEvent.at, days(env().ACCESS_LOG_RETENTION_DAYS))).returning({ id: schema.accessEvent.id });
  const admin = await db().delete(schema.adminEvent).where(lt(schema.adminEvent.at, days(env().ADMIN_LOG_RETENTION_DAYS))).returning({ id: schema.adminEvent.id });
  // Old acknowledgements can go: a replay that late is refused by its revision instead.
  const operations = await db().delete(schema.operation).where(lt(schema.operation.createdAt, days(30))).returning({ id: schema.operation.id });
  // Processed deliveries stay 30 days for dedup and replay checks; their content is already gone.
  const deliveries = await db().delete(schema.githubDelivery).where(and(inArray(schema.githubDelivery.state, ["done", "ignored", "dead"]), lt(schema.githubDelivery.receivedAt, days(30)))).returning({ id: schema.githubDelivery.id });
  const codes = await db().delete(schema.verification).where(lt(schema.verification.expiresAt, new Date())).returning({ id: schema.verification.id });
  const attachments = await sweepAttachments();
  return Response.json({
    purged: {
      accessEvents: access.length, adminEvents: admin.length, operations: operations.length, expiredCodes: codes.length, githubDeliveries: deliveries.length,
      attachments: attachments.rows, orphanFiles: attachments.files,
    },
  });
}
