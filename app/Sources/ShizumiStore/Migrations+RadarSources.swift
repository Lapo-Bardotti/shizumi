import GRDB

extension AppDatabase {
    /// Radar source kinds and what came with them.
    static func registerRadarSourcesMigrations(_ migrator: inout DatabaseMigrator) {
        // the kind of source the person says it is, and whether the feed filed an item as opinion.
        migrator.registerMigration("o4-radar-source-kind") { db in
            try db.alter(table: "feedSource") { t in t.add(column: "kind", .text) }
            try db.alter(table: "radarItem") { t in
                t.add(column: "isOpinion", .boolean).notNull().defaults(to: false)
            }
        }
    }
}
