import Foundation

/// What ranking reads besides the task itself: who waits on it, how risky its project is and when the
/// project's goal is due.
public struct RankingFacts: Equatable, Sendable {
    /// Open tasks waiting on each task.
    public var dependents: [TaskItem.ID: Int]
    /// Highest score of the open, assessed risks of each project.
    public var projectRisk: [Project.ID: Int]
    /// Target date of each active project that has one.
    public var projectTargets: [Project.ID: Day]

    public init(
        dependents: [TaskItem.ID: Int] = [:], projectRisk: [Project.ID: Int] = [:],
        projectTargets: [Project.ID: Day] = [:]
    ) {
        self.dependents = dependents
        self.projectRisk = projectRisk
        self.projectTargets = projectTargets
    }

    /// - Parameter open: tasks not finished or canceled. A dependency on a closed task waits on nothing.
    public init(open: Set<TaskItem.ID>, dependencies: [TaskDependency], risks: [RiskItem], projects: [Project]) {
        let waiting = dependencies.filter { open.contains($0.predecessorId) && open.contains($0.successorId) }
        dependents = Dictionary(grouping: waiting, by: \.predecessorId).mapValues(\.count)
        projectRisk = Dictionary(
            risks.filter { $0.status == .open && $0.kind == .risk }.compactMap { risk in
                risk.score.map { (risk.projectId, $0) }
            }, uniquingKeysWith: max)
        projectTargets = Dictionary(
            uniqueKeysWithValues: projects.compactMap { project in
                project.status == .active ? project.targetDate.map { (project.id, $0) } : nil
            })
    }

    /// The task's own deadline or its project's target, whichever comes first.
    public func date(of task: TaskItem) -> Day? {
        [task.dueDate, task.projectId.flatMap { projectTargets[$0] }].compactMap { $0 }.min()
    }

    public func risk(of task: TaskItem) -> Int? { task.projectId.flatMap { projectRisk[$0] } }
}

/// The order replanning serves open tasks in. Each step is a reason that can be said in words; there is
/// no weighted score (no universal priority formula). Dependencies still come first in the engine.
public enum WorkRanking {
    /// Nearest real date first (deadline or project target), then the task more work waits on, then the
    /// riskier project, then the explicit priority, then creation order.
    public static func sorted(_ tasks: [TaskItem], facts: RankingFacts) -> [TaskItem] {
        tasks.sorted { key($0, facts) < key($1, facts) }
    }

    static func key(_ task: TaskItem, _ facts: RankingFacts) -> (String, Int, Int, Int, Int) {
        (
            facts.date(of: task)?.iso ?? "9", -(facts.dependents[task.id] ?? 0), -(facts.risk(of: task) ?? 0),
            task.priority?.rawValue ?? 9, task.number
        )
    }
}
