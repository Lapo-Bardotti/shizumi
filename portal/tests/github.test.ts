import { createHmac, createVerify, generateKeyPairSync, randomUUID } from "node:crypto";
import { eq, sql } from "drizzle-orm";
import { describe, expect, test } from "vitest";
import { db, schema } from "@/db";
import { POST as cron } from "@/app/api/cron/github/route";
import { POST as webhook } from "@/app/api/github/webhook/route";
import { GET as evidence } from "@/app/api/v1/github/evidence/route";
import { GET as listRepositories, PUT as declare } from "@/app/api/v1/github/repositories/route";
import { apiUrl, GitHubApp, pauseUntil, processQueue, RateLimited, rateLimit, reconcile, repoPath, validSignature } from "@/lib/github";

// Connected GitHub mode: the webhook, the durable queue, reconciliation and the owner's routes.
// Every payload is made up; nothing here talks to GitHub.

const secret = () => process.env.GITHUB_WEBHOOK_SECRET!;
const sign = (body: string, key = secret()) => `sha256=${createHmac("sha256", key).update(body).digest("hex")}`;
const INSTALLATION = 7001;
const REPO = 9001;
const OTHER_REPO = 9002;

let address = 0;
function deliver(event: string, payload: unknown, more: { id?: string; signature?: string | null; body?: string } = {}) {
  const body = more.body ?? JSON.stringify(payload);
  const headers: Record<string, string> = {
    "Content-Type": "application/json", "X-GitHub-Event": event, "X-GitHub-Delivery": more.id ?? randomUUID(),
    "X-Forwarded-For": `192.0.2.${++address % 250}`,
  };
  const signature = more.signature === undefined ? sign(body) : more.signature;
  if (signature !== null) headers["X-Hub-Signature-256"] = signature;
  return webhook(new Request("http://localhost:3000/api/github/webhook", { method: "POST", body, headers }));
}

const owner = (path: string, init: { method?: string; body?: string; auth?: string | null } = {}) =>
  new Request(`http://localhost:3000${path}`, {
    method: init.method ?? "GET", body: init.body,
    headers: { ...(init.auth === null ? {} : { Authorization: `Bearer ${init.auth ?? process.env.OWNER_API_TOKEN}` }), "X-Forwarded-For": "203.0.113.9" },
  });

async function monitor(repositories = [{ id: REPO, installationId: INSTALLATION, fullName: "exemplo/site" }]) {
  const response = await declare(owner("/api/v1/github/repositories", { method: "PUT", body: JSON.stringify({ repositories }) }));
  expect(response.status).toBe(200);
}

const repository = (id = REPO) => ({ id, full_name: id === REPO ? "exemplo/site" : "exemplo/outro" });
const installation = { id: INSTALLATION };
const pullRequest = (updatedAt: string, more: Record<string, unknown> = {}) => ({
  action: "synchronize", installation, repository: repository(),
  pull_request: {
    id: 555, number: 12, title: "Ajusta cabeçalho", body: "", state: "open", draft: false, merged: false,
    head: { ref: "feature/header", sha: "a".repeat(40) }, base: { ref: "main" }, html_url: "https://github.com/exemplo/site/pull/12",
    user: { id: 1, login: "dona", type: "User" }, created_at: "2026-11-01T10:00:00Z", updated_at: updatedAt, ...more,
  },
});
const push = (sha = "b".repeat(40), repo = REPO) => ({
  ref: "refs/heads/main", installation, repository: repository(repo), pusher: { name: "dona" },
  commits: [{ id: sha, message: "Corrige rodapé", timestamp: "2026-11-02T09:00:00Z", url: "https://github.com/exemplo/site/commit/x", author: { username: "dona", email: "dona@example.com" }, committer: { email: "dona@example.com" }, added: ["docs/novo.md"], modified: ["src/rodape.ts"], removed: [42] }],
});

const deliveries = () => db().select().from(schema.githubDelivery);
const stored = () => db().select().from(schema.githubEvidence);

describe("the webhook trusts only GitHub's signature", () => {
  test("the signature check is exact and constant-length", () => {
    const body = '{"a":1}';
    expect(validSignature(body, sign(body), secret())).toBe(true);
    expect(validSignature(body, null, secret())).toBe(false);
    expect(validSignature(body, sign(body).slice(0, -1), secret())).toBe(false);
    expect(validSignature(body, sign(body).replace("sha256=", "sha1="), secret())).toBe(false);
    expect(validSignature(`${body} `, sign(body), secret())).toBe(false);
    expect(validSignature(body, sign(body, "another-secret-another-secret-another"), secret())).toBe(false);
  });

  test("forged, tampered and unsigned deliveries are refused and nothing is stored", async () => {
    await monitor();
    const body = JSON.stringify(push());
    const forged = await deliver("push", null, { body, signature: sign(body, "guessed-secret-guessed-secret-guessed") });
    const tampered = await deliver("push", null, { body: body.replace("Corrige", "Apaga"), signature: sign(body) });
    const unsigned = await deliver("push", null, { body, signature: null });
    for (const response of [forged, tampered, unsigned]) {
      expect(response.status).toBe(401);
      expect(await response.json()).toEqual({ error: { code: "bad_signature", message: "The signature does not match." } });
    }
    expect(await deliveries()).toEqual([]);
  });

  test("a signed body that is not an object, or bad headers, are refused", async () => {
    expect((await deliver("push", null, { body: "[1,2]" })).status).toBe(400);
    expect((await deliver("push", null, { body: "not json" })).status).toBe(400);
    expect((await deliver("push", push(), { id: "../../etc" })).status).toBe(400);
    expect((await deliver("Push; drop", push())).status).toBe(400);
    expect(await deliveries()).toEqual([]);
  });

  test("a declared length over 5 MB is refused before the body is read", async () => {
    const response = await webhook(new Request("http://localhost:3000/api/github/webhook", {
      method: "POST", body: "{}", headers: { "Content-Length": String(6 * 1024 * 1024), "X-GitHub-Event": "push", "X-GitHub-Delivery": randomUUID() },
    }));
    expect(response.status).toBe(413);
  });

  test("repeated bad signatures from one address are slowed down", async () => {
    const statuses: number[] = [];
    for (let i = 0; i < 22; i++) {
      const response = await webhook(new Request("http://localhost:3000/api/github/webhook", {
        method: "POST", body: "{}", headers: { "X-GitHub-Event": "push", "X-GitHub-Delivery": randomUUID(), "X-Hub-Signature-256": "sha256=00", "X-Forwarded-For": "198.51.100.77" },
      }));
      statuses.push(response.status);
    }
    expect(statuses.slice(0, 20).every((status) => status === 401)).toBe(true);
    expect(statuses.slice(20)).toEqual([429, 429]);
  });
});

describe("deliveries are recorded once and processed later", () => {
  test("a delivery is queued, its retry and a replay under a new id are duplicates", async () => {
    await monitor();
    const id = randomUUID();
    const body = JSON.stringify(push());
    const first = await deliver("push", null, { id, body });
    const retry = await deliver("push", null, { id, body });
    const replay = await deliver("push", null, { body });
    expect([first.status, retry.status, replay.status]).toEqual([202, 200, 200]);
    expect(await first.json()).toEqual({ outcome: "queued" });
    expect(await replay.json()).toEqual({ outcome: "duplicate" });
    const rows = await deliveries();
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({ id, state: "queued", installationId: INSTALLATION, repositoryId: REPO });
  });

  test("a repository the Mac did not declare is acknowledged and its content is never kept", async () => {
    await monitor();
    const response = await deliver("push", push("c".repeat(40), OTHER_REPO));
    expect(response.status).toBe(202);
    expect(await response.json()).toEqual({ outcome: "ignored" });
    const [row] = await deliveries();
    expect(row).toMatchObject({ state: "ignored", payload: null });
    expect(await processQueue()).toEqual({ done: 0, ignored: 0, failed: 0, dead: 0 });
    expect(await stored()).toEqual([]);
  });

  test("events the service does not use are dropped without their content", async () => {
    await monitor();
    expect(await (await deliver("star", { action: "created", installation, repository: repository() })).json()).toEqual({ outcome: "ignored" });
    expect((await deliveries())[0]!.payload).toBeNull();
  });

  test("processing turns the queue into evidence and clears the stored payload", async () => {
    await monitor();
    await deliver("push", push());
    await deliver("pull_request", pullRequest("2026-11-03T12:00:00Z"));
    expect(await processQueue()).toEqual({ done: 2, ignored: 0, failed: 0, dead: 0 });
    expect((await deliveries()).every((row) => row.state === "done" && row.payload === null)).toBe(true);
    const rows = await stored();
    expect(rows.map((row) => row.kind).sort()).toEqual(["commit", "pullRequest"]);
    const pr = rows.find((row) => row.kind === "pullRequest")!;
    expect(pr).toMatchObject({ key: `${REPO}:pullRequest:555`, source: "webhook", needsReconcile: true });
    expect(pr.payload).toMatchObject({ number: 12, state: "open", branch: "feature/header", author: { id: 1, login: "dona", isBot: false } });
    // A commit is immutable: nothing to read back.
    expect(rows.find((row) => row.kind === "commit")!.needsReconcile).toBe(false);
    // The paths it changed travel as text, so the Mac can apply excluded paths; a non-string entry is dropped.
    expect(rows.find((row) => row.kind === "commit")!.payload).toMatchObject({ files: ["docs/novo.md", "src/rodape.ts"] });
  });

  test("processing twice changes nothing, and an older event never overwrites a newer state", async () => {
    await monitor();
    await deliver("pull_request", pullRequest("2026-11-05T12:00:00Z", { state: "closed", merged: true }));
    await processQueue();
    const [before] = await stored();
    await deliver("pull_request", pullRequest("2026-11-04T12:00:00Z"));
    await processQueue();
    const [after] = await stored();
    expect(after!.payload).toMatchObject({ state: "merged" });
    expect(after!.cursor).toBe(before!.cursor);
  });

  test("a NUL character in a payload does not make the delivery fail forever", async () => {
    await monitor();
    const response = await deliver("pull_request", pullRequest("2026-11-03T12:00:00Z", { title: "Título\u0000oculto" }));
    expect(response.status).toBe(202);
    await processQueue();
    expect((await stored())[0]!.payload).toMatchObject({ title: "Títulooculto" });
  });

  test("a failing step backs off and ends in the dead-letter state after 8 attempts", async () => {
    await monitor();
    await deliver("push", push());
    await db().execute(sql`create or replace function w3_fail() returns trigger language plpgsql as $$ begin raise exception 'storage unavailable'; end $$`);
    await db().execute(sql`create trigger w3_fail before insert on github_evidence for each row execute function w3_fail()`);
    try {
      let now = new Date();
      expect(await processQueue(now)).toEqual({ done: 0, ignored: 0, failed: 1, dead: 0 });
      const [row] = await deliveries();
      expect(row).toMatchObject({ state: "queued", attempts: 1 });
      expect(row!.nextAttemptAt.getTime() - now.getTime()).toBe(60_000);
      expect(row!.lastError).toContain("storage unavailable");
      // Not due yet: nothing happens.
      expect(await processQueue(now)).toEqual({ done: 0, ignored: 0, failed: 0, dead: 0 });
      for (let i = 0; i < 7; i++) {
        now = new Date(now.getTime() + 3_600_000);
        await processQueue(now);
      }
      expect((await deliveries())[0]).toMatchObject({ state: "dead", attempts: 8 });
    } finally {
      await db().execute(sql`drop trigger w3_fail on github_evidence`);
      await db().execute(sql`drop function w3_fail()`);
    }
  });
});

describe("access withdrawn stops everything that depends on it", () => {
  test("a suspended installation drops deliveries queued behind it and the next ones", async () => {
    await monitor();
    await deliver("installation", { action: "suspend", installation });
    await new Promise((resolve) => setTimeout(resolve, 5));
    await deliver("push", push());
    await processQueue();
    const rows = await deliveries();
    expect(rows.find((row) => row.event === "push")).toMatchObject({ state: "ignored", payload: null });
    expect(await stored()).toEqual([]);
    expect(await (await deliver("push", push("d".repeat(40)))).json()).toEqual({ outcome: "ignored" });
  });

  test("a deleted installation is final: a later 'created' does not bring it back", async () => {
    await monitor();
    await deliver("installation", { action: "deleted", installation });
    await processQueue();
    await deliver("installation", { action: "created", installation });
    await processQueue();
    const [state] = await db().select().from(schema.githubInstallation);
    expect(state!.state).toBe("revoked");
    expect(await db().select().from(schema.githubRepository)).toEqual([]);
  });

  test("a repository removed from the installation stops being monitored", async () => {
    await monitor();
    await deliver("installation_repositories", { action: "removed", installation, repositories_removed: [{ id: REPO }] });
    await processQueue();
    expect(await (await deliver("push", push())).json()).toEqual({ outcome: "ignored" });
  });

  test("evidence of a revoked installation or a removed repository is deleted and no longer served", async () => {
    await monitor([{ id: REPO, installationId: INSTALLATION, fullName: "exemplo/site" }, { id: OTHER_REPO, installationId: INSTALLATION, fullName: "exemplo/outro" }]);
    await deliver("push", push());
    await deliver("push", push("c".repeat(40), OTHER_REPO));
    await processQueue();
    expect((await stored()).length).toBe(2);
    await deliver("installation_repositories", { action: "removed", installation, repositories_removed: [{ id: REPO }] });
    await processQueue();
    expect((await stored()).map((row) => row.repositoryId)).toEqual([OTHER_REPO]);
    const served = await (await evidence(owner("/api/v1/github/evidence?cursor=0"))).json();
    expect(served.items.map((item: { repositoryId: number }) => item.repositoryId)).toEqual([OTHER_REPO]);
    await deliver("installation", { action: "deleted", installation });
    await processQueue();
    expect(await stored()).toEqual([]);
    expect((await (await evidence(owner("/api/v1/github/evidence?cursor=0"))).json()).items).toEqual([]);
  });

  test("evidence is hidden while the installation is suspended and served again after", async () => {
    await monitor();
    await deliver("push", push());
    await processQueue();
    const before = await (await evidence(owner("/api/v1/github/evidence?cursor=0"))).json();
    expect(before.items.length).toBe(1);
    await deliver("installation", { action: "suspend", installation });
    await processQueue();
    expect((await (await evidence(owner("/api/v1/github/evidence?cursor=0"))).json()).items).toEqual([]);
    await deliver("installation", { action: "unsuspend", installation });
    await processQueue();
    // The Mac already moved past the old cursor; the evidence comes back after it.
    const after = await (await evidence(owner(`/api/v1/github/evidence?cursor=${before.nextCursor}`))).json();
    expect(after.items.length).toBe(1);
  });

  test("access withdrawn between receipt and processing keeps nothing", async () => {
    await monitor();
    await deliver("push", push());
    await db().delete(schema.githubRepository);
    expect(await processQueue()).toMatchObject({ done: 0, ignored: 1 });
    expect(await stored()).toEqual([]);
  });

  test("a repository the Mac stops declaring loses its queue and its evidence", async () => {
    await monitor([{ id: REPO, installationId: INSTALLATION, fullName: "exemplo/site" }, { id: OTHER_REPO, installationId: INSTALLATION, fullName: "exemplo/outro" }]);
    await deliver("push", push("e".repeat(40), OTHER_REPO));
    await processQueue();
    await deliver("push", push("f".repeat(40), OTHER_REPO));
    await monitor();
    expect(await stored()).toEqual([]);
    expect((await deliveries()).find((row) => row.state === "queued")).toBeUndefined();
    const listed = await (await listRepositories(owner("/api/v1/github/repositories"))).json();
    expect(listed.repositories).toEqual([{ id: REPO, installationId: INSTALLATION, fullName: "exemplo/site" }]);
  });
});

describe("the owner's routes", () => {
  test("every GitHub route of the owner refuses a missing or wrong credential", async () => {
    const calls: [string, Promise<Response>][] = [
      ["evidence", evidence(owner("/api/v1/github/evidence", { auth: null }))],
      ["repositories", listRepositories(owner("/api/v1/github/repositories", { auth: "wrong" }))],
      ["declare", declare(owner("/api/v1/github/repositories", { method: "PUT", body: '{"repositories":[]}', auth: null }))],
      ["cron", cron(owner("/api/cron/github", { method: "POST", auth: process.env.OWNER_API_TOKEN }))],
    ];
    for (const [, call] of calls) expect((await call).status).toBe(401);
  });

  test("a repository name that could change the API path is refused", async () => {
    for (const fullName of ["exemplo/../admin", "exemplo/site/extra", "../site", "exemplo/si te", "https://evil.example/x"]) {
      const body = JSON.stringify({ repositories: [{ id: REPO, installationId: INSTALLATION, fullName }] });
      expect((await declare(owner("/api/v1/github/repositories", { method: "PUT", body }))).status).toBe(422);
    }
    expect(await db().select().from(schema.githubRepository)).toEqual([]);
  });

  test("the Mac pulls evidence by cursor, and only what changed", async () => {
    await monitor();
    await deliver("push", push());
    await deliver("pull_request", pullRequest("2026-11-03T12:00:00Z"));
    await processQueue();
    const first = await (await evidence(owner("/api/v1/github/evidence?cursor=0"))).json();
    expect(first.items).toHaveLength(2);
    expect(first.queue).toEqual({ queued: 0, dead: 0 });
    const empty = await (await evidence(owner(`/api/v1/github/evidence?cursor=${first.nextCursor}`))).json();
    expect(empty).toMatchObject({ items: [], nextCursor: first.nextCursor });
    await deliver("pull_request", pullRequest("2026-11-04T12:00:00Z", { state: "closed", merged: true }));
    await processQueue();
    const next = await (await evidence(owner(`/api/v1/github/evidence?cursor=${first.nextCursor}`))).json();
    expect(next.items.map((item: { kind: string; fields: { state: string } }) => [item.kind, item.fields.state])).toEqual([["pullRequest", "merged"]]);
    expect((await evidence(owner("/api/v1/github/evidence?cursor=-1"))).status).toBe(422);
  });

  test("the cron route works the queue and reports reconciliation as unconfigured without the App", async () => {
    await monitor();
    await deliver("push", push());
    const response = await cron(owner("/api/cron/github", { method: "POST", auth: process.env.CRON_SECRET }));
    expect(await response.json()).toEqual({ queue: { done: 1, ignored: 0, failed: 0, dead: 0 }, reconciliation: { status: "unconfigured", read: 0, failed: 0, limited: 0 } });
  });
});

describe("reconciliation reads only from the GitHub API (SSRF boundary)", () => {
  test("URLs off the API origin, with credentials or from a path trick are refused", () => {
    expect(apiUrl("/repos/a/b").href).toBe("https://api.github.com/repos/a/b");
    for (const url of ["https://evil.example/repos", "//evil.example/x", "https://api.github.com@evil.example/", "https://user:pw@api.github.com/x", "http://api.github.com/x", "https://api.github.com.evil.example/"]) {
      expect(() => apiUrl(url)).toThrow(/refused/);
    }
    expect(repoPath("exemplo/site")).toBe("/repos/exemplo/site");
    for (const name of ["exemplo/..", "./x", "../x", "a/b/c", "a", "a/b?c", "a/b#c", "a%2F/b"]) expect(() => repoPath(name)).toThrow(/refused/);
  });

  const { privateKey, publicKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
  const pem = privateKey.export({ type: "pkcs8", format: "pem" }).toString();

  function fakeGitHub(routes: Record<string, () => Response>) {
    const seen: { url: string; method: string; redirect?: string; auth?: string }[] = [];
    const fetcher = async (url: URL, init: RequestInit) => {
      seen.push({ url: url.href, method: init.method ?? "GET", redirect: init.redirect, auth: (init.headers as Record<string, string>).Authorization });
      const key = `${init.method ?? "GET"} ${url.pathname}`;
      return routes[key]?.() ?? new Response("not found", { status: 404 });
    };
    return { seen, app: new GitHubApp("12345", pem, fetcher) };
  }

  test("the App's JWT is RS256, signed with its key, and short-lived", () => {
    const { app } = fakeGitHub({});
    const now = Date.UTC(2026, 11, 4, 12);
    const [header, claims, signature] = app.jwt(now).split(".");
    expect(JSON.parse(Buffer.from(header!, "base64url").toString())).toEqual({ alg: "RS256", typ: "JWT" });
    const body = JSON.parse(Buffer.from(claims!, "base64url").toString());
    expect(body).toEqual({ iss: "12345", iat: now / 1000 - 60, exp: now / 1000 + 540 });
    expect(createVerify("RSA-SHA256").update(`${header}.${claims}`).verify(publicKey, signature!, "base64url")).toBe(true);
  });

  test("a pull request known from a webhook is read back with its checks, and pagination stays on the API", async () => {
    await monitor();
    await deliver("pull_request", pullRequest("2026-11-03T12:00:00Z"));
    await processQueue();
    const sha = "a".repeat(40);
    const { app, seen } = fakeGitHub({
      [`POST /app/installations/${INSTALLATION}/access_tokens`]: () => Response.json({ token: "ghs_madeup", expires_at: "2099-01-01T00:00:00Z" }),
      "GET /repos/exemplo/site/pulls/12": () => Response.json({ ...pullRequest("2026-11-03T12:00:00Z", { state: "closed", merged: true }).pull_request }),
      [`GET /repos/exemplo/site/commits/${sha}/check-runs`]: () => Response.json(
        { check_runs: [{ id: 77, name: "test", status: "completed", conclusion: "success", head_sha: sha, completed_at: "2026-11-03T12:05:00Z", pull_requests: [{ number: 12 }] }] },
        { headers: { link: '<https://evil.example/next?page=2>; rel="next"' } },
      ),
    });
    expect(await reconcile(app)).toEqual({ status: "ran", read: 1, failed: 0, limited: 0 });
    const rows = await stored();
    expect(rows.find((row) => row.kind === "pullRequest")).toMatchObject({ source: "api", needsReconcile: false, payload: expect.objectContaining({ state: "merged" }) });
    expect(rows.find((row) => row.kind === "checkRun")).toMatchObject({ externalId: "77", payload: expect.objectContaining({ conclusion: "success" }) });
    expect(seen.every((call) => call.url.startsWith("https://api.github.com/") && call.redirect === "manual")).toBe(true);
    expect(seen.filter((call) => call.method === "POST")).toHaveLength(1);
    expect(seen.some((call) => call.url.includes("evil.example"))).toBe(false);
    // Nothing left to read back.
    expect(await reconcile(app)).toEqual({ status: "ran", read: 0, failed: 0, limited: 0 });
  });

  test("a redirect or an error from GitHub is a failure that changes nothing", async () => {
    await monitor();
    await deliver("pull_request", pullRequest("2026-11-03T12:00:00Z"));
    await processQueue();
    const { app } = fakeGitHub({
      [`POST /app/installations/${INSTALLATION}/access_tokens`]: () => Response.json({ token: "ghs_madeup", expires_at: "2099-01-01T00:00:00Z" }),
      "GET /repos/exemplo/site/pulls/12": () => new Response(null, { status: 302, headers: { location: "http://169.254.169.254/latest/meta-data" } }),
    });
    expect(await reconcile(app)).toEqual({ status: "ran", read: 0, failed: 1, limited: 0 });
    const [row] = await stored();
    expect(row).toMatchObject({ source: "webhook", needsReconcile: true });
  });

  test("a repository whose installation changed is not read with the old installation's token", async () => {
    await monitor();
    await deliver("pull_request", pullRequest("2026-11-03T12:00:00Z"));
    await processQueue();
    await db().update(schema.githubRepository).set({ installationId: 7002 }).where(eq(schema.githubRepository.id, REPO));
    const { app, seen } = fakeGitHub({});
    expect(await reconcile(app)).toEqual({ status: "ran", read: 0, failed: 0, limited: 0 });
    expect(seen).toEqual([]);
  });
});

describe("reconciliation respects GitHub's rate limits", () => {
  const { privateKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
  const pem = privateKey.export({ type: "pkcs8", format: "pem" }).toString();
  const token = () => Response.json({ token: "ghs_madeup", expires_at: "2099-01-01T00:00:00Z" });
  const pulled = () => Response.json({ ...pullRequest("2026-11-03T12:00:00Z", { state: "closed", merged: true }).pull_request });
  const noChecks = () => Response.json({ check_runs: [] });

  /// A fake GitHub whose answer to the pull request can change between runs.
  function fakeGitHub(answer: { pull: () => Response }) {
    const seen: string[] = [];
    const fetcher = async (url: URL, init: RequestInit) => {
      seen.push(`${init.method ?? "GET"} ${url.pathname}`);
      if (url.pathname === `/app/installations/${INSTALLATION}/access_tokens`) return token();
      if (url.pathname === "/repos/exemplo/site/pulls/12") return answer.pull();
      if (url.pathname.endsWith("/check-runs")) return noChecks();
      return new Response("not found", { status: 404 });
    };
    return { seen, app: new GitHubApp("12345", pem, fetcher) };
  }

  async function queued() {
    await monitor();
    await deliver("pull_request", pullRequest("2026-11-03T12:00:00Z"));
    await processQueue();
  }
  const installationRow = async () => (await db().select().from(schema.githubInstallation))[0];
  const at = (iso: string) => new Date(iso);

  test("classifying a refusal: retry-after, an exhausted quota, a secondary limit, a plain 403", () => {
    const headers = (values: Record<string, string>) => new Headers(values);
    expect(rateLimit(429, headers({ "retry-after": "30" }), "")).toMatchObject({ retryAfter: 30, resetAt: null });
    expect(rateLimit(403, headers({ "x-ratelimit-remaining": "0", "x-ratelimit-reset": "1796500000" }), "")).toMatchObject({ retryAfter: null, resetAt: 1796500000 });
    // The reset time counts only when the quota is spent.
    expect(rateLimit(403, headers({ "x-ratelimit-remaining": "12", "x-ratelimit-reset": "1796500000" }), "Resource not accessible by integration")).toBeNull();
    expect(rateLimit(403, headers({}), "You have exceeded a secondary rate limit.")).toMatchObject({ retryAfter: null, resetAt: null });
    expect(rateLimit(429, headers({}), "")).toMatchObject({ retryAfter: null, resetAt: null });
    expect(rateLimit(404, headers({ "retry-after": "30" }), "")).toBeNull();
    const now = at("2026-12-05T12:00:00Z");
    expect(pauseUntil(new RateLimited(30, 1796500000), 0, now)).toEqual(at("2026-12-05T12:00:30Z"));
    expect(pauseUntil(new RateLimited(null, now.getTime() / 1000 + 600), 0, now)).toEqual(at("2026-12-05T12:10:00Z"));
    expect(pauseUntil(new RateLimited(null, null), 0, now)).toEqual(at("2026-12-05T12:01:00Z"));
    expect(pauseUntil(new RateLimited(null, null), 3, now)).toEqual(at("2026-12-05T12:08:00Z"));
    expect(pauseUntil(new RateLimited(null, null), 20, now)).toEqual(at("2026-12-05T13:00:00Z"));
  });

  test("an exhausted quota stops the run and nothing is asked again before the reset", async () => {
    await queued();
    const now = at("2026-12-05T12:00:00Z");
    const reset = String(now.getTime() / 1000 + 900);
    const answer = { pull: () => new Response(JSON.stringify({ message: "API rate limit exceeded" }), { status: 403, headers: { "x-ratelimit-remaining": "0", "x-ratelimit-reset": reset } }) };
    const { app, seen } = fakeGitHub(answer);
    expect(await reconcile(app, now)).toEqual({ status: "ran", read: 0, failed: 0, limited: 1 });
    expect(await installationRow()).toMatchObject({ state: "active", rateLimitedUntil: at("2026-12-05T12:15:00Z"), rateLimitStrikes: 1 });
    const asked = seen.length;
    // A minute later, and right before the reset: not a single request.
    expect(await reconcile(app, at("2026-12-05T12:01:00Z"))).toEqual({ status: "ran", read: 0, failed: 0, limited: 0 });
    expect(await reconcile(app, at("2026-12-05T12:14:59Z"))).toEqual({ status: "ran", read: 0, failed: 0, limited: 0 });
    expect(seen.length).toBe(asked);
    // After the reset it reads, and the pause is cleared.
    answer.pull = pulled;
    expect(await reconcile(app, at("2026-12-05T12:15:01Z"))).toEqual({ status: "ran", read: 1, failed: 0, limited: 0 });
    expect(await installationRow()).toMatchObject({ rateLimitedUntil: null, rateLimitStrikes: 0 });
    expect((await stored()).find((row) => row.kind === "pullRequest")).toMatchObject({ source: "api", needsReconcile: false });
  });

  test("429 with retry-after waits that long; without a time it doubles the wait for each limit in a row", async () => {
    await queued();
    const answer = { pull: () => new Response(null, { status: 429, headers: { "retry-after": "120" } }) };
    const { app } = fakeGitHub(answer);
    expect((await reconcile(app, at("2026-12-05T12:00:00Z"))).limited).toBe(1);
    expect((await installationRow())!.rateLimitedUntil).toEqual(at("2026-12-05T12:02:00Z"));

    answer.pull = () => new Response(null, { status: 429 });
    expect((await reconcile(app, at("2026-12-05T12:02:01Z"))).limited).toBe(1);
    expect((await installationRow())!.rateLimitedUntil).toEqual(at("2026-12-05T12:04:01Z"));
    expect((await reconcile(app, at("2026-12-05T12:06:02Z"))).limited).toBe(1);
    expect((await installationRow())).toMatchObject({ rateLimitedUntil: at("2026-12-05T12:10:02Z"), rateLimitStrikes: 3 });
  });

  test("a 403 for a missing permission is a failure, not a pause, and the evidence stays unconfirmed", async () => {
    await queued();
    const { app } = fakeGitHub({ pull: () => new Response(JSON.stringify({ message: "Resource not accessible by integration" }), { status: 403 }) });
    expect(await reconcile(app, at("2026-12-05T12:00:00Z"))).toEqual({ status: "ran", read: 0, failed: 1, limited: 0 });
    expect(await installationRow()).toBeUndefined();
    expect((await stored())[0]).toMatchObject({ source: "webhook", needsReconcile: true });
  });

  test("recording a pause never changes the state of a known installation", async () => {
    await queued();
    await db().insert(schema.githubInstallation).values({ id: INSTALLATION, state: "suspended", updatedAt: new Date() });
    const { app } = fakeGitHub({ pull: () => new Response(null, { status: 429 }) });
    await reconcile(app, at("2026-12-05T12:00:00Z"));
    expect(await installationRow()).toMatchObject({ state: "suspended", rateLimitStrikes: 1 });
  });
});
