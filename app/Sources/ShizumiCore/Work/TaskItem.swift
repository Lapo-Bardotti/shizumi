import Foundation
import ShizumiLocalization

/// One unit of work. Only the title is required; everything else is filled in when known.
public struct TaskItem: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<TaskItem>

    /// Task priority.
    public enum Priority: Int, Codable, Sendable, CaseIterable, Comparable {
        case p1 = 1
        case p2, p3, p4

        public static func < (lhs: Priority, rhs: Priority) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public enum Kind: String, Codable, Sendable, CaseIterable {
        case feature, bug, research, study, review, maintenance, administrative, other
    }

    /// How well the work is proven. Independent of the column the task sits in.
    public enum EvidenceState: String, Codable, Sendable, CaseIterable {
        case none, partial, verifiable, accepted, rejected
    }

    public enum Origin: String, Codable, Sendable {
        case manual, inbox, assistant, github, automation
    }

    public var id: ID
    public var workspaceId: Workspace.ID
    /// Short number shown as `#12`. Never reused and never changes when the task moves between projects.
    public var number: Int
    public var projectId: Project.ID?
    /// The deliverable of the project this task works towards, when it has one.
    public var deliverableId: Deliverable.ID?
    public var columnId: WorkflowColumn.ID
    public var title: String
    public var details: String
    public var priority: Priority?
    public var kind: Kind?
    public var tags: [String]
    /// Who is doing it, by name. Empty means the person using the app.
    public var assignees: [String]
    /// The likely effort. Always a hypothesis, never a measurement.
    public var estimateMinutes: Int?
    /// Optional lower and upper bounds of the same hypothesis.
    public var estimateLowMinutes: Int?
    public var estimateHighMinutes: Int?
    /// The likely effort as first written. Owned by the store and never revised, so forecasts learn
    /// from what was really expected instead of from hindsight.
    public var originalEstimateMinutes: Int?
    /// When the person intends to start working on it. An estimate, free to move.
    public var plannedDate: Day?
    /// Last planned day, inclusive. Without it the task is a point in time, not a bar.
    public var plannedEndDate: Day?
    /// Planned dates the person committed to. Replanning leaves them alone.
    public var isPlanFixed: Bool
    /// A commitment made to someone. Never moved without explicit confirmation.
    public var dueDate: Day?
    /// Order inside the column. Fractional so a card can be dropped between two others.
    public var rank: Double
    public var evidenceState: EvidenceState
    public var origin: Origin
    /// Non-nil means blocked, and says why (blocked is a property, not a column).
    public var blockedReason: String?
    /// Grows on every change, including changes to its checklist, criteria and dependencies.
    public var version: Int
    public var createdAt: Date
    public var updatedAt: Date
    public var startedAt: Date?
    public var finishedAt: Date?
    /// Starts at 1 and grows each time a finished task is reopened.
    public var cycle: Int
    /// Set on the open occurrence of a repeating task. Finishing it creates the next one.
    public var recurrence: TaskRecurrence?

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, number: Int, projectId: Project.ID? = nil,
        deliverableId: Deliverable.ID? = nil, columnId: WorkflowColumn.ID, title: String, details: String = "",
        priority: Priority? = nil,
        kind: Kind? = nil, tags: [String] = [], assignees: [String] = [], estimateMinutes: Int? = nil,
        estimateLowMinutes: Int? = nil,
        estimateHighMinutes: Int? = nil, plannedDate: Day? = nil, plannedEndDate: Day? = nil,
        isPlanFixed: Bool = false, dueDate: Day? = nil, rank: Double = 0, evidenceState: EvidenceState = .none,
        origin: Origin = .manual,
        blockedReason: String? = nil, version: Int = 1, createdAt: Date, updatedAt: Date? = nil,
        startedAt: Date? = nil, finishedAt: Date? = nil, cycle: Int = 1, originalEstimateMinutes: Int? = nil,
        recurrence: TaskRecurrence? = nil
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.number = number
        self.projectId = projectId
        self.deliverableId = deliverableId
        self.columnId = columnId
        self.title = title
        self.details = details
        self.priority = priority
        self.kind = kind
        self.tags = tags
        self.assignees = assignees
        self.estimateMinutes = estimateMinutes
        self.estimateLowMinutes = estimateLowMinutes
        self.estimateHighMinutes = estimateHighMinutes
        self.originalEstimateMinutes = originalEstimateMinutes ?? estimateMinutes
        self.plannedDate = plannedDate
        self.plannedEndDate = plannedEndDate
        self.isPlanFixed = isPlanFixed
        self.dueDate = dueDate
        self.rank = rank
        self.evidenceState = evidenceState
        self.origin = origin
        self.blockedReason = blockedReason
        self.version = version
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.cycle = cycle
        self.recurrence = recurrence
    }

    public var isBlocked: Bool { blockedReason != nil }

    /// Applies the lifecycle effects of landing in `column` coming from a column with status `previous`.
    public mutating func enter(_ column: WorkflowColumn, from previous: SemanticStatus?, at date: Date) {
        columnId = column.id
        guard previous != column.semanticStatus else { return }
        // Leaving "finished" reopens the task: a new cycle starts and the old dates stay in the history.
        if previous == .finished {
            cycle += 1
            finishedAt = nil
        }
        switch column.semanticStatus {
        case .active:
            if startedAt == nil || previous == .finished { startedAt = date }
        case .finished:
            finishedAt = date
        case .notStarted, .canceled:
            break
        }
    }

    /// Field-level difference for the audit log: field name to old and new value as text.
    public func changes(from old: TaskItem) -> [String: [String?]] {
        var result: [String: [String?]] = [:]
        func note<T: Equatable>(_ name: String, _ keyPath: KeyPath<TaskItem, T>, _ text: (T) -> String?) {
            if old[keyPath: keyPath] != self[keyPath: keyPath] {
                result[name] = [text(old[keyPath: keyPath]), text(self[keyPath: keyPath])]
            }
        }
        note("title", \.title) { $0 }
        // Long text is logged as changed, not copied, so the log stays small.
        note("details", \.details) { _ in "…" }
        note("projectId", \.projectId) { $0?.description }
        note("deliverableId", \.deliverableId) { $0?.description }
        note("columnId", \.columnId) { $0.description }
        note("priority", \.priority) { $0.map { "P\($0.rawValue)" } }
        note("kind", \.kind) { $0?.rawValue }
        note("tags", \.tags) { $0.joined(separator: ",") }
        note("assignees", \.assignees) { $0.joined(separator: ",") }
        note("estimateMinutes", \.estimateMinutes) { $0.map(String.init) }
        note("estimateLowMinutes", \.estimateLowMinutes) { $0.map(String.init) }
        note("estimateHighMinutes", \.estimateHighMinutes) { $0.map(String.init) }
        note("plannedDate", \.plannedDate) { $0?.iso }
        note("plannedEndDate", \.plannedEndDate) { $0?.iso }
        note("isPlanFixed", \.isPlanFixed) { $0 ? "true" : "false" }
        note("dueDate", \.dueDate) { $0?.iso }
        note("evidenceState", \.evidenceState) { $0.rawValue }
        note("blockedReason", \.blockedReason) { $0 }
        note("recurrence", \.recurrence) { $0.map { "\($0.cadence)" } }
        return result
    }
}

public struct AcceptanceCriterion: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<AcceptanceCriterion>

    public var id: ID
    public var taskId: TaskItem.ID
    public var text: String
    public var isMet: Bool
    public var position: Int

    public init(id: ID = ID(), taskId: TaskItem.ID, text: String, isMet: Bool = false, position: Int) {
        self.id = id
        self.taskId = taskId
        self.text = text
        self.isMet = isMet
        self.position = position
    }
}

public struct ChecklistItem: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<ChecklistItem>

    public var id: ID
    public var taskId: TaskItem.ID
    public var text: String
    public var isDone: Bool
    public var position: Int

    public init(id: ID = ID(), taskId: TaskItem.ID, text: String, isDone: Bool = false, position: Int) {
        self.id = id
        self.taskId = taskId
        self.text = text
        self.isDone = isDone
        self.position = position
    }
}

/// A decision taken about the task, with when and by whom. Append-only, like a minute book.
public struct TaskDecision: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<TaskDecision>

    public var id: ID
    public var taskId: TaskItem.ID
    public var text: String
    public var decidedAt: Date
    public var actor: ActionLogEntry.Actor

    public init(id: ID = ID(), taskId: TaskItem.ID, text: String, decidedAt: Date, actor: ActionLogEntry.Actor = .user)
    {
        self.id = id
        self.taskId = taskId
        self.text = text
        self.decidedAt = decidedAt
        self.actor = actor
    }
}

/// A file attached to a task. The original stays where it is; the app keeps a bookmark to reach it.
public struct TaskAttachment: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<TaskAttachment>

    public var id: ID
    public var taskId: TaskItem.ID
    public var name: String
    public var bookmark: Data
    /// Where it was when attached, to show. Never used to open it.
    public var originPath: String
    public var addedAt: Date

    public init(
        id: ID = ID(), taskId: TaskItem.ID, name: String, bookmark: Data, originPath: String, addedAt: Date
    ) {
        self.id = id
        self.taskId = taskId
        self.name = name
        self.bookmark = bookmark
        self.originPath = originPath
        self.addedAt = addedAt
    }
}

/// One entry of the status history. Append-only: an undo adds a new entry, it never erases one.
public struct TaskStatusChange: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<TaskStatusChange>

    public var id: ID
    public var taskId: TaskItem.ID
    public var fromColumnId: WorkflowColumn.ID?
    public var toColumnId: WorkflowColumn.ID
    /// Column names and statuses are copied so the history survives renames and deleted columns.
    public var fromColumnName: String?
    public var toColumnName: String
    public var fromStatus: SemanticStatus?
    public var toStatus: SemanticStatus
    public var cycle: Int
    public var occurredAt: Date
    public var actor: ActionLogEntry.Actor

    public init(
        id: ID = ID(), taskId: TaskItem.ID, from: WorkflowColumn?, to: WorkflowColumn, cycle: Int, occurredAt: Date,
        actor: ActionLogEntry.Actor
    ) {
        self.id = id
        self.taskId = taskId
        fromColumnId = from?.id
        toColumnId = to.id
        fromColumnName = from?.name
        toColumnName = to.name
        fromStatus = from?.semanticStatus
        toStatus = to.semanticStatus
        self.cycle = cycle
        self.occurredAt = occurredAt
        self.actor = actor
    }
}
