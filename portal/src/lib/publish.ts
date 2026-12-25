import { and, eq, inArray, isNull, sql } from "drizzle-orm";
import { createHash } from "node:crypto";
import { db, schema, type Transaction } from "@/db";
import { env } from "./env";
import { dropAttachments, removeFiles, requireAttachments } from "./attachments";
import { invitationMail, sendMail } from "./mail";
import type { ReportChange } from "./access";
import { notifyReport } from "./notify";
import { contentKinds, envelope, issues, payloads, type ContentKind, type Envelope, type Kind, type Payload } from "./schemas";

/// A refusal the Mac can act on. `code` is the contract (docs/portal/api.md); the message is for a person reading a log.
export class Refusal extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
    message: string,
    readonly details?: Record<string, unknown>,
  ) {
    super(message);
  }
}

export type Ack = {
  operationId: string;
  status: "applied";
  type: Envelope["type"];
  kind: Kind;
  id: string;
  revision: number;
  policyVersion: number;
  /// published, withdrawn, or the state of a membership or invitation after the operation.
  state: string;
  appliedAt: string;
  expiresAt?: string;
};

export const sha256 = (value: string) => createHash("sha256").update(value).digest("hex");

/// JSON with sorted keys, so the same operation hashes the same whatever order its fields came in.
function stable(value: unknown): string {
  if (Array.isArray(value)) return `[${value.map(stable).join(",")}]`;
  if (value && typeof value === "object") {
    const entries = Object.entries(value as Record<string, unknown>).filter(([, v]) => v !== undefined);
    return `{${entries.sort(([a], [b]) => (a < b ? -1 : 1)).map(([k, v]) => `${JSON.stringify(k)}:${stable(v)}`).join(",")}}`;
  }
  return JSON.stringify(value);
}

const isContent = (kind: Kind): kind is ContentKind => (contentKinds as readonly string[]).includes(kind);

/// Applies one operation of the owner in one transaction and returns its acknowledgement.
/// The same `operationId` with the same body returns the acknowledgement already given.
export async function applyOperation(raw: unknown): Promise<{ ack: Ack; replay: boolean }> {
  const parsed = envelope.safeParse(raw);
  if (!parsed.success) throw new Refusal(422, "invalid_schema", "The operation does not match the schema.", { issues: issues(parsed.error) });
  const op = parsed.data;
  let payload: unknown;
  if (op.type !== "withdraw") {
    const result = payloads[op.kind].safeParse(op.payload);
    if (!result.success) {
      throw new Refusal(422, "invalid_schema", `The payload does not match the schema of ${op.kind}.`, {
        issues: issues(result.error).map((issue) => ({ ...issue, path: `payload.${issue.path}` })),
      });
    }
    payload = result.data;
  }
  const bodyHash = sha256(stable(raw));

  try {
    const result: { ack: Ack; replay: boolean; notify?: ReportChange; removeFiles?: string[] } = await db().transaction(async (tx) => {
      // One operation id and one entity at a time, so a retry racing the first attempt waits for it.
      await tx.execute(sql`select pg_advisory_xact_lock(hashtext(${"op:" + op.operationId})), pg_advisory_xact_lock(hashtext(${op.kind + ":" + op.id}))`);
      const [seen] = await tx.select().from(schema.operation).where(eq(schema.operation.id, op.operationId));
      if (seen) {
        if (seen.bodyHash !== bodyHash) {
          throw new Refusal(409, "operation_conflict", "This operationId was already used with different content.");
        }
        return { ack: seen.ack as Ack, replay: true };
      }

      const now = new Date();
      const state = await apply(tx, op, payload, now);
      const ack: Ack = {
        operationId: op.operationId,
        status: "applied",
        type: op.type,
        kind: op.kind,
        id: op.id,
        revision: op.revision,
        policyVersion: op.policyVersion,
        state: state.state,
        appliedAt: now.toISOString(),
        ...(state.expiresAt ? { expiresAt: state.expiresAt.toISOString() } : {}),
      };
      await tx.insert(schema.operation).values({ id: op.operationId, bodyHash, ack, createdAt: now });
      await tx.insert(schema.adminEvent).values({
        at: now, operationId: op.operationId, action: `${op.type}:${op.kind}`, clientId: op.clientId, resource: op.id,
        revision: op.revision, result: `applied:${state.state}`,
      });
      return { ack, replay: false, notify: state.notify, removeFiles: state.removeFiles };
    });
    // After the commit: a rolled-back publication never sends anything nor deletes a file.
    await removeFiles(result.removeFiles);
    if (result.notify) await notifyReport(op.clientId, op.id, result.notify).catch(() => undefined);
    return { ack: result.ack, replay: result.replay };
  } catch (error) {
    if (error instanceof Refusal) {
      // Refusals are part of the administration trail too, without any content.
      await db().insert(schema.adminEvent).values({
        // The owner's token sent it, so the client it names is the owner's claim; members see only their own client's.
        operationId: op.operationId, action: `${op.type}:${op.kind}`, clientId: op.clientId, resource: op.id, revision: op.revision,
        result: `refused:${error.code}`,
      });
    }
    throw error;
  }
}

/// `notify` asks for the report e-mails of that change once the transaction is committed; `removeFiles`
/// names the attachment files to delete then.
type Applied = { state: string; expiresAt?: Date; notify?: ReportChange; removeFiles?: string[] };

async function apply(tx: Transaction, op: Envelope, payload: unknown, now: Date): Promise<Applied> {
  const [owner] = await tx.select().from(schema.client).where(eq(schema.client.id, op.clientId)).for("update");

  if (op.kind === "client") return applyClient(tx, op, payload as Payload<"client"> | undefined, owner, now);

  if (!owner) throw new Refusal(404, "unknown_client", "The client of this operation was never published.");
  // A policy that was tightened after this message was queued wins over the message.
  if (op.policyVersion < owner.policyVersion) {
    throw new Refusal(409, "stale_policy", "The operation was prepared under an older publication policy.", { currentPolicyVersion: owner.policyVersion });
  }
  if (op.type === "withdraw" && isContent(op.kind)) return withdrawContent(tx, op, now);
  if (owner.withdrawnAt) throw new Refusal(409, "client_withdrawn", "The client was withdrawn; nothing can be published to it.");

  if (op.kind === "membership") return applyMembership(tx, op, payload as Payload<"membership">, now);
  if (op.kind === "invitation") return applyInvitation(tx, op, payload as Payload<"invitation">, owner.name, now);
  if (isContent(op.kind)) return publishContent(tx, op, op.kind, payload, now);
  throw new Refusal(422, "invalid_schema", "Unsupported combination of type and kind.");
}

function requireNewer(current: number | undefined, op: Envelope) {
  if (current !== undefined && op.revision <= current) {
    throw new Refusal(409, "stale_revision", "A newer or equal revision is already stored.", { currentRevision: current });
  }
}

async function applyClient(
  tx: Transaction, op: Envelope, payload: Payload<"client"> | undefined, existing: typeof schema.client.$inferSelect | undefined, now: Date,
): Promise<Applied> {
  requireNewer(existing?.revision, op);
  if (existing && op.policyVersion < existing.policyVersion) {
    throw new Refusal(409, "stale_policy", "The policy version cannot go back.", { currentPolicyVersion: existing.policyVersion });
  }
  if (op.type === "withdraw") {
    if (!existing) throw new Refusal(404, "unknown_client", "The client of this operation was never published.");
    await tx.update(schema.client)
      .set({ revision: op.revision, policyVersion: op.policyVersion, withdrawnAt: existing.withdrawnAt ?? now, updatedAt: now })
      .where(eq(schema.client.id, op.id));
    // A withdrawn client keeps no file anywhere.
    return { state: "withdrawn", removeFiles: await dropAttachments(tx, op.id) };
  }
  if (!payload) throw new Refusal(422, "invalid_schema", "payload is required");
  if (existing?.withdrawnAt && !op.republish) throw new Refusal(409, "withdrawn", "The client was withdrawn. Publishing it again takes republish: true.");
  const [taken] = await tx.select({ id: schema.client.id }).from(schema.client).where(eq(schema.client.slug, payload.slug));
  if (taken && taken.id !== op.id) throw new Refusal(409, "slug_taken", "Another client already uses this address.");
  const values = { slug: payload.slug, name: payload.name, timezone: payload.timezone, logo: payload.logo ?? null, revision: op.revision, policyVersion: op.policyVersion, updatedAt: now, withdrawnAt: null };
  if (existing) {
    await tx.update(schema.client).set(values).where(eq(schema.client.id, op.id));
  } else {
    await tx.insert(schema.client).values({ id: op.id, ...values });
  }
  return { state: "published" };
}

async function projectsOf(tx: Transaction, clientId: string, ids: string[]) {
  if (ids.length === 0) return;
  const rows = await tx.select({ id: schema.entity.id }).from(schema.entity)
    .where(and(eq(schema.entity.kind, "project"), eq(schema.entity.clientId, clientId), inArray(schema.entity.id, ids)));
  if (rows.length !== new Set(ids).size) {
    throw new Refusal(422, "scope_mismatch", "A referenced project was not published for this client.");
  }
}

async function publishContent(tx: Transaction, op: Envelope, kind: ContentKind, payload: unknown, now: Date): Promise<Applied> {
  const [existing] = await tx.select().from(schema.entity).where(and(eq(schema.entity.kind, kind), eq(schema.entity.id, op.id)));
  // An id never changes client: that would move published content across tenants.
  if (existing && existing.clientId !== op.clientId) throw new Refusal(422, "scope_mismatch", "This id belongs to another client.");
  requireNewer(existing?.revision, op);
  if (existing?.withdrawnAt && !op.republish) {
    throw new Refusal(409, "withdrawn", "This item was withdrawn. Publishing it again takes republish: true.");
  }

  let projectIds: string[];
  let sortDate: string | null = null;
  switch (kind) {
    case "project":
      projectIds = [op.id];
      break;
    case "report": {
      const data = payload as Payload<"report">;
      projectIds = [...new Set(data.projectIds)];
      sortDate = data.period.to;
      await requireAttachments(tx, op.clientId, op.id, data.attachments ?? []);
      break;
    }
    case "activity": {
      const data = payload as Payload<"activity">;
      projectIds = [data.projectId];
      sortDate = data.occurredOn;
      await projectsOf(tx, op.clientId, data.additionalProjectIds ?? []);
      break;
    }
    case "scheduleItem": {
      const data = payload as Payload<"scheduleItem">;
      projectIds = [data.projectId];
      sortDate = data.start;
      break;
    }
    case "dependency": {
      const data = payload as Payload<"dependency">;
      projectIds = [data.projectId];
      const ends = await tx.select({ id: schema.entity.id }).from(schema.entity)
        .where(and(eq(schema.entity.kind, "scheduleItem"), eq(schema.entity.clientId, op.clientId), inArray(schema.entity.id, [data.fromId, data.toId])));
      if (ends.length !== 2) throw new Refusal(422, "scope_mismatch", "Both ends of a dependency must be published schedule items of this client.");
      break;
    }
    case "task": {
      const data = payload as Payload<"task">;
      projectIds = [data.projectId];
      sortDate = data.estimatedDate ?? null;
      break;
    }
  }
  if (kind !== "project") await projectsOf(tx, op.clientId, projectIds);

  const values = {
    clientId: op.clientId, projectIds, sortDate, payload, revision: op.revision, policyVersion: op.policyVersion, updatedAt: now, withdrawnAt: null,
  };
  if (existing) {
    await tx.update(schema.entity)
      .set({ ...values, publishedAt: existing.withdrawnAt ? now : existing.publishedAt })
      .where(and(eq(schema.entity.kind, kind), eq(schema.entity.id, op.id)));
  } else {
    await tx.insert(schema.entity).values({ kind, id: op.id, publishedAt: now, ...values });
  }
  // A copy the new revision no longer lists is deleted with it.
  const removeFiles = kind === "report"
    ? await dropAttachments(tx, op.clientId, op.id, ((payload as Payload<"report">).attachments ?? []).map((item) => item.id))
    : undefined;
  // A report's first appearance is news; a later revision with other content is a correction, mailed only to
  // those who asked for every change. A republication or a resend of the same content is not mailed.
  const notify: ReportChange | undefined = kind !== "report" ? undefined
    : !existing ? "new"
    : !existing.withdrawnAt && stable(existing.payload) !== stable(payload) ? "corrected" : undefined;
  return { state: "published", notify, removeFiles };
}

/// A tombstone. It is written even for an item this server never saw, so the publication that was
/// overtaken by its own withdrawal cannot show up afterwards.
async function withdrawContent(tx: Transaction, op: Envelope, now: Date): Promise<Applied> {
  const [existing] = await tx.select().from(schema.entity).where(and(eq(schema.entity.kind, op.kind), eq(schema.entity.id, op.id)));
  if (existing && existing.clientId !== op.clientId) throw new Refusal(422, "scope_mismatch", "This id belongs to another client.");
  requireNewer(existing?.revision, op);
  if (existing) {
    await tx.update(schema.entity)
      // The content goes with the withdrawal: only the fact that it existed stays.
      .set({ payload: {}, revision: op.revision, policyVersion: op.policyVersion, withdrawnAt: existing.withdrawnAt ?? now, updatedAt: now })
      .where(and(eq(schema.entity.kind, op.kind), eq(schema.entity.id, op.id)));
  } else {
    await tx.insert(schema.entity).values({
      kind: op.kind, id: op.id, clientId: op.clientId, projectIds: [], payload: {}, revision: op.revision, policyVersion: op.policyVersion,
      publishedAt: now, updatedAt: now, withdrawnAt: now,
    });
  }
  return { state: "withdrawn", removeFiles: op.kind === "report" ? await dropAttachments(tx, op.clientId, op.id) : undefined };
}

async function applyMembership(tx: Transaction, op: Envelope, payload: Payload<"membership">, now: Date): Promise<Applied> {
  const [existing] = await tx.select().from(schema.membership).where(eq(schema.membership.id, op.id)).for("update");
  if (existing && existing.clientId !== op.clientId) throw new Refusal(422, "scope_mismatch", "This id belongs to another client.");
  requireNewer(existing?.revision, op);
  // Revocation is final. Giving access again takes a new membership and a new invitation.
  if (existing?.state === "revoked") throw new Refusal(409, "revoked", "This membership was revoked and cannot be changed.");
  if (existing?.userId && existing.email !== payload.email) {
    throw new Refusal(422, "email_locked", "The address of an accepted membership cannot change.");
  }
  const state =
    payload.access === "revoked" ? "revoked" : payload.access === "suspended" ? "suspended" : existing?.acceptedAt ? "active" : "invited";
  const values = {
    clientId: op.clientId, email: payload.email, name: payload.name, state, scope: payload.scope,
    expiresAt: payload.expiresAt ? new Date(payload.expiresAt) : null, revision: op.revision, policyVersion: op.policyVersion, updatedAt: now,
  };
  if (existing) {
    await tx.update(schema.membership).set(values).where(eq(schema.membership.id, op.id));
  } else {
    await tx.insert(schema.membership).values({ id: op.id, ...values });
  }
  if (state === "revoked") {
    await tx.update(schema.invitation).set({ revokedAt: now })
      .where(and(eq(schema.invitation.membershipId, op.id), isNull(schema.invitation.acceptedAt), isNull(schema.invitation.revokedAt)));
  }
  return { state };
}

async function applyInvitation(tx: Transaction, op: Envelope, payload: Payload<"invitation">, clientName: string, now: Date): Promise<Applied> {
  const [member] = await tx.select().from(schema.membership).where(eq(schema.membership.id, payload.membershipId)).for("update");
  if (!member || member.clientId !== op.clientId) throw new Refusal(404, "unknown_membership", "The membership of this invitation does not exist for this client.");
  if (member.state === "revoked" || member.state === "suspended") throw new Refusal(409, "revoked", "A revoked or suspended membership cannot be invited.");
  if (member.acceptedAt) throw new Refusal(409, "already_accepted", "This membership was already accepted.");
  const tokenHash = sha256(payload.token);
  const [reused] = await tx.select({ id: schema.invitation.id }).from(schema.invitation).where(eq(schema.invitation.tokenHash, tokenHash));
  if (reused) throw new Refusal(409, "token_reused", "This token was already used by another invitation.");
  // Sending again invalidates the invitation sent before.
  await tx.update(schema.invitation).set({ revokedAt: now })
    .where(and(eq(schema.invitation.membershipId, member.id), isNull(schema.invitation.acceptedAt), isNull(schema.invitation.revokedAt)));
  const hours = env().INVITATION_HOURS;
  const expiresAt = new Date(now.getTime() + hours * 3_600_000);
  await tx.insert(schema.invitation).values({ id: op.id, membershipId: member.id, tokenHash, expiresAt, createdAt: now });
  if (payload.sendEmail) {
    // Inside the transaction on purpose: if the message cannot be sent nothing is stored and the Mac retries.
    await sendMail(invitationMail(member.email, member.name, clientName, `${env().APP_URL}/convite/${payload.token}`, hours));
  }
  return { state: "invited", expiresAt };
}
