import GRDB

extension AppDatabase {
    /// Copies of files attached to client reports. The bytes live in the managed files folder.
    static func registerReportAttachmentsMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("016-report-attachments") { db in
            try db.create(table: "clientReportAttachment") { t in
                t.primaryKey("id", .text)
                t.column("reportId", .text).notNull().references("clientReport", onDelete: .cascade)
                t.column("publicId", .text).notNull().unique()
                t.column("fileName", .text).notNull()
                t.column("contentType", .text).notNull()
                t.column("byteCount", .integer).notNull()
                t.column("checksum", .text).notNull()
                t.column("storedFileName", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(
                index: "clientReportAttachment_on_report", on: "clientReportAttachment", columns: ["reportId"])
        }
    }
}
