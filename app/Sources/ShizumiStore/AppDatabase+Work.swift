import Foundation
import GRDB
import ShizumiCore
import ShizumiLocalization

// Writes of the work domain. Each one is a single transaction that also leaves an audit entry.

extension AppDatabase {
    // MARK: Workflows and projects

    /// The workflow shared by tasks without a project and by projects that did not customise theirs.
    public func defaultWorkflow(for workspaceID: Workspace.ID, now: Date) throws -> Workflow {
        try write("workflow.default") { db in try Self.defaultWorkflow(db, workspaceID: workspaceID, now: now) }
    }

    static func defaultWorkflow(_ db: Database, workspaceID: Workspace.ID, now: Date) throws -> Workflow {
        let existing =
            try Workflow
            .filter(Column("workspaceId") == workspaceID && Column("isDefault") == true)
            .fetchOne(db)
        if let existing { return existing }
        let workflow = Workflow(workspaceId: workspaceID, name: L("Fluxo padrão"), isDefault: true, createdAt: now)
        try workflow.insert(db)
        for column in Workflow.standardColumns(for: workflow.id) { try column.insert(db) }
        return workflow
    }

    public func createProject(named name: String, in workspaceID: Workspace.ID, context: ChangeContext) throws
        -> Project
    {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw WorkError.emptyTitle }
        return try write("project.create") { db in
            let workflow = try Self.defaultWorkflow(db, workspaceID: workspaceID, now: context.now)
            let project = Project(workspaceId: workspaceID, name: name, workflowId: workflow.id, createdAt: context.now)
            try project.insert(db)
            try Self.log(db, context, workspaceID, "project", project.id.description, "project.create")
            return project
        }
    }

    // MARK: Tasks

    public func createTask(_ draft: TaskDraft, in workspaceID: Workspace.ID, context: ChangeContext) throws -> TaskItem
    {
        try write("task.create") { db in try Self.createTask(db, draft, in: workspaceID, context: context) }
    }

    static func createTask(
        _ db: Database, _ draft: TaskDraft, in workspaceID: Workspace.ID, context: ChangeContext
    ) throws -> TaskItem {
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw WorkError.emptyTitle }
        let workflowID = try Self.workflowID(db, projectID: draft.projectId, workspaceID: workspaceID, context)
        let columns = try Self.columns(db, of: workflowID)
        guard let column = columns.first(where: { $0.id == draft.columnId }) ?? columns.first else {
            throw WorkError.columnNotFound
        }
        let number = try Int.fetchOne(
            db, sql: "SELECT COALESCE(MAX(number), 0) + 1 FROM task WHERE workspaceId = ?", arguments: [workspaceID]
        )
        var task = TaskItem(
            workspaceId: workspaceID, number: number ?? 1, projectId: draft.projectId, columnId: column.id,
            title: title, details: draft.details, priority: draft.priority, kind: draft.kind,
            tags: Self.normalized(draft.tags), estimateMinutes: draft.estimateMinutes,
            plannedDate: draft.plannedDate, dueDate: draft.dueDate,
            rank: try Self.lastRank(db, in: column.id) + BoardRules.rankStep, origin: draft.origin,
            createdAt: context.now)
        task.enter(column, from: nil, at: context.now)
        try task.insert(db)
        let steps = draft.checklist.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        for (position, text) in steps.enumerated() {
            try ChecklistItem(taskId: task.id, text: text, position: position).insert(db)
        }
        try TaskStatusChange(
            taskId: task.id, from: nil, to: column, cycle: task.cycle, occurredAt: context.now, actor: context.actor
        ).insert(db)
        try Self.log(db, context, workspaceID, "task", task.id.description, "task.create")
        return task
    }

    /// Edits the fields of a task. The column is changed with `moveTasks`, except when a new project
    /// brings a different workflow: then the task lands in the matching stage of that workflow.
    @discardableResult
    public func updateTask(
        _ id: TaskItem.ID, expectedVersion: Int? = nil, context: ChangeContext,
        _ mutate: @Sendable (inout TaskItem) -> Void
    ) throws -> TaskItem {
        try write("task.update") { db in
            guard let old = try TaskItem.fetchOne(db, id: id) else { throw WorkError.taskNotFound }
            if let expectedVersion, old.version != expectedVersion { throw WorkError.versionConflict }

            var new = old
            mutate(&new)
            // Identity, order and lifecycle are owned by the store.
            new.id = old.id
            new.workspaceId = old.workspaceId
            new.number = old.number
            new.columnId = old.columnId
            new.rank = old.rank
            new.cycle = old.cycle
            new.createdAt = old.createdAt
            new.startedAt = old.startedAt
            new.finishedAt = old.finishedAt
            new.originalEstimateMinutes = old.originalEstimateMinutes ?? new.estimateMinutes
            new.title = new.title.trimmingCharacters(in: .whitespacesAndNewlines)
            new.tags = Self.normalized(new.tags)
            new.assignees = Self.normalized(new.assignees)
            new.blockedReason = new.blockedReason.flatMap { $0.isEmpty ? nil : $0 }
            guard !new.title.isEmpty else { throw WorkError.emptyTitle }

            if new.projectId != old.projectId {
                try Self.adoptWorkflow(db, of: &new, context)
            }
            // A deliverable belongs to one project; a task outside it cannot point at it.
            if let deliverable = new.deliverableId,
                new.deliverableId != old.deliverableId || new.projectId != old.projectId
            {
                let owner = try Project.ID.fetchOne(
                    db, sql: "SELECT projectId FROM deliverable WHERE id = ?", arguments: [deliverable])
                if owner == nil || owner != new.projectId { new.deliverableId = nil }
            }
            guard new != old else { return old }

            new.version = old.version + 1
            new.updatedAt = context.now
            try new.update(db)
            let diff = try Self.json(new.changes(from: old))
            try Self.log(db, context, old.workspaceId, "task", id.description, "task.update", diff: diff)
            return new
        }
    }

    /// Moves cards into `columnID`, in the given order, just before `anchor` or at the end.
    /// Returns the next occurrences created by finishing repeating tasks, so an undo can remove them too.
    @discardableResult
    public func moveTasks(
        _ ids: [TaskItem.ID], to columnID: WorkflowColumn.ID, before anchor: TaskItem.ID? = nil, context: ChangeContext
    ) throws -> [TaskItem.ID] {
        try write("task.move") { db in
            var created: [TaskItem.ID] = []
            guard let destination = try WorkflowColumn.fetchOne(db, id: columnID) else {
                throw WorkError.columnNotFound
            }
            let moving = Set(ids)
            var neighbours =
                try TaskItem
                .filter(Column("columnId") == columnID).order(Column("rank")).fetchAll(db)
                .filter { !moving.contains($0.id) }

            // Ranks are fractions; when two neighbours get too close the column is renumbered once.
            if zip(neighbours, neighbours.dropFirst()).contains(where: { $1.rank - $0.rank < 0.001 }) {
                for index in neighbours.indices {
                    neighbours[index].rank = Double(index + 1) * BoardRules.rankStep
                    try neighbours[index].update(db, columns: ["rank"])
                }
            }
            let index = anchor.flatMap { id in neighbours.firstIndex { $0.id == id } } ?? neighbours.count
            let previous = index > 0 ? neighbours[index - 1].rank : nil
            let next = index < neighbours.count ? neighbours[index].rank : nil

            for (offset, id) in ids.enumerated() {
                guard var task = try TaskItem.fetchOne(db, id: id) else { throw WorkError.taskNotFound }
                guard let origin = try WorkflowColumn.fetchOne(db, id: task.columnId) else {
                    throw WorkError.columnNotFound
                }
                guard origin.workflowId == destination.workflowId else { throw WorkError.columnNotInWorkflow }

                task.rank =
                    switch (previous, next) {
                    case (let previous?, let next?):
                        previous + (next - previous) * Double(offset + 1) / Double(ids.count + 1)
                    case (nil, let next?): next - BoardRules.rankStep * Double(ids.count - offset)
                    default: (previous ?? 0) + BoardRules.rankStep * Double(offset + 1)
                    }
                if origin.id != destination.id {
                    task.enter(destination, from: origin.semanticStatus, at: context.now)
                    try TaskStatusChange(
                        taskId: id, from: origin, to: destination, cycle: task.cycle, occurredAt: context.now,
                        actor: context.actor
                    ).insert(db)
                    let diff = try Self.json(["column": [origin.name, destination.name]])
                    try Self.log(db, context, task.workspaceId, "task", id.description, "task.move", diff: diff)
                    if destination.semanticStatus == .finished, let rule = task.recurrence {
                        created.append(try Self.createNextOccurrence(db, of: task, rule: rule, context))
                        // The rule moves on with the new occurrence, so reopening this one never repeats it.
                        task.recurrence = nil
                    }
                }
                task.version += 1
                task.updatedAt = context.now
                try task.update(db)
            }
            return created
        }
    }

    /// The next occurrence of a repeating task: same work, fresh checklist and criteria, dates one period on.
    static func createNextOccurrence(
        _ db: Database, of task: TaskItem, rule: TaskRecurrence, _ context: ChangeContext
    ) throws -> TaskItem.ID {
        // The day it was finished where the person lives, not in UTC.
        var calendar = Calendar(identifier: .gregorian)
        if let zone = try Workspace.fetchOne(db, id: task.workspaceId).flatMap({
            TimeZone(identifier: $0.timeZoneIdentifier)
        }) {
            calendar.timeZone = zone
        }
        let finished = Day(context.now, in: calendar)
        let dates = rule.nextDates(of: task, finished: finished)
        var draft = TaskDraft(title: task.title)
        draft.details = task.details
        draft.projectId = task.projectId
        draft.priority = task.priority
        draft.kind = task.kind
        draft.tags = task.tags
        draft.estimateMinutes = task.estimateMinutes
        draft.plannedDate = dates.planned?.start
        draft.dueDate = dates.due
        draft.origin = .automation
        var next = try createTask(db, draft, in: task.workspaceId, context: context)
        next.deliverableId = task.deliverableId
        next.estimateLowMinutes = task.estimateLowMinutes
        next.estimateHighMinutes = task.estimateHighMinutes
        next.plannedEndDate = task.plannedEndDate == nil ? nil : dates.planned?.end
        next.recurrence = rule
        try next.update(db)
        let checklist = try ChecklistItem.filter(Column("taskId") == task.id).order(Column("position")).fetchAll(db)
        for item in checklist {
            try ChecklistItem(taskId: next.id, text: item.text, position: item.position).insert(db)
        }
        let criteria = try AcceptanceCriterion.filter(Column("taskId") == task.id).order(Column("position")).fetchAll(
            db)
        for item in criteria {
            try AcceptanceCriterion(taskId: next.id, text: item.text, position: item.position).insert(db)
        }
        return next.id
    }

    /// What the person should know before moving a card. Never a refusal.
    public func transitionWarnings(moving id: TaskItem.ID, to columnID: WorkflowColumn.ID) throws
        -> [TransitionWarning]
    {
        try read { db in
            guard let task = try TaskItem.fetchOne(db, id: id) else { throw WorkError.taskNotFound }
            guard let destination = try WorkflowColumn.fetchOne(db, id: columnID) else {
                throw WorkError.columnNotFound
            }
            let origin = try WorkflowColumn.fetchOne(db, id: task.columnId)
            let occupancy =
                try TaskItem
                .filter(Column("columnId") == columnID && Column("id") != id).fetchCount(db)
            let unmet =
                try AcceptanceCriterion
                .filter(Column("taskId") == id && Column("isMet") == false).fetchCount(db)
            let open = try Self.predecessors(db, of: id).filter(\.isOpen).count
            let openChecklist =
                try ChecklistItem
                .filter(Column("taskId") == id && Column("isDone") == false).fetchCount(db)
            return BoardRules.warnings(
                moving: task, from: origin, to: destination, occupancy: occupancy, unmetCriteria: unmet,
                openPredecessors: open, openChecklist: openChecklist)
        }
    }

    public func deleteTasks(_ ids: [TaskItem.ID], context: ChangeContext) throws {
        try write("task.delete") { db in
            for id in ids {
                guard let task = try TaskItem.fetchOne(db, id: id) else { continue }
                try task.delete(db)
                try Self.log(db, context, task.workspaceId, "task", id.description, "task.delete")
            }
        }
    }

    // MARK: Checklist, criteria and dependencies

    /// Replaces the whole checklist. The editor works on a copy and saves it in one step.
    public func setChecklist(_ items: [ChecklistItem], for taskID: TaskItem.ID, context: ChangeContext) throws {
        try write("task.checklist") { db in
            try ChecklistItem.filter(Column("taskId") == taskID).deleteAll(db)
            for (position, var item) in items.enumerated() where !item.text.isEmpty {
                item.taskId = taskID
                item.position = position
                try item.insert(db)
            }
            try Self.touch(db, taskID, context, action: "task.checklist")
        }
    }

    /// An edit that asks something new is logged as `task.criteria.change`: a task closed by GitHub evidence
    /// then gets a proposal to reopen it.
    public func setCriteria(_ items: [AcceptanceCriterion], for taskID: TaskItem.ID, context: ChangeContext) throws {
        try write("task.criteria") { db in
            let old = try AcceptanceCriterion.filter(Column("taskId") == taskID).fetchAll(db)
            try AcceptanceCriterion.filter(Column("taskId") == taskID).deleteAll(db)
            for (position, var item) in items.enumerated() where !item.text.isEmpty {
                item.taskId = taskID
                item.position = position
                try item.insert(db)
            }
            let changed = StatusRules.criteriaChanged(from: old, to: items)
            try Self.touch(db, taskID, context, action: changed ? "task.criteria.change" : "task.criteria")
            if changed { _ = try Self.refreshProposals(db, for: [taskID], context: context, stale: .superseded) }
        }
    }

    /// Appends a decision. Blank text is refused: an empty line in a minute book says nothing.
    public func addDecision(_ text: String, to taskID: TaskItem.ID, context: ChangeContext) throws {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw WorkError.emptyTitle }
        try write("task.decision") { db in
            try TaskDecision(taskId: taskID, text: text, decidedAt: context.now, actor: context.actor).insert(db)
            try Self.touch(db, taskID, context, action: "task.decision")
        }
    }

    /// Attaches a file by bookmark. The original is never copied, moved or changed.
    @discardableResult
    public func attach(fileAt url: URL, to taskID: TaskItem.ID, context: ChangeContext) throws -> TaskAttachment {
        let attachment = TaskAttachment(
            taskId: taskID, name: url.lastPathComponent, bookmark: try Self.bookmark(of: url), originPath: url.path,
            addedAt: context.now)
        try write("task.attachment.add") { db in
            try attachment.insert(db)
            try Self.touch(db, taskID, context, action: "task.attachment.add")
        }
        return attachment
    }

    public func removeAttachment(_ id: TaskAttachment.ID, context: ChangeContext) throws {
        try write("task.attachment.remove") { db in
            guard let attachment = try TaskAttachment.fetchOne(db, id: id) else { return }
            try attachment.delete(db)
            try Self.touch(db, attachment.taskId, context, action: "task.attachment.remove")
        }
    }

    /// Runs `body` with the attached file, through its bookmark. Nil when the file can no longer be reached.
    public func withAttachment<T>(_ attachment: TaskAttachment, _ body: (URL) throws -> T) rethrows -> T? {
        var stale = false
        guard
            let url =
                (try? URL(
                    resolvingBookmarkData: attachment.bookmark, options: .withSecurityScope, bookmarkDataIsStale: &stale
                ))
                ?? (try? URL(resolvingBookmarkData: attachment.bookmark, bookmarkDataIsStale: &stale))
        else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try body(url)
    }

    public func addDependency(_ dependency: TaskDependency, context: ChangeContext) throws {
        try write("task.dependency.add") { db in
            let existing = try TaskDependency.fetchAll(db)
            try DependencyGraph.validate(adding: dependency, to: existing)
            try dependency.insert(db)
            try Self.touch(db, dependency.successorId, context, action: "task.dependency.add")
        }
    }

    public func removeDependency(_ dependency: TaskDependency, context: ChangeContext) throws {
        try write("task.dependency.remove") { db in
            try TaskDependency
                .filter(
                    Column("predecessorId") == dependency.predecessorId
                        && Column("successorId") == dependency.successorId
                )
                .deleteAll(db)
            try Self.touch(db, dependency.successorId, context, action: "task.dependency.remove")
        }
    }

    // MARK: Undo (compensation, never a rewind)

    /// Captures the tasks as they are now. IDs that do not exist are recorded as absent.
    public func undoState(for ids: [TaskItem.ID]) throws -> TaskUndoState {
        try read { db in
            var state = TaskUndoState()
            for id in ids {
                guard let task = try TaskItem.fetchOne(db, id: id) else {
                    state.absent.append(id)
                    continue
                }
                state.present.append(
                    TaskSnapshot(
                        task: task,
                        criteria: try AcceptanceCriterion.filter(Column("taskId") == id).order(Column("position"))
                            .fetchAll(db),
                        checklist: try ChecklistItem.filter(Column("taskId") == id).order(Column("position"))
                            .fetchAll(db),
                        dependencies:
                            try TaskDependency
                            .filter(Column("predecessorId") == id || Column("successorId") == id).fetchAll(db),
                        decisions: try TaskDecision.filter(Column("taskId") == id).order(Column("decidedAt"))
                            .fetchAll(db),
                        attachments: try TaskAttachment.filter(Column("taskId") == id).order(Column("addedAt"))
                            .fetchAll(db)))
            }
            return state
        }
    }

    /// Brings the tasks back to `state` with new writes. Refuses when a task changed after `versions`
    /// were read, so an undo never overwrites work done in between.
    public func restore(_ state: TaskUndoState, expecting versions: [TaskItem.ID: Int], context: ChangeContext) throws {
        try write("task.restore") { db in
            for id in state.absent {
                guard let current = try TaskItem.fetchOne(db, id: id) else { continue }
                if let expected = versions[id], current.version != expected { throw WorkError.versionConflict }
                try current.delete(db)
                try Self.log(db, context, current.workspaceId, "task", id.description, "task.delete")
            }
            for snapshot in state.present {
                var task = snapshot.task
                let id = task.id
                let current = try TaskItem.fetchOne(db, id: id)
                if let current, let expected = versions[id], current.version != expected {
                    throw WorkError.versionConflict
                }
                guard let column = try WorkflowColumn.fetchOne(db, id: task.columnId) else {
                    throw WorkError.columnNotFound
                }
                task.version = (current?.version ?? task.version) + 1
                task.updatedAt = context.now
                try task.save(db)

                if current?.columnId != column.id {
                    let origin = try current.flatMap { try WorkflowColumn.fetchOne(db, id: $0.columnId) }
                    try TaskStatusChange(
                        taskId: id, from: origin, to: column, cycle: task.cycle, occurredAt: context.now,
                        actor: context.actor
                    ).insert(db)
                }
                try AcceptanceCriterion.filter(Column("taskId") == id).deleteAll(db)
                try ChecklistItem.filter(Column("taskId") == id).deleteAll(db)
                try TaskDecision.filter(Column("taskId") == id).deleteAll(db)
                try TaskAttachment.filter(Column("taskId") == id).deleteAll(db)
                for item in snapshot.criteria { try item.insert(db) }
                for item in snapshot.checklist { try item.insert(db) }
                for item in snapshot.decisions { try item.insert(db) }
                for item in snapshot.attachments { try item.insert(db) }
                // Edges are restored from this task's side only.
                try TaskDependency.filter(Column("predecessorId") == id || Column("successorId") == id).deleteAll(db)
                for edge in snapshot.dependencies {
                    let other = edge.predecessorId == id ? edge.successorId : edge.predecessorId
                    if try TaskItem.exists(db, id: other) { try edge.insert(db, onConflict: .ignore) }
                }
                try Self.log(db, context, task.workspaceId, "task", id.description, "task.restore")
            }
        }
    }

    // MARK: Saved views

    public func save(_ view: SavedView) throws {
        try write("savedView.save") { db in try view.save(db) }
    }

    public func deleteSavedView(_ id: SavedView.ID) throws {
        try write("savedView.delete") { db in _ = try SavedView.deleteOne(db, id: id) }
    }
}

// MARK: - Shared pieces

extension AppDatabase {
    static func columns(_ db: Database, of workflowID: Workflow.ID) throws -> [WorkflowColumn] {
        try WorkflowColumn.filter(Column("workflowId") == workflowID).order(Column("position")).fetchAll(db)
    }

    static func workflowID(
        _ db: Database, projectID: Project.ID?, workspaceID: Workspace.ID, _ context: ChangeContext
    ) throws -> Workflow.ID {
        guard let projectID else {
            return try defaultWorkflow(db, workspaceID: workspaceID, now: context.now).id
        }
        guard let project = try Project.fetchOne(db, id: projectID) else { throw WorkError.projectNotFound }
        return project.workflowId
    }

    static func lastRank(_ db: Database, in columnID: WorkflowColumn.ID) throws -> Double {
        try Double.fetchOne(
            db, sql: "SELECT COALESCE(MAX(rank), 0) FROM task WHERE columnId = ?", arguments: [columnID]) ?? 0
    }

    /// After a change of project: keeps the column when the workflow is the same, otherwise lands in
    /// the first column of the new workflow with the same stage.
    static func adoptWorkflow(_ db: Database, of task: inout TaskItem, _ context: ChangeContext) throws {
        let workflowID = try workflowID(db, projectID: task.projectId, workspaceID: task.workspaceId, context)
        guard let origin = try WorkflowColumn.fetchOne(db, id: task.columnId) else { throw WorkError.columnNotFound }
        guard origin.workflowId != workflowID else { return }
        let candidates = try columns(db, of: workflowID)
        guard let destination = candidates.first(where: { $0.bucket == origin.bucket }) ?? candidates.first else {
            throw WorkError.columnNotFound
        }
        task.enter(destination, from: origin.semanticStatus, at: context.now)
        task.rank = try lastRank(db, in: destination.id) + BoardRules.rankStep
        try TaskStatusChange(
            taskId: task.id, from: origin, to: destination, cycle: task.cycle, occurredAt: context.now,
            actor: context.actor
        ).insert(db)
    }

    static func predecessors(_ db: Database, of id: TaskItem.ID) throws -> [TaskLink] {
        try TaskLink.fetchAll(
            db,
            sql: """
                SELECT task.id, task.number, task.title, workflowColumn.semanticStatus, task.projectId,
                    (SELECT name FROM project WHERE project.id = task.projectId) AS projectName
                FROM taskDependency
                JOIN task ON task.id = taskDependency.predecessorId
                JOIN workflowColumn ON workflowColumn.id = task.columnId
                WHERE taskDependency.successorId = ?
                ORDER BY task.number
                """, arguments: [id])
    }

    /// Bumps the version of a task whose checklist, criteria or dependencies changed.
    static func touch(_ db: Database, _ id: TaskItem.ID, _ context: ChangeContext, action: String) throws {
        guard var task = try TaskItem.fetchOne(db, id: id) else { throw WorkError.taskNotFound }
        task.version += 1
        task.updatedAt = context.now
        try task.update(db, columns: ["version", "updatedAt"])
        try log(db, context, task.workspaceId, "task", id.description, action)
    }

    static func log(
        _ db: Database, _ context: ChangeContext, _ workspaceID: Workspace.ID, _ entityType: String,
        _ entityID: String, _ action: String, diff: String? = nil, policyVersion: Int? = nil
    ) throws {
        try ActionLogEntry(
            workspaceId: workspaceID, occurredAt: context.now, actor: context.actor, source: context.source,
            entityType: entityType, entityId: entityID, action: action, diff: diff, policyVersion: policyVersion
        ).insert(db)
    }

    static func json(_ value: [String: [String?]]) throws -> String? {
        guard !value.isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(data: try encoder.encode(value), encoding: .utf8)
    }

    /// Trimmed, without blanks or repeats, in the order given.
    static func normalized(_ tags: [String]) -> [String] {
        var seen: Set<String> = []
        return tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }
}
