import Foundation
import Testing

@testable import ShizumiCore

@Suite("Task recurrence (R10)")
struct TaskRecurrenceTests {
    func day(_ iso: String) -> Day { Day(iso: iso)! }

    func task(from start: String? = nil, to end: String? = nil, due: String? = nil) -> TaskItem {
        TaskItem(
            workspaceId: Workspace.ID(), number: 1, columnId: WorkflowColumn.ID(), title: "Fechar o mês",
            plannedDate: start.map(day), plannedEndDate: end.map(day), dueDate: due.map(day), createdAt: .now)
    }

    @Test("each cadence moves the dates one period, keeping the planned length")
    func cadences() {
        let weekly = TaskRecurrence(cadence: .weekly)
        let next = weekly.nextDates(
            of: task(from: "2026-12-07", to: "2026-12-08", due: "2026-12-09"), finished: day("2026-12-08"))
        #expect(next.planned == PlannedSpan(start: day("2026-12-14"), end: day("2026-12-15")))
        #expect(next.due == day("2026-12-16"))

        let monthly = TaskRecurrence(cadence: .monthly)
        #expect(monthly.next(day("2027-01-31")) == day("2027-02-28"))
        #expect(TaskRecurrence(cadence: .days(2)).next(day("2026-12-31")) == day("2027-01-02"))
    }

    @Test("a late finish skips the periods already past instead of creating overdue work")
    func lateFinish() {
        let weekly = TaskRecurrence(cadence: .weekly)
        let next = weekly.nextDates(of: task(from: "2026-12-01", due: "2026-12-01"), finished: day("2026-12-16"))
        #expect(next.planned?.start == day("2026-12-22"))
        #expect(next.due == day("2026-12-22"))
    }

    @Test("a task with no dates gets its next one a period after it was finished")
    func noDates() {
        let next = TaskRecurrence(cadence: .weekly).nextDates(of: task(), finished: day("2026-12-07"))
        #expect(next.planned?.start == day("2026-12-14"))
        #expect(next.due == nil)
    }
}
