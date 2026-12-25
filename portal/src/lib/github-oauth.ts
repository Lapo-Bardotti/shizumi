import { randomBytes } from "node:crypto";
import { and, eq, gt, lte } from "drizzle-orm";
import { db, schema } from "@/db";
import { env } from "./env";
import { apiUrl } from "./github";
import { sha256 } from "./publish";

// The browser side of the authorisation: the owner authorises the GitHub App in the browser and the
// service confirms, with GitHub, which installations that person reaches. GitHub's web flow sends back a
// `state`; the callback trusts nothing it receives until that state matches one this service issued to the
// owner, unexpired and unused. An `installation_id` in a query string is never believed (GitHub warns it
// can be spoofed): the installations come from GitHub's answer for the authorised user.

export const GITHUB_WEB = "https://github.com";
const STATE_MINUTES = 10;

type Fetch = (url: URL, init: RequestInit) => Promise<Response>;
type Json = Record<string, unknown>;
const object = (value: unknown): Json | undefined => (value && typeof value === "object" && !Array.isArray(value) ? (value as Json) : undefined);

const callbackUrl = () => new URL("/api/github/callback", env().APP_URL).href;

/// A fresh state for the owner, kept only as a hash, and the GitHub address to open. Null without the App's
/// client id and secret.
export async function startAuthorization(now = new Date()): Promise<{ url: string; expiresAt: Date } | null> {
  const { GITHUB_APP_CLIENT_ID, GITHUB_APP_CLIENT_SECRET } = env();
  if (!GITHUB_APP_CLIENT_ID || !GITHUB_APP_CLIENT_SECRET) return null;
  const state = randomBytes(32).toString("base64url");
  const expiresAt = new Date(now.getTime() + STATE_MINUTES * 60_000);
  await db().delete(schema.githubOauthState).where(lte(schema.githubOauthState.expiresAt, now));
  await db().insert(schema.githubOauthState).values({ hash: sha256(state), createdAt: now, expiresAt });
  const url = new URL("/login/oauth/authorize", GITHUB_WEB);
  url.searchParams.set("client_id", GITHUB_APP_CLIENT_ID);
  url.searchParams.set("redirect_uri", callbackUrl());
  url.searchParams.set("state", state);
  return { url: url.href, expiresAt };
}

export type Completion =
  | { status: 200; code: "authorized"; login: string; installations: number }
  | { status: 400 | 502 | 503; code: "bad_state" | "bad_code" | "github_refused" | "not_configured" };

/// The callback. The state is checked and spent first; only then is the code exchanged, the person read
/// and their installations of this App recorded. The user token lives in this function only.
export async function completeAuthorization(
  input: { code: string | null; state: string | null }, fetcher: Fetch = (url, init) => fetch(url, init), now = new Date(),
): Promise<Completion> {
  const { GITHUB_APP_CLIENT_ID: clientId, GITHUB_APP_CLIENT_SECRET: secret } = env();
  if (!clientId || !secret) return { status: 503, code: "not_configured" };
  if (!input.state || !/^[A-Za-z0-9_-]{20,100}$/.test(input.state)) return { status: 400, code: "bad_state" };
  // Deleted as it is checked: a replayed callback, or a second tab, finds nothing.
  const spent = await db().delete(schema.githubOauthState)
    .where(and(eq(schema.githubOauthState.hash, sha256(input.state)), gt(schema.githubOauthState.expiresAt, now)))
    .returning({ hash: schema.githubOauthState.hash });
  if (spent.length === 0) return { status: 400, code: "bad_state" };
  if (!input.code || !/^[A-Za-z0-9_-]{1,100}$/.test(input.code)) return { status: 400, code: "bad_code" };

  const headers = { Accept: "application/json", "User-Agent": "shizumi-portal" };
  const exchange = await fetcher(new URL("/login/oauth/access_token", GITHUB_WEB), {
    method: "POST", redirect: "manual",
    headers: { ...headers, "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ client_id: clientId, client_secret: secret, code: input.code, redirect_uri: callbackUrl() }).toString(),
  });
  const granted = exchange.ok ? object(await exchange.json().catch(() => null)) : undefined;
  const token = typeof granted?.access_token === "string" ? granted.access_token : undefined;
  if (!token) return { status: 502, code: "github_refused" };

  const read = async (path: string) => {
    const response = await fetcher(apiUrl(path), {
      method: "GET", redirect: "manual",
      headers: { ...headers, Accept: "application/vnd.github+json", Authorization: `Bearer ${token}`, "X-GitHub-Api-Version": "2022-11-28" },
    });
    return response.ok ? object(await response.json().catch(() => null)) : undefined;
  };
  const user = await read("/user");
  const login = typeof user?.login === "string" ? user.login.slice(0, 100) : undefined;
  const listed = await read("/user/installations?per_page=100");
  if (!login || !Array.isArray(listed?.installations)) return { status: 502, code: "github_refused" };

  let installations = 0;
  for (const raw of listed.installations as unknown[]) {
    const id = object(raw)?.id;
    if (typeof id !== "number" || !Number.isSafeInteger(id)) continue;
    const state = object(raw)?.suspended_at ? "suspended" : "active";
    const [current] = await db().select().from(schema.githubInstallation).where(eq(schema.githubInstallation.id, id));
    // Revoked is final for an id, whatever a later authorisation says.
    if (current?.state === "revoked") continue;
    await db().insert(schema.githubInstallation).values({ id, state, updatedAt: now })
      .onConflictDoUpdate({ target: schema.githubInstallation.id, set: { state, updatedAt: now } });
    installations += 1;
  }
  return { status: 200, code: "authorized", login, installations };
}
