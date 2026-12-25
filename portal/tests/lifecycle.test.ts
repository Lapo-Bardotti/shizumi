import { eq, sql } from "drizzle-orm";
import { describe, expect, test } from "vitest";
import * as access from "@/lib/access";
import { db, schema } from "@/db";
import { auth } from "@/lib/auth";
import { beginAcceptance, completeAcceptance, pendingInvitation } from "@/lib/invitations";
import { accept, activity, client, codeFor, invite, member, newId, newToken, outbox, outcome, project, scope, send } from "./helpers";

// Invitations, access, revocation and the access log.

async function world() {
  const acme = await client("Clínica Exemplo", "clinica-exemplo");
  const site = await project(acme, "Site institucional");
  await activity(acme, site, "Layout aprovado");
  return { acme, site };
}

describe("invitations", () => {
  test("opening the link consumes nothing; accepting works once", async () => {
    const { acme, site } = await world();
    const { token } = await invite(acme, "ana@exemplo.test", scope([site]));
    // A mail scanner opens the link a few times.
    for (let i = 0; i < 3; i++) expect(await pendingInvitation(token)).not.toBeNull();
    expect(await db().select().from(schema.user)).toEqual([]);
    expect(await accept(token, "ana@exemplo.test")).toBe(true);
    // Used: the same link is now worth nothing, to anyone.
    expect(await pendingInvitation(token)).toBeNull();
    expect(await beginAcceptance(token)).toBeNull();
    expect(await completeAcceptance(token, "000000", new Headers())).toBeNull();
  });

  test("an expired, replaced, unknown or malformed invitation is refused the same way", async () => {
    const { acme, site } = await world();
    const expired = await invite(acme, "ana@exemplo.test", scope([site]));
    await db().update(schema.invitation).set({ expiresAt: new Date(Date.now() - 1000) }).where(eq(schema.invitation.id, expired.invitationId));
    const replaced = await invite(acme, "bruno@exemplo.test", scope([site]));
    const fresh = newToken();
    await send("invite", "invitation", newId("invite"), acme, 1, { membershipId: replaced.membershipId, token: fresh, sendEmail: false });
    for (const token of [expired.token, replaced.token, newToken(), "curto", "../../etc/passwd"]) {
      expect(await pendingInvitation(token)).toBeNull();
      expect(await beginAcceptance(token)).toBeNull();
    }
    expect(await pendingInvitation(fresh)).not.toBeNull();
    // The same token cannot back two invitations.
    expect(await outcome(send("invite", "invitation", newId("invite"), acme, 1, { membershipId: replaced.membershipId, token: fresh, sendEmail: false }))).toBe("token_reused");
  });

  test("the code goes only to the invited address, and a wrong code accepts nothing", async () => {
    const { acme, site } = await world();
    const { token, membershipId } = await invite(acme, "ana@exemplo.test", scope([site]));
    outbox.length = 0;
    await beginAcceptance(token);
    expect(outbox.map((mail) => mail.to)).toEqual(["ana@exemplo.test"]);
    const right = codeFor("ana@exemplo.test");
    const wrong = right === "000000" ? "111111" : "000000";
    // Three wrong attempts burn the code; the right one no longer works.
    for (let i = 0; i < 3; i++) expect(await completeAcceptance(token, wrong, new Headers())).toBeNull();
    expect(await completeAcceptance(token, right, new Headers())).toBeNull();
    const [row] = await db().select().from(schema.membership).where(eq(schema.membership.id, membershipId));
    expect(row).toMatchObject({ state: "invited", userId: null, acceptedAt: null });
    // The invitation itself is still good: a new code can be asked for.
    expect(await accept(token, "ana@exemplo.test")).toBe(true);
  });

  test("someone signed in with another address cannot take over an invitation", async () => {
    const { acme, site } = await world();
    const other = await client("Escritório Modelo", "escritorio-modelo");
    const intranet = await project(other, "Intranet");
    const carla = await member(other, "escritorio-modelo", "carla@modelo.test", scope([intranet]));
    const { token, membershipId } = await invite(acme, "ana@exemplo.test", scope([site]));
    // Carla got hold of the link. The code still goes to Ana, and Carla's own codes do not fit.
    outbox.length = 0;
    await beginAcceptance(token);
    expect(outbox.every((mail) => mail.to === "ana@exemplo.test")).toBe(true);
    await auth().api.sendVerificationOTP({ body: { email: "carla@modelo.test", type: "sign-in" } });
    expect(await completeAcceptance(token, codeFor("carla@modelo.test"), new Headers())).toBeNull();
    const [row] = await db().select().from(schema.membership).where(eq(schema.membership.id, membershipId));
    expect(row!.userId).toBeNull();
    expect(await access.viewerFor(carla.userId, "clinica-exemplo")).toBeNull();
  });

  test("nobody signs up alone: a code request for an unknown address creates no identity and signs nobody in", async () => {
    await world();
    await auth().api.sendVerificationOTP({ body: { email: "curioso@fora.test", type: "sign-in" } }).catch(() => undefined);
    expect(await db().select().from(schema.user)).toEqual([]);
    await expect(auth().api.signInEmailOTP({ body: { email: "curioso@fora.test", otp: "123456" }, headers: new Headers() })).rejects.toBeTruthy();
    expect(await db().select().from(schema.user)).toEqual([]);
    expect(await db().select().from(schema.session)).toEqual([]);
  });

  test("codes are stored hashed", async () => {
    const { acme, site } = await world();
    const { token } = await invite(acme, "ana@exemplo.test", scope([site]));
    await beginAcceptance(token);
    const stored = JSON.stringify(await db().select().from(schema.verification));
    expect(stored).not.toContain(codeFor("ana@exemplo.test"));
    // Neither is the invitation token.
    expect(JSON.stringify(await db().select().from(schema.invitation))).not.toContain(token);
    expect(JSON.stringify(await db().select().from(schema.operation))).not.toContain(token);
    expect(JSON.stringify(await db().select().from(schema.adminEvent))).not.toContain(token);
  });
});

describe("suspension, revocation and expiry", () => {
  test("revoking with a session open denies the very next request, for that link only, and is final", async () => {
    const { acme, site } = await world();
    const ana = await member(acme, "clinica-exemplo", "ana@exemplo.test", scope([site]));
    const bruno = await member(acme, "clinica-exemplo", "bruno@exemplo.test", scope([site]));
    const sessions = await db().select().from(schema.session).where(eq(schema.session.userId, ana.userId));
    expect(sessions.length).toBeGreaterThan(0); // Ana is signed in.

    await send("upsert", "membership", ana.membershipId, acme, 2, { email: "ana@exemplo.test", name: "Ana", access: "revoked", scope: scope([site]) });
    expect(await access.viewerFor(ana.userId, "clinica-exemplo")).toBeNull();
    expect(await access.portalsOf(ana.userId)).toEqual([]);
    expect(await access.viewerFor(bruno.userId, "clinica-exemplo")).not.toBeNull();

    // No operation brings a revoked link back, and it cannot be invited again.
    expect(await outcome(send("upsert", "membership", ana.membershipId, acme, 3, { email: "ana@exemplo.test", name: "Ana", access: "enabled", scope: scope([site]) }))).toBe("revoked");
    expect(await outcome(send("invite", "invitation", newId("invite"), acme, 1, { membershipId: ana.membershipId, token: newToken(), sendEmail: false }))).toBe("revoked");
    expect(await access.viewerFor(ana.userId, "clinica-exemplo")).toBeNull();
  });

  test("revoking before acceptance kills the pending invitation", async () => {
    const { acme, site } = await world();
    const pending = await invite(acme, "ana@exemplo.test", scope([site]));
    await send("upsert", "membership", pending.membershipId, acme, 2, { email: "ana@exemplo.test", name: "Ana", access: "revoked", scope: scope([site]) });
    expect(await pendingInvitation(pending.token)).toBeNull();
    expect(await accept(pending.token, "ana@exemplo.test")).toBe(false);
  });

  test("a suspended link reads nothing until the owner enables it again; an expired one reads nothing", async () => {
    const { acme, site } = await world();
    const ana = await member(acme, "clinica-exemplo", "ana@exemplo.test", scope([site]));
    const edit = (revision: number, more: Record<string, unknown>) =>
      send("upsert", "membership", ana.membershipId, acme, revision, { email: "ana@exemplo.test", name: "Ana", access: "enabled", scope: scope([site]), ...more });
    await edit(2, { access: "suspended" });
    expect(await access.viewerFor(ana.userId, "clinica-exemplo")).toBeNull();
    await edit(3, {});
    expect(await access.viewerFor(ana.userId, "clinica-exemplo")).not.toBeNull();
    await edit(4, { expiresAt: new Date(Date.now() - 60_000).toISOString() });
    expect(await access.viewerFor(ana.userId, "clinica-exemplo")).toBeNull();
    await edit(5, { expiresAt: new Date(Date.now() + 3_600_000).toISOString() });
    expect(await access.viewerFor(ana.userId, "clinica-exemplo")).not.toBeNull();
  });

  test("narrowing a link takes effect on the next read", async () => {
    const { acme, site } = await world();
    const app = await project(acme, "Aplicativo");
    await activity(acme, app, "Protótipo navegável");
    const ana = await member(acme, "clinica-exemplo", "ana@exemplo.test", scope([site, app]));
    expect(await access.activities(ana.viewer)).toHaveLength(2);
    await send("upsert", "membership", ana.membershipId, acme, 2, { email: "ana@exemplo.test", name: "Ana", access: "enabled", scope: scope([site]) });
    const again = (await access.viewerFor(ana.userId, "clinica-exemplo"))!;
    expect((await access.activities(again)).map((a) => a.title)).toEqual(["Layout aprovado"]);
    expect(await access.project(again, app)).toBeNull();
    // The address of an accepted link is the identity it was proven for.
    expect(await outcome(send("upsert", "membership", ana.membershipId, acme, 3, { email: "outra@exemplo.test", name: "Ana", access: "enabled", scope: scope([site]) }))).toBe("email_locked");
  });

  test("after a restore of an old backup, reconciliation revokes and withdraws again", async () => {
    const { acme, site } = await world();
    const ana = await member(acme, "clinica-exemplo", "ana@exemplo.test", scope([site]));
    const secret = await activity(acme, site, "Item que será retirado");
    // The backup is taken here.
    await db().execute(sql`create temp table backup_membership as table membership; create temp table backup_entity as table entity; create temp table backup_operation as table operation`);
    const revoke = { operationId: newId("op_0000000"), type: "upsert", kind: "membership", id: ana.membershipId, clientId: acme, revision: 2, policyVersion: 1,
      payload: { email: "ana@exemplo.test", name: "Ana", access: "revoked", scope: scope([site]) } };
    const withdraw = { operationId: newId("op_0000000"), type: "withdraw", kind: "activity", id: secret, clientId: acme, revision: 2, policyVersion: 1 };
    const { applyOperation } = await import("@/lib/publish");
    await applyOperation(revoke);
    await applyOperation(withdraw);
    expect(await access.viewerFor(ana.userId, "clinica-exemplo")).toBeNull();

    // The old dump is restored: the revocation and the withdrawal are undone on the server.
    await db().execute(sql`truncate membership cascade; insert into membership select * from backup_membership; truncate entity; insert into entity select * from backup_entity; truncate operation; insert into operation select * from backup_operation`);
    const resurrected = (await access.viewerFor(ana.userId, "clinica-exemplo"))!;
    expect((await access.activities(resurrected)).map((a) => a.title)).toContain("Item que será retirado");

    // The Mac sends its current policy again: the very same operations, which it kept.
    await applyOperation(revoke);
    await applyOperation(withdraw);
    expect(await access.viewerFor(ana.userId, "clinica-exemplo")).toBeNull();
    const [row] = await db().select().from(schema.entity).where(eq(schema.entity.id, secret));
    expect(row!.withdrawnAt).not.toBeNull();
    expect(JSON.stringify(row)).not.toContain("Item que será retirado");
  });
});

describe("logs", () => {
  test("the access log says who opened what and when, with no secrets, and the owner's preview is not in it", async () => {
    const { acme, site } = await world();
    const ana = await member(acme, "clinica-exemplo", "ana@exemplo.test", scope([site]));
    const before = Date.now();
    await access.logAccess({ viewer: ana.viewer, action: "view", resource: "atividades", result: "ok" });
    await access.logAccess({ userId: ana.userId, action: "denied", resource: "escritorio-modelo:inicio", result: "denied" });
    const preview = (await access.previewViewer(ana.membershipId))!;
    await access.logAccess({ viewer: preview, action: "view", resource: "atividades", result: "ok" });
    expect((await access.activities(preview)).map((a) => a.title)).toEqual(["Layout aprovado"]);

    const events = await db().select().from(schema.accessEvent).orderBy(schema.accessEvent.id);
    expect(events.map((e) => [e.action, e.resource, e.result, e.userId])).toEqual([
      ["accept_invitation", `membership:${ana.membershipId}`, "ok", ana.userId],
      ["view", "atividades", "ok", ana.userId],
      ["denied", "escritorio-modelo:inicio", "denied", ana.userId],
    ]);
    expect(events[1]!.at.getTime()).toBeGreaterThanOrEqual(before - 1000);
    expect(events[1]).toMatchObject({ membershipId: ana.membershipId, clientId: acme });
    const [link] = await db().select().from(schema.membership).where(eq(schema.membership.id, ana.membershipId));
    expect(link!.lastAccessAt).not.toBeNull();

    // Administration is another table, and neither holds a token, a code or published text.
    const admin = await db().select().from(schema.adminEvent);
    expect(admin.length).toBeGreaterThan(0);
    const everything = JSON.stringify([events, admin]);
    for (const secret of [ana.token, process.env.OWNER_API_TOKEN!, "Layout aprovado", "ana@exemplo.test"]) expect(everything).not.toContain(secret);
  });

  test("a preview is refused for a revoked link", async () => {
    const { acme, site } = await world();
    const ana = await member(acme, "clinica-exemplo", "ana@exemplo.test", scope([site]));
    await send("upsert", "membership", ana.membershipId, acme, 2, { email: "ana@exemplo.test", name: "Ana", access: "revoked", scope: scope([site]) });
    expect(await access.previewViewer(ana.membershipId)).toBeNull();
    expect(await access.previewViewer("does-not-exist")).toBeNull();
  });
});

describe("owner console", () => {
  test("the console session is signed, short and refused when tampered, expired or with the console off", async () => {
    const admin = await import("@/lib/admin");
    const { env } = await import("@/lib/env");
    const previous = env().ADMIN_CONSOLE;
    (env() as { ADMIN_CONSOLE: string }).ADMIN_CONSOLE = "true";
    try {
      const now = Date.now();
      const value = admin.adminSession(now);
      expect(admin.isAdminSession(value, now)).toBe(true);
      expect(admin.isAdminSession(value, now + admin.adminSessionSeconds * 1000 + 1)).toBe(false);
      const [stamp] = value.split(".");
      expect(admin.isAdminSession(`${Number(stamp) + 60_000}.${value.split(".")[1]}`, now)).toBe(false);
      expect(admin.isAdminSession("garbage", now)).toBe(false);
      expect(admin.isOwnerToken(env().OWNER_API_TOKEN)).toBe(true);
      expect(admin.isOwnerToken("wrong")).toBe(false);
      (env() as { ADMIN_CONSOLE: string }).ADMIN_CONSOLE = "false";
      expect(admin.isAdminSession(value, now)).toBe(false);
    } finally {
      (env() as { ADMIN_CONSOLE: string }).ADMIN_CONSOLE = previous;
    }
  });

  test("suspending or revoking from the console blocks the next request at once and is logged; revoking is final", async () => {
    const admin = await import("@/lib/admin");
    const acme = await client("Clínica Exemplo", "clinica-exemplo");
    const site = await project(acme, "Site institucional");
    const ana = await member(acme, "clinica-exemplo", "ana@exemplo.test", scope([site]));
    const pending = await invite(acme, "bruno@exemplo.test", scope([site]));

    expect(await admin.setMemberAccess(ana.membershipId, "suspended")).toBe(true);
    expect(await access.viewerFor(ana.userId, "clinica-exemplo")).toBeNull();
    expect(await admin.setMemberAccess(pending.membershipId, "revoked")).toBe(true);
    const [invitation] = await db().select().from(schema.invitation).where(eq(schema.invitation.membershipId, pending.membershipId));
    expect(invitation?.revokedAt).not.toBeNull();
    // Final: neither the console nor the Mac brings it back.
    expect(await admin.setMemberAccess(pending.membershipId, "suspended")).toBe(false);
    expect(await outcome(send("upsert", "membership", pending.membershipId, acme, 5, {
      email: "bruno@exemplo.test", name: "Bruno", access: "enabled", scope: scope([site]),
    }))).toBe("revoked");
    const events = await db().select().from(schema.adminEvent).where(eq(schema.adminEvent.clientId, acme));
    expect(events.map((event) => event.action)).toEqual(expect.arrayContaining(["console:suspend", "console:revoke"]));
    const listed = await admin.consoleClients();
    expect(listed[0]?.members.map((item) => item.state).sort()).toEqual(["revoked", "suspended"]);
  });
});
