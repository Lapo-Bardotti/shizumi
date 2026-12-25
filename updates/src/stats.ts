// Daily counters, nothing else: no address, no identifier, no user agent is stored.
// check    = the app asked for the feed (version = the version it runs)
// update   = the app downloaded an update, full or delta (version = the version it gets)
// download = a person downloaded a disk image from the site (version = that image's version)

import { mkdirSync } from "node:fs";
import { join } from "node:path";
import { DatabaseSync } from "node:sqlite";

export type Kind = "check" | "update" | "download";

export interface DailyCount {
  day: string;
  kind: Kind;
  version: string;
  count: number;
}

export class Stats {
  #db: DatabaseSync;

  constructor(dataDir: string) {
    mkdirSync(dataDir, { recursive: true });
    this.#db = new DatabaseSync(join(dataDir, "stats.sqlite"));
    this.#db.exec(`
      PRAGMA journal_mode = WAL;
      CREATE TABLE IF NOT EXISTS daily_counts (
        day TEXT NOT NULL,
        kind TEXT NOT NULL,
        version TEXT NOT NULL,
        count INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (day, kind, version)
      ) WITHOUT ROWID;
    `);
  }

  record(kind: Kind, version: string, when = new Date()): void {
    const day = when.toISOString().slice(0, 10);
    const safeVersion = /^[\w.+-]{1,32}$/.test(version) ? version : "unknown";
    this.#db
      .prepare(
        `INSERT INTO daily_counts (day, kind, version, count) VALUES (?, ?, ?, 1)
         ON CONFLICT (day, kind, version) DO UPDATE SET count = count + 1`,
      )
      .run(day, kind, safeVersion);
  }

  since(days: number, now = new Date()): DailyCount[] {
    const from = new Date(now.getTime() - (days - 1) * 86_400_000).toISOString().slice(0, 10);
    return this.#db
      .prepare(`SELECT day, kind, version, count FROM daily_counts WHERE day >= ? ORDER BY day DESC, kind, version`)
      .all(from) as unknown as DailyCount[];
  }

  close(): void {
    this.#db.close();
  }
}

/** The version in Sparkle's user agent, "Name/1.2.3 Sparkle/2.11.0". */
export function sparkleClientVersion(userAgent: string | undefined): string | null {
  const match = userAgent?.match(/^[^/]+\/([\w.+-]+)\s+Sparkle\//);
  return match ? match[1] : null;
}
