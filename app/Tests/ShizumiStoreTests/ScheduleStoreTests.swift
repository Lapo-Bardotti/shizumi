import Foundation
import ShizumiCore
import Testing

@testable import ShizumiStore

@Suite("Schedule store")
struct ScheduleStoreTests {
    let database: AppDatabase
    let workspace: Workspace
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    var context: ChangeContext { ChangeContext(now: now, source: "test") }

    init() throws {
        database = try AppDatabase.inMemory()
        workspace = try database.loadOrCreateWorkspace(now: now)
    }

    func day(_ iso: String) -> Day { Day(iso: iso)! }

    func snapshot(_ filter: TaskFilter = TaskFilter()) throws -> ScheduleSnapshot {
        try database.schedule(
            ActivitiesQuery(
                workspaceID: workspace.id, filter: filter, sort: TaskSort(), today: day("2026-12-07"),
                endOfWeek: day("2026-12-13")))
    }

    @discardableResult
    func task(_ title: String, from start: String? = nil, to end: String? = nil, due: String? = nil) throws -> TaskItem
    {
        var draft = TaskDraft(title: title)
        draft.plannedDate = start.map(day)
        draft.dueDate = due.map(day)
        let created = try database.createTask(draft, in: workspace.id, context: context)
        guard let end else { return created }
        return try database.updateTask(created.id, context: context) { $0.plannedEndDate = Day(iso: end) }
    }

    func block(_ kind: TimeBlock.Kind, title: String = "Reunião", task: TaskItem.ID? = nil, hours: Double = 1)
        -> TimeBlock
    {
        .timed(
            workspaceId: workspace.id, kind: kind, taskId: task, title: title, from: now,
            to: now.addingTimeInterval(hours * 3600), timeZoneIdentifier: "America/Sao_Paulo", createdAt: now)
    }

    @Test("planning fields are stored with the task and audited")
    func planningFields() throws {
        let created = try task("Escrever proposta", from: "2026-12-07")
        let updated = try database.updateTask(created.id, context: context) {
            $0.plannedEndDate = Day(iso: "2026-12-09")
            $0.isPlanFixed = true
            $0.estimateLowMinutes = 60
            $0.estimateHighMinutes = 240
        }
        let stored = try #require(try snapshot().tasks.first?.task)
        #expect(stored == updated)
        #expect(stored.plannedSpan == PlannedSpan(start: day("2026-12-07"), end: day("2026-12-09")))
        #expect(stored.isPlanFixed)
        #expect(stored.estimateHighMinutes == 240)
    }

    @Test("availability round-trips and starts unconfigured")
    func availability() throws {
        #expect(try !snapshot().availability.isConfigured)
        let weekdays = Availability(minutesByWeekday: [0, 240, 240, 240, 240, 240, 0], holidays: [day("2026-12-25")])
        try database.saveAvailability(weekdays, for: workspace.id)
        #expect(try snapshot().availability == weekdays)
    }

    @Test("blocks are validated, versioned, and removed with their task")
    func blocks() throws {
        #expect(throws: ScheduleError.emptyTitle) {
            try database.saveBlock(block(.commitment, title: "  "), context: context)
        }
        #expect(throws: ScheduleError.invalidInterval) {
            try database.saveBlock(block(.commitment, hours: 0), context: context)
        }

        let work = try task("Layout")
        var reserved = try database.saveBlock(block(.execution, title: "", task: work.id), context: context)
        #expect(reserved.version == 1)
        reserved.endsAt = now.addingTimeInterval(7200)
        #expect(try database.saveBlock(reserved, context: context).version == 2)
        // Saving the same values again writes nothing.
        reserved.version = 2
        #expect(try database.saveBlock(reserved, context: context).version == 2)

        let meeting = try database.saveBlock(block(.commitment), context: context)
        #expect(try snapshot().blocks.count == 2)
        #expect(try database.deleteBlock(meeting.id, context: context) == meeting)
        #expect(throws: ScheduleError.blockNotFound) { try database.deleteBlock(meeting.id, context: context) }

        try database.deleteTasks([work.id], context: context)
        #expect(try snapshot().blocks.isEmpty)
    }

    @Test("a commitment stays in the snapshot when the project filter hides every task")
    func commitmentsIgnoreTheProjectFilter() throws {
        let project = try database.createProject(named: "Site", in: workspace.id, context: context)
        try task("Sem projeto", from: "2026-12-07")
        try database.saveBlock(block(.commitment), context: context)

        var filter = TaskFilter()
        filter.projectIDs = [project.id]
        let filtered = try snapshot(filter)
        #expect(filtered.tasks.isEmpty)
        #expect(filtered.blocks.count == 1)
        // Capacity is one person's: the planned task still counts.
        #expect(filtered.plannedOpenTasks.count == 1)
    }

    @Test("the schedule reads the open risks of its own workspace, for ranking")
    func openRisks() throws {
        let project = try database.createProject(named: "Site", in: workspace.id, context: context)
        let open = try database.saveRisk(
            RiskItem(projectId: project.id, title: "Atraso", probability: 3, impact: 4, createdAt: now),
            context: context)
        try database.saveRisk(
            RiskItem(projectId: project.id, title: "Resolvido", status: .closed, createdAt: now), context: context)
        #expect(try snapshot().risks.map(\.id) == [open.id])
    }

    @Test("milestones need a title and keep their fixed flag")
    func milestones() throws {
        #expect(throws: ScheduleError.emptyTitle) {
            try database.saveMilestone(
                Milestone(workspaceId: workspace.id, title: " ", day: day("2026-12-15"), createdAt: now),
                context: context)
        }
        var milestone = try database.saveMilestone(
            Milestone(
                workspaceId: workspace.id, title: "Entrega", day: day("2026-12-15"), isFixed: true, createdAt: now),
            context: context)
        milestone.day = day("2026-12-18")
        milestone = try database.saveMilestone(milestone, context: context)
        #expect(milestone.version == 2)
        #expect(try snapshot().milestones == [milestone])
        try database.deleteMilestone(milestone.id, context: context)
        #expect(try snapshot().milestones.isEmpty)
    }

    @Test("logged time is entered by hand and added per task")
    func loggedTime() throws {
        let work = try task("Layout")
        #expect(throws: ScheduleError.invalidMinutes) {
            try database.logTime(
                TimeEntry(taskId: work.id, day: day("2026-12-07"), minutes: 0, createdAt: now), context: context)
        }
        try database.logTime(
            TimeEntry(taskId: work.id, day: day("2026-12-07"), minutes: 45, createdAt: now), context: context)
        let second = TimeEntry(taskId: work.id, day: day("2026-12-08"), minutes: 30, note: "revisão", createdAt: now)
        try database.logTime(second, context: context)
        #expect(try snapshot().loggedMinutes == [work.id: 75])
        #expect(try database.timeEntries(for: work.id).first == second)
        try database.deleteTimeEntry(second.id, context: context)
        #expect(try snapshot().loggedMinutes == [work.id: 45])
    }

    @Test("applying a plan moves planned dates only, records a version and refuses a stale task")
    func applyPlan() throws {
        let first = try task("Primeira", from: "2026-12-07", to: "2026-12-07", due: "2026-12-10")
        let second = try task("Segunda")
        let changes = [
            PlanChange(
                taskId: first.id, before: first.plannedDays,
                after: PlannedSpan(start: day("2026-12-08"), end: day("2026-12-09"))),
            PlanChange(
                taskId: second.id, before: nil, after: PlannedSpan(start: day("2026-12-10"), end: day("2026-12-11"))),
        ]
        let versions = [first.id: first.version, second.id: second.version]

        let version = try database.applyPlan(
            changes, reason: "Replanejamento", expecting: versions, in: workspace.id, context: context)
        #expect(version.number == 1)
        #expect(version.entries.count == 2)

        let stored = try snapshot().tasks.map(\.task).sorted { $0.number < $1.number }
        #expect(stored[0].plannedSpan == changes[0].after)
        #expect(stored[0].dueDate == day("2026-12-10"))
        #expect(stored[0].version == first.version + 1)
        #expect(stored[1].plannedSpan == changes[1].after)

        // The proposal was computed on versions that no longer exist: nothing is written.
        #expect(throws: WorkError.versionConflict) {
            try database.applyPlan(changes, reason: "De novo", expecting: versions, in: workspace.id, context: context)
        }
        #expect(try snapshot().lastPlanNumber == 1)
    }

    @Test("one baseline at a time, and the snapshot carries it")
    func baseline() throws {
        try task("Primeira", from: "2026-12-07", to: "2026-12-08")
        let first = try database.recordPlanVersion(
            reason: "Baseline", isBaseline: true, in: workspace.id, context: context)
        #expect(try snapshot().baseline == first)
        let second = try database.recordPlanVersion(
            reason: "Nova baseline", isBaseline: true, in: workspace.id, context: context)
        #expect(try snapshot().baseline == second)
        let flags: [Bool] = try database.planVersions(for: workspace.id).map(\.isBaseline)
        #expect(flags == [true, false])
        try database.clearBaseline(in: workspace.id)
        #expect(try snapshot().baseline == nil)
    }

    @Test("a saved view keeps the schedule layout, and one saved in Activities has none")
    func savedViewLayout() throws {
        var layout = ScheduleLayout(mode: .calendar, calendarScale: .month)
        layout.layers.showsBaseline = false
        let fromSchedule = SavedView(
            workspaceId: workspace.id, name: "Mês", filter: TaskFilter(), sort: TaskSort(), mode: .list,
            schedule: layout, position: 0, createdAt: now)
        let fromActivities = SavedView(
            workspaceId: workspace.id, name: "Quadro", filter: TaskFilter(), sort: TaskSort(), mode: .board,
            position: 1,
            createdAt: now)
        try database.save(fromSchedule)
        try database.save(fromActivities)
        let stored = try snapshot().activities.savedViews
        let layouts: [ScheduleLayout?] = stored.map(\.schedule)
        #expect(layouts == [layout, nil])
    }
}
