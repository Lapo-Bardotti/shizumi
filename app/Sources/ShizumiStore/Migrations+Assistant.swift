import GRDB

extension AppDatabase {
    /// Conversations, proposals, memory and the companion's record of notices.
    static func registerAssistantMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("007-assistant") { db in
            try db.create(table: "conversation") { t in
                t.primaryKey("id", .text)
                t.column("workspaceId", .text).notNull().references("workspace", onDelete: .cascade)
                t.column("title", .text).notNull()
                t.column("scope", .text).notNull()
                t.column("excludedSources", .text).notNull()
                t.column("draft", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(table: "chatMessage") { t in
                t.primaryKey("id", .text)
                t.column("conversationId", .text).notNull().references("conversation", onDelete: .cascade)
                t.column("role", .text).notNull()
                t.column("text", .text).notNull()
                t.column("status", .text).notNull()
                t.column("citations", .text).notNull()
                t.column("proposalIds", .text).notNull()
                t.column("failure", .text)
                t.column("providerName", .text)
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(
                index: "chatMessage_on_conversation", on: "chatMessage", columns: ["conversationId", "createdAt"])

            // Deleting a conversation keeps its proposals: what was decided stays auditable.
            try db.create(table: "agentProposal") { t in
                t.primaryKey("id", .text)
                t.column("workspaceId", .text).notNull().references("workspace", onDelete: .cascade)
                t.column("conversationId", .text).references("conversation", onDelete: .setNull)
                t.column("agent", .text).notNull()
                t.column("payload", .text).notNull()
                t.column("reason", .text).notNull()
                t.column("warnings", .text).notNull()
                t.column("status", .text).notNull()
                t.column("wasAutomatic", .boolean).notNull()
                t.column("providerName", .text).notNull()
                t.column("undo", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("decidedAt", .datetime)
            }
            try db.create(index: "agentProposal_on_status", on: "agentProposal", columns: ["workspaceId", "status"])

            try db.create(table: "memoryItem") { t in
                t.primaryKey("id", .text)
                t.column("workspaceId", .text).notNull().references("workspace", onDelete: .cascade)
                t.column("kind", .text).notNull()
                t.column("text", .text).notNull()
                t.column("conversationId", .text).references("conversation", onDelete: .setNull)
                t.column("validUntil", .text)
                t.column("version", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }

            // One row per subject: what the person last did with it.
            try db.create(table: "nudgeRecord") { t in
                t.primaryKey("id", .text)
                t.column("workspaceId", .text).notNull().references("workspace", onDelete: .cascade)
                t.column("topic", .text).notNull()
                t.column("fact", .text).notNull()
                t.column("state", .text).notNull()
                t.column("isUrgent", .boolean).notNull()
                t.column("day", .text).notNull()
                t.column("until", .datetime)
                t.column("updatedAt", .datetime).notNull()
                t.uniqueKey(["workspaceId", "topic"])
            }
        }
    }
}
