import Foundation

/// Planned days of a task, both ends inclusive.
public struct PlannedSpan: Hashable, Codable, Sendable {
    public var start: Day
    public var end: Day

    public init(start: Day, end: Day) {
        self.start = start
        self.end = max(start, end)
    }

    public func contains(_ day: Day) -> Bool { start <= day && day <= end }

    public func days(in calendar: Calendar) -> [Day] {
        var result = [start]
        while let last = result.last, last < end { result.append(last.adding(days: 1, in: calendar)) }
        return result
    }

    public func shifted(by days: Int, in calendar: Calendar) -> PlannedSpan {
        PlannedSpan(start: start.adding(days: days, in: calendar), end: end.adding(days: days, in: calendar))
    }
}

extension TaskItem {
    /// A bar needs both ends. A lone planned day is a point, never an invented duration.
    public var plannedSpan: PlannedSpan? {
        guard let plannedDate, let plannedEndDate else { return nil }
        return PlannedSpan(start: plannedDate, end: plannedEndDate)
    }

    /// The days the task is planned on, one day when only the start is known.
    public var plannedDays: PlannedSpan? {
        plannedDate.map { PlannedSpan(start: $0, end: plannedEndDate ?? $0) }
    }
}

public enum ScheduleError: Error, Equatable, Sendable {
    case emptyTitle
    /// The end is not after the start.
    case invalidInterval
    case blockNotFound
    case milestoneNotFound
    case invalidMinutes
}

/// How much time the person offers per weekday, and the days that offer none.
public struct Availability: Equatable, Codable, Sendable {
    /// Seven values, Sunday first, matching `Calendar`'s weekday numbers minus one.
    public var minutesByWeekday: [Int]
    public var holidays: Set<Day>

    public init(minutesByWeekday: [Int] = Array(repeating: 0, count: 7), holidays: Set<Day> = []) {
        self.minutesByWeekday = (minutesByWeekday + Array(repeating: 0, count: 7)).prefix(7).map { max($0, 0) }
        self.holidays = holidays
    }

    /// Nothing was entered yet. The screen says so instead of showing zero capacity as a fact.
    public var isConfigured: Bool { minutesByWeekday.contains { $0 > 0 } }

    public func grossMinutes(on day: Day, in calendar: Calendar) -> Int {
        guard !holidays.contains(day) else { return 0 }
        return minutesByWeekday[calendar.component(.weekday, from: day.date(in: calendar)) - 1]
    }
}

/// An interval on the calendar: time set aside for a task, or a commitment that takes time away.
public struct TimeBlock: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<TimeBlock>

    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// Time reserved to work on a task.
        case execution
        /// A personal or professional commitment entered by hand.
        case commitment
        /// An event read from an outside calendar.
        case external
    }

    public var id: ID
    public var workspaceId: Workspace.ID
    public var kind: Kind
    public var taskId: TaskItem.ID?
    public var title: String
    /// Timed blocks only: instants, stored in UTC.
    public var startsAt: Date?
    public var endsAt: Date?
    /// All-day blocks only: civil days, the last one included. They do not move with the time zone.
    public var startDay: Day?
    public var endDay: Day?
    /// IANA zone the block was entered in, so it can be shown as written.
    public var timeZoneIdentifier: String
    public var version: Int
    public var createdAt: Date
    /// Outside events only: which integration wrote the block and the occurrence's key there.
    public var externalSource: String? = nil
    public var externalKey: String? = nil
    /// The outside event this block was written to after the person approved it. A sync skips
    /// that event, so it does not count twice; undo removes exactly it.
    public var calendarEventId: String? = nil

    /// Written by a calendar sync. Changing it here would be undone by the next sync.
    public var isSynced: Bool { externalSource != nil }

    public static func timed(
        id: ID = ID(), workspaceId: Workspace.ID, kind: Kind, taskId: TaskItem.ID? = nil, title: String,
        from start: Date, to end: Date, timeZoneIdentifier: String, createdAt: Date
    ) -> TimeBlock {
        TimeBlock(
            id: id, workspaceId: workspaceId, kind: kind, taskId: taskId, title: title, startsAt: start,
            endsAt: end, startDay: nil, endDay: nil, timeZoneIdentifier: timeZoneIdentifier, version: 1,
            createdAt: createdAt)
    }

    public static func allDay(
        id: ID = ID(), workspaceId: Workspace.ID, kind: Kind, taskId: TaskItem.ID? = nil, title: String,
        from start: Day, through end: Day, timeZoneIdentifier: String, createdAt: Date
    ) -> TimeBlock {
        TimeBlock(
            id: id, workspaceId: workspaceId, kind: kind, taskId: taskId, title: title, startsAt: nil,
            endsAt: nil, startDay: start, endDay: max(start, end), timeZoneIdentifier: timeZoneIdentifier,
            version: 1, createdAt: createdAt)
    }

    public var isAllDay: Bool { startDay != nil }

    public var isValid: Bool {
        if let startDay, let endDay { return startDay <= endDay && startsAt == nil && endsAt == nil }
        if let startsAt, let endsAt { return startsAt < endsAt }
        return false
    }

    /// The part of the block that falls on `day`, in minutes counted from that day's midnight.
    /// Computed on real instants, so a day with 23 or 25 hours is measured as it is.
    public func minutes(on day: Day, in calendar: Calendar) -> Range<Int>? {
        let dayStart = day.date(in: calendar)
        let dayEnd = day.adding(days: 1, in: calendar).date(in: calendar)
        if let startDay, let endDay {
            guard startDay <= day, day <= endDay else { return nil }
            return 0..<Int(dayEnd.timeIntervalSince(dayStart) / 60)
        }
        guard let startsAt, let endsAt else { return nil }
        let from = max(startsAt, dayStart)
        let until = min(endsAt, dayEnd)
        guard from < until else { return nil }
        return Int(from.timeIntervalSince(dayStart) / 60)..<Int((until.timeIntervalSince(dayStart) / 60).rounded(.up))
    }

    /// The same timed block moved by whole days, keeping its clock time across a change of daylight saving
    /// time, then by `minutes`. The length does not change. Nil for all-day blocks and for blocks a calendar
    /// sync wrote, which the next sync would put back.
    public func shifted(byDays days: Int, minutes: Int, in calendar: Calendar) -> TimeBlock? {
        guard !isSynced, let startsAt, let endsAt,
            let day = calendar.date(byAdding: .day, value: days, to: startsAt)
        else { return nil }
        var block = self
        block.startsAt = day.addingTimeInterval(TimeInterval(minutes * 60))
        block.endsAt = block.startsAt?.addingTimeInterval(endsAt.timeIntervalSince(startsAt))
        return block
    }

    /// The days the block touches in `calendar`'s time zone.
    public func days(in calendar: Calendar) -> PlannedSpan? {
        if let startDay, let endDay { return PlannedSpan(start: startDay, end: endDay) }
        guard let startsAt, let endsAt else { return nil }
        // The end instant is exclusive: a block that ends at midnight does not touch the next day.
        return PlannedSpan(start: Day(startsAt, in: calendar), end: Day(endsAt.addingTimeInterval(-1), in: calendar))
    }
}

/// A date that matters for a project, with no duration.
public struct Milestone: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<Milestone>

    public var id: ID
    public var workspaceId: Workspace.ID
    public var projectId: Project.ID?
    public var title: String
    public var day: Day
    /// A date promised to someone. Replanning and dragging never move it without a specific confirmation.
    public var isFixed: Bool
    public var version: Int
    public var createdAt: Date

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, projectId: Project.ID? = nil, title: String, day: Day,
        isFixed: Bool = false, version: Int = 1, createdAt: Date
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.projectId = projectId
        self.title = title
        self.day = day
        self.isFixed = isFixed
        self.version = version
        self.createdAt = createdAt
    }
}

/// Time the person says they spent. Entered by hand, never inferred from commits.
public struct TimeEntry: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<TimeEntry>

    public var id: ID
    public var taskId: TaskItem.ID
    public var day: Day
    public var minutes: Int
    public var note: String
    public var createdAt: Date

    public init(id: ID = ID(), taskId: TaskItem.ID, day: Day, minutes: Int, note: String = "", createdAt: Date) {
        self.id = id
        self.taskId = taskId
        self.day = day
        self.minutes = minutes
        self.note = note
        self.createdAt = createdAt
    }
}

/// The plan as it stood at one moment: dates of every planned task and milestone.
public struct PlanVersion: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<PlanVersion>

    public struct Entry: Equatable, Codable, Sendable {
        public var taskId: TaskItem.ID
        public var plannedDate: Day?
        public var plannedEndDate: Day?
        public var dueDate: Day?

        public init(task: TaskItem) {
            taskId = task.id
            plannedDate = task.plannedDate
            plannedEndDate = task.plannedEndDate
            dueDate = task.dueDate
        }

        public var span: PlannedSpan? {
            guard let plannedDate, let plannedEndDate else { return nil }
            return PlannedSpan(start: plannedDate, end: plannedEndDate)
        }
    }

    public var id: ID
    public var workspaceId: Workspace.ID
    /// Sequential per workspace, starting at 1.
    public var number: Int
    /// Why the plan changed, in the person's words or the engine's.
    public var reason: String
    /// The version the timeline compares against. At most one per workspace.
    public var isBaseline: Bool
    public var entries: [Entry]
    public var createdAt: Date

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, number: Int, reason: String, isBaseline: Bool = false,
        entries: [Entry], createdAt: Date
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.number = number
        self.reason = reason
        self.isBaseline = isBaseline
        self.entries = entries
        self.createdAt = createdAt
    }
}
