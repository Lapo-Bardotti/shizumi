import Foundation

/// Why a task is suggested for today. Shown next to it, so the order is never a black box.
public enum PriorityReason: Equatable, Sendable {
    /// The person put it there.
    case chosen
    case overdue(days: Int)
    case dueToday
    case inProgress
    /// The Schedule has it on today.
    case plannedToday
    case dueSoon(days: Int)
    /// Its project's target date is near.
    case projectTarget(days: Int)
    case highPriority(TaskItem.Priority)
}

/// What the Schedule knows about today, so the Home suggests what fits and what serves an objective.
public struct TodayContext: Equatable, Sendable {
    /// Who waits on each task, project risk and project targets, as the replan ranks them.
    public var facts: RankingFacts
    /// Today's net capacity minus the work planned on it. Nil when today has no capacity at all.
    public var slackMinutes: Int?

    public init(facts: RankingFacts = RankingFacts(), slackMinutes: Int? = nil) {
        self.facts = facts
        self.slackMinutes = slackMinutes
    }
}

public struct TodayPriority: Identifiable, Equatable, Sendable {
    public var row: TaskRow
    public var reason: PriorityReason

    public var id: TaskItem.ID { row.id }
}

/// The person's edits to today's list. It starts over on a new day.
public struct TodaySelection: Codable, Equatable, Sendable {
    public var day: Day?
    /// In the order chosen.
    public var chosen: [TaskItem.ID] = []
    /// Suggestions the person removed for the day.
    public var dismissed: Set<TaskItem.ID> = []

    public init() {}

    public func current(on today: Day) -> TodaySelection {
        day == today ? self : TodaySelection()
    }
}

/// Counts for the briefing written without AI.
public struct TodayBriefing: Equatable, Sendable {
    public var open = 0
    public var inProgress = 0
    public var overdue = 0
    public var dueToday = 0
    public var blocked = 0

    public init() {}
}

/// What changed in the tasks since the last visit to the Home.
public struct ChangeSummary: Equatable, Sendable {
    public var since: Date
    public var created = 0
    public var finished = 0
    /// Column changes that did not finish the task.
    public var moved = 0
    /// The latest of those changes, newest first, so the counts can be opened.
    public var details: [ProjectEvent] = []

    public init(since: Date, created: Int = 0, finished: Int = 0, moved: Int = 0, details: [ProjectEvent] = []) {
        self.since = since
        self.created = created
        self.finished = finished
        self.moved = moved
        self.details = details
    }

    public var isEmpty: Bool { created + finished + moved == 0 }
}

extension PriorityReason {
    /// A suggestion that could move to another day, so it only stays when it fits today's slack.
    /// Deadlines, work under way and the Schedule's own plan for today are never dropped for capacity.
    var canWait: Bool {
        switch self {
        case .dueSoon, .projectTarget, .highPriority: true
        case .chosen, .overdue, .dueToday, .inProgress, .plannedToday: false
        }
    }
}

public enum TodayEngine {
    public static let limit = 3
    /// How many days ahead a deadline counts as near.
    public static let soonWindow = 3
    /// How many days ahead a project's target counts as near. Targets are coarser than deadlines.
    public static let targetWindow = 7

    /// Up to three tasks: the person's choices first, then suggestions by real deadline, work under way,
    /// the Schedule's plan for today, the project's target and priority. Ties go to the task more work
    /// waits on, then to the riskier project. Work that could wait is left out when it does not fit
    /// today's slack. Blocked tasks and tasks waiting on others are left to the blocked list.
    public static func priorities(
        rows: [TaskRow], buckets: [WorkflowColumn.ID: SummaryBucket], today: Day, selection: TodaySelection,
        context: TodayContext = TodayContext(), calendar: Calendar
    ) -> [TodayPriority] {
        let selection = selection.current(on: today)
        let open = rows.filter { isOpen($0, buckets) }
        var result = selection.chosen.compactMap { id in
            open.first { $0.id == id }.map { TodayPriority(row: $0, reason: .chosen) }
        }
        let taken = Set(result.map(\.id)).union(selection.dismissed)
        let facts = context.facts
        let suggestions =
            open
            .filter { !taken.contains($0.id) && !$0.task.isBlocked && $0.openPredecessors == 0 }
            .compactMap { row in
                reason(for: row, bucket: buckets[row.task.columnId], today: today, facts: facts, calendar: calendar)
                    .map { (TodayPriority(row: row, reason: $0), $1) }
            }
            .sorted { tieKey($0, facts) < tieKey($1, facts) }
            .map(\.0)
        var slack = context.slackMinutes
        for suggestion in suggestions where result.count < limit {
            if let free = slack, suggestion.reason.canWait {
                let effort = suggestion.row.task.estimateMinutes ?? 0
                guard effort <= free else { continue }
                slack = free - effort
            }
            result.append(suggestion)
        }
        return Array(result.prefix(limit))
    }

    /// The next timed block that has not ended: a commitment, an outside event or time reserved for a task.
    public static func nextCommitment(blocks: [TimeBlock], now: Date) -> TimeBlock? {
        blocks.filter { !$0.isAllDay && ($0.endsAt ?? .distantPast) > now }
            .min { ($0.startsAt ?? .distantPast, $0.id.description) < ($1.startsAt ?? .distantPast, $1.id.description) }
    }

    private static func tieKey(_ item: (TodayPriority, Int), _ facts: RankingFacts) -> (Int, Int, Int, Double) {
        let task = item.0.row.task
        return (item.1, -(facts.dependents[task.id] ?? 0), -(facts.risk(of: task) ?? 0), task.rank)
    }

    /// Open tasks that cannot move: blocked with a reason, or waiting on other open tasks.
    public static func blocked(rows: [TaskRow], buckets: [WorkflowColumn.ID: SummaryBucket]) -> [TaskRow] {
        rows.filter { isOpen($0, buckets) && ($0.task.isBlocked || $0.openPredecessors > 0) }
    }

    public static func briefing(
        rows: [TaskRow], buckets: [WorkflowColumn.ID: SummaryBucket], today: Day
    ) -> TodayBriefing {
        var briefing = TodayBriefing()
        for row in rows where isOpen(row, buckets) {
            briefing.open += 1
            if buckets[row.task.columnId] != .pending { briefing.inProgress += 1 }
            if let due = row.task.dueDate {
                if due < today { briefing.overdue += 1 } else if due == today { briefing.dueToday += 1 }
            }
            if row.task.isBlocked || row.openPredecessors > 0 { briefing.blocked += 1 }
        }
        return briefing
    }

    private static func isOpen(_ row: TaskRow, _ buckets: [WorkflowColumn.ID: SummaryBucket]) -> Bool {
        guard let bucket = buckets[row.task.columnId] else { return false }
        return bucket != .done && bucket != .canceled
    }

    /// The reason and a sort key: lower comes first. Nil means there is nothing to say for the task,
    /// so it is not suggested: the list is not filled just to reach three.
    private static func reason(
        for row: TaskRow, bucket: SummaryBucket?, today: Day, facts: RankingFacts, calendar: Calendar
    ) -> (PriorityReason, Int)? {
        let distance = { (day: Day) in
            calendar.dateComponents([.day], from: today.date(in: calendar), to: day.date(in: calendar)).day ?? 0
        }
        let days = row.task.dueDate.map(distance)
        if let days, days < 0 { return (.overdue(days: -days), -1000 + days) }
        if days == 0 { return (.dueToday, 0) }
        if bucket == .inProgress || bucket == .inReview { return (.inProgress, 100) }
        if row.task.plannedDays?.contains(today) == true { return (.plannedToday, 150) }
        if let days, days <= soonWindow { return (.dueSoon(days: days), 200 + days) }
        if let target = row.task.projectId.flatMap({ facts.projectTargets[$0] }).map(distance),
            target >= 0, target <= targetWindow
        {
            return (.projectTarget(days: target), 250 + target)
        }
        if let priority = row.task.priority, priority == .p1 || priority == .p2 {
            return (.highPriority(priority), priority == .p1 ? 300 : 400)
        }
        return nil
    }
}
