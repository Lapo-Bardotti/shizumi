import Foundation

/// What a replanning run needs. Pure data, so the same input always gives the same plan.
public struct PlanInput: Sendable {
    /// Open tasks, in the order they should be served when nothing else decides.
    public var tasks: [TaskItem]
    public var dependencies: [TaskDependency]
    public var availability: Availability
    /// Commitments that take capacity away. Execution blocks are ignored: the plan is rebuilt in days.
    public var blocks: [TimeBlock]
    /// First day work can be planned on.
    public var start: Day
    /// The search stops this many days after `start`.
    public var horizonDays: Int

    public init(
        tasks: [TaskItem], dependencies: [TaskDependency], availability: Availability, blocks: [TimeBlock] = [],
        start: Day, horizonDays: Int = 366
    ) {
        self.tasks = tasks
        self.dependencies = dependencies
        self.availability = availability
        self.blocks = blocks
        self.start = start
        self.horizonDays = horizonDays
    }
}

public struct PlanChange: Identifiable, Equatable, Sendable {
    public var taskId: TaskItem.ID
    public var before: PlannedSpan?
    public var after: PlannedSpan

    public init(taskId: TaskItem.ID, before: PlannedSpan?, after: PlannedSpan) {
        self.taskId = taskId
        self.before = before
        self.after = after
    }

    public var id: TaskItem.ID { taskId }
}

public enum PlanIssue: Equatable, Sendable {
    /// The task would end after its deadline. The deadline itself is never moved.
    case missesDeadline(TaskItem.ID, due: Day, plannedEnd: Day)
    /// No estimate, so no dates can be computed. The task keeps the dates it has.
    case noEstimate(TaskItem.ID)
    /// Capacity ran out before the horizon.
    case beyondHorizon(TaskItem.ID)
    /// Fixed work alone already exceeds the day's capacity.
    case fixedOverload(Day, minutesOver: Int)
    /// A fixed task starts before something it depends on ends.
    case fixedBeforePredecessor(TaskItem.ID, predecessor: TaskItem.ID)
}

public enum PlanError: Error, Equatable, Sendable {
    case cycle
    /// No weekday offers any time, so no date can be computed.
    case noAvailability
}

public struct PlanProposal: Equatable, Sendable {
    /// Only the tasks whose dates would change.
    public var changes: [PlanChange]
    public var issues: [PlanIssue]
    /// The plan after the changes, for every task that has dates.
    public var spans: [TaskItem.ID: PlannedSpan]

    /// Nothing prevents applying it. Missing estimates are gaps, not conflicts.
    public var isFeasible: Bool {
        issues.allSatisfy { if case .noEstimate = $0 { true } else { false } }
    }
}

/// Computes dates from estimates, dependencies and capacity. The model may suggest; this decides.
public enum PlanEngine {
    public static func propose(_ input: PlanInput, in calendar: Calendar) throws(PlanError) -> PlanProposal {
        guard input.availability.isConfigured else { throw .noAvailability }
        let order = try sorted(input.tasks, by: input.dependencies)
        let predecessors = Dictionary(grouping: input.dependencies, by: \.successorId)
            .mapValues { $0.map(\.predecessorId) }

        var remaining: [Day: Int] = [:]
        func capacity(_ day: Day) -> Int {
            if let known = remaining[day] { return known }
            let gross = input.availability.grossMinutes(on: day, in: calendar)
            return gross - CapacityEngine.unavailableMinutes(on: day, gross: gross, blocks: input.blocks, in: calendar)
        }

        var issues: [PlanIssue] = []
        var spans: [TaskItem.ID: PlannedSpan] = [:]

        // Fixed work is served first and keeps its dates.
        for task in order where isPinned(task) {
            guard let span = task.plannedDays else { continue }
            spans[task.id] = span
            let byDay = CapacityEngine.estimateByDay(of: task, availability: input.availability, in: calendar)
            for (day, minutes) in byDay.sorted(by: { $0.key < $1.key }) {
                let left = capacity(day) - minutes
                remaining[day] = max(left, 0)
                if left < 0 { issues.append(.fixedOverload(day, minutesOver: -left)) }
            }
        }

        let lastDay = input.start.adding(days: input.horizonDays, in: calendar)
        for task in order {
            // Work can start the day after everything it depends on ends.
            let afterPredecessors = (predecessors[task.id] ?? []).compactMap { spans[$0]?.end }.max()
                .map { $0.adding(days: 1, in: calendar) }
            if isPinned(task) {
                if let span = spans[task.id] {
                    for other in predecessors[task.id] ?? [] where (spans[other]?.end).map({ $0 >= span.start }) == true
                    {
                        issues.append(.fixedBeforePredecessor(task.id, predecessor: other))
                    }
                }
                continue
            }
            guard var left = task.estimateMinutes, left > 0 else {
                issues.append(.noEstimate(task.id))
                if let current = task.plannedDays { spans[task.id] = current }
                continue
            }
            var day = max(input.start, afterPredecessors ?? input.start)
            var first: Day?
            while left > 0, day <= lastDay {
                let take = min(capacity(day), left)
                if take > 0 {
                    remaining[day] = capacity(day) - take
                    left -= take
                    first = first ?? day
                }
                if left > 0 { day = day.adding(days: 1, in: calendar) }
            }
            guard left == 0, let first else {
                issues.append(.beyondHorizon(task.id))
                continue
            }
            spans[task.id] = PlannedSpan(start: first, end: day)
        }

        for task in order {
            if let due = task.dueDate, let end = spans[task.id]?.end, end > due {
                issues.append(.missesDeadline(task.id, due: due, plannedEnd: end))
            }
        }
        let changes = order.compactMap { task -> PlanChange? in
            // Compared by days, so a task planned as a single day is not given an end it never had.
            guard let after = spans[task.id], after != task.plannedDays else { return nil }
            return PlanChange(taskId: task.id, before: task.plannedDays, after: after)
        }
        return PlanProposal(changes: changes, issues: issues, spans: spans)
    }

    /// Fixed dates need dates: the flag alone, on a task never planned, pins nothing.
    static func isPinned(_ task: TaskItem) -> Bool { task.isPlanFixed && task.plannedDate != nil }

    /// Dependencies first, keeping the given order among tasks that do not depend on each other.
    static func sorted(_ tasks: [TaskItem], by dependencies: [TaskDependency]) throws(PlanError) -> [TaskItem] {
        let ids = Set(tasks.map(\.id))
        // A dependency on a task outside the plan (finished, canceled) is already satisfied.
        let edges = dependencies.filter { ids.contains($0.predecessorId) && ids.contains($0.successorId) }
        var waiting = Dictionary(grouping: edges, by: \.successorId).mapValues { Set($0.map(\.predecessorId)) }
        var pending = tasks
        var result: [TaskItem] = []
        while !pending.isEmpty {
            guard let index = pending.firstIndex(where: { waiting[$0.id, default: []].isEmpty }) else {
                throw .cycle
            }
            let next = pending.remove(at: index)
            result.append(next)
            for key in Array(waiting.keys) { waiting[key]?.remove(next.id) }
        }
        return result
    }
}
