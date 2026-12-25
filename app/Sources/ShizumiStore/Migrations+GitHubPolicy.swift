import GRDB

extension AppDatabase {
    /// GitHub rules, paths and limits.
    static func registerGitHubPolicyMigrations(_ migrator: inout DatabaseMigrator) {
        // filter by task state in a rule; the responsible policy recorded on each proposal.
        migrator.registerMigration("w12f-github-policy") { db in
            try db.alter(table: "automationRule") { t in
                t.add(column: "taskStates", .text).notNull().defaults(to: "[]")
            }
            try db.alter(table: "statusProposal") { t in
                t.add(column: "policy", .text)
            }
        }
        // paths excluded per repository binding.
        migrator.registerMigration("w12f-exclude-paths") { db in
            try db.alter(table: "repositoryBinding") { t in
                t.add(column: "excludePaths", .text).notNull().defaults(to: "[]")
            }
        }
    }
}
