import GRDB

extension AppDatabase {
    /// Deliverables, the risk register, notes, the file library and its text index.
    static func registerProjectsMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("005-projects") { db in
            try db.create(table: "deliverable") { t in
                t.primaryKey("id", .text)
                t.column("projectId", .text).notNull().references("project", onDelete: .cascade)
                t.column("title", .text).notNull()
                t.column("details", .text).notNull()
                t.column("state", .text).notNull()
                t.column("acceptedAt", .datetime)
                t.column("position", .integer).notNull()
                t.column("version", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(index: "deliverable_on_project", on: "deliverable", columns: ["projectId"])

            // Removing a deliverable leaves its tasks in the project, without one.
            try db.alter(table: "task") { t in
                t.add(column: "deliverableId", .text).references("deliverable", onDelete: .setNull)
            }

            try db.create(table: "risk") { t in
                t.primaryKey("id", .text)
                t.column("projectId", .text).notNull().references("project", onDelete: .cascade)
                t.column("kind", .text).notNull()
                t.column("title", .text).notNull()
                t.column("cause", .text).notNull()
                t.column("event", .text).notNull()
                t.column("consequence", .text).notNull()
                t.column("category", .text).notNull()
                t.column("probability", .integer)
                t.column("impact", .integer)
                t.column("horizon", .text)
                t.column("response", .text)
                t.column("responsePlan", .text).notNull()
                t.column("contingency", .text).notNull()
                t.column("owner", .text).notNull()
                t.column("trigger", .text).notNull()
                t.column("reviewAt", .text)
                t.column("evidence", .text).notNull()
                t.column("residualProbability", .integer)
                t.column("residualImpact", .integer)
                t.column("status", .text).notNull()
                t.column("version", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(index: "risk_on_project", on: "risk", columns: ["projectId"])

            try db.create(table: "projectNote") { t in
                t.primaryKey("id", .text)
                t.column("projectId", .text).notNull().references("project", onDelete: .cascade)
                t.column("title", .text).notNull()
                t.column("body", .text).notNull()
                t.column("version", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(index: "projectNote_on_project", on: "projectNote", columns: ["projectId"])

            try db.create(table: "projectFile") { t in
                t.primaryKey("id", .text)
                t.column("projectId", .text).notNull().references("project", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("mode", .text).notNull()
                t.column("storedFileName", .text)
                t.column("bookmark", .blob)
                t.column("originPath", .text).notNull()
                t.column("folder", .text).notNull()
                t.column("tags", .text).notNull()
                t.column("byteSize", .integer)
                t.column("checksum", .text)
                t.column("revision", .integer).notNull()
                t.column("indexStatus", .text).notNull()
                t.column("indexedAt", .datetime)
                t.column("version", .integer).notNull()
                t.column("addedAt", .datetime).notNull()
            }
            try db.create(index: "projectFile_on_project", on: "projectFile", columns: ["projectId"])

            // Text read from files and notes, in pieces small enough to cite. Derived data: it is
            // rebuilt from the source and goes away with it.
            try db.create(table: "documentChunk") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("projectId", .text).notNull().references("project", onDelete: .cascade)
                t.column("fileId", .text).references("projectFile", onDelete: .cascade)
                t.column("noteId", .text).references("projectNote", onDelete: .cascade)
                t.column("ordinal", .integer).notNull()
                t.column("location", .text)
                t.column("text", .text).notNull()
                t.column("revision", .integer).notNull()
            }
            try db.create(index: "documentChunk_on_file", on: "documentChunk", columns: ["fileId"])
            try db.create(index: "documentChunk_on_note", on: "documentChunk", columns: ["noteId"])
            // Accents are ignored when matching, so "relatorio" finds "relatório".
            try db.create(virtualTable: "documentChunkText", using: FTS5()) { t in
                t.synchronize(withTable: "documentChunk")
                t.tokenizer = .unicode61(diacritics: .remove)
                t.column("text")
            }
        }
    }
}
