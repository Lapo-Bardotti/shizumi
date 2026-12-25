import * as access from "@/lib/access";
import { ownerRoute, refuse } from "@/lib/owner-route";

export const dynamic = "force-dynamic";

/// "Preview as the client": the read model one member gets, through the same module the portal
/// pages use. Nothing is written to the access log and nobody is impersonated.
export const GET = ownerRoute(async (request) => {
  const query = new URL(request.url).searchParams;
  const viewer = await access.previewViewer(query.get("membershipId") ?? "");
  if (!viewer) return refuse(404, "unknown_membership", "No membership with this id can be previewed.");
  const [overview, activities, projects, schedule, reports] = await Promise.all([
    access.overview(viewer), access.activities(viewer), access.projects(viewer), access.schedule(viewer), access.reports(viewer),
  ]);
  return Response.json({ client: { slug: viewer.slug, name: viewer.clientName }, member: { name: viewer.memberName }, overview, activities, projects, schedule, reports });
});
