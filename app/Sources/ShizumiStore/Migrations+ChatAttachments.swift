import GRDB

extension AppDatabase {
    /// Assistant and security.
    static func registerChatAttachmentsMigrations(_ migrator: inout DatabaseMigrator) {
        // The text of files sent with a message, already masked.
        migrator.registerMigration("w12e-chat-attachments") { db in
            try db.alter(table: "chatMessage") { t in
                t.add(column: "attachments", .text).notNull().defaults(to: "[]")
            }
        }
        // The policy version each proposal was judged under. 0 marks the ones made before.
        migrator.registerMigration("w12e-proposal-policy") { db in
            try db.alter(table: "agentProposal") { t in
                t.add(column: "policyVersion", .integer).notNull().defaults(to: 0)
            }
        }
    }
}
