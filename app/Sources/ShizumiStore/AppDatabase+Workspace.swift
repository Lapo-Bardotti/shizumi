import Foundation
import GRDB
import ShizumiCore

extension AppDatabase {
    /// Returns the workspace, creating it on first launch. No account is needed for local use.
    public func loadOrCreateWorkspace(now: Date) throws -> Workspace {
        try write("workspace.bootstrap") { db in
            if let existing = try Workspace.fetchOne(db) { return existing }
            let workspace = Workspace(createdAt: now)
            try workspace.insert(db)
            _ = try Self.defaultWorkflow(db, workspaceID: workspace.id, now: now)
            return workspace
        }
    }

    public func save(_ workspace: Workspace) throws {
        try write("workspace.save") { db in try workspace.save(db) }
    }

    // MARK: Navigation

    public func navigationLayout(for workspaceID: Workspace.ID, registry: ModuleRegistry) throws -> NavigationLayout {
        let stored = try read { db in
            try NavigationPreferenceRecord
                .filter(Column("workspaceId") == workspaceID)
                .order(Column("rank"))
                .fetchAll(db)
        }
        let items = stored.map {
            NavigationItem(moduleID: $0.moduleId, isVisible: $0.visible, isExplicit: $0.explicitChoice)
        }
        return NavigationLayout(registry: registry, stored: items)
    }

    /// Replaces the stored layout atomically so a crash never leaves half an order behind.
    public func save(_ layout: NavigationLayout, for workspaceID: Workspace.ID) throws {
        try write("navigation.save") { db in
            try NavigationPreferenceRecord.filter(Column("workspaceId") == workspaceID).deleteAll(db)
            for (rank, item) in layout.items.enumerated() {
                try NavigationPreferenceRecord(
                    workspaceId: workspaceID, moduleId: item.moduleID, visible: item.isVisible,
                    rank: rank, explicitChoice: item.isExplicit,
                    schemaVersion: NavigationPreferenceRecord.currentSchemaVersion
                ).insert(db)
            }
        }
    }

    // MARK: Module state

    public func moduleStates(for workspaceID: Workspace.ID) throws -> [ModuleID: OperationalState] {
        let records = try read { db in
            try ModulePreferenceRecord.filter(Column("workspaceId") == workspaceID).fetchAll(db)
        }
        return Dictionary(uniqueKeysWithValues: records.map { ($0.moduleId, $0.operationalState) })
    }

    /// Stores the new state and audits the transition in the same transaction.
    public func setModuleState(
        _ state: OperationalState, for moduleID: ModuleID, in workspaceID: Workspace.ID, now: Date
    ) throws {
        try write("module.setState") { db in
            try ModulePreferenceRecord(
                workspaceId: workspaceID, moduleId: moduleID, operationalState: state, changedAt: now
            ).save(db)
            try ActionLogEntry(
                workspaceId: workspaceID, occurredAt: now, actor: .user, source: "settings",
                entityType: "module", entityId: moduleID.rawValue, action: "module.\(state.rawValue)"
            ).insert(db)
        }
    }

    // MARK: Action log

    /// Appends an audit entry. A repeated idempotency key is ignored and reported as `false`.
    @discardableResult
    public func record(_ entry: ActionLogEntry) throws -> Bool {
        try write("actionLog.record") { db in
            try entry.insert(db, onConflict: .ignore)
            return db.changesCount > 0
        }
    }

    public func actionLog(entityType: String, entityId: String) throws -> [ActionLogEntry] {
        try read { db in
            try ActionLogEntry
                .filter(Column("entityType") == entityType && Column("entityId") == entityId)
                .order(Column("occurredAt"))
                .fetchAll(db)
        }
    }
}
