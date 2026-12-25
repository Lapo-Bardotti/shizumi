import Foundation

public struct ScheduledTask: Identifiable, Equatable, Sendable {
    public var task: TaskItem
    public var status: SemanticStatus

    public init(task: TaskItem, status: SemanticStatus) {
        self.task = task
        self.status = status
    }

    public var id: TaskItem.ID { task.id }
    public var isOpen: Bool { status == .notStarted || status == .active }
}

public enum ScheduleMode: String, Codable, Sendable, CaseIterable {
    case timeline, calendar
}

/// How much time one screen of the timeline or of the calendar covers.
public enum ScheduleScale: String, Codable, Sendable, CaseIterable {
    case day, week, month
}

/// What the schedule draws on top of the tasks. Hiding a layer never changes a record.
public struct ScheduleLayers: Equatable, Codable, Sendable {
    public var showsTasks = true
    public var showsMilestones = true
    public var showsCommitments = true
    public var showsDependencies = true
    public var showsBaseline = true
    public var showsActual = true
    public var showsCapacity = true

    public init() {}
}

/// The part of a saved view that only the schedule uses.
public struct ScheduleLayout: Equatable, Codable, Sendable {
    public var mode: ScheduleMode
    public var timelineScale: ScheduleScale
    public var calendarScale: ScheduleScale
    public var layers: ScheduleLayers
    /// Days one timeline screen shows after zooming. Nil follows the scale's own period.
    public var timelineDays: Int?

    public init(
        mode: ScheduleMode = .timeline, timelineScale: ScheduleScale = .week, calendarScale: ScheduleScale = .week,
        layers: ScheduleLayers = ScheduleLayers(), timelineDays: Int? = nil
    ) {
        self.mode = mode
        self.timelineScale = timelineScale
        self.calendarScale = calendarScale
        self.layers = layers
        self.timelineDays = timelineDays
    }

    /// From one week to one year on a timeline screen.
    public static let zoomRange = 7...366
    static let zoomFactor = 1.5

    /// Days a timeline screen shows at each scale before any zoom.
    public static func days(at scale: ScheduleScale) -> Int {
        switch scale {
        case .day: 14
        case .week: 56
        case .month: 183
        }
    }

    public var visibleTimelineDays: Int { timelineDays ?? Self.days(at: timelineScale) }

    public func canZoom(in zoomsIn: Bool) -> Bool {
        zoomsIn ? visibleTimelineDays > Self.zoomRange.lowerBound : visibleTimelineDays < Self.zoomRange.upperBound
    }

    /// Shows fewer or more days by a fixed factor, between the scales. The scale follows, so the tick marks
    /// stay readable: days up to four weeks, weeks up to four months, months beyond.
    public mutating func zoom(in zoomsIn: Bool) {
        let current = Double(visibleTimelineDays)
        let next = Int((zoomsIn ? current / Self.zoomFactor : current * Self.zoomFactor).rounded())
        let days = min(max(next, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        timelineDays = days
        timelineScale = days <= 28 ? .day : days <= 120 ? .week : .month
    }
}

/// Everything the schedule shows, read in one transaction so the parts agree.
/// The tasks are the same rows Activities reads, through the same filter.
public struct ScheduleSnapshot: Equatable, Sendable {
    public var activities = ActivitiesSnapshot()
    public var milestones: [Milestone] = []
    /// Deliverables of the workspace's projects, for grouping the timeline.
    public var deliverables: [Deliverable] = []
    /// Every block of the workspace: a commitment outside the project filter still takes capacity.
    public var blocks: [TimeBlock] = []
    public var dependencies: [TaskDependency] = []
    public var baseline: PlanVersion?
    public var lastPlanNumber = 0
    public var availability = Availability()
    /// Open tasks with a planned day in the whole workspace. Capacity is one person's, whatever the filter.
    public var plannedOpenTasks: [TaskItem] = []
    public var loggedMinutes: [TaskItem.ID: Int] = [:]
    /// Open risks of the workspace's projects, for ranking.
    public var risks: [RiskItem] = []

    public init() {}

    public var tasks: [ScheduledTask] {
        let status = Dictionary(uniqueKeysWithValues: activities.columns.map { ($0.id, $0.semanticStatus) })
        return activities.rows.compactMap { row in
            status[row.task.columnId].map { ScheduledTask(task: row.task, status: $0) }
        }
    }
}
