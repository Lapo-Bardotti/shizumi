import Foundation

/// Combinable filters of Activities. Empty sets mean "no restriction".
public struct TaskFilter: Equatable, Codable, Sendable {
    public enum DueWindow: String, Codable, Sendable, CaseIterable {
        case today, thisWeek, overdue, noDate
    }

    public var projectIDs: Set<Project.ID> = []
    /// Also show tasks that have no project.
    public var includesTasksWithoutProject = false
    public var buckets: Set<SummaryBucket> = []
    public var priorities: Set<TaskItem.Priority> = []
    public var includesTasksWithoutPriority = false
    public var due: DueWindow?
    public var tags: Set<String> = []
    public var blockedOnly = false
    public var withDependenciesOnly = false
    public var text = ""

    public init() {}

    public var isEmpty: Bool { self == TaskFilter() }

    public var hasProjectScope: Bool { !projectIDs.isEmpty || includesTasksWithoutProject }

    /// Only the part that defines the scope of the indicators: they are counted before the status filter.
    public var scope: TaskFilter {
        var scope = TaskFilter()
        scope.projectIDs = projectIDs
        scope.includesTasksWithoutProject = includesTasksWithoutProject
        return scope
    }

    /// Drops references to projects that no longer exist and reports whether anything was dropped.
    public mutating func removeMissingProjects(existing: Set<Project.ID>) -> Bool {
        let missing = projectIDs.subtracting(existing)
        projectIDs.subtract(missing)
        return !missing.isEmpty
    }
}

public struct TaskSort: Equatable, Codable, Sendable {
    public enum Field: String, Codable, Sendable, CaseIterable {
        case manual, number, title, project, status, priority, dueDate
    }

    public var field: Field
    public var ascending: Bool

    public init(field: Field = .manual, ascending: Bool = true) {
        self.field = field
        self.ascending = ascending
    }
}

public enum ActivitiesMode: String, Codable, Sendable, CaseIterable {
    case list, board
}

/// A named combination of filters, order and mode. It stores no tasks and grants no access.
public struct SavedView: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<SavedView>

    public var id: ID
    public var workspaceId: Workspace.ID
    public var name: String
    public var filter: TaskFilter
    public var sort: TaskSort
    public var mode: ActivitiesMode
    /// Present when the view was saved from the schedule. Activities ignores it.
    public var schedule: ScheduleLayout?
    public var position: Int
    public var createdAt: Date

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, name: String, filter: TaskFilter, sort: TaskSort,
        mode: ActivitiesMode, schedule: ScheduleLayout? = nil, position: Int, createdAt: Date
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.name = name
        self.filter = filter
        self.sort = sort
        self.mode = mode
        self.schedule = schedule
        self.position = position
        self.createdAt = createdAt
    }
}
