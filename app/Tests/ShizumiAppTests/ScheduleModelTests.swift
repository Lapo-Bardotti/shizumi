import Foundation
import ShizumiCore
import ShizumiStore
import Testing

@testable import ShizumiApp
@testable import ShizumiCore

@MainActor
@Suite("Schedule model")
struct ScheduleModelTests {
    let database: AppDatabase
    let workspace: Workspace
    let model: ScheduleModel
    let undoManager = UndoManager()
    let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        calendar.firstWeekday = 2
        return calendar
    }()
    /// Monday 2026-12-07, 09:00 in São Paulo.
    let now: Date

    var context: ChangeContext { ChangeContext(now: now, source: "test") }

    init() throws {
        database = try AppDatabase.inMemory()
        let start = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 9))!
        now = start
        workspace = try database.loadOrCreateWorkspace(now: start)
        model = ScheduleModel(
            database: database, workspaceID: workspace.id, calendar: calendar, defaults: nil, now: { start })
        undoManager.groupsByEvent = false
        model.undoManager = undoManager
    }

    func day(_ iso: String) -> Day { Day(iso: iso)! }

    @discardableResult
    func task(
        _ title: String, estimate: Int? = nil, from start: String? = nil, to end: String? = nil, due: String? = nil
    ) throws -> TaskItem {
        var draft = TaskDraft(title: title)
        draft.estimateMinutes = estimate
        draft.plannedDate = start.map(day)
        draft.dueDate = due.map(day)
        let created = try database.createTask(draft, in: workspace.id, context: context)
        defer { model.refresh() }
        guard let end else { return created }
        return try database.updateTask(created.id, context: context) { $0.plannedEndDate = Day(iso: end) }
    }

    func stored(_ id: TaskItem.ID) throws -> TaskItem { try #require(try database.taskDetail(id)).task }

    var weekdays: Availability { Availability(minutesByWeekday: [0, 240, 240, 240, 240, 240, 0]) }

    @Test("each mode and scale shows its period, and changing them keeps the reference day")
    func periods() {
        model.anchor = day("2026-12-09")
        model.layout.mode = .calendar
        model.layout.calendarScale = .day
        #expect(model.period == PlannedSpan(start: day("2026-12-09"), end: day("2026-12-09")))
        model.layout.calendarScale = .week
        #expect(model.period == PlannedSpan(start: day("2026-12-07"), end: day("2026-12-13")))
        model.layout.calendarScale = .month
        #expect(model.period == PlannedSpan(start: day("2026-11-30"), end: day("2027-01-03")))
        #expect(model.days.count == 35)

        model.layout.mode = .timeline
        model.layout.timelineScale = .day
        #expect(model.period == PlannedSpan(start: day("2026-12-07"), end: day("2026-12-20")))
        model.layout.timelineScale = .month
        #expect(model.period == PlannedSpan(start: day("2026-12-01"), end: day("2027-05-31")))
        #expect(model.anchor == day("2026-12-09"))

        // Zoomed, the timeline shows the zoom's days from the start of the week and steps half a screen.
        model.layout.timelineScale = .week
        model.zoom(in: true)
        #expect(model.period == PlannedSpan(start: day("2026-12-07"), end: day("2027-01-12")))
        #expect(model.days.count == 37)
        model.step(1)
        #expect(model.anchor == day("2026-12-27"))
        model.step(-1)

        model.layout.mode = .calendar
        model.step(1)
        #expect(model.anchor == day("2027-01-09"))
        model.goToToday()
        #expect(model.anchor == day("2026-12-07"))
    }

    @Test("an undated task is scheduled as a point, with no invented duration, and undo takes it back")
    func scheduleUnscheduled() throws {
        let loose = try task("Ligar para o contador", estimate: 30)
        #expect(model.unscheduled.map(\.id) == [loose.id])

        model.requestDates(for: loose.id, start: day("2026-12-09"), end: nil)
        #expect(model.pendingEdit == nil)
        #expect(model.unscheduled.isEmpty)
        let row = try #require(model.groups.first?.rows.first)
        #expect(row.planned == nil)
        #expect(row.plannedPoint == day("2026-12-09"))
        #expect(try stored(loose.id).plannedEndDate == nil)

        undoManager.undo()
        #expect(model.unscheduled.map(\.id) == [loose.id])
        undoManager.redo()
        #expect(model.unscheduled.isEmpty)
    }

    @Test("a move with consequences waits for confirmation and never touches the deadline")
    func moveWithImpact() throws {
        let work = try task("Entrega", estimate: 60, from: "2026-12-08", to: "2026-12-09", due: "2026-12-10")

        model.shift(work.id, byDays: 1)
        #expect(model.pendingEdit == nil)
        #expect(try stored(work.id).plannedSpan == PlannedSpan(start: day("2026-12-09"), end: day("2026-12-10")))

        model.extend(work.id, byDays: 2)
        let pending = try #require(model.pendingEdit)
        #expect(pending.impact.missedDeadline == day("2026-12-10"))
        // Nothing was written yet.
        #expect(try stored(work.id).plannedEndDate == day("2026-12-10"))

        model.confirmPendingEdit()
        let saved = try stored(work.id)
        #expect(saved.plannedEndDate == day("2026-12-12"))
        #expect(saved.dueDate == day("2026-12-10"))
        #expect(model.groups.first?.rows.first?.isLate == true)

        undoManager.undo()
        #expect(try stored(work.id).plannedEndDate == day("2026-12-10"))
    }

    @Test("moving fixed dates asks first; canceling writes nothing")
    func fixedDates() throws {
        let work = try task("Reunião de entrega", from: "2026-12-08", to: "2026-12-08")
        try database.updateTask(work.id, context: context) { $0.isPlanFixed = true }
        model.refresh()
        model.shift(work.id, byDays: 1)
        #expect(model.pendingEdit?.impact.movesFixedPlan == true)
        model.pendingEdit = nil
        #expect(try stored(work.id).plannedDate == day("2026-12-08"))
    }

    @Test("capacity uses every planned task, and a simulation changes the numbers without saving")
    func capacityAndSimulation() throws {
        try database.saveAvailability(weekdays, for: workspace.id)
        let project = try database.createProject(named: "Site", in: workspace.id, context: context)
        try task("Fora do filtro", estimate: 300, from: "2026-12-07", to: "2026-12-07")
        model.layout.mode = .calendar
        model.layout.calendarScale = .week

        var filter = TaskFilter()
        filter.projectIDs = [project.id]
        model.filter = filter
        #expect(model.groups.isEmpty)
        let monday = try #require(model.loads.first)
        #expect(monday.plannedMinutes == 300)
        #expect(monday.isOverloaded)
        #expect(model.weekLoads.first?.isOverloaded == false)

        model.simulation = Availability(minutesByWeekday: [0, 360, 240, 240, 240, 240, 0])
        #expect(model.loads.first?.isOverloaded == false)
        #expect(
            try database.schedule(
                ActivitiesQuery(
                    workspaceID: workspace.id, filter: TaskFilter(), sort: TaskSort(), today: day("2026-12-07"),
                    endOfWeek: day("2026-12-13"))
            ).availability == weekdays)
        model.simulation = nil
        #expect(model.loads.first?.isOverloaded == true)
    }

    @Test("replanning serves first the task others wait on, and gives each end a range from min and max")
    func replanRanking() throws {
        try database.saveAvailability(weekdays, for: workspace.id)
        let first = try task("Primeira", estimate: 240)
        let blocker = try database.updateTask(try task("Libera a terceira", estimate: 240).id, context: context) {
            $0.estimateLowMinutes = 120
            $0.estimateHighMinutes = 480
        }
        let third = try task("Terceira", estimate: 240)
        try database.addDependency(TaskDependency(predecessorId: blocker.id, successorId: third.id), context: context)
        model.refresh()

        model.prepareReplan()
        let preview = try #require(model.replan)
        #expect(preview.proposal.spans[blocker.id] == PlannedSpan(start: day("2026-12-07"), end: day("2026-12-07")))
        #expect(preview.proposal.spans[first.id] == PlannedSpan(start: day("2026-12-08"), end: day("2026-12-08")))
        #expect(preview.endRange[blocker.id] == day("2026-12-07")...day("2026-12-08"))
    }

    @Test("replanning needs availability, shows a preview, applies as a version and undoes with another")
    func replan() throws {
        let first = try task("Primeira", estimate: 360)
        let second = try task("Segunda", estimate: 120, due: "2026-12-08")
        try database.addDependency(TaskDependency(predecessorId: first.id, successorId: second.id), context: context)
        model.refresh()

        model.prepareReplan()
        #expect(model.replan == nil)
        #expect(model.notice?.contains("Capacidade") == true)

        try database.saveAvailability(weekdays, for: workspace.id)
        model.refresh()
        model.prepareReplan()
        let preview = try #require(model.replan)
        #expect(preview.proposal.changes.count == 2)
        #expect(
            preview.proposal.issues == [
                .missesDeadline(second.id, due: day("2026-12-08"), plannedEnd: day("2026-12-09"))
            ])
        #expect(try stored(first.id).plannedDate == nil)

        model.applyReplan(reason: "Semana nova")
        #expect(try stored(first.id).plannedSpan == PlannedSpan(start: day("2026-12-07"), end: day("2026-12-08")))
        #expect(try stored(second.id).plannedSpan == PlannedSpan(start: day("2026-12-09"), end: day("2026-12-09")))
        #expect(try stored(second.id).dueDate == day("2026-12-08"))
        #expect(try database.planVersions(for: workspace.id).map(\.reason) == ["Semana nova"])

        undoManager.undo()
        #expect(try stored(first.id).plannedDate == nil)
        #expect(try database.planVersions(for: workspace.id).count == 2)
    }

    @Test("blocks and milestones are created, shown on their day, and undone")
    func blocksAndMilestones() throws {
        model.layout.mode = .calendar
        model.layout.calendarScale = .week
        var meeting = model.draftBlock(.commitment, on: day("2026-12-08"))
        #expect(!model.save(meeting))
        #expect(model.errorMessage != nil)
        meeting.title = "Dentista"
        #expect(model.save(meeting))

        var overlap = model.draftBlock(.commitment, on: day("2026-12-08"))
        overlap.title = "Ligação"
        model.save(overlap)
        #expect(model.collisions == [meeting.id, overlap.id])

        var milestone = model.draftMilestone(on: day("2026-12-10"))
        milestone.title = "Entrega"
        model.save(milestone)
        let tuesday: [String] = (model.entries[day("2026-12-08")] ?? []).map(\.title)
        #expect(tuesday.sorted() == ["Dentista", "Ligação"])
        #expect(model.entries[day("2026-12-10")]?.first?.title == "Entrega")

        undoManager.undo()
        #expect(model.snapshot.milestones.isEmpty)
        model.deleteBlock(overlap.id)
        #expect(model.collisions.isEmpty)
        undoManager.undo()
        #expect(model.snapshot.blocks.count == 2)
    }

    @Test("a selected range becomes a commitment draft; a dragged block moves whole and undoes; now is on the grid")
    func calendarDrag() throws {
        // 10:00 to 11:30 on the grid, snapped to the quarter hour; a click-sized drag still gives one step.
        let minutes = TimeGridLayout.range(from: 44 * 10 + 4, to: 44 * 11.5 - 3, hourHeight: 44)
        #expect(minutes == 600..<690)
        #expect(TimeGridLayout.range(from: 44 * 24, to: 44 * 24, hourHeight: 44) == 1425..<1440)
        #expect(TimeGridLayout.minutes(for: -30, hourHeight: 44) == -45)

        var meeting = model.draftBlock(.commitment, on: day("2026-12-08"), minutes: minutes)
        #expect(meeting.minutes(on: day("2026-12-08"), in: calendar) == 600..<690)
        meeting.title = "Dentista"
        #expect(model.save(meeting))

        model.move(meeting.id, byDays: 1, minutes: 45)
        let moved = try #require(model.snapshot.blocks.first)
        #expect(moved.minutes(on: day("2026-12-09"), in: calendar) == 645..<735)
        undoManager.undo()
        #expect(model.snapshot.blocks.first?.minutes(on: day("2026-12-08"), in: calendar) == 600..<690)

        // Monday 09:00 in São Paulo.
        #expect(model.minuteOfDay == 540)
    }

    @Test("a saved view brings back filters and layout; the export lists what is in view")
    func viewsAndExport() throws {
        try task("Planejada", from: "2026-12-08", to: "2026-12-09")
        model.layout.mode = .calendar
        model.layout.calendarScale = .month
        model.layout.layers.showsBaseline = false
        model.saveCurrentView(named: "Mês")
        let saved = try #require(model.savedViews.first)

        model.layout = ScheduleLayout()
        model.apply(saved)
        #expect(model.layout.mode == .calendar)
        #expect(model.layout.calendarScale == .month)
        #expect(!model.layout.layers.showsBaseline)

        let ics = model.icsDocument()
        #expect(ics.contains("SUMMARY:Planejada"))
        #expect(ics.contains("DTSTART;VALUE=DATE:20261208"))
    }

    @Test("the filters Activities has also narrow the schedule: priority, deadline, tags, blocks and text")
    func activityFilters() throws {
        let urgent = try database.updateTask(
            try task("Proposta", from: "2026-12-08", due: "2026-12-07").id, context: context
        ) {
            $0.priority = .p1
            $0.tags = ["cliente"]
        }
        let blocked = try database.updateTask(try task("Fotos", from: "2026-12-09").id, context: context) {
            $0.blockedReason = "Aguardando material"
        }
        try task("Leitura", from: "2026-12-10")
        model.refresh()
        func shown() -> Set<TaskItem.ID> { Set(model.groups.flatMap(\.rows).map(\.id)) }
        #expect(shown().count == 3)

        model.filter.priorities = [.p1]
        #expect(shown() == [urgent.id])
        model.clearFilters()
        model.filter.due = .today
        #expect(shown() == [urgent.id])
        model.clearFilters()
        model.filter.tags = ["cliente"]
        #expect(shown() == [urgent.id])
        model.clearFilters()
        model.filter.blockedOnly = true
        #expect(shown() == [blocked.id])
        model.clearFilters()
        model.filter.text = "foto"
        #expect(shown() == [blocked.id])
        #expect(model.snapshot.activities.tags == ["cliente"])
    }

    @Test("the baseline keeps where the plan was")
    func baseline() throws {
        let work = try task("Layout", from: "2026-12-08", to: "2026-12-09")
        model.setBaseline()
        model.shift(work.id, byDays: 2)
        let row = try #require(model.groups.first?.rows.first)
        #expect(row.baseline == PlannedSpan(start: day("2026-12-08"), end: day("2026-12-09")))
        #expect(row.planned == PlannedSpan(start: day("2026-12-10"), end: day("2026-12-11")))
        // The forecast sheet lists how many days each end moved since the baseline.
        #expect(ForecastSheet(model: model).drift().map(\.days) == [2])
        #expect(ForecastSheet.days(2) == "+2 dias" && ForecastSheet.days(-1) == "−1 dia")
        model.clearBaseline()
        #expect(model.groups.first?.rows.first?.baseline == nil)
    }

    @Test("overlapping blocks share the width; blocks that only touch do not")
    func timeGridLanes() {
        let lanes = TimeGridLayout.lanes(for: [600..<690, 660..<720, 720..<780, 60..<120])
        let placed: [[Int]] = lanes.map { [$0.lane, $0.lanes] }
        #expect(placed == [[0, 2], [1, 2], [0, 1], [0, 1]])
    }

    @Test("only what is in the visible layers is drawn on a day; the records stay")
    func layersHideEntries() throws {
        let work = try task("Escrever", estimate: 60, from: "2026-12-08", due: "2026-12-08")
        var meeting = model.draftBlock(.commitment, on: day("2026-12-08"))
        meeting.title = "Reunião"
        #expect(model.save(meeting))
        model.layout.mode = .calendar
        let all: [String] = model.visibleEntries(on: day("2026-12-08")).map(\.id)
        #expect(all == ["due-\(work.id)", "plan-\(work.id)", "block-\(meeting.id)"])
        model.layout.layers.showsTasks = false
        let withoutTasks: [String] = model.visibleEntries(on: day("2026-12-08")).map(\.id)
        #expect(withoutTasks == ["block-\(meeting.id)"])
        #expect(try stored(work.id).plannedDate == day("2026-12-08"))
    }

    @Test("the forecast names its method, the critical path is marked, and nothing is saved")
    func forecast() throws {
        let first = try task("Levantar requisitos", estimate: 480)
        let second = try task("Escrever proposta", estimate: 240, due: "2026-12-08")
        try database.addDependency(TaskDependency(predecessorId: first.id, successorId: second.id), context: context)
        try database.saveAvailability(weekdays, for: workspace.id)
        model.refresh()

        model.prepareForecast()
        let preview = try #require(model.forecast)
        #expect(preview.forecast.method == .heuristic(sample: 0))
        #expect(preview.forecast.scenario(.likely)?.ends[second.id] == day("2026-12-09"))
        #expect(preview.criticalPath == [first.id, second.id])
        #expect(ForecastSheet.method(preview.forecast).contains("sem percentis"))
        let simulated = try ForecastEngine.forecast(
            PlanInput(tasks: [], dependencies: [], availability: weekdays, start: day("2026-12-07")),
            history: Array(repeating: EstimateOutcome(estimateMinutes: 60, actualMinutes: 60), count: 20),
            in: calendar)
        #expect(ForecastSheet.method(simulated).contains("não uma garantia"))
        #expect(try stored(first.id).plannedDate == nil)

        // On the timeline, the path follows the saved dates.
        try database.updateTask(first.id, context: context) {
            $0.plannedDate = Day(iso: "2026-12-07")
            $0.plannedEndDate = Day(iso: "2026-12-08")
        }
        try database.updateTask(second.id, context: context) { $0.plannedDate = Day(iso: "2026-12-09") }
        model.refresh()
        #expect(model.criticalPath == [first.id, second.id])
    }

    @Test("the weekly review covers the whole workspace and evaluates the previous improvement")
    func weeklyReview() throws {
        try task("Fora do filtro")
        model.filter.text = "nada"
        let last = WeeklyReview(
            workspaceId: workspace.id, weekStart: day("2026-11-30"), improvement: "Uma coisa por vez", createdAt: now)
        try database.saveWeeklyReview(last, evaluating: nil, context: context)

        model.prepareReview()
        let preview = try #require(model.review)
        #expect(preview.summary.week == PlannedSpan(start: day("2026-12-07"), end: day("2026-12-13")))
        #expect(preview.summary.created == 1)
        #expect(preview.previous?.improvement == "Uma coisa por vez")

        var current = preview.current
        current.improvement = "Registrar tempo ao fim do dia"
        var previous = try #require(preview.previous)
        previous.evaluation = .partly
        model.saveReview(current, evaluating: previous)
        #expect(model.review == nil)
        let stored = try database.weeklyReviews(in: workspace.id)
        #expect(stored.map(\.improvement) == ["Registrar tempo ao fim do dia", "Uma coisa por vez"])
        #expect(stored.last?.evaluation == .partly)

        // Opening it again edits the same week instead of starting another.
        model.prepareReview()
        #expect(model.review?.current.id == stored.first?.id)
    }

    @Test("every review suggestion gives its reason, expected impact and reference")
    func reviewSuggestionText() throws {
        let work = try task("Migrar dados", estimate: 1500)
        let kinds: [ReviewSuggestion.Kind] = [
            .wipLimit(column: "Fazendo", count: 3, limit: 2),
            .agingItem(work, days: 16, expectedDays: 2, sample: 5),
            .split(work, estimateMinutes: 1500, weeklyMinutes: 1200),
            .estimateBias(medianRatio: 2, sample: 5),
        ]
        for kind in kinds {
            let text = ReviewSheet.text(ReviewSuggestion(kind: kind), model: model)
            #expect([text.proposal, text.reason, text.impact, text.reference].allSatisfy { !$0.isEmpty })
        }
    }
}
