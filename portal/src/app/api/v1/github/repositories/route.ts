import { z } from "zod";
import { db, schema } from "@/db";
import { declareRepositories, repoPath } from "@/lib/github";
import { ownerRoute, refuse } from "@/lib/owner-route";
import { issues } from "@/lib/schemas";

export const dynamic = "force-dynamic";

const body = z.strictObject({
  repositories: z.array(z.strictObject({
    id: z.number().int().positive().max(Number.MAX_SAFE_INTEGER),
    installationId: z.number().int().positive().max(Number.MAX_SAFE_INTEGER),
    fullName: z.string().max(201).refine((name) => {
      try {
        return Boolean(repoPath(name));
      } catch {
        return false;
      }
    }, "must be owner/name"),
  })).max(500),
});

/// What the service monitors, and the state of each installation it heard about.
export const GET = ownerRoute(async () => {
  const [repositories, installations] = await Promise.all([db().select().from(schema.githubRepository), db().select().from(schema.githubInstallation)]);
  return Response.json({
    repositories: repositories.map((row) => ({ id: row.id, installationId: row.installationId, fullName: row.fullName })),
    installations: installations.map((row) => ({ id: row.id, state: row.state })),
  });
});

/// The Mac declares the whole list. Anything left out stops being monitored and its data goes.
export const PUT = ownerRoute(async (request) => {
  let parsed: unknown;
  try {
    parsed = JSON.parse(await request.text());
  } catch {
    return refuse(400, "invalid_json", "The body is not valid JSON.");
  }
  const result = body.safeParse(parsed);
  if (!result.success) {
    return refuse(422, "invalid_schema", "The body does not match the schema.", { issues: issues(result.error) });
  }
  return Response.json(await declareRepositories(result.data.repositories));
});
