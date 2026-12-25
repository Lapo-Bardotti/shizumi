import { createHmac, createSign, timingSafeEqual } from "node:crypto";
import { and, asc, eq, gt, inArray, lte, notInArray, sql } from "drizzle-orm";
import { db, schema } from "@/db";
import { env } from "./env";
import { sha256 } from "./publish";

// Connected GitHub mode (portal/README.md).
// The service only receives, queues and normalises: linking evidence to
// tasks, attribution and status rules stay on the owner's Mac, which pulls through /api/v1/github.

export const MAX_BODY_BYTES = 5 * 1024 * 1024;
const MAX_ATTEMPTS = 8;
/// Events whose evidence the service keeps. Everything else is acknowledged and dropped.
const EVIDENCE_EVENTS = new Set(["push", "pull_request", "pull_request_review", "check_run", "issues"]);
const ACCESS_EVENTS = new Set(["installation", "installation_repositories"]);

/// GitHub signs the raw body with HMAC SHA-256 and sends `sha256=<hex>` in X-Hub-Signature-256.
/// Compared in constant time; a header of another length is refused before comparing.
export function validSignature(body: string, header: string | null, secret: string): boolean {
  if (!header) return false;
  const expected = Buffer.from(`sha256=${createHmac("sha256", secret).update(body, "utf8").digest("hex")}`);
  const presented = Buffer.from(header);
  return presented.length === expected.length && timingSafeEqual(presented, expected);
}

export type Received = { status: number; outcome: "queued" | "ignored" | "duplicate" | "refused"; code?: string };

type Json = Record<string, unknown>;
const object = (value: unknown): Json | undefined => (value && typeof value === "object" && !Array.isArray(value) ? (value as Json) : undefined);
const num = (value: unknown): number | undefined => (typeof value === "number" && Number.isSafeInteger(value) ? value : undefined);
const str = (value: unknown, max = 500): string | undefined => (typeof value === "string" ? value.slice(0, max) : undefined);

/// Check the signature, record the delivery once, answer fast.
export async function receiveDelivery(input: { id: string | null; event: string | null; signature: string | null; body: string }, now = new Date()): Promise<Received> {
  const secret = env().GITHUB_WEBHOOK_SECRET;
  if (!secret) return { status: 503, outcome: "refused", code: "not_configured" };
  if (Buffer.byteLength(input.body, "utf8") > MAX_BODY_BYTES) return { status: 413, outcome: "refused", code: "too_large" };
  if (!validSignature(input.body, input.signature, secret)) return { status: 401, outcome: "refused", code: "bad_signature" };
  if (!input.id || !/^[0-9a-f-]{8,64}$/i.test(input.id) || !input.event || !/^[a-z_]{1,64}$/.test(input.event)) {
    return { status: 400, outcome: "refused", code: "bad_headers" };
  }
  let payload: Json | undefined;
  try {
    // PostgreSQL's jsonb refuses \u0000 in text; dropped here so such a delivery is not refused forever.
    payload = object(JSON.parse(input.body, (_key, value) => (typeof value === "string" ? value.replaceAll("\u0000", "") : value)));
  } catch {
    payload = undefined;
  }
  if (!payload) return { status: 400, outcome: "refused", code: "bad_payload" };

  const installationId = num(object(payload.installation)?.id) ?? null;
  const repositoryId = num(object(payload.repository)?.id) ?? null;
  const wanted = ACCESS_EVENTS.has(input.event) || (EVIDENCE_EVENTS.has(input.event) && (await authorized(installationId, repositoryId)));
  const inserted = await db()
    .insert(schema.githubDelivery)
    .values({
      id: input.id, event: input.event, bodyHash: sha256(input.body), installationId, repositoryId,
      // Ignored deliveries keep only what dedup needs: their content is never stored.
      payload: wanted ? payload : null, state: wanted ? "queued" : "ignored",
      nextAttemptAt: now, receivedAt: now, processedAt: wanted ? null : now,
    })
    .onConflictDoNothing()
    .returning({ id: schema.githubDelivery.id });
  // Same delivery id, or the same signed body under a new id (a replay): both are already recorded.
  if (inserted.length === 0) return { status: 200, outcome: "duplicate" };
  return { status: 202, outcome: wanted ? "queued" : "ignored" };
}

/// A delivery counts only for a monitored repository of an installation that is not suspended or revoked.
async function authorized(installationId: number | null, repositoryId: number | null): Promise<boolean> {
  if (installationId === null || repositoryId === null) return false;
  const [repository] = await db().select().from(schema.githubRepository).where(eq(schema.githubRepository.id, repositoryId));
  if (!repository || repository.installationId !== installationId) return false;
  const [installation] = await db().select().from(schema.githubInstallation).where(eq(schema.githubInstallation.id, installationId));
  return !installation || installation.state === "active";
}

export type Evidence = { kind: "commit" | "pullRequest" | "review" | "checkRun" | "issue"; externalId: string; sourceUpdatedAt: Date; payload: Json };

const account = (value: unknown) => {
  const user = object(value);
  return user ? { id: num(user.id) ?? null, login: str(user.login, 100) ?? null, isBot: user.type === "Bot" } : null;
};
const date = (value: unknown): Date | undefined => {
  if (typeof value !== "string") return undefined;
  const parsed = new Date(value);
  return Number.isNaN(parsed.getTime()) ? undefined : parsed;
};

/// Turns an event into evidence about objects. URLs in the payload are kept as text for the Mac to
/// show and are never fetched by this service (SSRF).
export function normalize(event: string, payload: Json, now: Date): Evidence[] {
  switch (event) {
    case "push": {
      const branch = str(payload.ref)?.replace(/^refs\/heads\//, "") ?? null;
      const commits = Array.isArray(payload.commits) ? payload.commits.slice(0, 2048) : [];
      return commits.flatMap((raw) => {
        const commit = object(raw);
        const sha = str(commit?.id, 64);
        if (!commit || !sha || !/^[0-9a-f]{40,64}$/.test(sha)) return [];
        const author = object(commit.author);
        // Paths the commit changed, so the Mac can apply the paths each project excludes.
        const files = ["added", "modified", "removed"]
          .flatMap((key) => (Array.isArray(commit[key]) ? (commit[key] as unknown[]) : []))
          .flatMap((path) => str(path, 500) ?? []).slice(0, 300);
        return [{
          kind: "commit" as const, externalId: sha, sourceUpdatedAt: date(commit.timestamp) ?? now,
          payload: {
            sha, branch, message: str(commit.message, 4000) ?? "", url: str(commit.url, 500) ?? null, occurredAt: str(commit.timestamp, 40) ?? null,
            author: { login: str(author?.username, 100) ?? null, email: str(author?.email, 320) ?? null },
            committerEmail: str(object(commit.committer)?.email, 320) ?? null,
            pusher: str(object(payload.pusher)?.name, 100) ?? null, files,
          },
        }];
      });
    }
    case "pull_request": {
      const pr = object(payload.pull_request);
      const id = num(pr?.id);
      if (!pr || id === undefined) return [];
      const state = pr.merged === true ? "merged" : pr.state === "closed" ? "closed" : pr.draft === true ? "draft" : "open";
      return [{
        kind: "pullRequest", externalId: String(id), sourceUpdatedAt: date(pr.updated_at) ?? now,
        payload: {
          number: num(pr.number) ?? null, title: str(pr.title, 500) ?? "", body: str(pr.body, 4000) ?? "", state,
          branch: str(object(pr.head)?.ref, 255) ?? null, baseBranch: str(object(pr.base)?.ref, 255) ?? null, sha: str(object(pr.head)?.sha, 64) ?? null,
          url: str(pr.html_url, 500) ?? null, author: account(pr.user), mergedBy: account(pr.merged_by),
          createdAt: str(pr.created_at, 40) ?? null, mergedAt: str(pr.merged_at, 40) ?? null, closedAt: str(pr.closed_at, 40) ?? null,
        },
      }];
    }
    case "pull_request_review": {
      const review = object(payload.review);
      const id = num(review?.id);
      if (!review || id === undefined) return [];
      return [{
        kind: "review", externalId: String(id), sourceUpdatedAt: date(review.submitted_at) ?? now,
        payload: {
          pullRequestNumber: num(object(payload.pull_request)?.number) ?? null, state: str(review.state, 40)?.toLowerCase() ?? null,
          author: account(review.user), sha: str(review.commit_id, 64) ?? null, submittedAt: str(review.submitted_at, 40) ?? null,
        },
      }];
    }
    case "check_run": {
      const run = object(payload.check_run);
      const id = num(run?.id);
      if (!run || id === undefined) return [];
      const pulls = Array.isArray(run.pull_requests) ? run.pull_requests.map((p) => num(object(p)?.number)).filter((n) => n !== undefined) : [];
      return [{
        kind: "checkRun", externalId: String(id), sourceUpdatedAt: date(run.completed_at) ?? date(run.started_at) ?? now,
        payload: {
          name: str(run.name, 200) ?? "", status: str(run.status, 40) ?? null, conclusion: str(run.conclusion, 40) ?? null,
          sha: str(run.head_sha, 64) ?? null, pullRequestNumbers: pulls, app: str(object(run.app)?.slug, 100) ?? null,
        },
      }];
    }
    case "issues": {
      const issue = object(payload.issue);
      const id = num(issue?.id);
      if (!issue || id === undefined) return [];
      return [{
        kind: "issue", externalId: String(id), sourceUpdatedAt: date(issue.updated_at) ?? now,
        payload: {
          number: num(issue.number) ?? null, title: str(issue.title, 500) ?? "", body: str(issue.body, 4000) ?? "", state: str(issue.state, 20) ?? null,
          url: str(issue.html_url, 500) ?? null, author: account(issue.user), closedAt: str(issue.closed_at, 40) ?? null,
        },
      }];
    }
    default:
      return [];
  }
}

/// Inserts or updates one piece of evidence. A strictly newer state wins; the same instant wins only when
/// the content changed or when it is the API's confirmation of a webhook's state. Every change gets a new cursor.
export async function storeEvidence(items: Evidence[], where: { installationId: number; repositoryId: number }, source: "webhook" | "api", now: Date) {
  for (const item of items) {
    await db()
      .insert(schema.githubEvidence)
      .values({
        key: `${where.repositoryId}:${item.kind}:${item.externalId}`, cursor: sql`nextval('github_evidence_cursor')`,
        installationId: where.installationId, repositoryId: where.repositoryId, kind: item.kind, externalId: item.externalId,
        payload: item.payload, sourceUpdatedAt: item.sourceUpdatedAt, source, needsReconcile: source === "webhook" && item.kind !== "commit", ingestedAt: now,
      })
      .onConflictDoUpdate({
        target: schema.githubEvidence.key,
        set: {
          cursor: sql`nextval('github_evidence_cursor')`, payload: sql`excluded.payload`, sourceUpdatedAt: sql`excluded.source_updated_at`,
          source: sql`excluded.source`, needsReconcile: sql`excluded.needs_reconcile`, ingestedAt: sql`excluded.ingested_at`,
        },
        setWhere: sql`excluded.source_updated_at > ${schema.githubEvidence.sourceUpdatedAt}
          or (excluded.source_updated_at = ${schema.githubEvidence.sourceUpdatedAt}
              and (excluded.payload is distinct from ${schema.githubEvidence.payload}
                   or (excluded.source = 'api' and ${schema.githubEvidence.needsReconcile})))`,
      });
  }
}

/// Applies access events: a removed or suspended installation stops its queue at once.
async function applyAccess(event: string, payload: Json, now: Date) {
  const installationId = num(object(payload.installation)?.id);
  if (installationId === undefined) return;
  const action = str(payload.action, 40);
  if (event === "installation") {
    const [current] = await db().select().from(schema.githubInstallation).where(eq(schema.githubInstallation.id, installationId));
    const next = action === "deleted" ? "revoked" : action === "suspend" ? "suspended" : action === "unsuspend" || action === "created" ? "active" : undefined;
    // Revoked is final: a later "created" for the same id cannot bring it back.
    if (!next || current?.state === "revoked") return;
    await db().insert(schema.githubInstallation).values({ id: installationId, state: next, updatedAt: now })
      .onConflictDoUpdate({ target: schema.githubInstallation.id, set: { state: next, updatedAt: now } });
    if (next !== "active") {
      await db().update(schema.githubDelivery).set({ state: "ignored", payload: null, processedAt: now, lastError: `installation ${next}` })
        .where(and(eq(schema.githubDelivery.installationId, installationId), eq(schema.githubDelivery.state, "queued")));
    }
    if (next === "revoked") {
      await db().delete(schema.githubRepository).where(eq(schema.githubRepository.installationId, installationId));
      await db().delete(schema.githubEvidence).where(eq(schema.githubEvidence.installationId, installationId));
    }
    // Evidence is hidden while suspended; a fresh cursor serves it again to a Mac that already moved past it.
    if (next === "active" && current?.state === "suspended") {
      await db().update(schema.githubEvidence).set({ cursor: sql`nextval('github_evidence_cursor')` })
        .where(eq(schema.githubEvidence.installationId, installationId));
    }
  } else if (event === "installation_repositories" && action === "removed") {
    const removed = (Array.isArray(payload.repositories_removed) ? payload.repositories_removed : []).map((r) => num(object(r)?.id)).filter((id): id is number => id !== undefined);
    if (removed.length) {
      await db().delete(schema.githubRepository).where(and(eq(schema.githubRepository.installationId, installationId), inArray(schema.githubRepository.id, removed)));
      await db().delete(schema.githubEvidence).where(and(eq(schema.githubEvidence.installationId, installationId), inArray(schema.githubEvidence.repositoryId, removed)));
    }
  }
}

/// The database's own words, not the driver's wrapper, which quotes the query and its parameters.
const failureReason = (error: unknown) => {
  const cause = error instanceof Error && error.cause instanceof Error ? error.cause : error;
  return cause instanceof Error ? cause.message.slice(0, 300) : "unknown";
};

/// Works through due deliveries, oldest first. Idempotent: evidence is keyed by object, so processing a
/// delivery twice changes nothing. Failures back off and end in the dead-letter state after 8 attempts.
export async function processQueue(now = new Date(), limit = 100): Promise<{ done: number; ignored: number; failed: number; dead: number }> {
  const counts = { done: 0, ignored: 0, failed: 0, dead: 0 };
  const due = await db().select().from(schema.githubDelivery)
    .where(and(eq(schema.githubDelivery.state, "queued"), lte(schema.githubDelivery.nextAttemptAt, now)))
    .orderBy(asc(schema.githubDelivery.receivedAt)).limit(limit);
  for (const delivery of due) {
    try {
      const payload = object(delivery.payload) ?? {};
      if (ACCESS_EVENTS.has(delivery.event)) {
        await applyAccess(delivery.event, payload, now);
      } else if (await authorized(delivery.installationId, delivery.repositoryId)) {
        await storeEvidence(normalize(delivery.event, payload, now), { installationId: delivery.installationId!, repositoryId: delivery.repositoryId! }, "webhook", now);
      } else {
        // Access was withdrawn between receipt and processing: nothing is kept.
        await db().update(schema.githubDelivery).set({ state: "ignored", payload: null, processedAt: now }).where(eq(schema.githubDelivery.id, delivery.id));
        counts.ignored += 1;
        continue;
      }
      await db().update(schema.githubDelivery).set({ state: "done", payload: null, processedAt: now, lastError: null }).where(eq(schema.githubDelivery.id, delivery.id));
      counts.done += 1;
    } catch (error) {
      const attempts = delivery.attempts + 1;
      const dead = attempts >= MAX_ATTEMPTS;
      await db().update(schema.githubDelivery).set({
        attempts, state: dead ? "dead" : "queued", lastError: failureReason(error),
        nextAttemptAt: new Date(now.getTime() + Math.min(3600, 30 * 2 ** attempts) * 1000),
      }).where(eq(schema.githubDelivery.id, delivery.id));
      counts[dead ? "dead" : "failed"] += 1;
    }
  }
  return counts;
}

// Reconciliation: webhooks are signals, so pull requests and their checks are read
// back from the API. It needs the GitHub App; without it nothing is read and the evidence
// stays marked as needing reconciliation.

export const GITHUB_API = "https://api.github.com";

/// Builds a URL on the GitHub API only. Paths come from ids the service holds, never from a payload; a
/// next-page link is followed only on the same origin. This is the SSRF boundary of the service.
export function apiUrl(pathOrUrl: string): URL {
  const url = new URL(pathOrUrl, GITHUB_API);
  if (url.origin !== GITHUB_API || url.username || url.password) throw new Error("refused: not the GitHub API");
  return url;
}

const segment = /^[A-Za-z0-9._-]{1,100}$/;
/// `owner/name` as declared by the Mac, checked so it cannot change the path.
export function repoPath(fullName: string): string {
  const [owner, name, extra] = fullName.split("/");
  if (extra !== undefined || !owner || !name || !segment.test(owner) || !segment.test(name) || [owner, name].some((part) => /^\.+$/.test(part))) {
    throw new Error("refused: invalid repository name");
  }
  return `/repos/${owner}/${name}`;
}

type Fetch = (url: URL, init: RequestInit) => Promise<Response>;

/// GitHub refused a request for its rate limit. `retryAfter` (seconds) and `resetAt` (epoch seconds) are
/// GitHub's own words when it gave them; with neither, the caller waits at least a minute and backs off.
export class RateLimited extends Error {
  constructor(readonly retryAfter: number | null, readonly resetAt: number | null) {
    super("GitHub rate limit");
  }
}

/// GitHub's rules for a 403 or 429 (REST API, "Handle rate limit errors appropriately"): `retry-after`
/// first; with `x-ratelimit-remaining: 0`, `x-ratelimit-reset`; any other 429, or a 403 whose message
/// names a rate limit, is still a rate limit. Any other 403 is a missing permission, not a reason to wait.
export function rateLimit(status: number, headers: Headers, message: string): RateLimited | null {
  if (status !== 403 && status !== 429) return null;
  const seconds = (name: string) => {
    const value = Number(headers.get(name) ?? Number.NaN);
    return Number.isFinite(value) && value >= 0 ? value : null;
  };
  const retryAfter = seconds("retry-after");
  const resetAt = headers.get("x-ratelimit-remaining") === "0" ? seconds("x-ratelimit-reset") : null;
  if (retryAfter === null && resetAt === null && status === 403 && !/rate limit/i.test(message)) return null;
  return new RateLimited(retryAfter, resetAt);
}

/// Until when a rate-limited installation is left alone: GitHub's time when it said one, otherwise a
/// minute, doubled for each rate limit in a row, at most an hour.
export function pauseUntil(limit: RateLimited, strikes: number, now: Date): Date {
  if (limit.retryAfter !== null) return new Date(now.getTime() + limit.retryAfter * 1000);
  if (limit.resetAt !== null) return new Date(Math.max(limit.resetAt * 1000, now.getTime()));
  return new Date(now.getTime() + Math.min(3600, 60 * 2 ** strikes) * 1000);
}

/// A minimal reader for one GitHub App. Tokens live in memory only and are never logged or returned.
export class GitHubApp {
  private tokens = new Map<number, { token: string; expiresAt: number }>();
  constructor(private appId: string, private privateKey: string, private fetcher: Fetch = (url, init) => fetch(url, init)) {}

  /// The app's JWT (RS256), valid for nine minutes, back-dated a minute for clock drift.
  jwt(now = Date.now()): string {
    const encode = (value: unknown) => Buffer.from(JSON.stringify(value)).toString("base64url");
    const seconds = Math.floor(now / 1000);
    const unsigned = `${encode({ alg: "RS256", typ: "JWT" })}.${encode({ iat: seconds - 60, exp: seconds + 540, iss: this.appId })}`;
    return `${unsigned}.${createSign("RSA-SHA256").update(unsigned).sign(this.privateKey).toString("base64url")}`;
  }

  private async call(url: URL, token: string, method = "GET"): Promise<Response> {
    const response = await this.fetcher(url, {
      method, redirect: "manual",
      headers: { Accept: "application/vnd.github+json", Authorization: `Bearer ${token}`, "X-GitHub-Api-Version": "2022-11-28", "User-Agent": "shizumi-portal" },
    });
    if (response.status >= 300) {
      const limited = rateLimit(response.status, response.headers, response.status === 403 ? await response.text().catch(() => "") : "");
      throw limited ?? new Error(`GitHub answered ${response.status}`);
    }
    return response;
  }

  private async token(installationId: number, now = Date.now()): Promise<string> {
    const cached = this.tokens.get(installationId);
    if (cached && cached.expiresAt - 60_000 > now) return cached.token;
    const response = await this.call(apiUrl(`/app/installations/${installationId}/access_tokens`), this.jwt(now), "POST");
    const body = object(await response.json());
    const token = str(body?.token, 400);
    if (!token) throw new Error("GitHub returned no installation token");
    this.tokens.set(installationId, { token, expiresAt: date(body?.expires_at)?.getTime() ?? now + 3_000_000 });
    return token;
  }

  async get(installationId: number, path: string): Promise<{ body: unknown; next: URL | null }> {
    const response = await this.call(apiUrl(path), await this.token(installationId));
    const next = response.headers.get("link")?.match(/<([^>]+)>;\s*rel="next"/)?.[1];
    let nextUrl: URL | null = null;
    if (next) {
      try {
        nextUrl = apiUrl(next);
      } catch {
        nextUrl = null; // a next page on another host is not followed
      }
    }
    return { body: await response.json(), next: nextUrl };
  }
}

export function configuredApp(): GitHubApp | null {
  const { GITHUB_APP_ID, GITHUB_APP_PRIVATE_KEY } = env();
  return GITHUB_APP_ID && GITHUB_APP_PRIVATE_KEY ? new GitHubApp(GITHUB_APP_ID, GITHUB_APP_PRIVATE_KEY.replace(/\\n/g, "\n")) : null;
}

/// Reads back pull requests whose state came only from a webhook, and their check runs. An installation
/// GitHub rate-limited is left alone until the time it gave, in this run and the next ones: the
/// reconciliation never retries into a rate limit.
export async function reconcile(app: GitHubApp | null, now = new Date(), limit = 50): Promise<{ status: "unconfigured" | "ran"; read: number; failed: number; limited: number }> {
  if (!app) return { status: "unconfigured", read: 0, failed: 0, limited: 0 };
  const stale = await db().select().from(schema.githubEvidence)
    .where(and(eq(schema.githubEvidence.needsReconcile, true), eq(schema.githubEvidence.kind, "pullRequest")))
    .orderBy(asc(schema.githubEvidence.ingestedAt)).limit(limit);
  const paused = new Set((await db().select({ id: schema.githubInstallation.id }).from(schema.githubInstallation)
    .where(gt(schema.githubInstallation.rateLimitedUntil, now))).map((row) => row.id));
  const succeeded = new Set<number>();
  let read = 0;
  let failed = 0;
  let limited = 0;
  for (const row of stale) {
    if (paused.has(row.installationId)) continue;
    const [repository] = await db().select().from(schema.githubRepository).where(eq(schema.githubRepository.id, row.repositoryId));
    const number = num(object(row.payload)?.number);
    if (!repository || repository.installationId !== row.installationId || number === undefined) continue;
    try {
      const where = { installationId: row.installationId, repositoryId: row.repositoryId };
      const pr = await app.get(row.installationId, `${repoPath(repository.fullName)}/pulls/${number}`);
      const prEvidence = normalize("pull_request", { pull_request: pr.body }, now);
      await storeEvidence(prEvidence, where, "api", now);
      const sha = str(object(object(pr.body)?.head)?.sha, 64);
      if (sha && /^[0-9a-f]{40,64}$/.test(sha)) {
        let page: URL | null = apiUrl(`${repoPath(repository.fullName)}/commits/${sha}/check-runs?per_page=100`);
        for (let pages = 0; page && pages < 5; pages++) {
          const result: { body: unknown; next: URL | null } = await app.get(row.installationId, page.pathname + page.search);
          const runs = Array.isArray(object(result.body)?.check_runs) ? (object(result.body)!.check_runs as unknown[]) : [];
          await storeEvidence(runs.flatMap((run) => normalize("check_run", { check_run: run }, now)), where, "api", now);
          page = result.next;
        }
      }
      read += 1;
      succeeded.add(row.installationId);
    } catch (error) {
      if (!(error instanceof RateLimited)) {
        failed += 1;
        continue;
      }
      limited += 1;
      paused.add(row.installationId);
      const [current] = await db().select().from(schema.githubInstallation).where(eq(schema.githubInstallation.id, row.installationId));
      const strikes = current?.rateLimitStrikes ?? 0;
      const until = pauseUntil(error, strikes, now);
      // An installation not heard of yet is recorded as active, which is what its absence already meant.
      await db().insert(schema.githubInstallation)
        .values({ id: row.installationId, state: "active", updatedAt: now, rateLimitedUntil: until, rateLimitStrikes: strikes + 1 })
        .onConflictDoUpdate({ target: schema.githubInstallation.id, set: { rateLimitedUntil: until, rateLimitStrikes: strikes + 1 } });
    }
  }
  // A read that went through ends the run of rate limits for that installation.
  const cleared = [...succeeded].filter((id) => !paused.has(id));
  if (cleared.length) {
    await db().update(schema.githubInstallation).set({ rateLimitedUntil: null, rateLimitStrikes: 0 })
      .where(inArray(schema.githubInstallation.id, cleared));
  }
  return { status: "ran", read, failed, limited };
}

/// Replaces the monitored list with what the Mac declared. A repository left out loses its queued
/// deliveries and its evidence at once: the service keeps nothing it is no longer allowed to watch.
export async function declareRepositories(list: { id: number; installationId: number; fullName: string }[], now = new Date()) {
  return db().transaction(async (tx) => {
    const kept = list.map((repository) => repository.id);
    const others = kept.length ? notInArray(schema.githubRepository.id, kept) : undefined;
    const removed = await tx.delete(schema.githubRepository).where(others).returning({ id: schema.githubRepository.id });
    const gone = removed.map((row) => row.id);
    if (gone.length) {
      await tx.update(schema.githubDelivery).set({ state: "ignored", payload: null, processedAt: now, lastError: "repository no longer monitored" })
        .where(and(inArray(schema.githubDelivery.repositoryId, gone), eq(schema.githubDelivery.state, "queued")));
      await tx.delete(schema.githubEvidence).where(inArray(schema.githubEvidence.repositoryId, gone));
    }
    for (const repository of list) {
      await tx.insert(schema.githubRepository).values({ ...repository, updatedAt: now })
        .onConflictDoUpdate({ target: schema.githubRepository.id, set: { installationId: repository.installationId, fullName: repository.fullName, updatedAt: now } });
    }
    return { monitored: list.length, removed: gone.length };
  });
}

/// What the Mac pulls: evidence changed after `cursor`, in cursor order, only for repositories still
/// monitored under an installation that is not suspended or revoked.
export async function evidenceAfter(cursor: number, limit: number) {
  const rows = await db().select().from(schema.githubEvidence).where(and(
    gt(schema.githubEvidence.cursor, cursor),
    sql`${schema.githubEvidence.repositoryId} in (select id from github_repository)`,
    sql`not exists (select 1 from github_installation i where i.id = ${schema.githubEvidence.installationId} and i.state <> 'active')`,
  ))
    .orderBy(asc(schema.githubEvidence.cursor)).limit(limit);
  const [queue] = await db().select({
    queued: sql<number>`count(*) filter (where ${schema.githubDelivery.state} = 'queued')::int`,
    dead: sql<number>`count(*) filter (where ${schema.githubDelivery.state} = 'dead')::int`,
  }).from(schema.githubDelivery);
  return {
    items: rows.map((row) => ({
      cursor: row.cursor, installationId: row.installationId, repositoryId: row.repositoryId, kind: row.kind, externalId: row.externalId,
      sourceUpdatedAt: row.sourceUpdatedAt.toISOString(), ingestedAt: row.ingestedAt.toISOString(), source: row.source,
      needsReconcile: row.needsReconcile, fields: row.payload,
    })),
    nextCursor: rows.at(-1)?.cursor ?? cursor,
    queue: queue ?? { queued: 0, dead: 0 },
  };
}
