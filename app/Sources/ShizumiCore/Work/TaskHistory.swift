import Foundation

/// One line of a task's history: a field that changed, or a part of the task (checklist, criteria,
/// dependencies, decisions, attachments, logged time) that was edited. Column moves have their own,
/// richer history (`TaskStatusChange`) and are left out here.
public struct TaskFieldChange: Identifiable, Equatable, Sendable {
    public var id: String
    public var occurredAt: Date
    public var actor: ActionLogEntry.Actor
    public var source: String
    /// A `TaskItem` property name for a field, or the logged action for a part of the task.
    public var field: String
    /// Nil when there was no value, or for a part of the task. Long text is logged as "…".
    public var old: String?
    public var new: String?

    public init(
        id: String, occurredAt: Date, actor: ActionLogEntry.Actor, source: String, field: String, old: String? = nil,
        new: String? = nil
    ) {
        self.id = id
        self.occurredAt = occurredAt
        self.actor = actor
        self.source = source
        self.field = field
        self.old = old
        self.new = new
    }
}

public enum TaskHistory {
    /// Actions that change a part of the task without a field diff.
    public static let partActions: Set<String> = [
        "task.checklist", "task.criteria", "task.criteria.change", "task.dependency.add", "task.dependency.remove",
        "task.decision",
        "task.attachment.add", "task.attachment.remove", "task.time.log", "task.time.delete",
    ]

    /// Every field change in `log`, in the log's order, one line per field. Entries whose diff cannot be read
    /// are skipped rather than guessed.
    public static func fieldChanges(_ log: [ActionLogEntry]) -> [TaskFieldChange] {
        log.flatMap { entry -> [TaskFieldChange] in
            if partActions.contains(entry.action) {
                return [
                    TaskFieldChange(
                        id: entry.id.description, occurredAt: entry.occurredAt, actor: entry.actor,
                        source: entry.source, field: entry.action)
                ]
            }
            guard entry.action == "task.update", let data = entry.diff?.data(using: .utf8),
                let diff = try? JSONDecoder().decode([String: [String?]].self, from: data)
            else { return [] }
            return diff.keys.sorted().filter { $0 != "columnId" }.compactMap { field in
                guard let values = diff[field], values.count == 2 else { return nil }
                return TaskFieldChange(
                    id: "\(entry.id)-\(field)", occurredAt: entry.occurredAt, actor: entry.actor,
                    source: entry.source, field: field, old: values[0], new: values[1])
            }
        }
    }
}
