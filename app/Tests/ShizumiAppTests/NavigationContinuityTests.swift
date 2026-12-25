import Foundation
import ShizumiCore
import ShizumiStore
import Testing

@testable import ShizumiApp

/// an interrupted transition leaves a consistent state, and what the app keeps per screen
/// (sidebar selection, Activities filters and selection, Schedule scale and period) survives a round trip.
@MainActor
@Suite("Navigation continuity")
struct NavigationContinuityTests {
    let database: AppDatabase
    let defaults: UserDefaults
    let model: AppModel
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        database = try AppDatabase.inMemory()
        defaults = try #require(UserDefaults(suiteName: "test.continuity.\(UUID().uuidString)"))
        model = try AppModel(database: database, defaults: defaults, now: { [now] in now })
        model.completeOnboarding(preset: nil)
    }

    var activities: ActivitiesModel { model.activities }
    var schedule: ScheduleModel { model.schedule }
    var columns: [WorkflowColumn] {
        activities.snapshot.columns.filter { $0.workflowId == activities.snapshot.workflows[0].id }
    }

    func add(_ title: String) throws -> TaskItem { try #require(activities.createTask(TaskDraft(title: title))) }
    func column(of id: TaskItem.ID) throws -> WorkflowColumn.ID {
        try #require(try database.taskDetail(id)).task.columnId
    }

    /// What the views do on the way out of one destination and into another.
    func goAwayAndBack() {
        model.home.visit()
        model.home.leave()
        schedule.refresh()
    }

    @Test("leaving a destination and coming back keeps the sidebar, Activities and Cronograma as they were")
    func roundTrip() throws {
        let alfa = try add("Alfa")
        try add("Beta")
        activities.filter.text = "Alfa"
        activities.mode = .board
        activities.selection = [alfa.id]
        activities.inspectedTaskID = alfa.id
        schedule.layout.mode = .calendar
        schedule.layout.calendarScale = .month
        schedule.step(1)
        let (period, anchor) = (schedule.period, schedule.anchor)

        goAwayAndBack()
        #expect(model.resolvedSelection(.schedule) == .schedule)
        #expect(activities.rows.map(\.task.title) == ["Alfa"])
        #expect(activities.mode == .board)
        #expect(activities.selection == [alfa.id])
        #expect(activities.inspectedTaskID == alfa.id)
        #expect(schedule.scale == .month)
        #expect(schedule.anchor == anchor)
        #expect(schedule.period == period)

        // Reordering the sidebar keeps the destination on screen.
        model.nudge(.schedule, by: -1)
        #expect(model.resolvedSelection(.schedule) == .schedule)

        // Filters and scale are kept across a relaunch; the period starts again from today.
        let relaunched = try AppModel(database: database, defaults: defaults, now: { [now] in now })
        #expect(relaunched.activities.filter.text == "Alfa")
        #expect(relaunched.activities.mode == .board)
        #expect(relaunched.schedule.layout.mode == .calendar)
        #expect(relaunched.schedule.scale == .month)
        #expect(relaunched.schedule.anchor == relaunched.schedule.today)
    }

    @Test("a move interrupted by another drag writes nothing; only the last one waits and lands")
    func interruptedMove() throws {
        let (a, b, c, d) = try (add("A"), add("B"), add("C"), add("D"))
        let doing = BoardLane(kind: .column(columns[2]))
        activities.requestMove([a.id, b.id], to: doing)
        activities.selection = [c.id]
        activities.requestMove([c.id], to: doing)
        #expect(activities.pendingMove?.taskIDs == [c.id])

        activities.requestMove([d.id], to: doing)
        activities.mode = .board
        #expect(activities.pendingMove?.taskIDs == [d.id])
        #expect(try column(of: c.id) == columns[0].id)
        #expect(try column(of: d.id) == columns[0].id)
        #expect(activities.selection == [c.id])

        activities.confirmPendingMove()
        #expect(try column(of: c.id) == columns[0].id)
        #expect(try column(of: d.id) == columns[2].id)
        #expect(activities.lanes.flatMap(\.rows).count == activities.rows.count)

        activities.requestMove([c.id], to: doing)
        activities.pendingMove = nil
        #expect(try column(of: c.id) == columns[0].id)
    }

    @Test("a reschedule interrupted by another, or by a change made elsewhere, never writes stale dates")
    func interruptedReschedule() throws {
        let today = schedule.today
        var draft = TaskDraft(title: "Reunião")
        draft.plannedDate = today
        let task = try database.createTask(
            draft, in: model.workspace.id, context: ChangeContext(now: now, source: "test"))
        try database.updateTask(task.id, context: ChangeContext(now: now, source: "test")) { $0.isPlanFixed = true }
        schedule.refresh()
        func planned() throws -> Day? { try #require(try database.taskDetail(task.id)).task.plannedDate }

        schedule.shift(task.id, byDays: 1)
        schedule.shift(task.id, byDays: 3)
        #expect(schedule.pendingEdit?.start == today.adding(days: 3, in: schedule.calendar))
        #expect(try planned() == today)
        schedule.confirmPendingEdit()
        #expect(try planned() == today.adding(days: 3, in: schedule.calendar))

        // The record changed while the confirmation was up: the old proposal does not overwrite it.
        schedule.shift(task.id, byDays: 1)
        try database.updateTask(task.id, context: ChangeContext(now: now, source: "test")) {
            $0.title = "Reunião com o cliente"
        }
        schedule.confirmPendingEdit()
        #expect(try planned() == today.adding(days: 3, in: schedule.calendar))
        #expect(schedule.pendingEdit == nil)
        #expect(schedule.errorMessage != nil)
    }

    @Test(
        "any mix of steps, modes, scales and zoom keeps the reference day on screen, and undoing it restores the period"
    )
    func periodKeepsReference() {
        let start = schedule.anchor
        let original = schedule.period
        for mode in ScheduleMode.allCases {
            for scale in ScheduleScale.allCases {
                for zooms in [0, 1, 3] {
                    schedule.layout.mode = mode
                    if mode == .timeline {
                        schedule.layout.timelineScale = scale
                    } else {
                        schedule.layout.calendarScale = scale
                    }
                    for _ in 0..<zooms { schedule.zoom(in: true) }
                    schedule.step(1)
                    // The mode switch lands between the two steps, as when a click interrupts a transition.
                    schedule.layout.mode = mode == .timeline ? .calendar : .timeline
                    schedule.layout.mode = mode
                    #expect(schedule.period.contains(schedule.anchor), "\(mode) \(scale) zoom \(zooms)")
                    schedule.step(-1)
                    #expect(schedule.period.contains(schedule.anchor), "\(mode) \(scale) zoom \(zooms)")
                    schedule.layout = ScheduleLayout()
                    schedule.anchor = start
                }
            }
        }
        #expect(schedule.period == original)
    }
}
