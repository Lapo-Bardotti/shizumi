import Foundation

/// A task that comes back: finishing it creates the next occurrence (R10). The rule travels with the
/// open occurrence, so a series never has two open copies.
public struct TaskRecurrence: Equatable, Hashable, Codable, Sendable {
    public var cadence: RecurrenceCadence

    public init(cadence: RecurrenceCadence) {
        self.cadence = cadence
    }

    /// The same day one period later. Months keep the day of the month, clamped to the month's length.
    /// The clamped day becomes the new anchor (31st, 28th, 28th).
    public func next(_ day: Day) -> Day {
        switch cadence {
        case .days(let n): day.addingCivil(days: n)
        case .weeks(let n): day.addingCivil(days: 7 * n)
        case .months(let n): Day.civil(monthIndex: day.monthIndex + n, day: day.dayOfMonth)
        }
    }

    /// Dates of the next occurrence of `task`, finished on `finished`. Each date moves one period, and more
    /// while the planned start is still before the day it was finished: a late finish never creates overdue work.
    public func nextDates(of task: TaskItem, finished: Day) -> (planned: PlannedSpan?, due: Day?) {
        guard let start = task.plannedDate ?? task.dueDate else {
            return (PlannedSpan(start: next(finished), end: next(finished)), nil)
        }
        var anchor = next(start)
        var due = task.dueDate.map(next)
        while anchor <= finished {
            anchor = next(anchor)
            due = due.map(next)
        }
        guard let plannedStart = task.plannedDate else { return (nil, due) }
        let shift =
            Calendar.gregorianUTC.dateComponents(
                [.day], from: plannedStart.date(in: .gregorianUTC), to: anchor.date(in: .gregorianUTC)
            ).day ?? 0
        let end = task.plannedEndDate.map { $0.addingCivil(days: shift) } ?? anchor
        return (PlannedSpan(start: anchor, end: end), due)
    }
}
