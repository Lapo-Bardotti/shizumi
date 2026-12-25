import { sql } from "drizzle-orm";
import { bigint, bigserial, boolean, index, integer, jsonb, pgSequence, pgTable, primaryKey, text, timestamp, uniqueIndex } from "drizzle-orm/pg-core";
import { user } from "./auth-schema";

export * from "./auth-schema";

const at = (name: string) => timestamp(name, { withTimezone: true, mode: "date" });

/// The tenant to isolate: an organisation the owner works for.
export const client = pgTable("client", {
  /// Opaque public id minted on the Mac. Never an internal row id of the private database.
  id: text("id").primaryKey(),
  /// Stable address of the client's portal. Not a credential.
  slug: text("slug").notNull().unique(),
  name: text("name").notNull(),
  /// Zone used for "today" and "this week" in this client's portal.
  timezone: text("timezone").notNull(),
  /// PNG or JPEG, base64, checked by the schema of the publication API. Null when the client has none.
  logo: jsonb("logo").$type<{ contentType: "image/png" | "image/jpeg"; data: string }>(),
  revision: integer("revision").notNull(),
  /// Every operation of this client must carry a policy version at least this high.
  policyVersion: integer("policy_version").notNull(),
  updatedAt: at("updated_at").notNull(),
  withdrawnAt: at("withdrawn_at"),
});

/// Every published projection, of any kind. One table, one write path, one read path.
export const entity = pgTable(
  "entity",
  {
    kind: text("kind").notNull(),
    id: text("id").notNull(),
    clientId: text("client_id").notNull().references(() => client.id),
    /// The project a member must be allowed to see. For a report, every project it draws from.
    projectIds: text("project_ids").array().notNull(),
    /// Day used for ordering and period filters (execution day, milestone day, end of a report's period).
    sortDate: text("sort_date"),
    /// Allowlisted fields only, already validated against the strict schema of its kind.
    payload: jsonb("payload").notNull(),
    revision: integer("revision").notNull(),
    policyVersion: integer("policy_version").notNull(),
    publishedAt: at("published_at").notNull(),
    updatedAt: at("updated_at").notNull(),
    /// Tombstone. A withdrawn entity keeps its revision and never comes back by an older message.
    withdrawnAt: at("withdrawn_at"),
  },
  (t) => [primaryKey({ columns: [t.kind, t.id] }), index("entity_client_kind").on(t.clientId, t.kind, t.sortDate)],
);

/// The link between an identity and a client: who may read what. Authorisation lives here, not in the session.
export const membership = pgTable(
  "membership",
  {
    id: text("id").primaryKey(),
    clientId: text("client_id").notNull().references(() => client.id),
    /// The address the invitation is bound to. Compared in lower case.
    email: text("email").notNull(),
    name: text("name").notNull(),
    /// Set when the invited person proves the address. Null until then.
    userId: text("user_id").references(() => user.id),
    /// invited, active, suspended, revoked. Revoked is final.
    state: text("state").notNull(),
    /// Projects and capabilities this member may read. Anything absent is private.
    scope: jsonb("scope").notNull(),
    expiresAt: at("expires_at"),
    revision: integer("revision").notNull(),
    policyVersion: integer("policy_version").notNull(),
    acceptedAt: at("accepted_at"),
    lastAccessAt: at("last_access_at"),
    /// The member's own choice of report e-mails: "all" (new reports and corrections), "new" (new
    /// reports only) or "none". Off by default. Checked again when each message is sent.
    reportMail: text("report_mail", { enum: ["all", "new", "none"] }).notNull().default("none"),
    updatedAt: at("updated_at").notNull(),
  },
  (t) => [index("membership_user").on(t.userId), index("membership_client").on(t.clientId)],
);

export const invitation = pgTable(
  "invitation",
  {
    id: text("id").primaryKey(),
    membershipId: text("membership_id").notNull().references(() => membership.id),
    /// SHA-256 of the token. The token itself is never stored or logged.
    tokenHash: text("token_hash").notNull(),
    expiresAt: at("expires_at").notNull(),
    acceptedAt: at("accepted_at"),
    revokedAt: at("revoked_at"),
    createdAt: at("created_at").notNull(),
  },
  (t) => [uniqueIndex("invitation_token").on(t.tokenHash)],
);

/// Idempotency: the acknowledgement given to each operation, returned again on a retry.
export const operation = pgTable("operation", {
  id: text("id").primaryKey(),
  /// Hash of the request body, so a reused id with different content is refused instead of acknowledged.
  bodyHash: text("body_hash").notNull(),
  ack: jsonb("ack").notNull(),
  createdAt: at("created_at").notNull(),
});

/// What visitors did. Kept apart from administration and purged sooner.
export const accessEvent = pgTable(
  "access_event",
  {
    id: bigserial("id", { mode: "number" }).primaryKey(),
    at: at("at").notNull().default(sql`now()`),
    userId: text("user_id"),
    membershipId: text("membership_id"),
    clientId: text("client_id"),
    action: text("action").notNull(),
    resource: text("resource"),
    result: text("result").notNull(),
  },
  (t) => [index("access_event_client_at").on(t.clientId, t.at)],
);

/// What the owner did through the publication API.
export const adminEvent = pgTable(
  "admin_event",
  {
    id: bigserial("id", { mode: "number" }).primaryKey(),
    at: at("at").notNull().default(sql`now()`),
    operationId: text("operation_id"),
    action: text("action").notNull(),
    clientId: text("client_id"),
    resource: text("resource"),
    revision: integer("revision"),
    result: text("result").notNull(),
  },
  (t) => [index("admin_event_client_at").on(t.clientId, t.at)],
);

/// A copy of a file the owner attached to a report. The bytes live in the file store, never in
/// the database; a row exists only for a file that arrived whole and matched its hash. It is readable only
/// through a published report that lists it with the same hash, checked again on every download.
export const attachment = pgTable(
  "attachment",
  {
    id: text("id").primaryKey(),
    clientId: text("client_id").notNull().references(() => client.id),
    /// The report this copy belongs to. It may not be published yet; an id never moves to another report.
    reportId: text("report_id").notNull(),
    name: text("name").notNull(),
    contentType: text("content_type").notNull(),
    size: integer("size").notNull(),
    sha256: text("sha256").notNull(),
    createdAt: at("created_at").notNull(),
  },
  (t) => [index("attachment_report").on(t.clientId, t.reportId)],
);

// Connected GitHub mode. Owner-only: nothing below is ever read by the
// client portal's data-access module, and nothing reaches a client unless the Mac publishes it.

/// The repositories the owner's Mac declared as monitored. Deliveries for anything else are dropped.
export const githubRepository = pgTable(
  "github_repository",
  {
    /// GitHub's stable numeric id. Names change on rename or transfer; this does not.
    id: bigint("id", { mode: "number" }).primaryKey(),
    installationId: bigint("installation_id", { mode: "number" }).notNull(),
    fullName: text("full_name").notNull(),
    updatedAt: at("updated_at").notNull(),
  },
  (t) => [index("github_repository_installation").on(t.installationId)],
);

/// Installations the service has heard about. A deleted or suspended one stops every delivery for it.
export const githubInstallation = pgTable("github_installation", {
  id: bigint("id", { mode: "number" }).primaryKey(),
  /// active, suspended, revoked. Revoked is final for that id.
  state: text("state").notNull(),
  updatedAt: at("updated_at").notNull(),
  /// GitHub asked the reconciliation to stop reading for this installation until then.
  rateLimitedUntil: at("rate_limited_until"),
  /// Rate limits in a row without a time from GitHub; each one doubles the wait.
  rateLimitStrikes: integer("rate_limit_strikes").notNull().default(0),
});

/// States issued to the owner for GitHub's browser authorisation. Kept as a hash, spent on
/// first use, and good for ten minutes: a callback whose state is not here is refused before any GitHub call.
export const githubOauthState = pgTable("github_oauth_state", {
  hash: text("hash").primaryKey(),
  createdAt: at("created_at").notNull(),
  expiresAt: at("expires_at").notNull(),
});

/// The durable queue: one row per delivery, written before the webhook is acknowledged.
export const githubDelivery = pgTable(
  "github_delivery",
  {
    /// X-GitHub-Delivery. A second delivery with the same id is a duplicate.
    id: text("id").primaryKey(),
    event: text("event").notNull(),
    /// SHA-256 of the raw body. The same signed body under another delivery id is a replay.
    bodyHash: text("body_hash").notNull(),
    installationId: bigint("installation_id", { mode: "number" }),
    repositoryId: bigint("repository_id", { mode: "number" }),
    /// Cleared once processed, so the queue never keeps more of GitHub's data than it needs.
    payload: jsonb("payload"),
    /// queued, done, ignored, dead.
    state: text("state").notNull(),
    attempts: integer("attempts").notNull().default(0),
    nextAttemptAt: at("next_attempt_at").notNull(),
    lastError: text("last_error"),
    receivedAt: at("received_at").notNull(),
    processedAt: at("processed_at"),
  },
  (t) => [uniqueIndex("github_delivery_body").on(t.bodyHash), index("github_delivery_due").on(t.state, t.nextAttemptAt)],
);

/// Hands out a growing cursor every time a piece of evidence changes, so the Mac pulls only what is new.
export const githubEvidenceCursor = pgSequence("github_evidence_cursor");

/// Normalised evidence: what happened in a repository, without deciding anything about a task.
/// Linking to tasks, attribution and status rules stay on the Mac.
export const githubEvidence = pgTable(
  "github_evidence",
  {
    /// `<repositoryId>:<kind>:<externalId>`: one row per object, never per event.
    key: text("key").primaryKey(),
    cursor: bigint("cursor", { mode: "number" }).notNull(),
    installationId: bigint("installation_id", { mode: "number" }).notNull(),
    repositoryId: bigint("repository_id", { mode: "number" }).notNull(),
    kind: text("kind").notNull(),
    externalId: text("external_id").notNull(),
    /// Fields of the object as GitHub last described it; see docs/portal/api.md for each kind.
    payload: jsonb("payload").notNull(),
    /// The object's own update time. An older event never overwrites a newer state.
    sourceUpdatedAt: at("source_updated_at").notNull(),
    /// webhook (as the event described it) or api (read back from GitHub by the reconciliation job).
    source: text("source").notNull(),
    /// True while the state came only from a webhook and has not been read back from the API.
    needsReconcile: boolean("needs_reconcile").notNull(),
    ingestedAt: at("ingested_at").notNull(),
  },
  (t) => [index("github_evidence_cursor_idx").on(t.cursor), index("github_evidence_repository").on(t.repositoryId)],
);
