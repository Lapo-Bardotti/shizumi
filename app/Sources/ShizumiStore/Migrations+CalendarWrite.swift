import GRDB

extension AppDatabase {
    /// Approved writes to outside calendars.
    static func registerCalendarWriteMigrations(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("w12-calendar-write") { db in
            try db.alter(table: "timeBlock") { t in
                t.add(column: "calendarEventId", .text)
            }
        }
    }
}
