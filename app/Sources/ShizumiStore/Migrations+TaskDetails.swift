import GRDB

extension AppDatabase {
    /// Execution and navigation.
    static func registerTaskDetailsMigrations(_ migrator: inout DatabaseMigrator) {
        // Assignees, decision log and attachments.
        migrator.registerMigration("w11b-task-details") { db in
            try db.alter(table: "task") { t in
                t.add(column: "assignees", .text).notNull().defaults(to: "[]")
            }
            try db.create(table: "taskDecision") { t in
                t.primaryKey("id", .text)
                t.belongsTo("task", onDelete: .cascade).notNull()
                t.column("text", .text).notNull()
                t.column("decidedAt", .datetime).notNull()
                t.column("actor", .text).notNull()
            }
            try db.create(table: "taskAttachment") { t in
                t.primaryKey("id", .text)
                t.belongsTo("task", onDelete: .cascade).notNull()
                t.column("name", .text).notNull()
                t.column("bookmark", .blob).notNull()
                t.column("originPath", .text).notNull()
                t.column("addedAt", .datetime).notNull()
            }
        }
        // Entry and exit rules per column.
        migrator.registerMigration("w11b-column-rules") { db in
            try db.alter(table: "workflowColumn") { t in
                t.add(column: "entryRules", .text).notNull().defaults(to: "[]")
                t.add(column: "exitRules", .text).notNull().defaults(to: "[]")
            }
        }
        // Author and internal evidence of the logged activity.
        migrator.registerMigration("w11b-worklog-author") { db in
            try db.alter(table: "workActivity") { t in
                t.add(column: "author", .text)
                t.add(column: "evidence", .text)
            }
        }
    }
}
