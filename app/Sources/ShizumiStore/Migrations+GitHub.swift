import GRDB

extension AppDatabase {
    /// Connections, repositories, evidence, proposals and automation rules of the GitHub integration.
    /// External keys carry the host and GitHub's stable numeric IDs; a name is never a key.
    static func registerGitHubMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("008-github") { db in
            try db.create(table: "integrationConnection") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("host", .text).notNull()
                t.column("externalUserId", .integer).notNull()
                t.column("login", .text).notNull()
                t.column("nickname", .text).notNull()
                t.column("method", .text).notNull()
                // The name of the Keychain item. The token is never stored here.
                t.column("credentialRef", .text).notNull()
                t.column("status", .text).notNull()
                t.column("grantedScopes", .text).notNull()
                t.column("lastSyncAt", .datetime)
                t.column("lastError", .text)
                t.column("rateLimitedUntil", .datetime)
                t.column("version", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
                t.uniqueKey(["workspaceId", "host", "externalUserId"])
            }

            try db.create(table: "installationGrant") { t in
                t.primaryKey("id", .text)
                t.column("connectionId", .text).notNull().references("integrationConnection", onDelete: .cascade)
                t.column("installationId", .integer)
                t.column("ownerAccountId", .integer).notNull()
                t.column("ownerLogin", .text).notNull()
                t.column("ownerType", .text).notNull()
                t.column("status", .text).notNull()
                t.column("permissions", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
                t.uniqueKey(["connectionId", "ownerAccountId"])
            }

            try db.create(table: "externalRepository") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("host", .text).notNull()
                t.column("externalId", .integer).notNull()
                t.column("fullName", .text).notNull()
                t.column("ownerAccountId", .integer).notNull()
                t.column("isPrivate", .boolean).notNull()
                t.column("defaultBranch", .text).notNull()
                t.column("isMonitored", .boolean).notNull()
                t.column("isAccessible", .boolean).notNull()
                t.column("lastSyncAt", .datetime)
                t.column("syncCursor", .datetime)
                t.column("lastError", .text)
                t.column("createdAt", .datetime).notNull()
                // One row per repository, however many connections reach it.
                t.uniqueKey(["workspaceId", "host", "externalId"])
            }

            try db.create(table: "repositoryAccess") { t in
                t.column("repositoryId", .text).notNull().references("externalRepository", onDelete: .cascade)
                t.column("grantId", .text).notNull().references("installationGrant", onDelete: .cascade)
                t.primaryKey(["repositoryId", "grantId"])
            }

            try db.create(table: "repositoryBinding") { t in
                t.primaryKey("id", .text)
                t.column("repositoryId", .text).notNull().references("externalRepository", onDelete: .cascade)
                t.column("projectId", .text).notNull().references("project", onDelete: .cascade)
                t.column("branches", .text).notNull()
                t.column("targetBranches", .text).notNull()
                t.column("includePaths", .text).notNull()
                t.column("version", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
                t.uniqueKey(["repositoryId", "projectId"])
            }

            try db.create(table: "developerIdentity") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("projectId", .text).references("project", onDelete: .cascade)
                t.column("externalUserId", .integer)
                t.column("login", .text)
                t.column("emailAlias", .text)
                t.column("verification", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }

            // Deliveries of the connected mode are deduplicated by origin and ID. The local mode reads on
            // demand and has no delivery ID, so it never writes here.
            try db.create(table: "githubDelivery") { t in
                t.column("source", .text).notNull()
                t.column("deliveryId", .text).notNull()
                t.column("receivedAt", .datetime).notNull()
                t.primaryKey(["source", "deliveryId"])
            }

            try db.create(table: "evidence") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("repositoryId", .text).notNull().references("externalRepository", onDelete: .cascade)
                t.column("kind", .text).notNull()
                t.column("externalId", .text).notNull()
                t.column("number", .integer)
                t.column("title", .text).notNull()
                t.column("url", .text).notNull()
                t.column("state", .text).notNull()
                t.column("branch", .text)
                t.column("baseBranch", .text)
                t.column("sha", .text)
                t.column("checkSummary", .text)
                t.column("occurredAt", .datetime).notNull()
                t.column("sourceUpdatedAt", .datetime).notNull()
                t.column("ingestedAt", .datetime).notNull()
                t.column("authorId", .integer)
                t.column("authorLogin", .text)
                t.column("authorEmail", .text)
                t.column("mergedById", .integer)
                t.column("coAuthors", .text).notNull()
                t.column("attribution", .text).notNull()
                t.column("attributionBasis", .text).notNull()
                t.column("revertsSha", .text)
                t.column("taskNumbers", .text).notNull()
                // Evidence is one per object of a repository: a second read updates it, never duplicates it.
                t.uniqueKey(["workspaceId", "repositoryId", "kind", "externalId"])
            }
            try db.create(index: "evidence_on_occurredAt", on: "evidence", columns: ["workspaceId", "occurredAt"])

            try db.create(table: "evidenceLink") { t in
                t.column("evidenceId", .text).notNull().references("evidence", onDelete: .cascade)
                t.column("taskId", .text).notNull().references("task", onDelete: .cascade)
                t.column("origin", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.primaryKey(["evidenceId", "taskId"])
            }
            try db.create(index: "evidenceLink_on_task", on: "evidenceLink", columns: ["taskId"])

            try db.create(table: "automationRule") { t in
                t.primaryKey("id", .text)
                t.column("projectId", .text).notNull().references("project", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("trigger", .text).notNull()
                t.column("repositoryId", .text).references("externalRepository", onDelete: .setNull)
                t.column("branchPattern", .text).notNull()
                t.column("requiresHealthyChecks", .boolean).notNull()
                t.column("isEnabled", .boolean).notNull()
                t.column("version", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
            }

            try db.create(table: "statusProposal") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("taskId", .text).notNull().references("task", onDelete: .cascade)
                t.column("kind", .text).notNull()
                t.column("reason", .text).notNull()
                t.column("missing", .text).notNull()
                t.column("evidenceIds", .text).notNull()
                t.column("expectedTaskVersion", .integer).notNull()
                t.column("state", .text).notNull()
                t.column("idempotencyKey", .text).notNull()
                t.column("ruleId", .text).references("automationRule", onDelete: .setNull)
                t.column("decidedBy", .text)
                t.column("decidedAt", .datetime)
                t.column("previousColumnId", .text)
                t.column("previousBlockedReason", .text)
                t.column("appliedTaskVersion", .integer)
                t.column("createdAt", .datetime).notNull()
                // The same evidence in the same state proposes once, whatever was decided about it.
                t.uniqueKey(["workspaceId", "idempotencyKey"])
            }
            try db.create(index: "statusProposal_on_task", on: "statusProposal", columns: ["taskId"])
        }
    }
}
