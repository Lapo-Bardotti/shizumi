import GRDB

extension AppDatabase {
    /// Every schema change is a new named migration. Never edit one that already shipped.
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("001-foundation") { db in
            try db.create(table: "workspace") { t in
                t.primaryKey("id", .text)
                t.column("treatmentName", .text)
                t.column("languageCode", .text).notNull()
                t.column("timeZoneIdentifier", .text).notNull()
                t.column("appearance", .text).notNull()
                t.column("aiMode", .text).notNull()
                t.column("city", .text)
                t.column("onboardingCompletedAt", .datetime)
                t.column("createdAt", .datetime).notNull()
            }

            // One row per workspace and module; array position is persisted as rank.
            try db.create(table: "navigationPreference") { t in
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("moduleId", .text).notNull()
                t.column("visible", .boolean).notNull()
                t.column("rank", .integer).notNull()
                t.column("explicitChoice", .boolean).notNull()
                t.column("schemaVersion", .integer).notNull()
                t.primaryKey(["workspaceId", "moduleId"])
            }

            // Operational state, separate from visibility.
            try db.create(table: "modulePreference") { t in
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("moduleId", .text).notNull()
                t.column("operationalState", .text).notNull()
                t.column("changedAt", .datetime).notNull()
                t.primaryKey(["workspaceId", "moduleId"])
            }

            try db.create(table: "actionLog") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("occurredAt", .datetime).notNull()
                t.column("actor", .text).notNull()
                t.column("source", .text).notNull()
                t.column("entityType", .text).notNull()
                t.column("entityId", .text).notNull()
                t.column("action", .text).notNull()
                t.column("diff", .text)
                t.column("reason", .text)
                t.column("policyVersion", .integer)
                t.column("idempotencyKey", .text)
            }
            try db.create(
                index: "actionLog_on_idempotencyKey", on: "actionLog",
                columns: ["workspaceId", "idempotencyKey"], options: .unique,
                condition: Column("idempotencyKey") != nil
            )
            try db.create(index: "actionLog_on_entity", on: "actionLog", columns: ["entityType", "entityId"])
        }

        migrator.registerMigration("002-work") { db in
            try db.create(table: "workflow") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("name", .text).notNull()
                t.column("isDefault", .boolean).notNull()
                t.column("version", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
            }

            try db.create(table: "workflowColumn") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workflow", onDelete: .cascade).notNull()
                t.column("name", .text).notNull()
                t.column("position", .integer).notNull()
                t.column("semanticStatus", .text).notNull()
                t.column("isReviewStage", .boolean).notNull()
                t.column("wipLimit", .integer)
                t.column("tint", .text)
                t.column("systemImage", .text)
            }

            try db.create(table: "project") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("name", .text).notNull()
                t.column("objective", .text)
                t.column("details", .text)
                t.column("scopeIncluded", .text)
                t.column("scopeExcluded", .text)
                t.column("successCriterion", .text)
                t.column("targetDate", .text)
                t.column("status", .text).notNull()
                t.column("tags", .text).notNull()
                t.column("weeklyCapacityMinutes", .integer)
                t.belongsTo("workflow").notNull()
                t.column("version", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }

            try db.create(table: "task") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("number", .integer).notNull()
                t.belongsTo("project")
                // A column cannot disappear while it holds cards: the editor migrates them first.
                t.column("columnId", .text).notNull().indexed().references("workflowColumn")
                t.column("title", .text).notNull()
                t.column("details", .text).notNull()
                t.column("priority", .integer)
                t.column("kind", .text)
                t.column("tags", .text).notNull()
                t.column("estimateMinutes", .integer)
                t.column("plannedDate", .text)
                t.column("dueDate", .text)
                t.column("rank", .double).notNull()
                t.column("evidenceState", .text).notNull()
                t.column("origin", .text).notNull()
                t.column("blockedReason", .text)
                t.column("version", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
                t.column("startedAt", .datetime)
                t.column("finishedAt", .datetime)
                t.column("cycle", .integer).notNull()
                t.uniqueKey(["workspaceId", "number"])
            }
            try db.create(index: "task_on_dueDate", on: "task", columns: ["dueDate"])

            for table in ["acceptanceCriterion", "checklistItem"] {
                try db.create(table: table) { t in
                    t.primaryKey("id", .text)
                    t.belongsTo("task", onDelete: .cascade).notNull()
                    t.column("text", .text).notNull()
                    t.column(table == "checklistItem" ? "isDone" : "isMet", .boolean).notNull()
                    t.column("position", .integer).notNull()
                }
            }

            try db.create(table: "taskDependency") { t in
                t.column("predecessorId", .text).notNull().references("task", onDelete: .cascade)
                t.column("successorId", .text).notNull().indexed().references("task", onDelete: .cascade)
                t.primaryKey(["predecessorId", "successorId"])
                t.check(sql: "predecessorId <> successorId")
            }

            // No foreign keys to columns: the history must outlive renamed and deleted columns.
            try db.create(table: "taskStatusChange") { t in
                t.primaryKey("id", .text)
                t.belongsTo("task", onDelete: .cascade).notNull()
                t.column("fromColumnId", .text)
                t.column("toColumnId", .text).notNull()
                t.column("fromColumnName", .text)
                t.column("toColumnName", .text).notNull()
                t.column("fromStatus", .text)
                t.column("toStatus", .text).notNull()
                t.column("cycle", .integer).notNull()
                t.column("occurredAt", .datetime).notNull()
                t.column("actor", .text).notNull()
            }

            try db.create(table: "savedView") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("name", .text).notNull()
                t.column("filter", .text).notNull()
                t.column("sort", .text).notNull()
                t.column("mode", .text).notNull()
                t.column("position", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
            }

            // Local text search over tasks, kept in sync by triggers (first page p95 up to 200 ms).
            try db.create(virtualTable: "taskSearch", using: FTS5()) { t in
                t.synchronize(withTable: "task")
                t.column("title")
                t.column("details")
            }
        }

        migrator.registerMigration("003-home") { db in
            // Small JSON values per workspace: Home preferences, greeting memory, weather cache, last visit.
            try db.create(table: "setting") { t in
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("key", .text).notNull()
                t.column("value", .text).notNull()
                t.primaryKey(["workspaceId", "key"])
            }

            try db.create(table: "inboxItem") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("kind", .text).notNull()
                t.column("text", .text).notNull()
                t.column("storedFileName", .text)
                t.column("state", .text).notNull()
                t.column("taskId", .text).references("task", onDelete: .setNull)
                t.column("createdAt", .datetime).notNull()
                t.column("triagedAt", .datetime)
            }
            try db.create(index: "inboxItem_on_state", on: "inboxItem", columns: ["workspaceId", "state"])
        }

        migrator.registerMigration("004-schedule") { db in
            try db.alter(table: "task") { t in
                t.add(column: "estimateLowMinutes", .integer)
                t.add(column: "estimateHighMinutes", .integer)
                t.add(column: "plannedEndDate", .text)
                t.add(column: "isPlanFixed", .boolean).notNull().defaults(to: false)
            }
            // Views are shared with Activities; one saved from the schedule also keeps its layout.
            try db.alter(table: "savedView") { t in
                t.add(column: "schedule", .text)
            }

            // Timed blocks use the two instants, all-day blocks the two days; never both.
            try db.create(table: "timeBlock") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("kind", .text).notNull()
                t.column("taskId", .text).references("task", onDelete: .cascade)
                t.column("title", .text).notNull()
                t.column("startsAt", .datetime)
                t.column("endsAt", .datetime)
                t.column("startDay", .text)
                t.column("endDay", .text)
                t.column("timeZoneIdentifier", .text).notNull()
                t.column("version", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(index: "timeBlock_on_task", on: "timeBlock", columns: ["taskId"])

            try db.create(table: "milestone") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("projectId", .text).references("project", onDelete: .cascade)
                t.column("title", .text).notNull()
                t.column("day", .text).notNull()
                t.column("isFixed", .boolean).notNull()
                t.column("version", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
            }

            try db.create(table: "timeEntry") { t in
                t.primaryKey("id", .text)
                t.column("taskId", .text).notNull().references("task", onDelete: .cascade)
                t.column("day", .text).notNull()
                t.column("minutes", .integer).notNull()
                t.column("note", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(index: "timeEntry_on_task", on: "timeEntry", columns: ["taskId"])

            try db.create(table: "planVersion") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workspace", onDelete: .cascade).notNull()
                t.column("number", .integer).notNull()
                t.column("reason", .text).notNull()
                t.column("isBaseline", .boolean).notNull()
                t.column("entries", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.uniqueKey(["workspaceId", "number"])
            }
        }

        registerProjectsMigration(&migrator)
        registerFinanceMigration(&migrator)
        registerAssistantMigration(&migrator)
        registerGitHubMigration(&migrator)
        registerClientsMigration(&migrator)
        registerPlanningMigration(&migrator)
        registerFinanceAdvancedMigration(&migrator)
        registerCalendarMigration(&migrator)
        registerAutomationMigration(&migrator)
        registerWiringMigration(&migrator)
        registerReportAttachmentsMigration(&migrator)
        registerClientsPortalMigrations(&migrator)
        registerTaskDetailsMigrations(&migrator)
        registerGitHubPolicyMigrations(&migrator)
        registerProjectLinksMigrations(&migrator)
        registerChatAttachmentsMigrations(&migrator)
        registerActivityCommitmentsMigrations(&migrator)
        registerRadarSourcesMigrations(&migrator)
        registerProposalLabelsMigrations(&migrator)
        registerCalendarWriteMigrations(&migrator)
        registerLocalGitMigrations(&migrator)
        return migrator
    }
}
