import { env } from "@/lib/env";
import { configuredApp, processQueue, reconcile } from "@/lib/github";
import { bearer, sameSecret } from "@/lib/owner";
import { refuse } from "@/lib/owner-route";

export const dynamic = "force-dynamic";

/// Works the GitHub queue, then reads back pull requests known only from webhooks. Called by a
/// scheduled task with CRON_SECRET, every minute or so while the connected mode is on.
export async function POST(request: Request) {
  if (!sameSecret(bearer(request), env().CRON_SECRET)) return refuse(401, "unauthorized", "A valid cron secret is required.");
  const queue = await processQueue();
  const reconciliation = await reconcile(configuredApp());
  return Response.json({ queue, reconciliation }, { headers: { "Cache-Control": "no-store" } });
}
