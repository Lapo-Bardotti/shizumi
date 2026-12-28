import assert from "node:assert/strict";
import { createHmac } from "node:crypto";
import { mkdtemp, rm } from "node:fs/promises";
import { createServer, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { after, before, test } from "node:test";
import { createHandler } from "../src/app.ts";
import { Catalog } from "../src/catalog.ts";
import { loadConfig } from "../src/config.ts";
import { GitHub } from "../src/github.ts";
import { Stats } from "../src/stats.ts";

const SIG = "A".repeat(86) + "==";
const files: Record<number, Buffer> = {
  11: Buffer.from("dmg-0.1.0"),
  21: Buffer.from("dmg-0.2.0 newer"),
  22: Buffer.from("delta 120 from 100"),
  31: Buffer.from("dmg-0.3.0-beta"),
};
const manifest = (body: object) => Buffer.from(JSON.stringify(body));
files[12] = manifest({ version: "0.1.0", build: "100", minimumSystemVersion: "26.0", archive: { file: "Shizumi-0.1.0.dmg", length: files[11].length, edSignature: SIG } });
files[23] = manifest({
  version: "0.2.0",
  build: "120",
  minimumSystemVersion: "26.0",
  archive: { file: "Shizumi-0.2.0.dmg", length: files[21].length, edSignature: SIG },
  deltas: [{ file: "Shizumi120-100.delta", from: "100", length: files[22].length, edSignature: SIG }],
});
files[32] = manifest({ version: "0.3.0-beta", build: "130", archive: { file: "Shizumi-0.3.0-beta.dmg", length: files[31].length, edSignature: SIG } });
files[42] = manifest({ version: "0.0.9", build: "90", archive: { file: "Shizumi-0.0.9.dmg", length: 999, edSignature: SIG } });

const asset = (id: number, name: string) => ({ id, name, size: files[id]?.length ?? 5 });
const githubReleases = [
  { tag_name: "v0.3.0-beta", name: "0.3.0 beta", body: "Beta", draft: false, prerelease: true, published_at: "2026-12-22T10:00:00Z", assets: [asset(31, "Shizumi-0.3.0-beta.dmg"), asset(32, "sparkle.json")] },
  { tag_name: "v0.1.0", name: "Shizumi 0.1.0", body: "First <b>release</b>", draft: false, prerelease: false, published_at: "2026-12-20T10:00:00Z", assets: [asset(11, "Shizumi-0.1.0.dmg"), asset(12, "sparkle.json")] },
  { tag_name: "v0.2.0", name: "Shizumi 0.2.0", body: "## New\n\n- Focus mode", draft: false, prerelease: false, published_at: "2026-12-21T10:00:00Z", assets: [asset(21, "Shizumi-0.2.0.dmg"), asset(22, "Shizumi120-100.delta"), asset(23, "sparkle.json")] },
  { tag_name: "v0.4.0", name: "draft", body: "", draft: true, prerelease: false, published_at: null, assets: [] },
  { tag_name: "v0.0.8", name: "no manifest", body: "", draft: false, prerelease: false, published_at: "2026-12-01T10:00:00Z", assets: [asset(41, "Shizumi-0.0.8.dmg")] },
  { tag_name: "v0.0.9", name: "wrong size", body: "", draft: false, prerelease: false, published_at: "2026-12-02T10:00:00Z", assets: [{ id: 43, name: "Shizumi-0.0.9.dmg", size: 5 }, asset(42, "sparkle.json")] },
];

let apiCalls = 0;
const fakeFetch = (async (input: string | URL | Request, init?: RequestInit) => {
  apiCalls++;
  const url = new URL(String(input));
  assert.equal(new Headers(init?.headers).get("authorization"), "Bearer test-token");
  if (url.pathname === "/repos/acme/app/releases") return Response.json(url.searchParams.get("page") === "1" ? githubReleases : []);
  const id = Number(url.pathname.match(/\/releases\/assets\/(\d+)$/)?.[1]);
  if (files[id]) return new Response(new Uint8Array(files[id]));
  return new Response("missing", { status: 404 });
}) as typeof fetch;

let server: Server;
let base: string;
let dataDir: string;
let stats: Stats;
const WEBHOOK_SECRET = "hook-secret";
const STATS_TOKEN = "s".repeat(32);

before(async () => {
  dataDir = await mkdtemp(join(tmpdir(), "updates-test-"));
  const config = loadConfig({
    GITHUB_REPOSITORY: "acme/app",
    GITHUB_TOKEN: "test-token",
    PUBLIC_URL: "https://dl.example.test/",
    SITE_URL: "https://example.test",
    WEBHOOK_SECRET,
    STATS_TOKEN,
    DATA_DIR: dataDir,
  });
  const catalog = new Catalog(config, new GitHub(config, fakeFetch));
  stats = new Stats(dataDir);
  await catalog.refresh();
  server = createServer(createHandler(config, catalog, stats));
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
});

after(async () => {
  server.close();
  stats.close();
  await rm(dataDir, { recursive: true, force: true });
});

const SPARKLE_UA = { "User-Agent": "Shizumi/0.1.0 Sparkle/2.11.0" };

test("appcast lists stable releases with signatures and deltas, newest first", async () => {
  const response = await fetch(`${base}/appcast.xml`, { headers: SPARKLE_UA });
  assert.equal(response.status, 200);
  const xml = await response.text();
  assert.ok(xml.indexOf("<sparkle:version>120</sparkle:version>") < xml.indexOf("<sparkle:version>100</sparkle:version>"));
  assert.match(xml, /<enclosure url="https:\/\/dl\.example\.test\/Shizumi-0\.2\.0\.dmg" length="15" type="application\/x-apple-diskimage" sparkle:edSignature="A+=="\/>/);
  assert.match(xml, /sparkle:deltaFrom="100"/);
  assert.match(xml, /<sparkle:minimumSystemVersion>26\.0<\/sparkle:minimumSystemVersion>/);
  assert.match(xml, /<description><!\[CDATA\[<h2>New<\/h2>/);
  assert.doesNotMatch(xml, /beta|0\.0\.8|0\.0\.9|0\.4\.0/);
});

test("latest alias and versioned files are served from GitHub assets", async () => {
  const latest = await fetch(`${base}/Shizumi.dmg`);
  assert.equal(latest.status, 200);
  assert.equal(await latest.text(), "dmg-0.2.0 newer");
  assert.equal(latest.headers.get("cache-control"), "public, max-age=300");

  const old = await fetch(`${base}/Shizumi-0.1.0.dmg`);
  assert.equal(await old.text(), "dmg-0.1.0");
  assert.match(old.headers.get("cache-control") ?? "", /immutable/);

  const callsBefore = apiCalls;
  const again = await fetch(`${base}/Shizumi-0.1.0.dmg`);
  assert.equal(await again.text(), "dmg-0.1.0");
  assert.equal(apiCalls, callsBefore, "second download comes from the disk cache");

  const range = await fetch(`${base}/Shizumi120-100.delta`, { headers: { Range: "bytes=6-" } });
  assert.equal(range.status, 206);
  assert.equal(await range.text(), "120 from 100");

  const head = await fetch(`${base}/Shizumi-0.2.0.dmg`, { method: "HEAD" });
  assert.equal(head.headers.get("content-length"), "15");
});

test("prereleases, unknown files and paths outside the catalog are 404", async () => {
  for (const path of ["/Shizumi-0.3.0-beta.dmg", "/sparkle.json", "/Shizumi-0.0.8.dmg", "/../etc/passwd", "/x/Shizumi-0.2.0.dmg"]) {
    assert.equal((await fetch(`${base}${path}`)).status, 404, path);
  }
});

test("changelog page and JSON", async () => {
  const page = await (await fetch(`${base}/changelog`)).text();
  assert.match(page, /<article id="0\.2\.0">/);
  assert.match(page, /<li>Focus mode<\/li>/);
  const json = (await (await fetch(`${base}/changelog.json`)).json()) as { latest: string; releases: { version: string }[] };
  assert.equal(json.latest, "0.2.0");
  assert.deepEqual(json.releases.map((r) => r.version), ["0.2.0", "0.1.0"]);
});

test("stats need the token and count checks, updates and downloads", async () => {
  assert.equal((await fetch(`${base}/stats`)).status, 401);
  await fetch(`${base}/Shizumi-0.2.0.dmg`, { headers: SPARKLE_UA }).then((r) => r.text());
  const response = await fetch(`${base}/stats?days=7`, { headers: { Authorization: `Bearer ${STATS_TOKEN}` } });
  const body = (await response.json()) as { totals: Record<string, number>; daily: { kind: string; version: string; count: number }[] };
  assert.equal(body.totals.check, 1);
  assert.ok(body.daily.some((row) => row.kind === "check" && row.version === "0.1.0"));
  assert.ok(body.daily.some((row) => row.kind === "update" && row.version === "0.2.0"));
  assert.ok(body.daily.some((row) => row.kind === "download" && row.version === "0.2.0"));
});

test("webhook needs a valid signature", async () => {
  const payload = JSON.stringify({ action: "published" });
  const bad = await fetch(`${base}/hooks/github`, { method: "POST", body: payload, headers: { "X-Hub-Signature-256": "sha256=00", "X-GitHub-Event": "release" } });
  assert.equal(bad.status, 401);
  const signature = `sha256=${createHmac("sha256", WEBHOOK_SECRET).update(payload).digest("hex")}`;
  const good = await fetch(`${base}/hooks/github`, { method: "POST", body: payload, headers: { "X-Hub-Signature-256": signature, "X-GitHub-Event": "release" } });
  assert.equal(good.status, 202);
});

test("health reports the latest version", async () => {
  const body = (await (await fetch(`${base}/health`)).json()) as { ok: boolean; latest: string };
  assert.deepEqual([body.ok, body.latest], [true, "0.2.0"]);
});

test("configuration refuses missing values", () => {
  assert.throws(() => loadConfig({}), /GITHUB_REPOSITORY is required/);
  assert.throws(() => loadConfig({ GITHUB_REPOSITORY: "acme/app", GITHUB_TOKEN: "x", PUBLIC_URL: "ftp://x" }), /PUBLIC_URL/);
});

test("without a token, GitHub is read with no Authorization header", async () => {
  const config = loadConfig({ GITHUB_REPOSITORY: "acme/app", PUBLIC_URL: "https://dl.example.test" });
  const sent: (string | null)[] = [];
  const github = new GitHub(config, (async (_input: unknown, init?: RequestInit) => {
    sent.push(new Headers(init?.headers).get("authorization"));
    return Response.json([]);
  }) as typeof fetch);
  await github.releases();
  assert.deepEqual(sent, [null]);
});
