import { and, asc, eq, isNull } from "drizzle-orm";
import { createHmac } from "node:crypto";
import { db, schema } from "@/db";
import { env } from "./env";
import { sameSecret } from "./owner";

// The owner's minimal web console: urgent suspension or revocation of one link when the
// Mac is far away. It reads names, addresses and states, never published content. The Mac stays the
// canonical record and is told by the state it reads on its next reconciliation.

export const adminCookie = "portal_admin";
/// Short on purpose: the console is for an emergency, not a place to stay signed in.
export const adminSessionSeconds = 15 * 60;

export const consoleEnabled = () => env().ADMIN_CONSOLE === "true";

const signature = (expires: number) =>
  createHmac("sha256", env().BETTER_AUTH_SECRET).update(`admin-console:${expires}`).digest("base64url");

/// A value only this server can make: an expiry and its signature, nothing else.
export function adminSession(now = Date.now()): string {
  const expires = now + adminSessionSeconds * 1000;
  return `${expires}.${signature(expires)}`;
}

export function isAdminSession(value: string | undefined, now = Date.now()): boolean {
  if (!consoleEnabled() || !value) return false;
  const [stamp, mac] = value.split(".");
  const expires = Number(stamp);
  return Number.isSafeInteger(expires) && expires > now && expires <= now + adminSessionSeconds * 1000 && sameSecret(mac, signature(expires));
}

/// The owner proves the console with the Mac's token, compared in constant time.
export const isOwnerToken = (presented: string) => sameSecret(presented, env().OWNER_API_TOKEN);

export type ConsoleMember = { id: string; name: string; email: string; state: string; lastAccessAt: Date | null; expiresAt: Date | null };
export type ConsoleClient = { id: string; name: string; slug: string; timezone: string; withdrawn: boolean; members: ConsoleMember[] };

export async function consoleClients(): Promise<ConsoleClient[]> {
  const clients = await db().select().from(schema.client).orderBy(asc(schema.client.name));
  const members = await db().select().from(schema.membership).orderBy(asc(schema.membership.name));
  return clients.map((client) => ({
    id: client.id, name: client.name, slug: client.slug, timezone: client.timezone, withdrawn: client.withdrawnAt !== null,
    members: members.filter((member) => member.clientId === client.id).map((member) => ({
      id: member.id, name: member.name, email: member.email, state: member.state, lastAccessAt: member.lastAccessAt, expiresAt: member.expiresAt,
    })),
  }));
}

/// Suspends or revokes one link at once. Authorisation is read from the membership on every request,
/// so the person loses access on their next page without waiting for a session to end. Revoking also
/// cancels pending invitations and, as anywhere else, is final.
export async function setMemberAccess(membershipId: string, state: "suspended" | "revoked"): Promise<boolean> {
  return db().transaction(async (tx) => {
    const [member] = await tx.select().from(schema.membership).where(eq(schema.membership.id, membershipId)).for("update");
    if (!member || member.state === "revoked" || member.state === state) return false;
    const now = new Date();
    await tx.update(schema.membership).set({ state, updatedAt: now }).where(eq(schema.membership.id, membershipId));
    if (state === "revoked") {
      await tx.update(schema.invitation).set({ revokedAt: now })
        .where(and(eq(schema.invitation.membershipId, membershipId), isNull(schema.invitation.acceptedAt), isNull(schema.invitation.revokedAt)));
    }
    await tx.insert(schema.adminEvent).values({
      at: now, action: `console:${state === "revoked" ? "revoke" : "suspend"}`, clientId: member.clientId, resource: membershipId, result: "applied",
    });
    return true;
  });
}

export async function logConsole(action: "sign_in" | "denied" | "sign_out"): Promise<void> {
  await db().insert(schema.adminEvent).values({ action: `console:${action}`, result: action === "denied" ? "refused" : "ok" });
}
