import { randomBytes } from "node:crypto";
import { mkdir, readdir, readFile, rename, rm, stat, writeFile } from "node:fs/promises";
import path from "node:path";
import { env } from "./env";

/// Where attachment bytes live. Keys are `<clientId>/<attachmentId>`, both opaque ids, so a key can never
/// name a path outside the store. Only a local folder exists.
export interface FileStore {
  put(key: string, bytes: Uint8Array): Promise<void>;
  get(key: string): Promise<Buffer | null>;
  remove(key: string): Promise<void>;
  /// Every stored key with the time it was written, for the purge of orphans.
  list(): Promise<{ key: string; writtenAt: Date }[]>;
}

// The optional suffix names the leftover of an interrupted write, so the purge can remove it too.
const keyPattern = /^[A-Za-z0-9_-]{8,64}\/[A-Za-z0-9_-]{8,64}(\.[a-f0-9]{12}\.part)?$/;

function checked(key: string): string {
  if (!keyPattern.test(key)) throw new Error("invalid file key");
  return key;
}

export function localFileStore(root: string): FileStore {
  const file = (key: string) => path.join(root, checked(key));
  return {
    async put(key, bytes) {
      const target = file(key);
      await mkdir(path.dirname(target), { recursive: true });
      // Written aside and renamed, so a reader never sees half a file.
      const partial = `${target}.${randomBytes(6).toString("hex")}.part`;
      await writeFile(partial, bytes, { mode: 0o600 });
      await rename(partial, target);
    },
    async get(key) {
      try {
        return await readFile(file(key));
      } catch (error) {
        if ((error as NodeJS.ErrnoException).code === "ENOENT") return null;
        throw error;
      }
    },
    async remove(key) {
      await rm(file(key), { force: true });
    },
    async list() {
      const found: { key: string; writtenAt: Date }[] = [];
      const folders = await readdir(root).catch(() => [] as string[]);
      for (const folder of folders) {
        const names = await readdir(path.join(root, folder)).catch(() => [] as string[]);
        for (const name of names) {
          const key = `${folder}/${name}`;
          // Leftovers of an interrupted write end in .part and are listed under their own name.
          const info = await stat(path.join(root, key)).catch(() => null);
          if (info?.isFile()) found.push({ key, writtenAt: info.mtime });
        }
      }
      return found;
    },
  };
}

let store: FileStore | undefined;

export function fileStore(): FileStore {
  store ??= localFileStore(path.resolve(env().ATTACHMENTS_DIR));
  return store;
}
