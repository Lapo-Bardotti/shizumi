import { describe, expect, test } from "vitest";
import { db, schema } from "@/db";
import { GET as callback } from "@/app/api/github/callback/route";
import { POST as authorize } from "@/app/api/v1/github/authorize/route";
import { completeAuthorization } from "@/lib/github-oauth";

// authorising the GitHub App in the browser. A fake GitHub answers; nothing here leaves the
// process. No real App is involved.

let address = 0;
const owner = (auth: string | null = process.env.OWNER_API_TOKEN!) =>
  new Request("http://localhost:3000/api/v1/github/authorize", {
    method: "POST", headers: { ...(auth ? { Authorization: `Bearer ${auth}` } : {}), "X-Forwarded-For": "203.0.113.20" },
  });
const back = (query: string) =>
  callback(new Request(`http://localhost:3000/api/github/callback?${query}`, { headers: { "X-Forwarded-For": `198.51.100.${++address % 250}` } }));

async function issued(): Promise<string> {
  const response = await authorize(owner());
  expect(response.status).toBe(200);
  const url = new URL((await response.json()).url);
  return url.searchParams.get("state")!;
}

/// GitHub as the callback sees it: the code exchange, the user and their installations.
function fakeGitHub(installations: unknown[] = [{ id: 7001, suspended_at: null }], grant: Record<string, unknown> = { access_token: "ghu_madeup", token_type: "bearer" }) {
  const seen: { method: string; url: string; body?: string; auth?: string }[] = [];
  const fetcher = async (url: URL, init: RequestInit) => {
    const headers = new Headers(init.headers);
    seen.push({ method: init.method ?? "GET", url: url.href, body: init.body?.toString(), auth: headers.get("authorization") ?? undefined });
    if (url.href === "https://github.com/login/oauth/access_token") return Response.json(grant);
    if (url.href === "https://api.github.com/user") return Response.json({ login: "dona", id: 1 });
    if (url.href === "https://api.github.com/user/installations?per_page=100") return Response.json({ total_count: installations.length, installations });
    return new Response("not found", { status: 404 });
  };
  return { seen, fetcher };
}

describe("GitHub App authorisation in the browser", () => {
  test("only the owner gets an address, and it carries a fresh state kept only as a hash", async () => {
    expect((await authorize(owner(null))).status).toBe(401);
    const response = await authorize(owner());
    const body = await response.json();
    const url = new URL(body.url);
    expect(url.origin + url.pathname).toBe("https://github.com/login/oauth/authorize");
    expect(url.searchParams.get("client_id")).toBe(process.env.GITHUB_APP_CLIENT_ID);
    expect(url.searchParams.get("redirect_uri")).toBe("http://localhost:3000/api/github/callback");
    const state = url.searchParams.get("state")!;
    expect(state.length).toBeGreaterThanOrEqual(40);
    const rows = await db().select().from(schema.githubOauthState);
    expect(rows).toHaveLength(1);
    expect(rows[0]!.hash).not.toContain(state);
    expect(new Date(body.expiresAt).getTime() - rows[0]!.createdAt.getTime()).toBe(600_000);
    expect(new URL((await (await authorize(owner())).json()).url).searchParams.get("state")).not.toBe(state);
  });

  test("a matching state is spent once: the code is exchanged, the installations recorded, no token kept", async () => {
    const state = await issued();
    const { seen, fetcher } = fakeGitHub([{ id: 7001, suspended_at: null }, { id: 7002, suspended_at: "2026-11-01T00:00:00Z" }]);
    const result = await completeAuthorization({ code: "abc123", state }, fetcher);
    expect(result).toEqual({ status: 200, code: "authorized", login: "dona", installations: 2 });
    const exchange = seen[0]!;
    expect(exchange.method).toBe("POST");
    expect(new URLSearchParams(exchange.body)).toEqual(new URLSearchParams({
      client_id: process.env.GITHUB_APP_CLIENT_ID!, client_secret: process.env.GITHUB_APP_CLIENT_SECRET!, code: "abc123",
      redirect_uri: "http://localhost:3000/api/github/callback",
    }));
    expect(seen.slice(1).every((call) => call.auth === "Bearer ghu_madeup")).toBe(true);
    const installations = await db().select().from(schema.githubInstallation);
    expect(installations.map((row) => [row.id, row.state]).sort()).toEqual([[7001, "active"], [7002, "suspended"]]);
    expect(await db().select().from(schema.githubOauthState)).toEqual([]);
    expect(JSON.stringify(await db().select().from(schema.githubInstallation))).not.toContain("ghu_madeup");

    // The same callback again (a replay, a second tab): refused before GitHub is called.
    const again = fakeGitHub();
    expect(await completeAuthorization({ code: "abc123", state }, again.fetcher)).toEqual({ status: 400, code: "bad_state" });
    expect(again.seen).toEqual([]);
  });

  test("a wrong, missing or expired state is refused and GitHub is never called", async () => {
    const state = await issued();
    const { seen, fetcher } = fakeGitHub();
    for (const wrong of [null, "", "x", state.slice(0, -2) + "zz", "a".repeat(43)]) {
      expect(await completeAuthorization({ code: "abc123", state: wrong }, fetcher)).toEqual({ status: 400, code: "bad_state" });
    }
    // Eleven minutes later the real one has expired too.
    const later = new Date(Date.now() + 11 * 60_000);
    expect(await completeAuthorization({ code: "abc123", state }, fetcher, later)).toEqual({ status: 400, code: "bad_state" });
    expect(seen).toEqual([]);
    expect(await db().select().from(schema.githubInstallation)).toEqual([]);
  });

  test("a state is spent even when the code is bad, and an installation_id in the query is never believed", async () => {
    const state = await issued();
    const response = await back(`state=${state}&installation_id=999&setup_action=install`);
    expect(response.status).toBe(400);
    expect(response.headers.get("cache-control")).toBe("no-store");
    expect(await db().select().from(schema.githubInstallation)).toEqual([]);
    expect(await db().select().from(schema.githubOauthState)).toEqual([]);
  });

  test("GitHub refusing the code, or the reads, records nothing", async () => {
    const refused = fakeGitHub(undefined, { error: "bad_verification_code" });
    expect(await completeAuthorization({ code: "abc123", state: await issued() }, refused.fetcher)).toEqual({ status: 502, code: "github_refused" });
    expect(refused.seen).toHaveLength(1);
    const noList = fakeGitHub("nope" as unknown as unknown[]);
    expect(await completeAuthorization({ code: "abc123", state: await issued() }, noList.fetcher)).toEqual({ status: 502, code: "github_refused" });
    expect(await db().select().from(schema.githubInstallation)).toEqual([]);
  });

  test("a revoked installation stays revoked whatever a later authorisation lists", async () => {
    await db().insert(schema.githubInstallation).values({ id: 7001, state: "revoked", updatedAt: new Date() });
    const { fetcher } = fakeGitHub([{ id: 7001, suspended_at: null }, { id: 7003 }]);
    expect(await completeAuthorization({ code: "abc123", state: await issued() }, fetcher)).toMatchObject({ status: 200, installations: 1 });
    const rows = await db().select().from(schema.githubInstallation);
    expect(rows.map((row) => [row.id, row.state]).sort()).toEqual([[7001, "revoked"], [7003, "active"]]);
  });
});
