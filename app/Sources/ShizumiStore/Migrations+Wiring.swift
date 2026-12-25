import GRDB

extension AppDatabase {
    /// Ties each income source to a client record. A source whose typed company or
    /// name matches exactly one client of the same workspace gets that client; every other one stays
    /// without, and keeps its typed name.
    static func registerWiringMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("015-wiring") { db in
            try db.alter(table: "financialSource") { t in
                t.add(column: "clientId", .text).references("clientOrganization", onDelete: .setNull)
            }
            try db.create(index: "financialSource_on_client", on: "financialSource", columns: ["clientId"])
            try db.execute(
                sql: """
                    UPDATE financialSource SET clientId = (
                        SELECT c.id FROM clientOrganization c
                        WHERE c.workspaceId = financialSource.workspaceId
                          AND lower(c.name) = lower(coalesce(nullif(financialSource.organizationName, ''), financialSource.name))
                    )
                    WHERE (
                        SELECT count(*) FROM clientOrganization c
                        WHERE c.workspaceId = financialSource.workspaceId
                          AND lower(c.name) = lower(coalesce(nullif(financialSource.organizationName, ''), financialSource.name))
                    ) = 1
                    """)
        }
    }
}
