import { sql } from "drizzle-orm";
import { rm } from "node:fs/promises";
import { afterAll, beforeAll, beforeEach } from "vitest";

// Made-up secrets for the test process only. DATABASE_URL comes from the environment and must
// point at a disposable PostgreSQL (see README.md).
process.env.APP_URL ??= "http://localhost:3000";
process.env.BETTER_AUTH_SECRET ??= "test-secret-test-secret-test-secret-0001";
process.env.OWNER_API_TOKEN ??= "test-owner-token-test-owner-token-test-owner-0001";
process.env.CRON_SECRET ??= "test-cron-secret-test-cron-secret-0001";
process.env.EMAIL_TRANSPORT = "console";
process.env.ATTACHMENTS_DIR ??= `tests/.tmp/attachments-${process.pid}`;
process.env.GITHUB_WEBHOOK_SECRET ??= "test-webhook-secret-test-webhook-secret-0001";
process.env.GITHUB_APP_CLIENT_ID ??= "Iv23testclient0001";
process.env.GITHUB_APP_CLIENT_SECRET ??= "test-client-secret-test-client-secret-0001";
if (!process.env.DATABASE_URL) throw new Error("Set DATABASE_URL to a disposable PostgreSQL before running the tests.");

const { db, migrateDatabase, closeDatabase } = await import("@/db");
const { setMailSender } = await import("@/lib/mail");
const { resetRateLimits } = await import("@/lib/rate-limit");
const { outbox } = await import("./helpers");

beforeAll(async () => {
  await migrateDatabase();
});

beforeEach(async () => {
  await db().execute(sql`truncate table access_event, admin_event, operation, invitation, membership, entity, client, passkey, verification, session, account, "user", github_delivery, github_evidence, github_installation, github_oauth_state, github_repository, attachment restart identity cascade`);
  await rm(process.env.ATTACHMENTS_DIR!, { recursive: true, force: true });
  outbox.length = 0;
  setMailSender(async (mail) => void outbox.push(mail));
  resetRateLimits();
});

afterAll(async () => {
  await rm(process.env.ATTACHMENTS_DIR!, { recursive: true, force: true });
  await closeDatabase();
});
