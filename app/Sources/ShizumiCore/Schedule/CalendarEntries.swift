import Foundation

/// One thing shown on a calendar day. Each kind is drawn differently and named in words.
public struct CalendarEntry: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// An interval reserved for a task, a commitment, or an outside event.
        case block(TimeBlock)
        /// The task's deadline: a marker, not an interval.
        case deadline(TaskItem)
        case milestone(Milestone)
        /// A day the task is planned on, when it has no reserved block on that day.
        case planned(TaskItem)
    }

    public var kind: Kind
    public var title: String
    /// Minutes from midnight on this day, for timed blocks only.
    public var minutes: Range<Int>?

    public var id: String {
        switch kind {
        case .block(let block): "block-\(block.id)"
        case .deadline(let task): "due-\(task.id)"
        case .milestone(let milestone): "milestone-\(milestone.id)"
        case .planned(let task): "plan-\(task.id)"
        }
    }

    public var isTimed: Bool { minutes != nil }
}

public enum CalendarBuilder {
    /// Entries per day: all-day ones first, then timed ones by start. The same task is never copied,
    /// only shown where its dates say.
    public static func entries(
        for days: [Day], tasks: [ScheduledTask], milestones: [Milestone], blocks: [TimeBlock], in calendar: Calendar
    ) -> [Day: [CalendarEntry]] {
        let titles = Dictionary(uniqueKeysWithValues: tasks.map { ($0.task.id, $0.task.title) })
        let visible = tasks.filter { $0.status != .canceled }
        var result: [Day: [CalendarEntry]] = [:]
        for day in days {
            var allDay: [CalendarEntry] = []
            var timed: [CalendarEntry] = []
            for milestone in milestones where milestone.day == day {
                allDay.append(CalendarEntry(kind: .milestone(milestone), title: milestone.title))
            }
            for item in visible {
                if item.task.dueDate == day {
                    allDay.append(CalendarEntry(kind: .deadline(item.task), title: item.task.title))
                }
                let isReserved = blocks.contains { $0.taskId == item.id && $0.minutes(on: day, in: calendar) != nil }
                if !isReserved, item.task.plannedDays?.contains(day) == true {
                    allDay.append(CalendarEntry(kind: .planned(item.task), title: item.task.title))
                }
            }
            for block in blocks {
                // A block of a task outside the filter is not drawn; it still counts for capacity.
                if let taskID = block.taskId, titles[taskID] == nil { continue }
                guard let minutes = block.minutes(on: day, in: calendar) else { continue }
                let title = block.taskId.flatMap { titles[$0] } ?? block.title
                if block.isAllDay {
                    allDay.append(CalendarEntry(kind: .block(block), title: title))
                } else {
                    timed.append(CalendarEntry(kind: .block(block), title: title, minutes: minutes))
                }
            }
            timed.sort { ($0.minutes?.lowerBound ?? 0, $0.id) < ($1.minutes?.lowerBound ?? 0, $1.id) }
            if !allDay.isEmpty || !timed.isEmpty { result[day] = allDay + timed }
        }
        return result
    }
}
