/// Runs once when the server process starts, before it takes a request.
export async function register() {
  if (process.env.NEXT_RUNTIME !== "nodejs") return;
  const { env } = await import("@/lib/env");
  env(); // A missing or weak secret stops the boot here.
  const { migrateDatabase } = await import("@/db");
  await migrateDatabase();
}
