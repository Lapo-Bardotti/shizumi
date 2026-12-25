import Foundation
import GRDB
import ShizumiCore

/// Keeps a database observation alive. Release it to stop receiving changes.
public final class ObservationToken {
    private let cancellable: AnyDatabaseCancellable

    init(_ cancellable: AnyDatabaseCancellable) {
        self.cancellable = cancellable
    }
}

// Reads of the work domain.

extension AppDatabase {
    public func activities(_ query: ActivitiesQuery) throws -> ActivitiesSnapshot {
        try read { db in try Self.activities(db, query) }
    }

    /// Calls `onChange` right away with the current content and again after every relevant write.
    @MainActor
    public func observeActivities(
        _ query: ActivitiesQuery, onError: @escaping @MainActor (any Error) -> Void,
        onChange: @escaping @MainActor (ActivitiesSnapshot) -> Void
    ) -> ObservationToken {
        let observation = ValueObservation.tracking { db in try Self.activities(db, query) }.removeDuplicates()
        return ObservationToken(
            observation.start(in: writer, scheduling: .immediate, onError: onError, onChange: onChange))
    }

    public func taskDetail(_ id: TaskItem.ID) throws -> TaskDetail? {
        try read { db in try Self.taskDetail(db, id) }
    }

    @MainActor
    public func observeTask(
        _ id: TaskItem.ID, onError: @escaping @MainActor (any Error) -> Void,
        onChange: @escaping @MainActor (TaskDetail?) -> Void
    ) -> ObservationToken {
        let observation = ValueObservation.tracking { db in try Self.taskDetail(db, id) }.removeDuplicates()
        return ObservationToken(
            observation.start(in: writer, scheduling: .immediate, onError: onError, onChange: onChange))
    }

    /// Tasks that `id` could depend on: same workspace, not itself, matching the text.
    public func dependencyCandidates(for id: TaskItem.ID, matching text: String, limit: Int = 20) throws -> [TaskLink] {
        try read { db in
            var conditions = SQLConditions()
            conditions.add("task.id <> ?", [id])
            conditions.add("task.workspaceId = (SELECT workspaceId FROM task WHERE id = ?)", [id])
            conditions.addText(text)
            return try TaskLink.fetchAll(
                db,
                sql: """
                    SELECT task.id, task.number, task.title, col.semanticStatus, task.projectId,
                    (SELECT name FROM project WHERE project.id = task.projectId) AS projectName
                    FROM task JOIN workflowColumn col ON col.id = task.columnId
                    WHERE \(conditions.sql) ORDER BY task.number DESC LIMIT \(limit)
                    """, arguments: conditions.arguments)
        }
    }

    /// Cards per column of a workflow, whatever the filters on screen. The workflow editor needs it
    /// to know which removed columns must hand their cards to another one.
    public func cardCounts(in workflowID: Workflow.ID) throws -> [WorkflowColumn.ID: Int] {
        try read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT task.columnId AS id, COUNT(*) AS total
                    FROM task JOIN workflowColumn col ON col.id = task.columnId
                    WHERE col.workflowId = ? GROUP BY 1
                    """, arguments: [workflowID])
            return Dictionary(uniqueKeysWithValues: rows.map { ($0["id"] as WorkflowColumn.ID, $0["total"] as Int) })
        }
    }

    // MARK: Queries

    /// `rowDetails: false` leaves out what only the list and the board show: the bucket counts and the
    /// checklist, criteria and dependency counts of each row (zero). The schedule reads it that way.
    static func activities(_ db: Database, _ query: ActivitiesQuery, rowDetails: Bool = true) throws
        -> ActivitiesSnapshot
    {
        var snapshot = ActivitiesSnapshot()
        let workspace = Column("workspaceId") == query.workspaceID
        snapshot.projects = try Project.filter(workspace).order(
            Column("name").collating(.localizedCaseInsensitiveCompare)
        )
        .fetchAll(db)
        snapshot.workflows = try Workflow.filter(workspace).order(Column("createdAt")).fetchAll(db)
        snapshot.columns = try WorkflowColumn.fetchAll(
            db,
            sql: """
                SELECT workflowColumn.* FROM workflowColumn
                JOIN workflow ON workflow.id = workflowColumn.workflowId
                WHERE workflow.workspaceId = ? ORDER BY workflow.createdAt, workflowColumn.position
                """, arguments: [query.workspaceID])
        snapshot.savedViews = try SavedView.filter(workspace).order(Column("position"), Column("createdAt")).fetchAll(
            db)
        let rowStats =
            rowDetails
            ? """
            (SELECT COUNT(*) FROM checklistItem c WHERE c.taskId = task.id) AS checklistTotal,
            (SELECT COUNT(*) FROM checklistItem c WHERE c.taskId = task.id AND c.isDone) AS checklistDone,
            (SELECT COUNT(*) FROM acceptanceCriterion a WHERE a.taskId = task.id AND NOT a.isMet)
                AS unmetCriteria,
            \(SQLConditions.openPredecessors) AS openPredecessors,
            (SELECT COUNT(*) FROM taskDependency d WHERE d.successorId = task.id OR d.predecessorId = task.id)
                AS dependencyCount
            """
            : "0 AS checklistTotal, 0 AS checklistDone, 0 AS unmetCriteria, 0 AS openPredecessors, 0 AS dependencyCount"
        var conditions = SQLConditions()
        conditions.add("task.workspaceId = ?", [query.workspaceID])
        conditions.add(query.filter, today: query.today, endOfWeek: query.endOfWeek)
        snapshot.rows = try TaskRow.fetchAll(
            db,
            sql: """
                SELECT task.*, \(rowStats)
                FROM task
                JOIN workflowColumn col ON col.id = task.columnId
                LEFT JOIN project ON project.id = task.projectId
                WHERE \(conditions.sql)
                ORDER BY \(orderClause(query.sort))
                """, arguments: conditions.arguments)
        // The tag filter is offered on both screens.
        snapshot.tags = try String.fetchAll(
            db,
            sql: """
                SELECT DISTINCT json_each.value FROM task, json_each(task.tags)
                WHERE task.workspaceId = ? ORDER BY 1 COLLATE NOCASE
                """, arguments: [query.workspaceID])
        guard rowDetails else { return snapshot }

        var scope = SQLConditions()
        scope.add("task.workspaceId = ?", [query.workspaceID])
        scope.addProjects(query.filter.scope)
        let counts = try Row.fetchAll(
            db,
            sql: """
                SELECT col.semanticStatus AS status, col.isReviewStage AS review, COUNT(*) AS total
                FROM task JOIN workflowColumn col ON col.id = task.columnId
                WHERE \(scope.sql) GROUP BY 1, 2
                """, arguments: scope.arguments)
        for row in counts {
            let column = WorkflowColumn(
                workflowId: Workflow.ID(), name: "", position: 0, semanticStatus: row["status"],
                isReviewStage: row["review"])
            snapshot.summary.counts[column.bucket, default: 0] += row["total"]
        }

        return snapshot
    }

    static func orderClause(_ sort: TaskSort) -> String {
        let direction = sort.ascending ? "ASC" : "DESC"
        // Missing values always go last, whatever the direction.
        let fields =
            switch sort.field {
            case .manual: "col.position \(direction), task.rank \(direction)"
            case .number: "task.number \(direction)"
            case .title: "task.title COLLATE NOCASE \(direction)"
            case .project: "project.name IS NULL, project.name COLLATE NOCASE \(direction)"
            case .status: "col.position \(direction)"
            case .priority: "task.priority IS NULL, task.priority \(direction)"
            case .dueDate: "task.dueDate IS NULL, task.dueDate \(direction)"
            }
        return fields + ", task.number ASC"
    }

    static func taskDetail(_ db: Database, _ id: TaskItem.ID) throws -> TaskDetail? {
        guard let task = try TaskItem.fetchOne(db, id: id) else { return nil }
        let owned = Column("taskId") == id
        return TaskDetail(
            task: task,
            criteria: try AcceptanceCriterion.filter(owned).order(Column("position")).fetchAll(db),
            checklist: try ChecklistItem.filter(owned).order(Column("position")).fetchAll(db),
            predecessors: try predecessors(db, of: id),
            successors: try TaskLink.fetchAll(
                db,
                sql: """
                    SELECT task.id, task.number, task.title, workflowColumn.semanticStatus, task.projectId,
                    (SELECT name FROM project WHERE project.id = task.projectId) AS projectName
                    FROM taskDependency
                    JOIN task ON task.id = taskDependency.successorId
                    JOIN workflowColumn ON workflowColumn.id = task.columnId
                    WHERE taskDependency.predecessorId = ? ORDER BY task.number
                    """, arguments: [id]),
            // Newest first; the row order breaks ties between changes made in the same instant.
            history: try TaskStatusChange.filter(owned).order(Column("occurredAt").desc, Column.rowID.desc)
                .fetchAll(db),
            log:
                try ActionLogEntry
                .filter(Column("entityType") == "task" && Column("entityId") == id.description)
                .order(Column("occurredAt").desc, Column.rowID.desc).limit(50).fetchAll(db),
            timeEntries: try TimeEntry.filter(owned).order(Column("day").desc, Column.rowID.desc).fetchAll(db),
            deliverables: try task.projectId.map { project in
                try Deliverable.filter(Column("projectId") == project).order(Column("position"), Column("createdAt"))
                    .fetchAll(db)
            } ?? [],
            decisions: try TaskDecision.filter(owned).order(Column("decidedAt"), Column.rowID).fetchAll(db),
            attachments: try TaskAttachment.filter(owned).order(Column("addedAt"), Column.rowID).fetchAll(db))
    }
}

/// Builds a WHERE clause from optional filters, always with bound arguments.
struct SQLConditions {
    private(set) var clauses: [String] = []
    private(set) var arguments = StatementArguments()

    var sql: String { clauses.isEmpty ? "1" : clauses.joined(separator: " AND ") }

    static let openPredecessors = """
        (SELECT COUNT(*) FROM taskDependency d
            JOIN task p ON p.id = d.predecessorId
            JOIN workflowColumn pc ON pc.id = p.columnId
            WHERE d.successorId = task.id AND pc.semanticStatus IN ('notStarted', 'active'))
        """

    mutating func add(_ clause: String, _ values: [(any DatabaseValueConvertible)?] = []) {
        clauses.append("(\(clause))")
        arguments += StatementArguments(values)
    }

    private func placeholders(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ", ")
    }

    mutating func addProjects(_ filter: TaskFilter) {
        guard filter.hasProjectScope else { return }
        var parts: [String] = []
        if !filter.projectIDs.isEmpty { parts.append("task.projectId IN (\(placeholders(filter.projectIDs.count)))") }
        if filter.includesTasksWithoutProject { parts.append("task.projectId IS NULL") }
        add(parts.joined(separator: " OR "), Array(filter.projectIDs))
    }

    mutating func addText(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        // "#12" or "12" also finds the task by its number.
        let number = Int(text.hasPrefix("#") ? String(text.dropFirst()) : text)
        guard let pattern = FTS5Pattern(matchingAllPrefixesIn: text) else {
            add("task.number = ?", [number ?? -1])
            return
        }
        add(
            "task.rowid IN (SELECT rowid FROM taskSearch WHERE taskSearch MATCH ?) OR task.number = ?",
            [pattern, number ?? -1])
    }

    mutating func add(_ filter: TaskFilter, today: Day, endOfWeek: Day) {
        addProjects(filter)

        if !filter.buckets.isEmpty {
            let parts = filter.buckets.map { bucket in
                switch bucket {
                case .pending: "col.semanticStatus = 'notStarted'"
                case .inProgress: "(col.semanticStatus = 'active' AND NOT col.isReviewStage)"
                case .inReview: "(col.semanticStatus = 'active' AND col.isReviewStage)"
                case .done: "col.semanticStatus = 'finished'"
                case .canceled: "col.semanticStatus = 'canceled'"
                }
            }
            add(parts.sorted().joined(separator: " OR "))
        }

        if !filter.priorities.isEmpty || filter.includesTasksWithoutPriority {
            var parts: [String] = []
            if !filter.priorities.isEmpty {
                parts.append("task.priority IN (\(placeholders(filter.priorities.count)))")
            }
            if filter.includesTasksWithoutPriority { parts.append("task.priority IS NULL") }
            add(parts.joined(separator: " OR "), filter.priorities.map(\.rawValue))
        }

        switch filter.due {
        case .today: add("task.dueDate = ?", [today])
        case .thisWeek: add("task.dueDate BETWEEN ? AND ?", [today, endOfWeek])
        case .overdue: add("task.dueDate < ? AND col.semanticStatus IN ('notStarted', 'active')", [today])
        case .noDate: add("task.dueDate IS NULL")
        case nil: break
        }

        if !filter.tags.isEmpty {
            add(
                "EXISTS (SELECT 1 FROM json_each(task.tags) WHERE json_each.value IN (\(placeholders(filter.tags.count))))",
                Array(filter.tags))
        }
        if filter.blockedOnly {
            add("task.blockedReason IS NOT NULL OR \(Self.openPredecessors) > 0")
        }
        if filter.withDependenciesOnly {
            add("EXISTS (SELECT 1 FROM taskDependency d WHERE d.successorId = task.id OR d.predecessorId = task.id)")
        }
        addText(filter.text)
    }
}
