import Foundation

/// Who is making a change, from where, and when. Passed to every write so the audit log is complete.
public struct ChangeContext: Sendable {
    public var now: Date
    public var actor: ActionLogEntry.Actor
    /// Screen or integration that originated the change: "activities", "undo", "assistant".
    public var source: String

    public init(now: Date, actor: ActionLogEntry.Actor = .user, source: String) {
        self.now = now
        self.actor = actor
        self.source = source
    }
}

public enum WorkError: Error, Equatable, Sendable {
    case emptyTitle
    case taskNotFound
    case projectNotFound
    case columnNotFound
    /// The destination column belongs to another workflow than the task's project.
    case columnNotInWorkflow
    /// The record changed since it was read. The caller decides whether to reload or give up.
    case versionConflict
}

/// What is needed to create a task. Only the title is required.
public struct TaskDraft: Equatable, Sendable {
    public var title: String
    public var details = ""
    public var projectId: Project.ID?
    /// Nil puts the task in the first column of its workflow.
    public var columnId: WorkflowColumn.ID?
    public var priority: TaskItem.Priority?
    public var kind: TaskItem.Kind?
    public var tags: [String] = []
    public var estimateMinutes: Int?
    public var plannedDate: Day?
    public var dueDate: Day?
    public var origin: TaskItem.Origin = .manual
    /// Items the task starts with; triage puts the next step here.
    public var checklist: [String] = []

    public init(title: String = "") {
        self.title = title
    }
}

/// A task as shown in the list and on the board, with the counts its row needs.
public struct TaskRow: Identifiable, Equatable, Sendable {
    public var task: TaskItem
    public var checklistDone: Int
    public var checklistTotal: Int
    public var unmetCriteria: Int
    /// Tasks it depends on that are not finished or canceled.
    public var openPredecessors: Int
    public var dependencyCount: Int

    public init(
        task: TaskItem, checklistDone: Int = 0, checklistTotal: Int = 0, unmetCriteria: Int = 0,
        openPredecessors: Int = 0, dependencyCount: Int = 0
    ) {
        self.task = task
        self.checklistDone = checklistDone
        self.checklistTotal = checklistTotal
        self.unmetCriteria = unmetCriteria
        self.openPredecessors = openPredecessors
        self.dependencyCount = dependencyCount
    }

    public var id: TaskItem.ID { task.id }
}

public struct ActivitiesQuery: Equatable, Sendable {
    public var workspaceID: Workspace.ID
    public var filter: TaskFilter
    public var sort: TaskSort
    /// The due-date filters are relative to these two days, supplied by the caller's calendar.
    public var today: Day
    public var endOfWeek: Day

    public init(workspaceID: Workspace.ID, filter: TaskFilter, sort: TaskSort, today: Day, endOfWeek: Day) {
        self.workspaceID = workspaceID
        self.filter = filter
        self.sort = sort
        self.today = today
        self.endOfWeek = endOfWeek
    }
}

/// Everything the Activities screen shows, read in one transaction so the parts always agree.
public struct ActivitiesSnapshot: Equatable, Sendable {
    public var rows: [TaskRow] = []
    /// Counted over the project scope only, before the status filter.
    public var summary = TaskSummary()
    public var projects: [Project] = []
    public var workflows: [Workflow] = []
    public var columns: [WorkflowColumn] = []
    public var savedViews: [SavedView] = []
    public var tags: [String] = []

    public init() {}
}

/// A short reference to another task, for dependency lists.
public struct TaskLink: Identifiable, Equatable, Sendable {
    public var id: TaskItem.ID
    public var number: Int
    public var title: String
    public var status: SemanticStatus
    /// The task's project, so a dependency on another project can be told apart.
    public var projectId: Project.ID?
    public var projectName: String?

    public init(
        id: TaskItem.ID, number: Int, title: String, status: SemanticStatus, projectId: Project.ID? = nil,
        projectName: String? = nil
    ) {
        self.id = id
        self.number = number
        self.title = title
        self.status = status
        self.projectId = projectId
        self.projectName = projectName
    }

    public var isOpen: Bool { status == .notStarted || status == .active }
}

/// Everything the task inspector shows.
public struct TaskDetail: Equatable, Sendable {
    public var task: TaskItem
    public var criteria: [AcceptanceCriterion]
    public var checklist: [ChecklistItem]
    public var predecessors: [TaskLink]
    public var successors: [TaskLink]
    public var history: [TaskStatusChange]
    public var log: [ActionLogEntry]
    /// Time entered by hand, newest first.
    public var timeEntries: [TimeEntry]
    /// Deliverables of the task's project, the ones the task can be counted under.
    public var deliverables: [Deliverable]
    /// Oldest first, as they were taken.
    public var decisions: [TaskDecision]
    public var attachments: [TaskAttachment]

    public init(
        task: TaskItem, criteria: [AcceptanceCriterion] = [], checklist: [ChecklistItem] = [],
        predecessors: [TaskLink] = [], successors: [TaskLink] = [], history: [TaskStatusChange] = [],
        log: [ActionLogEntry] = [], timeEntries: [TimeEntry] = [], deliverables: [Deliverable] = [],
        decisions: [TaskDecision] = [], attachments: [TaskAttachment] = []
    ) {
        self.task = task
        self.criteria = criteria
        self.checklist = checklist
        self.predecessors = predecessors
        self.successors = successors
        self.history = history
        self.log = log
        self.timeEntries = timeEntries
        self.deliverables = deliverables
        self.decisions = decisions
        self.attachments = attachments
    }
}

/// A task with everything that belongs to it, as it was at one moment.
public struct TaskSnapshot: Equatable, Sendable {
    public var task: TaskItem
    public var criteria: [AcceptanceCriterion]
    public var checklist: [ChecklistItem]
    /// Every dependency the task takes part in, on either side.
    public var dependencies: [TaskDependency]
    public var decisions: [TaskDecision]
    public var attachments: [TaskAttachment]

    public init(
        task: TaskItem, criteria: [AcceptanceCriterion] = [], checklist: [ChecklistItem] = [],
        dependencies: [TaskDependency] = [], decisions: [TaskDecision] = [], attachments: [TaskAttachment] = []
    ) {
        self.task = task
        self.criteria = criteria
        self.checklist = checklist
        self.dependencies = dependencies
        self.decisions = decisions
        self.attachments = attachments
    }
}

/// A state to go back to: these tasks exist with these values, those tasks do not exist.
/// Undo is a new versioned write that restores it, never a rewind of history.
public struct TaskUndoState: Equatable, Sendable {
    public var present: [TaskSnapshot]
    public var absent: [TaskItem.ID]

    public init(present: [TaskSnapshot] = [], absent: [TaskItem.ID] = []) {
        self.present = present
        self.absent = absent
    }

    /// The versions a later restore must still find, so it never overwrites a newer change.
    public var versions: [TaskItem.ID: Int] {
        Dictionary(uniqueKeysWithValues: present.map { ($0.task.id, $0.task.version) })
    }

    public var ids: [TaskItem.ID] { present.map(\.task.id) + absent }
}
