import GRDB

extension AppDatabase {
    /// Clients and portal. Nothing is published by these migrations: every row is written by an
    /// explicit act of the owner.
    static func registerClientsPortalMigrations(_ migrator: inout DatabaseMigrator) {
        // The owner's explanation of a changed forecast, one per task or milestone.
        migrator.registerMigration("w11g-forecast-notes") { db in
            try db.create(table: "forecastNote") { t in
                t.primaryKey("itemKey", .text)
                t.column("projectId", .text).notNull().references("project", onDelete: .cascade)
                t.column("text", .text).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(index: "forecastNote_on_project", on: "forecastNote", columns: ["projectId"])
        }
        // The client's logo, already shrunk. It reaches the portal with the next publication.
        migrator.registerMigration("w11g-client-logo") { db in
            try db.alter(table: "clientOrganization") { t in t.add(column: "logo", .blob) }
        }
    }
}
