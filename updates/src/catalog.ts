// The releases currently served. Refreshed on a timer and by the webhook; the last good list is kept on
// disk so a restart while GitHub is unreachable still serves the feed.

import { mkdir, readFile, rename, writeFile } from "node:fs/promises";
import { join } from "node:path";
import type { Config } from "./config.ts";
import type { GitHub, Release, UpdateFile } from "./github.ts";

export interface ServedFile extends UpdateFile {
  release: Release;
  kind: "archive" | "delta";
}

export class Catalog {
  releases: Release[] = [];
  refreshedAt: Date | null = null;
  lastError: string | null = null;
  #files = new Map<string, ServedFile>();
  #running: Promise<void> | null = null;
  #config: Config;
  #github: GitHub;

  constructor(config: Config, github: GitHub) {
    this.#config = config;
    this.#github = github;
  }

  get #snapshotPath(): string {
    return join(this.#config.dataDir, "catalog.json");
  }

  get #assetsDir(): string {
    return join(this.#config.dataDir, "assets");
  }

  /** Releases that go into the feed and the changelog, newest first. */
  get published(): Release[] {
    return this.releases.filter((release) => this.#config.includePrereleases || !release.prerelease);
  }

  get latest(): Release | undefined {
    return this.published[0];
  }

  file(name: string): ServedFile | undefined {
    return this.#files.get(name);
  }

  async restore(): Promise<void> {
    try {
      const saved = JSON.parse(await readFile(this.#snapshotPath, "utf8")) as { releases: Release[]; refreshedAt: string };
      this.#apply(saved.releases);
      this.refreshedAt = new Date(saved.refreshedAt);
    } catch {
      // First boot, nothing saved yet.
    }
  }

  /** Concurrent calls share one run. */
  refresh(): Promise<void> {
    this.#running ??= this.#refresh().finally(() => {
      this.#running = null;
    });
    return this.#running;
  }

  async #refresh(): Promise<void> {
    try {
      const releases = await this.#github.releases();
      this.#apply(releases);
      this.refreshedAt = new Date();
      this.lastError = null;
      await mkdir(this.#config.dataDir, { recursive: true });
      const temporary = `${this.#snapshotPath}.tmp`;
      await writeFile(temporary, JSON.stringify({ releases, refreshedAt: this.refreshedAt }));
      await rename(temporary, this.#snapshotPath);
      console.log(`Catalog: ${releases.length} release(s), latest ${this.latest?.version ?? "none"}`);
      void this.#warm();
    } catch (error) {
      this.lastError = (error as Error).message;
      console.error(`Catalog refresh failed: ${this.lastError}`);
    }
  }

  /** Path of the file on disk, downloading it from GitHub the first time. */
  path(file: ServedFile): Promise<string> {
    return this.#pending(file);
  }

  #downloads = new Map<number, Promise<string>>();
  #pending(file: UpdateFile): Promise<string> {
    let download = this.#downloads.get(file.assetId);
    if (!download) {
      download = this.#github.cache(file, this.#assetsDir).finally(() => this.#downloads.delete(file.assetId));
      this.#downloads.set(file.assetId, download);
    }
    return download;
  }

  /** The newest archive and its deltas are what installed apps ask for next, so they are fetched ahead. */
  async #warm(): Promise<void> {
    const latest = this.latest;
    if (!latest) return;
    for (const file of [latest.archive, ...latest.deltas]) {
      await this.#pending(file).catch((error) => console.warn(`Prefetch of ${file.name} failed: ${(error as Error).message}`));
    }
  }

  #apply(releases: Release[]): void {
    this.releases = releases;
    const files = new Map<string, ServedFile>();
    for (const release of releases) {
      files.set(release.archive.name, { ...release.archive, release, kind: "archive" });
      for (const delta of release.deltas) files.set(delta.name, { ...delta, release, kind: "delta" });
    }
    this.#files = files;
  }
}
