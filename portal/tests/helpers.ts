import { randomBytes } from "node:crypto";
import type { Viewer } from "@/lib/access";
import { viewerFor } from "@/lib/access";
import { beginAcceptance, completeAcceptance } from "@/lib/invitations";
import type { Mail } from "@/lib/mail";
import { applyOperation, type Ack } from "@/lib/publish";
import type { MemberScope } from "@/lib/schemas";

/// Every message the code under test "sent".
export const outbox: Mail[] = [];

let counter = 0;
export const newId = (prefix = "id") => `${prefix}_${(++counter).toString().padStart(4, "0")}_${randomBytes(6).toString("hex")}`;
export const newToken = () => randomBytes(32).toString("base64url");

/// The last six-digit code mailed to `email`.
export function codeFor(email: string): string {
  const mail = outbox.filter((message) => message.to === email && /código de acesso é/.test(message.text)).at(-1);
  const code = mail?.text.match(/\b(\d{6})\b/)?.[1];
  if (!code) throw new Error(`no code was mailed to ${email}`);
  return code;
}

type Extra = { policyVersion?: number; republish?: boolean; operationId?: string };

export async function send(type: "upsert" | "withdraw" | "invite", kind: string, id: string, clientId: string, revision: number, payload?: unknown, extra: Extra = {}): Promise<Ack> {
  const { ack } = await applyOperation({
    operationId: extra.operationId ?? newId("op_0000000"), type, kind, id, clientId, revision, policyVersion: extra.policyVersion ?? 1,
    ...(extra.republish ? { republish: true } : {}), ...(payload === undefined ? {} : { payload }),
  });
  return ack;
}

/// The code a refused operation carries, or "applied".
export async function outcome(run: Promise<unknown>): Promise<string> {
  try {
    await run;
    return "applied";
  } catch (error) {
    return (error as { code?: string }).code ?? `threw:${(error as Error).message}`;
  }
}

export async function client(name: string, slug: string) {
  const id = newId("client");
  await send("upsert", "client", id, id, 1, { slug, name, timezone: "America/Sao_Paulo" });
  return id;
}

export async function project(clientId: string, name: string, more: Record<string, unknown> = {}) {
  const id = newId("project");
  await send("upsert", "project", id, clientId, 1, { name, status: "doing", ...more });
  return id;
}

/// Every project gets the same view as the top level, unless `byProject` is given.
export const scope = (projects: string[], more: Partial<MemberScope> = {}): MemberScope => {
  const { byProject, ...rest } = more;
  const view = {
    sections: { activities: true, schedule: true, reports: true },
    scheduleDetail: "all" as const,
    show: { durations: true, estimatedDates: true, dependencies: true, meetings: true, progress: true, forecastNotes: true },
    ...rest,
  };
  const { sections, scheduleDetail, show } = view;
  return { projects, ...view, byProject: byProject ?? projects.map((project) => ({ project, sections, scheduleDetail, show })) };
};

/// Publishes a membership and its invitation, as the Mac would. Returns the ids and the token.
export async function invite(clientId: string, email: string, memberScope: MemberScope, name = "Pessoa Convidada") {
  const membershipId = newId("member");
  await send("upsert", "membership", membershipId, clientId, 1, { email, name, access: "enabled", scope: memberScope });
  const token = newToken();
  const invitationId = newId("invite");
  await send("invite", "invitation", invitationId, clientId, 1, { membershipId, token, sendEmail: true });
  return { membershipId, invitationId, token };
}

/// Accepts an invitation the way a person does: confirm, receive the code, type it.
export async function accept(token: string, email: string): Promise<boolean> {
  if (!(await beginAcceptance(token))) return false;
  return (await completeAcceptance(token, codeFor(email), new Headers())) !== null;
}

/// A member with an accepted link, and the id of the identity behind it.
export async function member(clientId: string, slug: string, email: string, memberScope: MemberScope) {
  const made = await invite(clientId, email, memberScope);
  if (!(await accept(made.token, email))) throw new Error("the invitation was not accepted");
  const { db, schema } = await import("@/db");
  const { eq } = await import("drizzle-orm");
  const [row] = await db().select().from(schema.user).where(eq(schema.user.email, email));
  const viewer = await viewerFor(row!.id, slug);
  if (!viewer) throw new Error("the accepted member has no viewer");
  return { ...made, userId: row!.id, viewer: viewer as Viewer };
}

export async function task(clientId: string, projectId: string, title: string, more: Record<string, unknown> = {}) {
  const id = newId("task");
  await send("upsert", "task", id, clientId, 1, { projectId, title, status: "doing", ...more });
  return id;
}

export async function activity(clientId: string, projectId: string, title: string, more: Record<string, unknown> = {}) {
  const id = newId("activity");
  await send("upsert", "activity", id, clientId, 1, { projectId, title, type: "implementation", state: "done", occurredOn: "2026-12-01", ...more });
  return id;
}

export async function scheduleItem(clientId: string, projectId: string, title: string, more: Record<string, unknown> = {}) {
  const id = newId("item");
  await send("upsert", "scheduleItem", id, clientId, 1, {
    projectId, title, kind: "milestone", start: "2026-12-10", dateKind: "fixed", done: false, detail: "milestones", ...more,
  });
  return id;
}

export async function report(clientId: string, projectIds: string[], title: string, more: Record<string, unknown> = {}) {
  const id = newId("report");
  await send("upsert", "report", id, clientId, 1, {
    projectIds, title, cadence: "weekly", period: { from: "2026-11-30", to: "2026-12-06" }, version: 1, cutoffAt: "2026-12-06T21:00:00-03:00",
    sections: [{ heading: "Realizado", items: [`Resumo de ${title}`] }], ...more,
  });
  return id;
}
