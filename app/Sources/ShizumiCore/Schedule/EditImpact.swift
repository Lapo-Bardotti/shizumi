import Foundation

/// What moving one task's planned days would cause, shown before anything is saved.
public struct EditImpact: Equatable, Sendable {
    /// The dates were marked as fixed. Moving them needs a confirmation of its own.
    public var movesFixedPlan = false
    /// The deadline the new end would pass. The deadline itself stays where it is.
    public var missedDeadline: Day?
    /// Tasks this one depends on that would still be running when it starts.
    public var unfinishedPredecessors: [TaskItem.ID] = []
    /// Tasks that depend on this one and are planned to start before it would end.
    public var overtakenSuccessors: [TaskItem.ID] = []
    /// Days that would go over capacity and are not over it today.
    public var newlyOverloadedDays: [Day] = []

    public init() {}

    public var isEmpty: Bool { self == EditImpact() }
}

public enum PlanEdit {
    /// `planned` are the open tasks with planned days in the whole workspace, the moved one included or not.
    public static func impact(
        moving task: TaskItem, to days: PlannedSpan?, among planned: [TaskItem], dependencies: [TaskDependency],
        availability: Availability, blocks: [TimeBlock], in calendar: Calendar
    ) -> EditImpact {
        var impact = EditImpact()
        guard days != task.plannedDays else { return impact }
        impact.movesFixedPlan = task.isPlanFixed && task.plannedDate != nil
        guard let days else { return impact }

        if let due = task.dueDate, days.end > due { impact.missedDeadline = due }
        let others = Dictionary(uniqueKeysWithValues: planned.filter { $0.id != task.id }.map { ($0.id, $0) })
        for dependency in dependencies {
            if dependency.successorId == task.id, let other = others[dependency.predecessorId]?.plannedDays,
                other.end >= days.start
            {
                impact.unfinishedPredecessors.append(dependency.predecessorId)
            }
            if dependency.predecessorId == task.id, let other = others[dependency.successorId]?.plannedDays,
                other.start <= days.end
            {
                impact.overtakenSuccessors.append(dependency.successorId)
            }
        }

        if availability.isConfigured {
            var moved = task
            moved.plannedDate = days.start
            moved.plannedEndDate = days.end
            let affected = days.days(in: calendar)
            func overloaded(_ tasks: [TaskItem]) -> Set<Day> {
                let loads = CapacityEngine.loads(
                    for: affected, availability: availability, blocks: blocks, tasks: tasks, in: calendar)
                return Set(loads.filter(\.isOverloaded).map(\.day))
            }
            let before = overloaded(Array(others.values) + (task.plannedDate == nil ? [] : [task]))
            impact.newlyOverloadedDays = overloaded(Array(others.values) + [moved]).subtracting(before).sorted()
        }
        return impact
    }
}
