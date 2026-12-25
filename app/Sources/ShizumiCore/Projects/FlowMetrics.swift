import Foundation

/// Flow figures, always with the window, the sample and the workflow they were measured on.
public struct FlowMetrics: Equatable, Sendable {
    public struct ItemAge: Identifiable, Equatable, Sendable {
        public var task: TaskItem
        /// Whole days since the task was started in its current cycle.
        public var days: Int

        public var id: TaskItem.ID { task.id }
    }

    public struct FlowVersion: Equatable, Sendable {
        public var name: String
        public var version: Int
    }

    public var window: DateInterval
    /// Started and not finished, blocked ones included.
    public var wip: Int
    public var blockedInProgress: Int
    /// Tasks finished inside the window that are still finished. Each task counts once, however many
    /// times it was reopened, and canceled tasks never count.
    public var throughput: Int
    /// How many tasks the cycle time figures come from.
    public var cycleSample: Int
    public var medianCycleDays: Double?
    public var p85CycleDays: Double?
    /// Tasks of the sample that were reopened: their time is the one of the last attempt only.
    public var reopenedInSample: Int
    /// Tasks in progress, oldest first.
    public var ages: [ItemAge]
    public var workflows: [FlowVersion]

    public var throughputPerWeek: Double { Double(throughput) / (window.duration / (7 * 86_400)) }
}

public enum FlowRules {
    /// - Parameter workflows: the definitions the tasks moved through, reported back with the figures.
    public static func metrics(
        tasks: [ScheduledTask], window: DateInterval, now: Date, workflows: [Workflow] = []
    ) -> FlowMetrics {
        let active = tasks.filter { $0.status == .active }
        let finished = tasks.filter { item in
            item.status == .finished && item.task.finishedAt.map(window.contains) == true
        }
        let cycles = cycleDays(of: finished)
        return FlowMetrics(
            window: window, wip: active.count, blockedInProgress: active.filter(\.task.isBlocked).count,
            throughput: finished.count, cycleSample: cycles.count, medianCycleDays: percentile(50, of: cycles),
            p85CycleDays: percentile(85, of: cycles),
            reopenedInSample: finished.filter { $0.task.cycle > 1 && $0.task.startedAt != nil }.count,
            ages: ages(of: active, now: now),
            workflows: workflows.map { FlowMetrics.FlowVersion(name: $0.name, version: $0.version) })
    }

    /// Start to finish of the current cycle, in days. A task finished without ever being started has no
    /// cycle time and stays out of the sample instead of counting as zero.
    public static func cycleDays(of finished: [ScheduledTask]) -> [Double] {
        finished.compactMap { item in
            guard let start = item.task.startedAt, let end = item.task.finishedAt, end >= start else { return nil }
            return end.timeIntervalSince(start) / 86_400
        }
    }

    public static func ages(of active: [ScheduledTask], now: Date) -> [FlowMetrics.ItemAge] {
        active.compactMap { item in
            item.task.startedAt.map { start in
                FlowMetrics.ItemAge(task: item.task, days: max(Int(now.timeIntervalSince(start) / 86_400), 0))
            }
        }
        .sorted { ($1.days, $0.task.number) < ($0.days, $1.task.number) }
    }

    /// Nearest-rank percentile: the smallest value with at least `rank` percent of the sample at or below it.
    public static func percentile(_ rank: Int, of values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let position = Int((Double(rank) / 100 * Double(sorted.count)).rounded(.up))
        return sorted[min(max(position, 1), sorted.count) - 1]
    }
}
