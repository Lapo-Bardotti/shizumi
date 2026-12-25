import Foundation

/// A condition found in the data that may deserve an entry in the risk register.
/// A signal carries its evidence and changes nothing: no date moves and no risk is created by itself.
public struct RiskSignal: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// An open task waits for another open task that is blocked.
        case blockedDependency(task: TaskItem.ID, blockedBy: TaskItem.ID, reason: String)
        /// The estimated effort due by `due` is larger than the time available until then.
        /// `unknownEffortTasks` are due in the same period and have no estimate: they are not counted as zero.
        case effortAboveCapacity(
            due: Day, effortMinutes: Int, capacityMinutes: Int, tasks: [TaskItem.ID], unknownEffortTasks: Int)
        /// A task in progress for longer than most finished tasks took, with the sample behind the comparison.
        case agedItem(task: TaskItem.ID, ageDays: Int, expectedDays: Int, sample: Int)
        /// The project's scope (included or excluded) was rewritten after it had been set, `changes` times
        /// since `since`, the last on `lastChangedAt`. Setting it the first time is not a change.
        case scopeChanged(fields: [String], changes: Int, lastChangedAt: Date, since: Date)
    }

    public var projectId: Project.ID?
    public var kind: Kind

    public var id: String {
        let project = projectId?.description ?? "none"
        switch kind {
        case .blockedDependency(let task, let blockedBy, _): return "blocked-\(task)-\(blockedBy)"
        case .effortAboveCapacity(let due, _, _, _, _): return "effort-\(project)-\(due)"
        case .agedItem(let task, _, _, _): return "aged-\(task)"
        case .scopeChanged: return "scope-\(project)"
        }
    }
}

public enum RiskTriggers {
    /// Deadlines further away than this are not "near" yet.
    public static let nearDays = 14
    /// Below this many finished tasks there is no history to compare an age against.
    public static let minimumSample = 5
    /// Finished tasks older than this say little about how work flows now.
    public static let historyDays = 90

    public static func signals(
        tasks: [ScheduledTask], dependencies: [TaskDependency], availability: Availability, blocks: [TimeBlock],
        now: Date, in calendar: Calendar, projectLog: [ActionLogEntry] = []
    ) -> [RiskSignal] {
        blockedDependencies(tasks: tasks, dependencies: dependencies)
            + effortAboveCapacity(
                tasks: tasks, availability: availability, blocks: blocks, today: Day(now, in: calendar), in: calendar)
            + agedItems(tasks: tasks, now: now)
            + scopeChanges(in: projectLog, now: now)
    }

    /// The scope fields of a project, as named in the "project.update" diff.
    public static let scopeFields = ["scopeIncluded", "scopeExcluded"]

    /// One signal per project whose scope was rewritten in the last `nearDays` days.
    /// Only a change of a scope that already existed counts; writing it down the first time does not.
    public static func scopeChanges(in log: [ActionLogEntry], now: Date, days: Int = nearDays) -> [RiskSignal] {
        let since = now.addingTimeInterval(-Double(days) * 86_400)
        var found: [String: (fields: Set<String>, changes: Int, last: Date)] = [:]
        for entry in log where entry.entityType == "project" && entry.action == "project.update" {
            guard entry.occurredAt >= since, entry.occurredAt <= now, let text = entry.diff,
                let diff = try? JSONDecoder().decode([String: [String?]].self, from: Data(text.utf8))
            else { continue }
            let fields = scopeFields.filter { diff[$0]?.first.flatMap { $0 } != nil }
            guard !fields.isEmpty else { continue }
            var current = found[entry.entityId] ?? ([], 0, entry.occurredAt)
            current.fields.formUnion(fields)
            current.changes += 1
            current.last = max(current.last, entry.occurredAt)
            found[entry.entityId] = current
        }
        return found.compactMap { id, value -> RiskSignal? in
            guard let uuid = UUID(uuidString: id) else { return nil }
            return RiskSignal(
                projectId: Project.ID(uuid),
                kind: .scopeChanged(
                    fields: scopeFields.filter(value.fields.contains), changes: value.changes,
                    lastChangedAt: value.last, since: since))
        }
        .sorted { $0.id < $1.id }
    }

    public static func blockedDependencies(tasks: [ScheduledTask], dependencies: [TaskDependency]) -> [RiskSignal] {
        let byID = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
        return dependencies.compactMap { dependency -> RiskSignal? in
            guard let waiting = byID[dependency.successorId], waiting.isOpen,
                let blocker = byID[dependency.predecessorId], blocker.isOpen,
                let reason = blocker.task.blockedReason
            else { return nil }
            return RiskSignal(
                projectId: waiting.task.projectId,
                kind: .blockedDependency(task: waiting.id, blockedBy: blocker.id, reason: reason))
        }
        .sorted { $0.id < $1.id }
    }

    /// One signal per project at most: the first near deadline by which its open, estimated work no longer
    /// fits in the time available from today. Capacity is the person's whole availability minus commitments,
    /// so work of other projects in the same days makes the real room smaller, never larger.
    public static func effortAboveCapacity(
        tasks: [ScheduledTask], availability: Availability, blocks: [TimeBlock], today: Day,
        nearDays: Int = nearDays, in calendar: Calendar
    ) -> [RiskSignal] {
        // Without availability there is nothing to compare the effort against.
        guard availability.isConfigured else { return [] }
        let last = today.adding(days: nearDays, in: calendar)
        let near = tasks.filter { item in
            item.isOpen && item.task.dueDate.map { today <= $0 && $0 <= last } == true
        }
        var capacityThrough: [Day: Int] = [:]
        var total = 0
        for day in PlannedSpan(start: today, end: last).days(in: calendar) {
            let gross = availability.grossMinutes(on: day, in: calendar)
            total += gross - CapacityEngine.unavailableMinutes(on: day, gross: gross, blocks: blocks, in: calendar)
            capacityThrough[day] = total
        }
        return Dictionary(grouping: near, by: \.task.projectId).compactMap { project, items -> RiskSignal? in
            for due in Set(items.compactMap(\.task.dueDate)).sorted() {
                let dueByThen = items.filter { ($0.task.dueDate ?? due) <= due }
                let effort = dueByThen.compactMap(\.task.estimateMinutes).reduce(0, +)
                let capacity = capacityThrough[due] ?? 0
                guard effort > capacity else { continue }
                return RiskSignal(
                    projectId: project,
                    kind: .effortAboveCapacity(
                        due: due, effortMinutes: effort, capacityMinutes: capacity,
                        tasks: dueByThen.sorted { $0.task.number < $1.task.number }.map(\.id),
                        unknownEffortTasks: dueByThen.filter { $0.task.estimateMinutes == nil }.count))
            }
            return nil
        }
        .sorted { $0.id < $1.id }
    }

    /// Tasks in progress for longer than 85% of the tasks finished in the last `historyDays` took.
    /// With fewer than `minimumSample` of those, nothing is reported: there is no expectation to exceed.
    public static func agedItems(
        tasks: [ScheduledTask], now: Date, historyDays: Int = historyDays, minimumSample: Int = minimumSample
    ) -> [RiskSignal] {
        let window = DateInterval(start: now.addingTimeInterval(-Double(historyDays) * 86_400), end: now)
        let finished = tasks.filter { $0.status == .finished && $0.task.finishedAt.map(window.contains) == true }
        let cycles = FlowRules.cycleDays(of: finished)
        guard cycles.count >= minimumSample, let expected = FlowRules.percentile(85, of: cycles) else { return [] }
        let expectedDays = Int(expected.rounded(.up))
        return FlowRules.ages(of: tasks.filter { $0.status == .active }, now: now)
            .filter { $0.days > expectedDays }
            .map { age in
                RiskSignal(
                    projectId: age.task.projectId,
                    kind: .agedItem(
                        task: age.task.id, ageDays: age.days, expectedDays: expectedDays, sample: cycles.count))
            }
    }
}
