import GRDB

extension AppDatabase {
    /// Forecasts, weekly review, task recurrence and the knowledge radar (R10 planning).
    static func registerPlanningMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("011-planning") { db in
            try db.alter(table: "task") { t in
                t.add(column: "originalEstimateMinutes", .integer)
                t.add(column: "recurrence", .text)
            }
            // Tasks estimated before this column existed: the current estimate is the best record left.
            try db.execute(sql: "UPDATE task SET originalEstimateMinutes = estimateMinutes")

            try db.create(table: "weeklyReview") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("weekStart", .text).notNull()
                t.column("improvement", .text).notNull()
                t.column("evaluation", .text)
                t.column("evaluationNote", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
                t.uniqueKey(["workspaceId", "weekStart"])
            }

            // Knowledge radar: sources and the short records collected from them.
            try db.create(table: "feedSource") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("title", .text).notNull()
                t.column("url", .text).notNull()
                t.column("isPreferred", .boolean).notNull()
                t.column("isPaused", .boolean).notNull()
                t.column("etag", .text)
                t.column("lastModified", .text)
                t.column("lastFetchedAt", .datetime)
                t.column("lastError", .text)
                t.column("createdAt", .datetime).notNull()
                t.uniqueKey(["workspaceId", "url"])
            }
            try db.create(table: "radarItem") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("sourceId", .text).notNull().references("feedSource", onDelete: .cascade)
                t.column("title", .text).notNull()
                t.column("summary", .text).notNull()
                t.column("url", .text).notNull()
                t.column("contentKey", .text).notNull()
                t.column("publishedAt", .datetime)
                t.column("collectedAt", .datetime).notNull()
                t.column("themes", .text).notNull()
                t.column("score", .double).notNull()
                t.column("state", .text).notNull()
                t.uniqueKey(["workspaceId", "url"])
            }
            try db.create(index: "radarItem_on_contentKey", on: "radarItem", columns: ["workspaceId", "contentKey"])
            try db.create(index: "radarItem_on_source", on: "radarItem", columns: ["sourceId"])
        }
    }
}
