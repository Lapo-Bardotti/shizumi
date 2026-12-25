import GRDB

extension AppDatabase {
    /// Labels of status proposals.
    static func registerProposalLabelsMigrations(_ migrator: inout DatabaseMigrator) {
        // what the person says was true of the task when the verdict was made.
        migrator.registerMigration("w11-proposal-label") { db in
            try db.alter(table: "statusProposal") { t in t.add(column: "label", .text) }
        }
    }
}
