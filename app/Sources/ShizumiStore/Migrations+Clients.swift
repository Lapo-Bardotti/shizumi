import GRDB

extension AppDatabase {
    /// Clients, the work log, publication policies, portal access and the outbox.
    /// Existing projects get no client and nothing published: every row here is created by an explicit act.
    static func registerClientsMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("009-clients") { db in
            try db.create(table: "clientOrganization") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("name", .text).notNull()
                t.column("displayBrand", .text)
                t.column("slug", .text).notNull()
                t.column("status", .text).notNull()
                t.column("notes", .text).notNull()
                t.column("publicId", .text).notNull().unique()
                t.column("timeZoneIdentifier", .text).notNull()
                t.column("policyVersion", .integer).notNull()
                t.column("version", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }

            try db.create(table: "clientContact") { t in
                t.primaryKey("id", .text)
                t.column("clientId", .text).notNull().references("clientOrganization", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("email", .text)
                t.column("role", .text)
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(index: "clientContact_on_client", on: "clientContact", columns: ["clientId"])

            // The project is the key: a project has at most one client.
            try db.create(table: "clientProjectLink") { t in
                t.primaryKey("projectId", .text).references("project", onDelete: .cascade)
                t.column("clientId", .text).notNull().references("clientOrganization", onDelete: .cascade)
                t.column("state", .text).notNull()
                t.column("publicId", .text).notNull().unique()
                t.column("publishedAt", .datetime)
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(index: "clientProjectLink_on_client", on: "clientProjectLink", columns: ["clientId"])

            try db.create(table: "workActivity") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("clientId", .text).references("clientOrganization", onDelete: .setNull)
                t.column("projectId", .text).references("project", onDelete: .setNull)
                t.column("additionalProjectIds", .text).notNull()
                t.column("taskIds", .text).notNull()
                t.column("title", .text).notNull()
                t.column("kind", .text).notNull()
                t.column("privateSummary", .text).notNull()
                t.column("publicDescription", .text).notNull()
                t.column("state", .text).notNull()
                t.column("outcome", .text)
                t.column("occurredAt", .datetime).notNull()
                t.column("timeZoneIdentifier", .text).notNull()
                t.column("durationMinutes", .integer)
                t.column("origin", .text).notNull()
                t.column("editorial", .text).notNull()
                t.column("publicId", .text).notNull().unique()
                t.column("publishedRevision", .integer).notNull()
                t.column("publishedCopy", .blob)
                t.column("publishedAt", .datetime)
                t.column("version", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(index: "workActivity_on_project", on: "workActivity", columns: ["projectId"])
            try db.create(
                index: "workActivity_on_occurredAt", on: "workActivity", columns: ["workspaceId", "occurredAt"])

            try db.create(table: "portalMembership") { t in
                t.primaryKey("id", .text)
                t.column("clientId", .text).notNull().references("clientOrganization", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("email", .text).notNull()
                t.column("projectIds", .text).notNull()
                t.column("expiresAt", .datetime)
                t.column("inviteExpiresAt", .datetime)
                t.column("state", .text).notNull()
                t.column("publicId", .text).notNull().unique()
                t.column("revokedAt", .datetime)
                t.column("version", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(index: "portalMembership_on_client", on: "portalMembership", columns: ["clientId"])

            try db.create(table: "publicationPolicy") { t in
                t.primaryKey("id", .text)
                t.column("clientId", .text).notNull().references("clientOrganization", onDelete: .cascade)
                t.column("projectId", .text).notNull().references("project", onDelete: .cascade)
                t.column("membershipId", .text).references("portalMembership", onDelete: .cascade)
                t.column("allowedFields", .text).notNull()
                t.column("scheduleDetail", .text)
                t.column("selectedTaskIds", .text).notNull()
                t.column("includesAllTasks", .boolean).notNull()
                t.column("excludedItems", .text).notNull()
                t.column("version", .integer).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(index: "publicationPolicy_on_project", on: "publicationPolicy", columns: ["projectId"])

            try db.create(table: "clientReport") { t in
                t.primaryKey("id", .text)
                t.column("clientId", .text).notNull().references("clientOrganization", onDelete: .cascade)
                t.column("title", .text).notNull()
                t.column("periodStart", .text).notNull()
                t.column("periodEnd", .text).notNull()
                t.column("projectIds", .text).notNull()
                t.column("version", .integer).notNull()
                t.column("cutoffAt", .datetime).notNull()
                t.column("document", .text).notNull()
                t.column("editorial", .text).notNull()
                t.column("publicId", .text).notNull().unique()
                t.column("publishedRevision", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }

            // Every version of a report that went out, so an old one can be shown as it was.
            try db.create(table: "clientReportRevision") { t in
                t.column("reportId", .text).notNull().references("clientReport", onDelete: .cascade)
                t.column("version", .integer).notNull()
                t.column("cutoffAt", .datetime).notNull()
                t.column("document", .text).notNull()
                t.column("publishedAt", .datetime).notNull()
                t.primaryKey(["reportId", "version"])
            }

            try db.create(table: "publicationOutbox") { t in
                t.primaryKey("id", .text)
                t.column("sequence", .integer).notNull().unique()
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                // No foreign key: the record of what was sent outlives the client it was sent for.
                t.column("clientId", .text).notNull()
                t.column("type", .text).notNull()
                t.column("entity", .text).notNull()
                t.column("revision", .integer).notNull()
                t.column("policyVersion", .integer).notNull()
                t.column("body", .blob).notNull()
                t.column("state", .text).notNull()
                t.column("attempts", .integer).notNull()
                t.column("nextAttemptAt", .datetime).notNull()
                t.column("lastError", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("ackedAt", .datetime)
            }
            try db.create(index: "publicationOutbox_on_entity", on: "publicationOutbox", columns: ["entity"])
            try db.create(index: "publicationOutbox_on_state", on: "publicationOutbox", columns: ["state"])

            // Opaque identifiers for records that have no column of their own for one (tasks, milestones,
            // deliverables). Made the first time the record is about to be shown outside.
            try db.create(table: "portalPublicId") { t in
                t.primaryKey("entityKey", .text)
                t.column("publicId", .text).notNull().unique()
            }
        }
    }
}
