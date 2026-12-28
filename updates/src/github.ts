// Reads published releases through the GitHub REST API. A release only counts when it carries a
// sparkle.json asset, written by app/scripts/release/release.sh, that names its archive, its deltas and their signatures.

import { createWriteStream } from "node:fs";
import { mkdir, rename, rm, stat } from "node:fs/promises";
import { join } from "node:path";
import { Readable } from "node:stream";
import { pipeline } from "node:stream/promises";
import type { Config } from "./config.ts";

export interface Asset {
  id: number;
  name: string;
  size: number;
}

export interface UpdateFile {
  name: string;
  assetId: number;
  length: number;
  edSignature: string;
}

export interface Delta extends UpdateFile {
  fromBuild: string;
}

export interface Release {
  tag: string;
  version: string;
  build: string;
  title: string;
  publishedAt: string;
  notes: string; // as written on GitHub: Markdown, HTML or both
  minimumSystemVersion: string;
  prerelease: boolean;
  archive: UpdateFile;
  deltas: Delta[];
}

interface GitHubRelease {
  tag_name: string;
  name: string | null;
  body: string | null;
  draft: boolean;
  prerelease: boolean;
  published_at: string | null;
  assets: { id: number; name: string; size: number }[];
}

export interface Manifest {
  version: string;
  build: string;
  minimumSystemVersion?: string;
  archive: { file: string; length: number; edSignature: string };
  deltas?: { file: string; from: string; length: number; edSignature: string }[];
}

export const MANIFEST_NAME = "sparkle.json";

export class GitHub {
  #config: Config;
  #fetch: typeof fetch;

  constructor(config: Config, fetchImpl: typeof fetch = fetch) {
    this.#config = config;
    this.#fetch = fetchImpl;
  }

  #headers(accept = "application/vnd.github+json"): Record<string, string> {
    return {
      Accept: accept,
      ...(this.#config.token && { Authorization: `Bearer ${this.#config.token}` }),
      "X-GitHub-Api-Version": "2022-11-28",
      "User-Agent": `${this.#config.appName}-updates`,
    };
  }

  async #get(path: string, accept?: string): Promise<Response> {
    const response = await this.#fetch(`https://api.github.com/repos/${this.#config.repository}${path}`, {
      headers: this.#headers(accept),
      signal: AbortSignal.timeout(60_000),
    });
    if (!response.ok) throw new Error(`GitHub ${path}: HTTP ${response.status}`);
    return response;
  }

  /** Every published release with a valid manifest, newest build first. */
  async releases(): Promise<Release[]> {
    const raw: GitHubRelease[] = [];
    for (let page = 1; page <= 10; page++) {
      const batch = (await (await this.#get(`/releases?per_page=100&page=${page}`)).json()) as GitHubRelease[];
      raw.push(...batch);
      if (batch.length < 100) break;
    }
    const releases: Release[] = [];
    for (const release of raw) {
      if (release.draft || !release.published_at) continue;
      const manifestAsset = release.assets.find((asset) => asset.name === MANIFEST_NAME);
      if (!manifestAsset) continue;
      try {
        const manifest = (await (await this.#get(`/releases/assets/${manifestAsset.id}`, "application/octet-stream")).json()) as Manifest;
        releases.push(toRelease(release, manifest));
      } catch (error) {
        console.warn(`Skipping ${release.tag_name}: ${(error as Error).message}`);
      }
    }
    return releases.sort((a, b) => compareBuilds(b.build, a.build));
  }

  /** Downloads an asset once into the cache folder and returns its path. */
  async cache(asset: UpdateFile, directory: string): Promise<string> {
    const path = join(directory, `${asset.assetId}-${asset.name}`);
    const existing = await stat(path).catch(() => null);
    if (existing?.size === asset.length) return path;
    await mkdir(directory, { recursive: true });
    const partial = `${path}.part`;
    const response = await this.#get(`/releases/assets/${asset.assetId}`, "application/octet-stream");
    if (!response.body) throw new Error(`Empty body for ${asset.name}`);
    try {
      await pipeline(Readable.fromWeb(response.body as never), createWriteStream(partial));
      const written = await stat(partial);
      if (written.size !== asset.length) throw new Error(`${asset.name}: got ${written.size} bytes, expected ${asset.length}`);
      await rename(partial, path);
    } catch (error) {
      await rm(partial, { force: true });
      throw error;
    }
    return path;
  }
}

export function toRelease(release: GitHubRelease, manifest: Manifest): Release {
  const byName = new Map(release.assets.map((asset) => [asset.name, asset]));
  const file = (name: string, length: number, edSignature: string): UpdateFile => {
    const asset = byName.get(name);
    if (!asset) throw new Error(`asset ${name} is missing`);
    if (asset.size !== length) throw new Error(`${name} has ${asset.size} bytes, the manifest says ${length}`);
    if (!/^[A-Za-z0-9+/=]{40,}$/.test(edSignature)) throw new Error(`${name} has no valid signature`);
    if (!/^[\w.-]+$/.test(name)) throw new Error(`${name} is not a safe file name`);
    return { name, assetId: asset.id, length, edSignature };
  };
  if (!/^\d+(\.\d+)*$/.test(String(manifest.build))) throw new Error("build must be numeric");
  if (!/^\d+(\.\d+)*([-.\w]*)$/.test(String(manifest.version))) throw new Error("version is invalid");
  const deltas = (manifest.deltas ?? []).flatMap((delta) => {
    try {
      return [{ ...file(delta.file, delta.length, delta.edSignature), fromBuild: String(delta.from) }];
    } catch (error) {
      console.warn(`${release.tag_name}: ignoring delta, ${(error as Error).message}`);
      return [];
    }
  });
  return {
    tag: release.tag_name,
    version: String(manifest.version),
    build: String(manifest.build),
    title: release.name?.trim() || String(manifest.version),
    publishedAt: release.published_at ?? new Date(0).toISOString(),
    notes: release.body ?? "",
    minimumSystemVersion: manifest.minimumSystemVersion ?? "",
    prerelease: release.prerelease,
    archive: file(manifest.archive.file, manifest.archive.length, manifest.archive.edSignature),
    deltas,
  };
}

export function compareBuilds(a: string, b: string): number {
  const left = a.split(".").map(Number);
  const right = b.split(".").map(Number);
  for (let i = 0; i < Math.max(left.length, right.length); i++) {
    const diff = (left[i] ?? 0) - (right[i] ?? 0);
    if (diff) return diff;
  }
  return 0;
}
