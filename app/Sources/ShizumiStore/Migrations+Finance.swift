import GRDB

extension AppDatabase {
    /// Tables of the finance module. Amounts are integers in minor units; no column holds a float.
    static func registerFinanceMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("006-finance") { db in
            try db.create(table: "revenueCategory") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("label", .text).notNull()
                t.column("colorName", .text)
                t.column("archivedAt", .datetime)
                t.column("createdAt", .datetime).notNull()
            }

            try db.create(table: "financialSource") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("name", .text).notNull()
                t.column("nature", .text).notNull()
                t.column("categoryId", .text).references("revenueCategory", onDelete: .setNull)
                t.column("organizationName", .text)
                t.column("colorName", .text)
                t.column("archivedAt", .datetime)
                t.column("version", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
            }

            // Archiving a project keeps its income: the link is cleared, the contract stays.
            try db.create(table: "financialAgreement") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("sourceId", .text).notNull().references("financialSource", onDelete: .restrict)
                t.column("projectId", .text).references("project", onDelete: .setNull)
                t.column("title", .text).notNull()
                t.column("currency", .text).notNull()
                t.column("totalMinor", .integer).notNull()
                t.column("plan", .text)
                t.column("terms", .text).notNull()
                t.column("status", .text).notNull()
                t.column("effectiveFrom", .text).notNull()
                t.column("revision", .integer).notNull()
                t.column("version", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(index: "financialAgreement_on_project", on: "financialAgreement", columns: ["projectId"])

            try db.create(table: "agreementRevision") { t in
                t.primaryKey("id", .text)
                t.column("agreementId", .text).notNull().references("financialAgreement", onDelete: .cascade)
                t.column("number", .integer).notNull()
                t.column("totalMinor", .integer).notNull()
                t.column("reason", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.uniqueKey(["agreementId", "number"])
            }

            try db.create(table: "recurrenceRule") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("sourceId", .text).notNull().references("financialSource", onDelete: .restrict)
                t.column("projectId", .text).references("project", onDelete: .setNull)
                t.column("title", .text).notNull()
                t.column("nature", .text).notNull()
                t.column("currency", .text).notNull()
                t.column("cadence", .text).notNull()
                t.column("startDay", .text).notNull()
                t.column("endDay", .text)
                t.column("revisions", .text).notNull()
                t.column("pauses", .text).notNull()
                t.column("horizonMonths", .integer).notNull()
                t.column("countsAsRecurringIncome", .boolean).notNull()
                t.column("version", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }

            try db.create(table: "receivable") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("sourceId", .text).notNull().references("financialSource", onDelete: .restrict)
                t.column("agreementId", .text).references("financialAgreement", onDelete: .cascade)
                t.column("recurrenceId", .text).references("recurrenceRule", onDelete: .restrict)
                t.column("occurrenceKey", .text)
                t.column("label", .text).notNull()
                t.column("amountMinor", .integer).notNull()
                t.column("currency", .text).notNull()
                t.column("dueDay", .text).notNull()
                t.column("canceledAt", .datetime)
                t.column("cancelReason", .text)
                t.column("note", .text).notNull()
                t.column("version", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            // The database itself refuses the same occurrence twice, whatever the caller does.
            try db.create(
                index: "receivable_occurrence", on: "receivable", columns: ["recurrenceId", "occurrenceKey"],
                options: .unique, condition: Column("recurrenceId") != nil)
            try db.create(index: "receivable_on_dueDay", on: "receivable", columns: ["workspaceId", "dueDay"])
            try db.create(index: "receivable_on_source", on: "receivable", columns: ["sourceId"])
            try db.create(index: "receivable_on_agreement", on: "receivable", columns: ["agreementId"])

            try db.create(table: "payment") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("sourceId", .text).notNull().references("financialSource", onDelete: .restrict)
                t.column("kind", .text).notNull()
                t.column("receivedDay", .text).notNull()
                t.column("amountMinor", .integer).notNull()
                t.column("currency", .text).notNull()
                t.column("method", .text)
                t.column("note", .text).notNull()
                t.column("version", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(index: "payment_on_receivedDay", on: "payment", columns: ["workspaceId", "receivedDay"])
            try db.create(index: "payment_on_source", on: "payment", columns: ["sourceId"])

            // A charge with money allocated to it cannot be deleted from under the payment.
            try db.create(table: "paymentAllocation") { t in
                t.primaryKey("id", .text)
                t.column("paymentId", .text).notNull().references("payment", onDelete: .cascade)
                t.column("receivableId", .text).notNull().references("receivable", onDelete: .restrict)
                t.column("amountMinor", .integer).notNull()
            }
            try db.create(index: "paymentAllocation_on_payment", on: "paymentAllocation", columns: ["paymentId"])
            try db.create(index: "paymentAllocation_on_receivable", on: "paymentAllocation", columns: ["receivableId"])

            try db.create(table: "refund") { t in
                t.primaryKey("id", .text)
                t.column("paymentId", .text).notNull().references("payment", onDelete: .cascade)
                t.column("receivableId", .text).references("receivable", onDelete: .restrict)
                t.column("day", .text).notNull()
                t.column("amountMinor", .integer).notNull()
                t.column("reason", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(index: "refund_on_payment", on: "refund", columns: ["paymentId"])

            try db.create(table: "paymentRevision") { t in
                t.primaryKey("id", .text)
                t.column("paymentId", .text).notNull().references("payment", onDelete: .cascade)
                t.column("version", .integer).notNull()
                t.column("previous", .text).notNull()
                t.column("reason", .text).notNull()
                t.column("actor", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }

            try db.create(table: "paymentAttachment") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("paymentId", .text).references("payment", onDelete: .cascade)
                t.column("receivableId", .text).references("receivable", onDelete: .cascade)
                t.column("fileName", .text).notNull()
                t.column("storedFileName", .text).notNull()
                t.column("checksum", .text).notNull()
                t.column("byteCount", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(index: "paymentAttachment_on_checksum", on: "paymentAttachment", columns: ["checksum"])

            try db.create(table: "netWorthItem") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("name", .text).notNull()
                t.column("category", .text).notNull()
                t.column("currency", .text).notNull()
                t.column("includedInId", .text).references("netWorthItem", onDelete: .setNull)
                t.column("archivedAt", .datetime)
                t.column("createdAt", .datetime).notNull()
            }

            // One current version per date; corrections keep the versions they replace.
            try db.create(table: "netWorthSnapshot") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("day", .text).notNull()
                t.column("versionNumber", .integer).notNull()
                t.column("isCurrent", .boolean).notNull()
                t.column("coverage", .text).notNull()
                t.column("confirmsNoLiabilities", .boolean).notNull()
                t.column("note", .text).notNull()
                t.column("lines", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.uniqueKey(["workspaceId", "day", "versionNumber"])
            }
        }
    }
}
