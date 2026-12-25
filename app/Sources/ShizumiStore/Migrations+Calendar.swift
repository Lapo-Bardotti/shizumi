import GRDB

extension AppDatabase {
    /// Outside calendars: a synced block remembers its source and the occurrence's key there, so a
    /// sync updates it in place and never stores the same occurrence twice.
    static func registerCalendarMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("013-calendar") { db in
            try db.alter(table: "timeBlock") { t in
                t.add(column: "externalSource", .text)
                t.add(column: "externalKey", .text)
            }
            try db.create(
                index: "timeBlock_on_external", on: "timeBlock",
                columns: ["workspaceId", "externalSource", "externalKey"],
                unique: true)
        }
    }
}
