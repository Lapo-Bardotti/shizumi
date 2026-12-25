import { sql } from "drizzle-orm";
import { drizzle, type NodePgDatabase } from "drizzle-orm/node-postgres";
import { AsyncLocalStorage } from "node:async_hooks";
import { migrate } from "drizzle-orm/node-postgres/migrator";
import path from "node:path";
import { Pool } from "pg";
import { env } from "@/lib/env";
import * as schema from "./schema";

export type Database = NodePgDatabase<typeof schema>;
export type Transaction = Parameters<Parameters<Database["transaction"]>[0]>[0];

// Kept on globalThis so development hot reloads do not open a new pool each time.
const holder = globalThis as unknown as { portalPool?: Pool; portalDb?: Database };

export function db(): Database {
  if (!holder.portalDb) {
    holder.portalPool = new Pool({ connectionString: env().DATABASE_URL, max: 10 });
    holder.portalDb = drizzle({ client: holder.portalPool, schema });
  }
  return holder.portalDb;
}

/// Applies pending migrations. Called once at boot, before the server takes requests.
export async function migrateDatabase(): Promise<void> {
  await migrate(db(), { migrationsFolder: path.join(process.cwd(), "drizzle") });
}

export async function closeDatabase(): Promise<void> {
  await holder.portalPool?.end();
  holder.portalPool = undefined;
  holder.portalDb = undefined;
}

const readerScope = new AsyncLocalStorage<Transaction>();

/// Runs the reads of one client's portal as the restricted role `portal_reader`, inside a transaction
/// that names the client. Row-level security then refuses rows of any other client even if a query forgot
/// its filter: a second wall behind the filters of `access.ts`, not a replacement.
export async function asReader<T>(clientId: string, work: () => Promise<T>): Promise<T> {
  if (readerScope.getStore()) return work();
  return db().transaction(async (tx) => {
    await tx.execute(sql`set local role portal_reader`);
    await tx.execute(sql`select set_config('app.client_id', ${clientId}, true)`);
    return readerScope.run(tx, work);
  });
}

/// The connection for a read: the reader's transaction inside `asReader`, the pool otherwise.
export function reader(): Database | Transaction {
  return readerScope.getStore() ?? db();
}

export { schema };
