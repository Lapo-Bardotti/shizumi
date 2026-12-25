import GRDB

extension AppDatabase {
    /// Home, projects and knowledge.
    static func registerProjectLinksMigrations(_ migrator: inout DatabaseMigrator) {
        // Web addresses in the project hub.
        migrator.registerMigration("w12c-project-links") { db in
            try db.create(table: "projectLink") { t in
                t.primaryKey("id", .text)
                t.column("projectId", .text).notNull().references("project", onDelete: .cascade)
                t.column("title", .text).notNull()
                t.column("url", .text).notNull()
                t.column("addedAt", .datetime).notNull()
            }
            try db.create(index: "projectLink_on_project", on: "projectLink", columns: ["projectId"])
        }
        // pastas do Finder seguidas pelo hub; os arquivos vinculados dela saem junto com ela.
        migrator.registerMigration("w12c-finder-folders") { db in
            try db.create(table: "projectFolderLink") { t in
                t.primaryKey("id", .text)
                t.column("projectId", .text).notNull().references("project", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("bookmark", .blob).notNull()
                t.column("originPath", .text).notNull()
                t.column("addedAt", .datetime).notNull()
            }
            try db.alter(table: "projectFile") { t in
                t.add(column: "folderLinkId", .text).references("projectFolderLink", onDelete: .cascade)
            }
            try db.create(index: "projectFile_on_folderLink", on: "projectFile", columns: ["folderLinkId"])
        }
    }
}
