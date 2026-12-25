import Foundation

/// A finished task with its first estimate and the time logged on it. The raw material of calibration.
public struct EstimateOutcome: Equatable, Sendable {
    public var kind: TaskItem.Kind?
    /// The estimate as first written, before any revision, so learning is not biased by hindsight.
    public var estimateMinutes: Int
    public var lowMinutes: Int?
    public var highMinutes: Int?
    public var actualMinutes: Int

    public init(
        kind: TaskItem.Kind? = nil, estimateMinutes: Int, lowMinutes: Int? = nil, highMinutes: Int? = nil,
        actualMinutes: Int
    ) {
        self.kind = kind
        self.estimateMinutes = estimateMinutes
        self.lowMinutes = lowMinutes
        self.highMinutes = highMinutes
        self.actualMinutes = actualMinutes
    }

    /// How many times the estimate the work really took.
    public var ratio: Double { Double(actualMinutes) / Double(estimateMinutes) }
}

/// How estimates compared with what happened: error and coverage, with the sample they come from.
public struct Calibration: Equatable, Sendable {
    public var sample: Int
    /// Median of actual divided by estimate. Above 1, the work took longer than estimated.
    public var medianRatio: Double?
    /// Tasks with a range whose actual time fell inside it, and how many had a range at all.
    public var insideRange: Int
    public var withRange: Int

    public static func of(_ history: [EstimateOutcome]) -> Calibration {
        let ranged = history.filter { $0.lowMinutes != nil && $0.highMinutes != nil }
        let inside = ranged.filter { item in
            (item.lowMinutes ?? 0) <= item.actualMinutes && item.actualMinutes <= (item.highMinutes ?? 0)
        }
        return Calibration(
            sample: history.count, medianRatio: FlowRules.percentile(50, of: history.map(\.ratio)),
            insideRange: inside.count, withRange: ranged.count)
    }
}

/// End dates under two readings of the history, or under the range the person gave when history is thin.
public struct PlanForecast: Equatable, Sendable {
    public enum Method: Equatable, Sendable {
        /// Monte Carlo over the actual/estimate ratios of comparable finished tasks.
        case empirical(sample: Int, runs: Int)
        /// Fewer comparable tasks than the threshold: the lowest, likely and highest estimates, no percentiles.
        case heuristic(sample: Int)
    }

    public struct Scenario: Equatable, Sendable {
        public enum Name: String, Sendable {
            case p50, p85, optimistic, likely, pessimistic
        }

        public var name: Name
        /// Planned end of every task the scenario could place.
        public var ends: [TaskItem.ID: Day]
        /// The latest end among them.
        public var end: Day?
    }

    public var method: Method
    public var scenarios: [Scenario]
    public var calibration: Calibration
    /// Tasks without an estimate: they stay out of every scenario.
    public var unestimated: [TaskItem.ID]

    public func scenario(_ name: Scenario.Name) -> Scenario? { scenarios.first { $0.name == name } }
}

public enum ForecastEngine {
    /// Comparable finished tasks needed before percentiles are shown. Experimental.
    public static let threshold = 20
    public static let runs = 200

    /// - Parameters:
    ///   - input: the plan to forecast, built the way replanning builds it.
    ///   - history: finished tasks with their first estimate and logged time.
    ///   - seed: fixes the simulation, so the same records give the same forecast.
    public static func forecast(
        _ input: PlanInput, history: [EstimateOutcome], seed: UInt64 = 1, in calendar: Calendar
    ) throws(PlanError) -> PlanForecast {
        let usable = history.filter { $0.estimateMinutes > 0 && $0.actualMinutes > 0 }
        let calibration = Calibration.of(usable)
        let unestimated = input.tasks.filter { !PlanEngine.isPinned($0) && ($0.estimateMinutes ?? 0) <= 0 }.map(\.id)

        guard usable.count >= threshold else {
            let runs: [(PlanForecast.Scenario.Name, (TaskItem) -> Int?)] = [
                (.optimistic, { $0.estimateLowMinutes ?? $0.estimateMinutes }),
                (.likely, { $0.estimateMinutes }),
                (.pessimistic, { $0.estimateHighMinutes ?? $0.estimateMinutes }),
            ]
            var scenarios: [PlanForecast.Scenario] = []
            for (name, effort) in runs {
                let ends = try plannedEnds(input, effort: effort, in: calendar)
                scenarios.append(PlanForecast.Scenario(name: name, ends: ends, end: ends.values.max()))
            }
            return PlanForecast(
                method: .heuristic(sample: usable.count), scenarios: scenarios, calibration: calibration,
                unestimated: unestimated)
        }

        // A task draws from its own kind when that kind alone reaches the threshold, otherwise from all.
        let all = usable.map(\.ratio)
        let byKind = Dictionary(grouping: usable, by: \.kind).compactMapValues { items in
            items.count >= threshold ? items.map(\.ratio) : nil
        }
        var generator = SplitMix64(seed: seed)
        var endsByTask: [TaskItem.ID: [Day]] = [:]
        var lastEnds: [Day] = []
        for _ in 0..<runs {
            let ends = try plannedEnds(
                input,
                effort: { task in
                    guard let estimate = task.estimateMinutes, estimate > 0 else { return nil }
                    let ratios = byKind[task.kind] ?? all
                    let ratio = ratios[Int(generator.next() % UInt64(ratios.count))]
                    return max(Int((Double(estimate) * ratio).rounded()), 1)
                }, in: calendar)
            for (id, day) in ends { endsByTask[id, default: []].append(day) }
            if let last = ends.values.max() { lastEnds.append(last) }
        }
        let scenarios = [(PlanForecast.Scenario.Name.p50, 50), (.p85, 85)].map { name, rank in
            PlanForecast.Scenario(
                name: name, ends: endsByTask.compactMapValues { percentile(rank, of: $0) },
                end: percentile(rank, of: lastEnds))
        }
        return PlanForecast(
            method: .empirical(sample: usable.count, runs: runs), scenarios: scenarios, calibration: calibration,
            unestimated: unestimated)
    }

    /// End of each task with every estimate at its lowest and at its highest. A task without a
    /// range uses its likely estimate at both ends; one without any estimate stays out.
    public static func endRange(_ input: PlanInput, in calendar: Calendar) throws(PlanError)
        -> [TaskItem.ID: ClosedRange<Day>]
    {
        let early = try plannedEnds(input, effort: { $0.estimateLowMinutes ?? $0.estimateMinutes }, in: calendar)
        let late = try plannedEnds(input, effort: { $0.estimateHighMinutes ?? $0.estimateMinutes }, in: calendar)
        return early.reduce(into: [:]) { result, item in
            if let end = late[item.key] { result[item.key] = min(item.value, end)...max(item.value, end) }
        }
    }

    /// Runs the plan engine with the effort `effort` gives each open task. Fixed tasks keep their dates.
    static func plannedEnds(
        _ input: PlanInput, effort: (TaskItem) -> Int?, in calendar: Calendar
    ) throws(PlanError) -> [TaskItem.ID: Day] {
        var input = input
        input.tasks = input.tasks.map { task in
            guard !PlanEngine.isPinned(task) else { return task }
            var task = task
            task.estimateMinutes = effort(task)
            return task
        }
        let proposal = try PlanEngine.propose(input, in: calendar)
        let open = Set(input.tasks.filter { ($0.estimateMinutes ?? 0) > 0 || PlanEngine.isPinned($0) }.map(\.id))
        return proposal.spans.filter { open.contains($0.key) }.mapValues(\.end)
    }

    static func percentile(_ rank: Int, of days: [Day]) -> Day? {
        guard !days.isEmpty else { return nil }
        let sorted = days.sorted()
        let position = Int((Double(rank) / 100 * Double(sorted.count)).rounded(.up))
        return sorted[min(max(position, 1), sorted.count) - 1]
    }
}

/// The chain of dependencies that ends last. Under the model's premises (the planned days hold and one
/// person works the plan), delaying any task on it delays the last end.
public enum CriticalPath {
    /// Task ids from the first task of the chain to the last. Empty when no dependency leads to the last end:
    /// a single task is not a path.
    public static func chain(
        spans: [TaskItem.ID: PlannedSpan], dependencies: [TaskDependency]
    ) -> [TaskItem.ID] {
        let predecessors = Dictionary(
            grouping: dependencies.filter { spans[$0.predecessorId] != nil }, by: \.successorId)
        // Ties broken by id so the same plan always draws the same path.
        func latest(_ ids: [TaskItem.ID]) -> TaskItem.ID? {
            ids.compactMap { id in spans[id].map { (id, $0.end) } }
                .max { ($0.1, $0.0.description) < ($1.1, $1.0.description) }?.0
        }
        // The last end reached through a dependency; a path needs at least one link.
        let candidates = spans.keys.filter { predecessors[$0] != nil }
        guard var current = latest(candidates),
            let last = latest(Array(spans.keys)), spans[current]?.end == spans[last]?.end
        else { return [] }
        var chain = [current]
        var seen: Set<TaskItem.ID> = [current]
        while let driving = latest((predecessors[current] ?? []).map(\.predecessorId)), seen.insert(driving).inserted {
            chain.append(driving)
            current = driving
        }
        return chain.reversed()
    }
}

/// Small deterministic generator, so a forecast can be reproduced from the same records.
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
