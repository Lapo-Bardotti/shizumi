import { startAuthorization } from "@/lib/github-oauth";
import { ownerRoute, refuse } from "@/lib/owner-route";

export const dynamic = "force-dynamic";

/// The owner asks for a GitHub authorisation address with a fresh, single-use state.
export const POST = ownerRoute(async () => {
  const started = await startAuthorization();
  if (!started) return refuse(503, "not_configured", "The GitHub App client id and secret are not configured.");
  return Response.json({ url: started.url, expiresAt: started.expiresAt.toISOString() });
});
