import Foundation
import GRDB
import ShizumiCore

// Storage behind the Home: small settings, the inbox and the summary of recent changes.

extension AppDatabase {
    // MARK: Settings

    /// A stored value, or nil when it was never saved or no longer decodes. A setting that stops
    /// decoding after an update falls back to its default instead of failing the screen.
    public func setting<Value: Decodable>(
        _ key: String, as type: Value.Type = Value.self, for workspaceID: Workspace.ID
    ) throws -> Value? {
        let json = try read { db in
            try String.fetchOne(
                db, sql: "SELECT value FROM setting WHERE workspaceId = ? AND key = ?", arguments: [workspaceID, key])
        }
        return json.flatMap { try? JSONDecoder().decode(Value.self, from: Data($0.utf8)) }
    }

    public func saveSetting(_ value: some Encodable, key: String, for workspaceID: Workspace.ID) throws {
        let json = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        try write("setting.save") { db in
            try SettingRecord(workspaceId: workspaceID, key: key, value: json).save(db)
        }
    }

    // MARK: Inbox

    /// Keeps a text or a link without asking where it belongs.
    @discardableResult
    public func capture(text: String, in workspaceID: Workspace.ID, context: ChangeContext) throws -> InboxItem {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw InboxError.emptyCapture }
        let item = InboxItem(
            workspaceId: workspaceID, kind: InboxItem.kind(of: trimmed), text: trimmed, createdAt: context.now)
        try insert(item, context: context)
        return item
    }

    /// Keeps a copy of the file in the data folder, so the capture survives the original being moved.
    /// There is no size limit.
    @discardableResult
    public func capture(fileAt url: URL, in workspaceID: Workspace.ID, context: ChangeContext) throws -> InboxItem {
        let id = InboxItem.ID()
        let stored = "\(id)-\(url.lastPathComponent)"
        try FileManager.default.createDirectory(at: filesDirectory, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: url, to: filesDirectory.appending(path: stored))
        let item = InboxItem(
            id: id, workspaceId: workspaceID, kind: .file, text: url.lastPathComponent, storedFileName: stored,
            createdAt: context.now)
        do {
            try insert(item, context: context)
        } catch {
            try? FileManager.default.removeItem(at: filesDirectory.appending(path: stored))
            throw error
        }
        return item
    }

    public func fileURL(of item: InboxItem) -> URL? {
        item.storedFileName.map { filesDirectory.appending(path: $0) }
    }

    /// Items still waiting for triage, newest first.
    public func inbox(for workspaceID: Workspace.ID) throws -> [InboxItem] {
        try read { db in try Self.inbox(db, workspaceID) }
    }

    @MainActor
    public func observeInbox(
        for workspaceID: Workspace.ID, onError: @escaping @MainActor (any Error) -> Void,
        onChange: @escaping @MainActor ([InboxItem]) -> Void
    ) -> ObservationToken {
        let observation = ValueObservation.tracking { db in try Self.inbox(db, workspaceID) }.removeDuplicates()
        return ObservationToken(
            observation.start(in: writer, scheduling: .immediate, onError: onError, onChange: onChange))
    }

    /// Turns an item into a task. Doing it twice returns the task made the first time.
    public func convert(_ id: InboxItem.ID, draft: TaskDraft, context: ChangeContext) throws -> TaskItem {
        try write("inbox.convert") { db in
            guard var item = try InboxItem.fetchOne(db, key: id) else { throw InboxError.itemNotFound }
            if let taskID = item.taskId, let existing = try TaskItem.fetchOne(db, key: taskID) { return existing }
            var draft = draft
            draft.origin = .inbox
            let task = try Self.createTask(db, draft, in: item.workspaceId, context: context)
            item.state = .converted
            item.taskId = task.id
            item.triagedAt = context.now
            try item.update(db)
            try Self.log(db, context, item.workspaceId, "inboxItem", id.description, "inbox.convert")
            return task
        }
    }

    /// Discards an item, or brings a discarded one back. The captured content is kept either way.
    public func setDiscarded(_ isDiscarded: Bool, item id: InboxItem.ID, context: ChangeContext) throws {
        try write("inbox.discard") { db in
            guard var item = try InboxItem.fetchOne(db, key: id) else { throw InboxError.itemNotFound }
            guard item.state != .converted else { return }
            item.state = isDiscarded ? .discarded : .pending
            item.triagedAt = isDiscarded ? context.now : nil
            try item.update(db)
            try Self.log(
                db, context, item.workspaceId, "inboxItem", id.description,
                isDiscarded ? "inbox.discard" : "inbox.restore")
        }
    }

    /// Open tasks whose title is the same apart from case, accents and outer spaces.
    public func openTasks(titled title: String, in workspaceID: Workspace.ID) throws -> [TaskLink] {
        let wanted = Self.comparable(title)
        guard !wanted.isEmpty else { return [] }
        return try read { db in
            try TaskLink.fetchAll(
                db,
                sql: """
                    SELECT task.id, task.number, task.title, col.semanticStatus
                    FROM task JOIN workflowColumn col ON col.id = task.columnId
                    WHERE task.workspaceId = ? AND col.semanticStatus IN ('notStarted', 'active')
                    ORDER BY task.number
                    """, arguments: [workspaceID]
            ).filter { Self.comparable($0.title) == wanted }
        }
    }

    /// Open tasks to focus on: the ones in progress first, then the ones not started, each group
    /// with the nearest due date first.
    public func focusCandidates(in workspaceID: Workspace.ID, limit: Int = 60) throws -> [TaskLink] {
        try read { db in
            try TaskLink.fetchAll(
                db,
                sql: """
                    SELECT task.id, task.number, task.title, col.semanticStatus,
                           task.projectId, project.name AS projectName
                    FROM task
                    JOIN workflowColumn col ON col.id = task.columnId
                    LEFT JOIN project ON project.id = task.projectId
                    WHERE task.workspaceId = ? AND col.semanticStatus IN ('notStarted', 'active')
                    ORDER BY col.semanticStatus = 'active' DESC, task.dueDate IS NULL, task.dueDate, task.number
                    LIMIT ?
                    """, arguments: [workspaceID, limit])
        }
    }

    // MARK: Changes since the last visit

    public func changeSummary(since: Date, in workspaceID: Workspace.ID) throws -> ChangeSummary {
        try read { db in
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT
                      COALESCE(SUM(change.fromColumnId IS NULL), 0) AS created,
                      COALESCE(SUM(change.fromColumnId IS NOT NULL AND change.toStatus = 'finished'), 0) AS finished,
                      COALESCE(SUM(change.fromColumnId IS NOT NULL AND change.toStatus <> 'finished'), 0) AS moved
                    FROM taskStatusChange change JOIN task ON task.id = change.taskId
                    WHERE task.workspaceId = ? AND change.occurredAt > ?
                    """, arguments: [workspaceID, since])
            let latest = try Row.fetchAll(
                db,
                sql: """
                    SELECT change.*, task.number AS taskNumber, task.title AS taskTitle
                    FROM taskStatusChange change JOIN task ON task.id = change.taskId
                    WHERE task.workspaceId = ? AND change.occurredAt > ?
                    ORDER BY change.occurredAt DESC, change.rowid DESC LIMIT ?
                    """, arguments: [workspaceID, since, Self.changeDetailLimit])
            return ChangeSummary(
                since: since, created: row?["created"] ?? 0, finished: row?["finished"] ?? 0, moved: row?["moved"] ?? 0,
                details: try latest.map {
                    .status(try TaskStatusChange(row: $0), taskNumber: $0["taskNumber"], taskTitle: $0["taskTitle"])
                })
        }
    }

    /// How many changes the Home lists under the counts.
    static let changeDetailLimit = 8

    /// Timed and all-day blocks, availability, dependencies and open risks: what the Home needs from the
    /// Schedule to name the next commitment and to weigh today's suggestions.
    public func todaySchedule(for workspaceID: Workspace.ID) throws -> ScheduleSnapshot {
        try read { db in try Self.todaySchedule(db, workspaceID) }
    }

    /// The same, again after every change to blocks (commitments, outside events, time reserved for tasks),
    /// dependencies, risks or availability, so the open Home follows them.
    @MainActor
    public func observeTodaySchedule(
        for workspaceID: Workspace.ID, onError: @escaping @MainActor (any Error) -> Void,
        onChange: @escaping @MainActor (ScheduleSnapshot) -> Void
    ) -> ObservationToken {
        let observation = ValueObservation.tracking { db in try Self.todaySchedule(db, workspaceID) }
            .removeDuplicates()
        return ObservationToken(
            observation.start(in: writer, scheduling: .immediate, onError: onError, onChange: onChange))
    }

    private static func todaySchedule(_ db: Database, _ workspaceID: Workspace.ID) throws -> ScheduleSnapshot {
        var snapshot = ScheduleSnapshot()
        snapshot.blocks = try TimeBlock.filter(Column("workspaceId") == workspaceID).fetchAll(db)
        snapshot.dependencies = try TaskDependency.fetchAll(
            db,
            sql: """
                SELECT d.* FROM taskDependency d JOIN task t ON t.id = d.successorId WHERE t.workspaceId = ?
                """, arguments: [workspaceID])
        snapshot.risks = try RiskItem.fetchAll(
            db,
            sql: """
                SELECT r.* FROM risk r JOIN project p ON p.id = r.projectId
                WHERE p.workspaceId = ? AND r.status = 'open'
                """, arguments: [workspaceID])
        snapshot.availability = try availability(db, workspaceID)
        return snapshot
    }

    // MARK: Helpers

    private func insert(_ item: InboxItem, context: ChangeContext) throws {
        try write("inbox.capture") { db in
            try item.insert(db)
            try Self.log(db, context, item.workspaceId, "inboxItem", item.id.description, "inbox.capture")
        }
    }

    private static func inbox(_ db: Database, _ workspaceID: Workspace.ID) throws -> [InboxItem] {
        try InboxItem
            .filter(Column("workspaceId") == workspaceID && Column("state") == InboxItem.State.pending.rawValue)
            .order(Column("createdAt").desc, Column.rowID.desc)
            .fetchAll(db)
    }

    private static func comparable(_ title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
