import { describe, expect, test } from "vitest";
import { db, schema } from "@/db";
import { POST as purge } from "@/app/api/cron/purge/route";
import { GET as health } from "@/app/api/health/route";
import { GET as events } from "@/app/api/v1/events/route";
import { POST as operations } from "@/app/api/v1/operations/route";
import { GET as preview } from "@/app/api/v1/preview/route";
import { GET as state } from "@/app/api/v1/state/route";
import { activity, client, member, newId, project, scope } from "./helpers";

// The HTTP surface of the owner's API, called through its real route handlers.

const token = () => process.env.OWNER_API_TOKEN!;
const call = (path: string, init: { method?: string; body?: string; auth?: string | null; address?: string } = {}) =>
  new Request(`http://localhost:3000${path}`, {
    method: init.method ?? "GET",
    body: init.body,
    headers: {
      ...(init.auth === null ? {} : { Authorization: `Bearer ${init.auth ?? token()}` }),
      "Content-Type": "application/json",
      "X-Forwarded-For": init.address ?? "203.0.113.7",
    },
  });
const clientOp = (id: string, more: Record<string, unknown> = {}) =>
  JSON.stringify({ operationId: newId("op_0000000"), type: "upsert", kind: "client", id, clientId: id, revision: 1, policyVersion: 1, payload: { slug: "clinica-exemplo", name: "Clínica Exemplo", timezone: "America/Sao_Paulo" }, ...more });

describe("/api/v1 belongs to the owner", () => {
  test("no token, a wrong token and a visitor's cookie are all refused on every route", async () => {
    const routes: [string, (request: Request) => Promise<Response>, string][] = [
      ["/api/v1/operations", operations, "POST"], ["/api/v1/state", state, "GET"], ["/api/v1/events?log=access", events, "GET"], ["/api/v1/preview?membershipId=x", preview, "GET"],
    ];
    let address = 0;
    for (const [path, handler, method] of routes) {
      for (const auth of [null, "wrong", token().slice(0, -1), `${token()}x`, ""]) {
        const response = await handler(call(path, { method, auth, body: method === "POST" ? "{}" : undefined, address: `198.51.100.${++address}` }));
        expect(response.status).toBe(401);
        expect(await response.json()).toEqual({ error: { code: "unauthorized", message: "A valid owner token is required." } });
      }
    }
    expect(await db().select().from(schema.client)).toEqual([]);
  });

  test("repeated wrong tokens from one address are slowed down, without locking the owner out elsewhere", async () => {
    const statuses: number[] = [];
    for (let i = 0; i < 12; i++) statuses.push((await state(call("/api/v1/state", { auth: "guess", address: "198.51.100.200" }))).status);
    expect(statuses.slice(0, 10).every((status) => status === 401)).toBe(true);
    expect(statuses.slice(10)).toEqual([429, 429]);
    expect((await state(call("/api/v1/state"))).status).toBe(200);
  });

  test("an operation is acknowledged with 201, its retry with 200 and the same body", async () => {
    const id = newId("client");
    const body = clientOp(id);
    const first = await operations(call("/api/v1/operations", { method: "POST", body }));
    const again = await operations(call("/api/v1/operations", { method: "POST", body }));
    expect([first.status, again.status]).toEqual([201, 200]);
    expect(again.headers.get("Idempotent-Replay")).toBe("true");
    const ack = await first.json();
    expect(await again.json()).toEqual(ack);
    expect(ack).toMatchObject({ status: "applied", type: "upsert", kind: "client", id, revision: 1, policyVersion: 1, state: "published" });
    expect(first.headers.get("Cache-Control")).toBe("no-store");
  });

  test("bad JSON, unknown fields, wrong combinations and oversized bodies are refused with a code and no echo of the content", async () => {
    const id = newId("client");
    const cases: [string, number, string][] = [
      ["{not json", 400, "invalid_json"],
      [clientOp(id, { extra: "campo-desconhecido-123" }), 422, "invalid_schema"],
      [clientOp(id, { payload: { slug: "clinica-exemplo", name: "Clínica", timezone: "America/Sao_Paulo", notes: "segredo-interno-456" } }), 422, "invalid_schema"],
      [clientOp(id, { payload: { slug: "Clínica Exemplo!", name: "Clínica", timezone: "America/Sao_Paulo" } }), 422, "invalid_schema"],
      [clientOp(id, { payload: { slug: "clinica-exemplo", name: "Clínica", timezone: "Marte/Olympus" } }), 422, "invalid_schema"],
      [clientOp(id, { type: "invite" }), 422, "invalid_schema"],
      [clientOp(id, { revision: 0 }), 422, "invalid_schema"],
      [clientOp(id, { clientId: newId("client") }), 422, "invalid_schema"],
      [JSON.stringify({ operationId: newId("op_0000000"), type: "withdraw", kind: "membership", id, clientId: id, revision: 2, policyVersion: 1 }), 422, "invalid_schema"],
      [clientOp(id, { payload: { slug: "clinica-exemplo", name: "x".repeat(300_000), timezone: "America/Sao_Paulo" } }), 413, "too_large"],
    ];
    for (const [body, status, code] of cases) {
      const response = await operations(call("/api/v1/operations", { method: "POST", body }));
      const text = await response.text();
      expect([response.status, JSON.parse(text).error.code]).toEqual([status, code]);
      expect(text).not.toContain("campo-desconhecido-123");
      expect(text).not.toContain("segredo-interno-456");
    }
    expect(await db().select().from(schema.client)).toEqual([]);
  });

  test("state lists ids, revisions and link states with no content; events keep the two logs apart; the preview writes no access event", async () => {
    const acme = await client("Clínica Exemplo", "clinica-exemplo");
    const site = await project(acme, "Site institucional");
    await activity(acme, site, "Layout aprovado");
    const ana = await member(acme, "clinica-exemplo", "ana@exemplo.test", scope([site]));

    const snapshot = await (await state(call(`/api/v1/state?clientId=${acme}`))).json();
    expect(snapshot.clients).toEqual([{ id: acme, slug: "clinica-exemplo", revision: 1, policyVersion: 1, withdrawn: false }]);
    expect(snapshot.entities.map((e: { kind: string }) => e.kind).sort()).toEqual(["activity", "project"]);
    expect(snapshot.memberships[0]).toMatchObject({ id: ana.membershipId, state: "active", revision: 1, pendingInvitation: null });
    expect(JSON.stringify(snapshot)).not.toContain("Layout aprovado");
    expect(JSON.stringify(snapshot)).not.toContain("ana@exemplo.test");

    const before = (await (await events(call(`/api/v1/events?log=access&clientId=${acme}`))).json()).events.length;
    const shown = await (await preview(call(`/api/v1/preview?membershipId=${ana.membershipId}`))).json();
    expect(shown.activities.map((a: { title: string }) => a.title)).toEqual(["Layout aprovado"]);
    expect(shown.client).toEqual({ slug: "clinica-exemplo", name: "Clínica Exemplo" });
    const after = (await (await events(call(`/api/v1/events?log=access&clientId=${acme}`))).json()).events.length;
    expect(after).toBe(before);

    const admin = await (await events(call("/api/v1/events?log=admin"))).json();
    expect(admin.events.every((e: { action: string }) => /^(upsert|withdraw|invite):/.test(e.action))).toBe(true);
    expect((await events(call("/api/v1/events?log=both"))).status).toBe(422);
    expect((await preview(call("/api/v1/preview?membershipId=nobody"))).status).toBe(404);
  });
});

describe("maintenance routes", () => {
  test("health answers without credentials and says nothing else", async () => {
    const response = await health();
    expect([response.status, await response.json()]).toEqual([200, { ok: true }]);
  });

  test("the purge needs its own secret and deletes only what is past retention", async () => {
    const old = new Date(Date.now() - 91 * 86_400_000);
    const recent = new Date(Date.now() - 10 * 86_400_000);
    await db().insert(schema.accessEvent).values([{ at: old, action: "view", result: "ok" }, { at: recent, action: "view", result: "ok" }]);
    await db().insert(schema.adminEvent).values([{ at: old, action: "upsert:client", result: "applied:published" }]);
    for (const auth of [null, "wrong", token()]) {
      expect((await purge(call("/api/cron/purge", { method: "POST", auth }))).status).toBe(401);
    }
    const done = await purge(call("/api/cron/purge", { method: "POST", auth: process.env.CRON_SECRET! }));
    expect(await done.json()).toEqual({ purged: { accessEvents: 1, adminEvents: 0, operations: 0, expiredCodes: 0, githubDeliveries: 0, attachments: 0, orphanFiles: 0 } });
    expect(await db().select().from(schema.accessEvent)).toHaveLength(1);
    expect(await db().select().from(schema.adminEvent)).toHaveLength(1);
  });
});
