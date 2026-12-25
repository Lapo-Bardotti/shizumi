import GRDB

extension AppDatabase {
    /// Automation of R10: shadow verdicts of automatic conclusion and scheduled reports.
    static func registerAutomationMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("014-automation") { db in
            try db.alter(table: "statusProposal") { t in
                t.add(column: "wouldAutoConclude", .boolean).notNull().defaults(to: false)
            }
            try db.create(table: "reportSchedule") { t in
                t.primaryKey("id", .text)
                t.column("clientId", .text).notNull().references("clientOrganization", onDelete: .cascade)
                t.column("title", .text).notNull()
                t.column("projectIds", .text).notNull()
                t.column("cadence", .text).notNull()
                t.column("delivery", .text).notNull()
                t.column("isEnabled", .boolean).notNull()
                t.column("lastPeriodEnd", .text)
                t.column("lastOutcome", .text)
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(index: "reportSchedule_on_client", on: "reportSchedule", columns: ["clientId"])
        }
    }
}
