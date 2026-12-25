import { and, eq, isNull } from "drizzle-orm";
import { db, schema } from "@/db";
import { ownerRoute } from "@/lib/owner-route";

export const dynamic = "force-dynamic";

/// What the server holds, by id and revision, with no content. The Mac compares it with its own
/// record after a restore and to show the state of each link.
export const GET = ownerRoute(async (request) => {
  const clientId = new URL(request.url).searchParams.get("clientId");
  const [clients, entities, memberships, invitations] = await Promise.all([
    db().select().from(schema.client).where(clientId ? eq(schema.client.id, clientId) : undefined),
    db().select({ kind: schema.entity.kind, id: schema.entity.id, clientId: schema.entity.clientId, revision: schema.entity.revision, withdrawnAt: schema.entity.withdrawnAt })
      .from(schema.entity).where(clientId ? eq(schema.entity.clientId, clientId) : undefined),
    db().select().from(schema.membership).where(clientId ? eq(schema.membership.clientId, clientId) : undefined),
    db().select().from(schema.invitation).where(and(isNull(schema.invitation.acceptedAt), isNull(schema.invitation.revokedAt))),
  ]);
  const now = Date.now();
  return Response.json({
    clients: clients.map((row) => ({ id: row.id, slug: row.slug, revision: row.revision, policyVersion: row.policyVersion, withdrawn: row.withdrawnAt !== null })),
    entities: entities.map((row) => ({ kind: row.kind, id: row.id, clientId: row.clientId, revision: row.revision, withdrawn: row.withdrawnAt !== null })),
    memberships: memberships.map((row) => {
      const pending = invitations.find((invite) => invite.membershipId === row.id && invite.expiresAt.getTime() > now);
      return {
        id: row.id, clientId: row.clientId, state: row.state, revision: row.revision, policyVersion: row.policyVersion,
        acceptedAt: row.acceptedAt?.toISOString() ?? null, lastAccessAt: row.lastAccessAt?.toISOString() ?? null,
        expiresAt: row.expiresAt?.toISOString() ?? null,
        pendingInvitation: pending ? { id: pending.id, expiresAt: pending.expiresAt.toISOString() } : null,
      };
    }),
  });
});
