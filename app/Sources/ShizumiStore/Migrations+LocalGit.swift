import GRDB

extension AppDatabase {
    /// Git repositories in folders of this Mac.
    static func registerLocalGitMigrations(_ migrator: inout DatabaseMigrator) {
        // Local Git repositories: the folder chosen in the file picker, kept as a security-scoped bookmark.
        migrator.registerMigration("w15-local-git-repository") { db in
            try db.alter(table: "externalRepository") { t in
                t.add(column: "bookmark", .blob)
                t.add(column: "originPath", .text)
            }
        }
    }
}
