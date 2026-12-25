import GRDB

extension AppDatabase {
    /// Advanced finance: movements that are not income, rates recorded per record, and the rows
    /// already imported from statements. Amounts are integers in minor units; rates are base-ten text.
    static func registerFinanceAdvancedMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("012-finance-advanced") { db in
            try db.create(table: "movement") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("kind", .text).notNull()
                t.column("day", .text).notNull()
                t.column("amountMinor", .integer).notNull()
                t.column("currency", .text).notNull()
                t.column("label", .text).notNull()
                t.column("category", .text).notNull()
                t.column("account", .text).notNull()
                t.column("note", .text).notNull()
                t.column("version", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(index: "movement_on_day", on: "movement", columns: ["workspaceId", "day"])

            // Only added to: the latest row per target is the rate in use, the earlier ones are the trail.
            try db.create(table: "exchangeRate") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("target", .text).notNull()
                t.column("targetKey", .text).notNull()
                t.column("currency", .text).notNull()
                t.column("base", .text).notNull()
                t.column("rate", .text).notNull()
                t.column("day", .text).notNull()
                t.column("origin", .text).notNull()
                t.column("convertedMinor", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(
                index: "exchangeRate_on_target", on: "exchangeRate", columns: ["workspaceId", "target", "targetKey"])

            // One row per statement line ever imported. The key makes a second import of a file add nothing.
            try db.create(table: "importedLine") { t in
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("key", .text).notNull()
                t.column("batchId", .text).notNull()
                t.column("targetKind", .text).notNull()
                t.column("targetId", .text).notNull()
                t.column("chargeId", .text)
                t.column("importedAt", .datetime).notNull()
                t.primaryKey(["workspaceId", "key"])
            }
            try db.create(index: "importedLine_on_batch", on: "importedLine", columns: ["batchId"])
        }
    }
}
