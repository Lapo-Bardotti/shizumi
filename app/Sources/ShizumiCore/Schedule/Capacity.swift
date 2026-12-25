import Foundation

/// One day of capacity against planned effort.
public struct DayLoad: Identifiable, Equatable, Sendable {
    public var day: Day
    /// Time offered on this weekday, zero on a holiday.
    public var grossMinutes: Int
    /// Commitments inside the day, overlapping ones counted once, never more than the gross.
    public var unavailableMinutes: Int
    /// Effort planned for the day: reserved blocks, or the estimate of tasks planned without blocks.
    public var plannedMinutes: Int
    /// Tasks planned for the day with no estimate and no block. Reported, never counted as zero effort.
    public var unknownEffortTasks: Int

    public var id: Day { day }
    public var netMinutes: Int { grossMinutes - unavailableMinutes }
    /// Positive is room left, negative is overload.
    public var slackMinutes: Int { netMinutes - plannedMinutes }
    public var isOverloaded: Bool { plannedMinutes > netMinutes }
}

/// The same numbers added over a week. A week with slack can still hold an overloaded day.
public struct WeekLoad: Equatable, Sendable {
    public var days: [DayLoad]

    public init(days: [DayLoad]) {
        self.days = days
    }

    public var netMinutes: Int { days.map(\.netMinutes).reduce(0, +) }
    public var plannedMinutes: Int { days.map(\.plannedMinutes).reduce(0, +) }
    public var slackMinutes: Int { netMinutes - plannedMinutes }
    public var unknownEffortTasks: Int { days.map(\.unknownEffortTasks).max() ?? 0 }
    public var overloadedDays: [Day] { days.filter(\.isOverloaded).map(\.day) }
    public var isOverloaded: Bool { plannedMinutes > netMinutes }
}

public enum CapacityEngine {
    /// Length covered by the ranges, with overlaps counted once.
    public static func mergedLength(_ ranges: [Range<Int>]) -> Int {
        var total = 0
        var covered = Int.min
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            let from = max(range.lowerBound, covered)
            if range.upperBound > from {
                total += range.upperBound - from
                covered = range.upperBound
            }
        }
        return total
    }

    /// Time commitments take from `day`, never more than the day offers.
    public static func unavailableMinutes(
        on day: Day, gross: Int, blocks: [TimeBlock], in calendar: Calendar
    ) -> Int {
        let taken = blocks.filter { $0.kind != .execution }.compactMap { $0.minutes(on: day, in: calendar) }
        return min(mergedLength(taken), gross)
    }

    /// Splits `minutes` over `days` in whole minutes, the remainder going to the first days.
    static func spread(_ minutes: Int, over days: [Day]) -> [Day: Int] {
        guard !days.isEmpty else { return [:] }
        let share = minutes / days.count
        let extra = minutes % days.count
        return Dictionary(uniqueKeysWithValues: days.enumerated().map { ($1, share + ($0 < extra ? 1 : 0)) })
    }

    /// Effort per day for one task that has no reserved block: the estimate over the planned working days.
    static func estimateByDay(
        of task: TaskItem, availability: Availability, in calendar: Calendar
    ) -> [Day: Int] {
        guard let span = task.plannedDays, let estimate = task.estimateMinutes else { return [:] }
        let days = span.days(in: calendar)
        let working = days.filter { availability.grossMinutes(on: $0, in: calendar) > 0 }
        return spread(estimate, over: working.isEmpty ? days : working)
    }

    /// Capacity and load for each day. `tasks` are the open tasks; finished work no longer needs time.
    public static func loads(
        for days: [Day], availability: Availability, blocks: [TimeBlock], tasks: [TaskItem], in calendar: Calendar
    ) -> [DayLoad] {
        let openIDs = Set(tasks.map(\.id))
        let execution = blocks.filter { $0.kind == .execution && $0.taskId.map(openIDs.contains) != false }
        let tasksWithBlocks = Set(execution.compactMap(\.taskId))
        // A task with reserved blocks is counted by its blocks, so its estimate is not added again.
        let unblocked = tasks.filter { !tasksWithBlocks.contains($0.id) }
        let estimates = unblocked.map { estimateByDay(of: $0, availability: availability, in: calendar) }
        let unknown = unblocked.filter { $0.estimateMinutes == nil }.compactMap(\.plannedDays)

        return days.map { day in
            let gross = availability.grossMinutes(on: day, in: calendar)
            // Two blocks for different tasks at the same time are a conflict, and both efforts still count.
            let reserved = execution.compactMap { $0.minutes(on: day, in: calendar)?.count }.reduce(0, +)
            return DayLoad(
                day: day, grossMinutes: gross,
                unavailableMinutes: unavailableMinutes(on: day, gross: gross, blocks: blocks, in: calendar),
                plannedMinutes: reserved + estimates.compactMap { $0[day] }.reduce(0, +),
                unknownEffortTasks: unknown.count { $0.contains(day) })
        }
    }

    /// Timed blocks that overlap another timed block. All-day blocks do not collide: they mark the day.
    public static func collisions(among blocks: [TimeBlock]) -> Set<TimeBlock.ID> {
        let timed = blocks.compactMap { block -> (TimeBlock.ID, Date, Date)? in
            guard let start = block.startsAt, let end = block.endsAt else { return nil }
            return (block.id, start, end)
        }.sorted { $0.1 < $1.1 }
        var result: Set<TimeBlock.ID> = []
        for (index, current) in timed.enumerated() {
            for other in timed[(index + 1)...] {
                guard other.1 < current.2 else { break }
                result.insert(current.0)
                result.insert(other.0)
            }
        }
        return result
    }
}
