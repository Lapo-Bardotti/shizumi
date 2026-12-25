import { and, eq, gt, isNull } from "drizzle-orm";
import { randomUUID } from "node:crypto";
import { db, schema } from "@/db";
import { logAccess } from "./access";
import { auth } from "./auth";
import { sha256 } from "./publish";

export type PendingInvitation = { invitationId: string; membershipId: string; email: string; memberName: string; clientName: string; slug: string };

/// The invitation behind a token while it can still be accepted, or null. Reading it changes
/// nothing: mail scanners open links, and a GET must not consume the invitation.
/// Every reason for refusal gives the same null, so the answer does not say whether a token existed.
export async function pendingInvitation(token: string): Promise<PendingInvitation | null> {
  if (!/^[A-Za-z0-9_-]{43,128}$/.test(token)) return null;
  const [row] = await db()
    .select({ invitation: schema.invitation, member: schema.membership, client: schema.client })
    .from(schema.invitation)
    .innerJoin(schema.membership, eq(schema.membership.id, schema.invitation.membershipId))
    .innerJoin(schema.client, eq(schema.client.id, schema.membership.clientId))
    .where(and(
      eq(schema.invitation.tokenHash, sha256(token)), isNull(schema.invitation.acceptedAt), isNull(schema.invitation.revokedAt),
      gt(schema.invitation.expiresAt, new Date()), eq(schema.membership.state, "invited"), isNull(schema.client.withdrawnAt),
    ));
  if (!row) return null;
  return {
    invitationId: row.invitation.id, membershipId: row.member.id, email: row.member.email, memberName: row.member.name,
    clientName: row.client.name, slug: row.client.slug,
  };
}

/// "r•••••@exemplo.com": enough for the invited person to recognise the mailbox, not enough to learn it.
export function maskEmail(email: string): string {
  const [name = "", domain = ""] = email.split("@");
  return `${name.slice(0, 1)}•••••@${domain}`;
}

/// The explicit act of accepting: a code goes to the address the invitation was made for, and to
/// no other. The person cannot choose where it is sent.
export async function beginAcceptance(token: string): Promise<PendingInvitation | null> {
  const pending = await pendingInvitation(token);
  if (!pending) return null;
  // Sign-up is closed: the identity is created here, for this address only.
  await db().insert(schema.user).values({ id: randomUUID(), name: pending.memberName, email: pending.email }).onConflictDoNothing({ target: schema.user.email });
  await auth().api.sendVerificationOTP({ body: { email: pending.email, type: "sign-in" } });
  return pending;
}

/// Proves the address with the code, then binds the link to that identity. The invitation is
/// marked used in the same statement that checks it is still unused, so it is accepted once.
export async function completeAcceptance(token: string, code: string, headers: Headers): Promise<{ slug: string } | null> {
  const pending = await pendingInvitation(token);
  if (!pending) return null;
  let userId: string;
  try {
    const signedIn = await auth().api.signInEmailOTP({ body: { email: pending.email, otp: code }, headers });
    userId = signedIn.user.id;
  } catch {
    return null;
  }
  const accepted = await db().transaction(async (tx) => {
    const now = new Date();
    const used = await tx.update(schema.invitation).set({ acceptedAt: now })
      .where(and(eq(schema.invitation.id, pending.invitationId), isNull(schema.invitation.acceptedAt), isNull(schema.invitation.revokedAt), gt(schema.invitation.expiresAt, now)))
      .returning({ id: schema.invitation.id });
    if (used.length === 0) return false;
    const bound = await tx.update(schema.membership).set({ userId, state: "active", acceptedAt: now, updatedAt: now })
      .where(and(eq(schema.membership.id, pending.membershipId), eq(schema.membership.state, "invited")))
      .returning({ id: schema.membership.id, clientId: schema.membership.clientId });
    if (bound.length === 0) throw new Error("membership changed while accepting");
    return true;
  }).catch(() => false);
  if (!accepted) return null;
  await logAccess({ userId, action: "accept_invitation", resource: `membership:${pending.membershipId}`, result: "ok" });
  return { slug: pending.slug };
}
