import GRDB

extension AppDatabase {
    /// Activities logged from a commitment.
    static func registerActivityCommitmentsMigrations(_ migrator: inout DatabaseMigrator) {
        // the calendar commitment or outside event an activity was logged from. A sync that
        // drops the event, or deleting the commitment, clears the link and keeps the activity.
        migrator.registerMigration("w13b-worklog-time-block") { db in
            try db.alter(table: "workActivity") { t in
                t.add(column: "timeBlockId", .text).references("timeBlock", onDelete: .setNull)
            }
        }
    }
}
