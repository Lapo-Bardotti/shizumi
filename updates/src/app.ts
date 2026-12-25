// HTTP routes. TLS and the public domain belong to whatever proxy sits in front of this service.

import { createHmac, timingSafeEqual } from "node:crypto";
import { createReadStream } from "node:fs";
import type { IncomingMessage, ServerResponse } from "node:http";
import type { Catalog, ServedFile } from "./catalog.ts";
import type { Config } from "./config.ts";
import { appcast, changelogJson, changelogPage } from "./render.ts";
import { sparkleClientVersion, type Stats } from "./stats.ts";

const SECURITY_HEADERS = {
  "X-Content-Type-Options": "nosniff",
  "Referrer-Policy": "no-referrer",
};

export function createHandler(config: Config, catalog: Catalog, stats: Stats) {
  const send = (res: ServerResponse, status: number, type: string, body: string, headers: Record<string, string> = {}) => {
    res.writeHead(status, { ...SECURITY_HEADERS, "Content-Type": type, "Content-Length": Buffer.byteLength(body), ...headers });
    res.end(res.req.method === "HEAD" ? undefined : body);
  };
  const notFound = (res: ServerResponse) => send(res, 404, "text/plain; charset=utf-8", "Not found\n");

  const count = (...args: Parameters<Stats["record"]>) => {
    try {
      stats.record(...args);
    } catch (error) {
      console.warn(`Stats: ${(error as Error).message}`);
    }
  };

  async function serveFile(req: IncomingMessage, res: ServerResponse, file: ServedFile, alias: boolean) {
    let path: string;
    try {
      path = await catalog.path(file);
    } catch (error) {
      console.error(`Download of ${file.name} failed: ${(error as Error).message}`);
      return send(res, 502, "text/plain; charset=utf-8", "The file is not available right now. Try again in a minute.\n", { "Retry-After": "60" });
    }
    const etag = `"${file.assetId}-${file.length}"`;
    const headers: Record<string, string> = {
      ...SECURITY_HEADERS,
      "Content-Type": file.kind === "archive" ? "application/x-apple-diskimage" : "application/octet-stream",
      "Cache-Control": alias ? "public, max-age=300" : "public, max-age=31536000, immutable",
      "Content-Disposition": `attachment; filename="${file.name}"`,
      "Accept-Ranges": "bytes",
      ETag: etag,
    };
    if (req.headers["if-none-match"] === etag) {
      res.writeHead(304, headers);
      res.end();
      return;
    }

    let start = 0;
    let end = file.length - 1;
    const range = req.headers.range?.match(/^bytes=(\d*)-(\d*)$/);
    if (range && (range[1] || range[2])) {
      start = range[1] ? Number(range[1]) : file.length - Number(range[2]);
      end = range[1] && range[2] ? Math.min(Number(range[2]), file.length - 1) : file.length - 1;
      if (start < 0 || start > end || start >= file.length) {
        res.writeHead(416, { ...headers, "Content-Range": `bytes */${file.length}` });
        res.end();
        return;
      }
    }
    const partial = start !== 0 || end !== file.length - 1;
    if (partial) headers["Content-Range"] = `bytes ${start}-${end}/${file.length}`;
    headers["Content-Length"] = String(end - start + 1);
    res.writeHead(partial ? 206 : 200, headers);
    if (req.method === "HEAD") {
      res.end();
      return;
    }

    // A resumed download is the same download: count only requests that start at the first byte.
    if (start === 0) {
      const fromApp = sparkleClientVersion(req.headers["user-agent"]) !== null || file.kind === "delta";
      count(fromApp ? "update" : "download", file.release.version);
    }
    createReadStream(path, { start, end })
      .on("error", (error) => {
        console.error(`Reading ${file.name}: ${error.message}`);
        res.destroy(error);
      })
      .pipe(res);
  }

  async function webhook(req: IncomingMessage, res: ServerResponse) {
    if (!config.webhookSecret) return notFound(res);
    const chunks: Buffer[] = [];
    let size = 0;
    for await (const chunk of req) {
      size += (chunk as Buffer).length;
      if (size > 2_000_000) return send(res, 413, "text/plain; charset=utf-8", "Too large\n");
      chunks.push(chunk as Buffer);
    }
    const body = Buffer.concat(chunks);
    const expected = Buffer.from(`sha256=${createHmac("sha256", config.webhookSecret).update(body).digest("hex")}`);
    const given = Buffer.from(String(req.headers["x-hub-signature-256"] ?? ""));
    if (given.length !== expected.length || !timingSafeEqual(given, expected)) {
      return send(res, 401, "text/plain; charset=utf-8", "Bad signature\n");
    }
    const event = req.headers["x-github-event"];
    if (event === "release") void catalog.refresh();
    return send(res, 202, "application/json", JSON.stringify({ ok: true, event }));
  }

  function statsRoute(req: IncomingMessage, res: ServerResponse, url: URL) {
    if (!config.statsToken) return notFound(res);
    const given = Buffer.from(String(req.headers.authorization ?? ""));
    const expected = Buffer.from(`Bearer ${config.statsToken}`);
    if (given.length !== expected.length || !timingSafeEqual(given, expected)) {
      return send(res, 401, "text/plain; charset=utf-8", "Unauthorized\n", { "WWW-Authenticate": "Bearer" });
    }
    const days = Math.min(Math.max(Number(url.searchParams.get("days")) || 30, 1), 3650);
    const rows = stats.since(days);
    const totals: Record<string, number> = {};
    for (const row of rows) totals[row.kind] = (totals[row.kind] ?? 0) + row.count;
    return send(res, 200, "application/json", JSON.stringify({ days, totals, daily: rows }, null, 2), { "Cache-Control": "no-store" });
  }

  return async function handle(req: IncomingMessage, res: ServerResponse): Promise<void> {
    const url = new URL(req.url ?? "/", "http://localhost");
    const path = decodeURIComponent(url.pathname);
    const method = req.method ?? "GET";

    if (method === "POST" && path === "/hooks/github") return webhook(req, res);
    if (method !== "GET" && method !== "HEAD") return send(res, 405, "text/plain; charset=utf-8", "Method not allowed\n", { Allow: "GET, HEAD" });

    switch (path) {
      case "/health": {
        const ok = catalog.refreshedAt !== null;
        return send(
          res,
          ok ? 200 : 503,
          "application/json",
          JSON.stringify({ ok, latest: catalog.latest?.version ?? null, refreshedAt: catalog.refreshedAt, lastError: catalog.lastError }),
          { "Cache-Control": "no-store" },
        );
      }
      case "/appcast.xml": {
        const client = sparkleClientVersion(req.headers["user-agent"]);
        if (client && method === "GET") count("check", client);
        return send(res, 200, "application/xml; charset=utf-8", appcast(config, catalog.published), { "Cache-Control": "public, max-age=300" });
      }
      case "/changelog":
        return send(res, 200, "text/html; charset=utf-8", changelogPage(config, catalog.published), { "Cache-Control": "public, max-age=300" });
      case "/changelog.json":
        return send(res, 200, "application/json", JSON.stringify(changelogJson(config, catalog.published)), {
          "Cache-Control": "public, max-age=300",
          "Access-Control-Allow-Origin": "*",
        });
      case "/stats":
        return statsRoute(req, res, url);
      case `/${config.appName}.dmg`: {
        const latest = catalog.latest;
        if (!latest) return notFound(res);
        return serveFile(req, res, { ...latest.archive, release: latest, kind: "archive" }, true);
      }
    }

    const file = path.startsWith("/") && !path.slice(1).includes("/") ? catalog.file(path.slice(1)) : undefined;
    if (file && (config.includePrereleases || !file.release.prerelease)) return serveFile(req, res, file, false);
    return notFound(res);
  };
}
