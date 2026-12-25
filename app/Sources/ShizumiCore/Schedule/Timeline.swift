import Foundation

/// One task on the timeline, with three things kept apart: the plan, what happened, the baseline.
public struct TimelineRow: Identifiable, Equatable, Sendable {
    public var task: TaskItem
    public var status: SemanticStatus
    /// The current plan. Nil when the task has no end date: no bar is invented.
    public var planned: PlannedSpan?
    /// A planned day without an end, drawn as a point.
    public var plannedPoint: Day?
    /// From the day work started to the day it ended, or to today while it is in progress.
    public var actual: PlannedSpan?
    /// Where the baseline version had it.
    public var baseline: PlannedSpan?
    /// Tasks in view that must end before this one starts.
    public var predecessors: [TaskItem.ID]

    public var id: TaskItem.ID { task.id }
    /// Planned to start before a task it depends on ends.
    public var hasDependencyConflict = false
    public var isLate: Bool { planned.map { end in task.dueDate.map { end.end > $0 } ?? false } ?? false }
}

public struct TimelineGroup: Identifiable, Equatable, Sendable {
    /// Nil gathers the tasks without a project.
    public var project: Project?
    public var rows: [TimelineRow]
    public var milestones: [Milestone]
    /// The same rows under each deliverable, in the deliverables' order, then those without one.
    /// Empty when no row of the group has a deliverable: the group needs no subheadings.
    public var sections: [TimelineSection] = []

    public var id: String { project?.id.description ?? "none" }
}

/// Rows of one deliverable inside a project group.
public struct TimelineSection: Identifiable, Equatable, Sendable {
    /// Nil gathers the rows of the project with no deliverable.
    public var deliverable: Deliverable?
    public var rows: [TimelineRow]

    public var id: String { deliverable?.id.description ?? "none" }
}

public enum TimelineBuilder {
    /// Groups dated tasks by project. Tasks without any planned day go to `unscheduled` instead.
    public static func groups(
        tasks: [ScheduledTask], projects: [Project], milestones: [Milestone],
        dependencies: [TaskDependency], baseline: PlanVersion?, today: Day, in calendar: Calendar,
        deliverables: [Deliverable] = []
    ) -> [TimelineGroup] {
        let baselineSpans = Dictionary(
            (baseline?.entries ?? []).compactMap { entry in entry.span.map { (entry.taskId, $0) } },
            uniquingKeysWith: { first, _ in first })
        let dated = tasks.filter { $0.task.plannedDate != nil || $0.task.startedAt != nil }
        let visible = Set(dated.map(\.task.id))
        let spans = Dictionary(
            uniqueKeysWithValues: dated.compactMap { item in
                item.task.plannedDays.map { (item.task.id, $0) }
            })
        let incoming = Dictionary(
            grouping: dependencies.filter { visible.contains($0.predecessorId) }, by: \.successorId)

        let rows = dated.map { item -> TimelineRow in
            let task = item.task
            let actual = task.startedAt.map { start in
                PlannedSpan(
                    start: Day(start, in: calendar),
                    end: task.finishedAt.map { Day($0, in: calendar) } ?? max(today, Day(start, in: calendar)))
            }
            let before = (incoming[task.id] ?? []).map(\.predecessorId)
            var row = TimelineRow(
                task: task, status: item.status, planned: task.plannedSpan,
                plannedPoint: task.plannedSpan == nil ? task.plannedDate : nil, actual: actual,
                baseline: baselineSpans[task.id], predecessors: before)
            if let start = task.plannedDate {
                row.hasDependencyConflict = before.contains { (spans[$0]?.end).map { $0 >= start } == true }
            }
            return row
        }

        let byProject = Dictionary(grouping: rows, by: \.task.projectId)
        let marks = Dictionary(grouping: milestones, by: \.projectId)
        var groups = projects.compactMap { project -> TimelineGroup? in
            let rows = byProject[project.id] ?? []
            let marks = marks[project.id] ?? []
            guard !rows.isEmpty || !marks.isEmpty else { return nil }
            var group = TimelineGroup(
                project: project, rows: sorted(rows), milestones: marks.sorted { $0.day < $1.day })
            if group.rows.contains(where: { $0.task.deliverableId != nil }) {
                let own = deliverables.filter { $0.projectId == project.id }.sorted { $0.position < $1.position }
                let byDeliverable = Dictionary(grouping: group.rows, by: \.task.deliverableId)
                group.sections = own.compactMap { deliverable in
                    byDeliverable[deliverable.id].map { TimelineSection(deliverable: deliverable, rows: $0) }
                }
                // A task pointing at a deliverable that is not listed falls with the ones without.
                let listed = Set(own.map(\.id))
                let rest = group.rows.filter { $0.task.deliverableId.map(listed.contains) != true }
                if !rest.isEmpty { group.sections.append(TimelineSection(deliverable: nil, rows: rest)) }
                group.rows = group.sections.flatMap(\.rows)
            }
            return group
        }
        let loose = byProject[nil] ?? []
        let looseMarks = marks[nil] ?? []
        if !loose.isEmpty || !looseMarks.isEmpty {
            groups.append(
                TimelineGroup(project: nil, rows: sorted(loose), milestones: looseMarks.sorted { $0.day < $1.day }))
        }
        return groups
    }

    /// Open tasks with no planned day and no reserved block, the ones the drawer offers to schedule.
    public static func unscheduled(
        tasks: [ScheduledTask], blocks: [TimeBlock]
    ) -> [TaskItem] {
        let reserved = Set(blocks.compactMap(\.taskId))
        return tasks.filter {
            $0.task.plannedDate == nil && !reserved.contains($0.task.id)
                && ($0.status == .notStarted || $0.status == .active)
        }.map(\.task)
    }

    private static func sorted(_ rows: [TimelineRow]) -> [TimelineRow] {
        rows.sorted {
            let left = $0.planned?.start ?? $0.plannedPoint ?? $0.actual?.start
            let right = $1.planned?.start ?? $1.plannedPoint ?? $1.actual?.start
            if left != right { return (left?.iso ?? "9") < (right?.iso ?? "9") }
            return $0.task.number < $1.task.number
        }
    }
}
