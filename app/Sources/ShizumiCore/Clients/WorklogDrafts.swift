import Foundation

/// Drafts of the work log taken from calendar commitments. A commitment can become a
/// draft after its time; it is never marked as done by itself.
public enum WorklogDrafts {
    /// How far back a finished commitment is still offered.
    public static let days = 7

    /// Timed commitments that already ended in the last `days` days and have no calendar draft yet, newest first.
    /// Each is the draft `fromEvent` makes.
    public static func fromCalendar(
        blocks: [TimeBlock], activities: [WorkActivity], workspace: Workspace.ID, now: Date, days: Int = days
    ) -> [WorkActivity] {
        let since = now.addingTimeInterval(-Double(days) * 86_400)
        let logged = activities.filter { $0.origin == .calendar }
        let linked = Set(logged.compactMap(\.timeBlockId))
        // Drafts saved before activities kept the link are matched by title and start.
        let drafted = Set(logged.map { "\($0.title)|\($0.occurredAt.timeIntervalSince1970)" })
        return
            blocks
            .filter { $0.kind != .execution }
            .compactMap { block -> WorkActivity? in
                guard let start = block.startsAt, let end = block.endsAt, end <= now, end >= since,
                    !linked.contains(block.id), !drafted.contains("\(block.title)|\(start.timeIntervalSince1970)")
                else { return nil }
                return fromEvent(block, task: nil, workspace: workspace, now: now)
            }
            .sorted { $0.occurredAt > $1.occurredAt }
    }

    /// "Registrar atividade" from a calendar event: its title (the task's, for time reserved for a task), the
    /// task's project when the event is linked to one, and a link back to the event. Always planned and without
    /// duration: saying it happened and how long it took is the person's act, because a commitment's length
    /// proves neither presence nor hours. Nil for an all-day block.
    public static func fromEvent(
        _ block: TimeBlock, task: TaskItem?, workspace: Workspace.ID, now: Date
    ) -> WorkActivity? {
        guard let start = block.startsAt, let end = block.endsAt, end > start else { return nil }
        let task = task.flatMap { $0.id == block.taskId ? $0 : nil }
        var draft = WorkActivity(
            workspaceId: workspace, projectId: task?.projectId, taskIds: task.map { [$0.id] } ?? [],
            title: task?.title ?? block.title, kind: task == nil ? .meeting : .implementation, state: .planned,
            occurredAt: start, timeZoneIdentifier: block.timeZoneIdentifier,
            origin: .calendar, createdAt: now)
        draft.timeBlockId = block.id
        return draft
    }
}
