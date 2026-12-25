import Foundation
import OSLog
import Observation
import ShizumiCore
import ShizumiLocalization
import ShizumiStore

/// A change of planned days waiting for the person to confirm, with what it would cause.
public struct PendingEdit: Identifiable, Equatable, Sendable {
    public var task: TaskItem
    public var start: Day?
    public var end: Day?
    public var impact: EditImpact

    public var id: TaskItem.ID { task.id }
}

/// A replanning proposal on screen. Nothing is saved until it is applied.
public struct ReplanPreview: Equatable, Sendable {
    public var proposal: PlanProposal
    public var tasks: [TaskItem.ID: TaskItem]
    /// Planned end with every estimate at its lowest and at its highest.
    public var endRange: [TaskItem.ID: ClosedRange<Day>] = [:]
}

/// A forecast on screen, with the tasks it names.
public struct ForecastPreview: Equatable, Sendable {
    public var forecast: PlanForecast
    public var tasks: [TaskItem.ID: TaskItem]
    /// Planned dates of the tasks in view, from the first task of the chain to the last.
    public var criticalPath: [TaskItem.ID]
}

/// The weekly review on screen: the facts of the week and the records the person edits.
public struct ReviewPreview: Equatable, Sendable {
    public var summary: ReviewSummary
    /// This week's review, new or already saved.
    public var current: WeeklyReview
    /// The last review before this week, whose improvement is evaluated now.
    public var previous: WeeklyReview?
}

/// State and actions of the Schedule destination. Timeline and calendar read the same records as
/// Activities, so a change made in one shows in the others.
@MainActor
@Observable
public final class ScheduleModel {
    struct ViewState: Codable, Equatable {
        var filter = TaskFilter()
        var layout = ScheduleLayout()
        var isUnscheduledOpen = true
        var collapsedGroups: Set<String> = []
    }

    public private(set) var snapshot = ScheduleSnapshot()
    public private(set) var groups: [TimelineGroup] = []
    public private(set) var unscheduled: [TaskItem] = []
    public private(set) var collisions: Set<TimeBlock.ID> = []
    public private(set) var days: [Day] = []
    public private(set) var loads: [DayLoad] = []
    public private(set) var entries: [Day: [CalendarEntry]] = [:]
    /// Tasks in view on the chain of dependencies that leads to the last planned end.
    public private(set) var criticalPath: Set<TaskItem.ID> = []

    /// Any day inside the period on screen. Kept when the mode or the scale changes.
    public var anchor: Day {
        didSet { if anchor != oldValue { recompute() } }
    }
    public var pendingEdit: PendingEdit?
    public var replan: ReplanPreview?
    public var forecast: ForecastPreview?
    public var review: ReviewPreview?
    /// Availability being tried out. It is never saved; the stored one stays in the snapshot.
    public var simulation: Availability? {
        didSet { if simulation != oldValue { recompute() } }
    }
    public var activeViewID: SavedView.ID?
    public var notice: String?
    public var errorMessage: String?
    @ObservationIgnored public weak var undoManager: UndoManager? {
        didSet { changes.undoManager = undoManager }
    }

    private var state: ViewState {
        didSet {
            guard state != oldValue else { return }
            persist()
            if state.filter != oldValue.filter { observe() } else { recompute() }
        }
    }
    @ObservationIgnored private var token: ObservationToken?
    @ObservationIgnored private var query: ActivitiesQuery?
    @ObservationIgnored private let changes: TaskChanges

    private let database: AppDatabase
    private let workspaceID: Workspace.ID
    private let now: () -> Date
    public let calendar: Calendar
    private let defaults: UserDefaults?
    private static let stateKey = "schedule.viewState"
    private static let log = Logger(subsystem: "app.shizumi.mac", category: "schedule")

    public init(
        database: AppDatabase, workspaceID: Workspace.ID, calendar: Calendar = .current,
        defaults: UserDefaults? = .standard, now: @escaping () -> Date = Date.init
    ) {
        self.database = database
        self.workspaceID = workspaceID
        self.calendar = calendar
        self.defaults = defaults
        self.now = now
        changes = TaskChanges(database: database, source: "schedule", now: now)
        anchor = Day(now(), in: calendar)
        state =
            defaults?.data(forKey: Self.stateKey).flatMap { try? JSONDecoder().decode(ViewState.self, from: $0) }
            ?? ViewState()
        changes.didChange = { [unowned self] in refresh() }
        changes.didFail = { [unowned self] in report($0) }
        observe()
    }

    // MARK: What is on screen

    public var filter: TaskFilter {
        get { state.filter }
        set { state.filter = newValue }
    }

    public var layout: ScheduleLayout {
        get { state.layout }
        set { state.layout = newValue }
    }

    public var isUnscheduledOpen: Bool {
        get { state.isUnscheduledOpen }
        set { state.isUnscheduledOpen = newValue }
    }

    public var today: Day { Day(now(), in: calendar) }
    public var scale: ScheduleScale {
        layout.mode == .timeline ? layout.timelineScale : layout.calendarScale
    }
    public var availability: Availability { simulation ?? snapshot.availability }
    public var projects: [Project] { snapshot.activities.projects }
    public var savedViews: [SavedView] { snapshot.activities.savedViews }

    /// First and last day on screen for the current mode and scale.
    public var period: PlannedSpan {
        let week = PlannedSpan(start: startOfWeek(anchor), end: anchor.endOfWeek(in: calendar))
        let month = calendar.dateInterval(of: .month, for: anchor.date(in: calendar))
        let monthStart = month.map { Day($0.start, in: calendar) } ?? anchor
        let monthEnd = month.map { Day($0.end.addingTimeInterval(-1), in: calendar) } ?? anchor
        if layout.mode == .timeline, let days = layout.timelineDays {
            let start = scale == .month ? monthStart : week.start
            return PlannedSpan(start: start, end: start.adding(days: days - 1, in: calendar))
        }
        switch (layout.mode, scale) {
        case (.calendar, .day): return PlannedSpan(start: anchor, end: anchor)
        case (.calendar, .week): return week
        // Whole weeks, so the month grid has no ragged edge.
        case (.calendar, .month):
            return PlannedSpan(start: startOfWeek(monthStart), end: monthEnd.endOfWeek(in: calendar))
        case (.timeline, .day): return PlannedSpan(start: week.start, end: week.start.adding(days: 13, in: calendar))
        case (.timeline, .week): return PlannedSpan(start: week.start, end: week.start.adding(days: 55, in: calendar))
        case (.timeline, .month):
            let end = calendar.date(byAdding: .month, value: 6, to: monthStart.date(in: calendar))
            return PlannedSpan(
                start: monthStart, end: end.map { Day($0.addingTimeInterval(-1), in: calendar) } ?? monthEnd)
        }
    }

    /// Capacity added per calendar week of the period.
    public var weekLoads: [WeekLoad] {
        Dictionary(grouping: loads) { $0.day.endOfWeek(in: calendar) }
            .sorted { $0.key < $1.key }
            .map { WeekLoad(days: $0.value) }
    }

    public func isCollapsed(_ group: TimelineGroup) -> Bool { state.collapsedGroups.contains(group.id) }

    public func toggle(_ group: TimelineGroup) {
        state.collapsedGroups.formSymmetricDifference([group.id])
    }

    public func task(_ id: TaskItem.ID) -> TaskItem? {
        snapshot.activities.rows.first { $0.id == id }?.task ?? snapshot.plannedOpenTasks.first { $0.id == id }
    }

    public func project(of task: TaskItem) -> Project? {
        task.projectId.flatMap { id in projects.first { $0.id == id } }
    }

    public func date(of day: Day) -> Date { day.date(in: calendar) }
    public func day(of date: Date) -> Day { Day(date, in: calendar) }

    // MARK: Period

    public func goToToday() { anchor = today }

    /// Moves one screen back or forward: a day, a week or a month on the calendar, part of the window on the timeline.
    public func step(_ direction: Int) {
        if layout.mode == .timeline, let days = layout.timelineDays {
            anchor = anchor.adding(days: max(days / 2, 1) * direction, in: calendar)
            return
        }
        let date = anchor.date(in: calendar)
        let next: Date?
        switch (layout.mode, scale) {
        case (.calendar, .day): next = calendar.date(byAdding: .day, value: direction, to: date)
        case (.calendar, .week), (.timeline, .day): next = calendar.date(byAdding: .day, value: 7 * direction, to: date)
        case (.calendar, .month): next = calendar.date(byAdding: .month, value: direction, to: date)
        case (.timeline, .week): next = calendar.date(byAdding: .day, value: 28 * direction, to: date)
        case (.timeline, .month): next = calendar.date(byAdding: .month, value: 3 * direction, to: date)
        }
        if let next { anchor = Day(next, in: calendar) }
    }

    /// Fewer or more days on the timeline, between and beyond the three scales.
    public func zoom(in zoomsIn: Bool) {
        layout.zoom(in: zoomsIn)
    }

    // MARK: Planned days

    /// What changing the planned days would cause, without saving anything. Used while dragging.
    public func impact(of id: TaskItem.ID, start: Day?, end: Day?) -> EditImpact {
        guard let task = task(id) else { return EditImpact() }
        return PlanEdit.impact(
            moving: task, to: start.map { PlannedSpan(start: $0, end: end ?? $0) }, among: snapshot.plannedOpenTasks,
            dependencies: snapshot.dependencies, availability: availability, blocks: snapshot.blocks, in: calendar)
    }

    /// Sets the planned days. A change with consequences waits in `pendingEdit` for confirmation.
    /// `end` nil keeps the task as a point: no duration is invented. The deadline is never touched here.
    public func requestDates(for id: TaskItem.ID, start: Day?, end: Day?) {
        guard let task = task(id) else { return }
        let end = start == nil ? nil : end.map { max($0, start ?? $0) }
        guard start != task.plannedDate || end != task.plannedEndDate else { return }
        let impact = impact(of: id, start: start, end: end)
        if impact.isEmpty {
            apply(PendingEdit(task: task, start: start, end: end, impact: impact))
        } else {
            pendingEdit = PendingEdit(task: task, start: start, end: end, impact: impact)
        }
    }

    public func confirmPendingEdit() {
        guard let edit = pendingEdit else { return }
        pendingEdit = nil
        apply(edit)
    }

    /// Keyboard alternative to dragging: moves the whole plan by days.
    public func shift(_ id: TaskItem.ID, byDays days: Int) {
        guard let task = task(id), let start = task.plannedDate else { return }
        requestDates(
            for: id, start: start.adding(days: days, in: calendar),
            end: task.plannedEndDate?.adding(days: days, in: calendar))
    }

    /// Keyboard alternative to resizing: moves the end only. Shrinking stops at one day.
    public func extend(_ id: TaskItem.ID, byDays days: Int) {
        guard let task = task(id), let start = task.plannedDate else { return }
        let end = (task.plannedEndDate ?? start).adding(days: days, in: calendar)
        requestDates(for: id, start: start, end: max(end, start))
    }

    public func update(_ id: TaskItem.ID, _ mutate: @escaping @Sendable (inout TaskItem) -> Void) {
        changes.perform(L("Editar tarefa"), on: [id]) {
            try database.updateTask(id, context: changes.context(), mutate)
        }
    }

    private func apply(_ edit: PendingEdit) {
        let (start, end) = (edit.start, edit.end)
        let name =
            edit.task.plannedDate == nil
            ? L("Agendar tarefa") : start == nil ? L("Tirar do cronograma") : L("Reagendar tarefa")
        changes.perform(name, on: [edit.task.id]) {
            try database.updateTask(edit.task.id, expectedVersion: edit.task.version, context: changes.context()) {
                $0.plannedDate = start
                $0.plannedEndDate = end
            }
        }
    }

    // MARK: Blocks and milestones

    /// A block ready for the form: one hour from 9:00 on `day`, to be adjusted before saving.
    public func draftBlock(_ kind: TimeBlock.Kind, on day: Day, taskID: TaskItem.ID? = nil) -> TimeBlock {
        let start = calendar.date(byAdding: .hour, value: 9, to: day.date(in: calendar)) ?? day.date(in: calendar)
        return .timed(
            workspaceId: workspaceID, kind: kind, taskId: taskID, title: "", from: start,
            to: start.addingTimeInterval(3600), timeZoneIdentifier: calendar.timeZone.identifier, createdAt: now())
    }

    /// A commitment for the minutes selected on the hour grid of `day`, to be named in the form.
    public func draftBlock(_ kind: TimeBlock.Kind, on day: Day, minutes: Range<Int>) -> TimeBlock {
        let midnight = day.date(in: calendar)
        return .timed(
            workspaceId: workspaceID, kind: kind, title: "",
            from: midnight.addingTimeInterval(TimeInterval(minutes.lowerBound * 60)),
            to: midnight.addingTimeInterval(TimeInterval(minutes.upperBound * 60)),
            timeZoneIdentifier: calendar.timeZone.identifier, createdAt: now())
    }

    /// Moves a timed block by whole days and minutes, keeping its length. Undo goes through `save`.
    public func move(_ id: TimeBlock.ID, byDays days: Int, minutes: Int) {
        guard let block = snapshot.blocks.first(where: { $0.id == id }),
            let moved = block.shifted(byDays: days, minutes: minutes, in: calendar), moved != block
        else { return }
        save(moved)
    }

    /// Minutes since today's midnight, for the line of the current time on the hour grid.
    public var minuteOfDay: Int { Int(now().timeIntervalSince(today.date(in: calendar)) / 60) }

    public func draftMilestone(on day: Day) -> Milestone {
        Milestone(
            workspaceId: workspaceID, projectId: filter.projectIDs.count == 1 ? filter.projectIDs.first : nil,
            title: "", day: day, createdAt: now())
    }

    @discardableResult
    public func save(_ block: TimeBlock) -> Bool {
        let old = snapshot.blocks.first { $0.id == block.id }
        return attempt {
            let saved = try database.saveBlock(block, context: changes.context())
            registerUndo(old == nil ? L("Criar bloco") : L("Editar bloco")) { model in
                if let old { model.save(old) } else { model.deleteBlock(saved.id) }
            }
        }
    }

    public func deleteBlock(_ id: TimeBlock.ID) {
        attempt {
            let removed = try database.deleteBlock(id, context: changes.context())
            registerUndo(L("Excluir bloco")) { $0.save(removed) }
        }
    }

    @discardableResult
    public func save(_ milestone: Milestone) -> Bool {
        let old = snapshot.milestones.first { $0.id == milestone.id }
        return attempt {
            let saved = try database.saveMilestone(milestone, context: changes.context())
            registerUndo(old == nil ? L("Criar marco") : L("Editar marco")) { model in
                if let old { model.save(old) } else { model.deleteMilestone(saved.id) }
            }
        }
    }

    public func deleteMilestone(_ id: Milestone.ID) {
        attempt {
            let removed = try database.deleteMilestone(id, context: changes.context())
            registerUndo(L("Excluir marco")) { $0.save(removed) }
        }
    }

    // MARK: Capacity

    public func saveAvailability(_ availability: Availability) {
        attempt { try database.saveAvailability(availability, for: workspaceID) }
    }

    // MARK: Replanning (the part that needs no AI)

    /// Computes new dates for the open tasks in view. Tasks outside the filter keep theirs and their capacity.
    public func prepareReplan() {
        let input = planInput()
        plan {
            let proposal = try PlanEngine.propose(input, in: calendar)
            replan = ReplanPreview(
                proposal: proposal, tasks: Dictionary(uniqueKeysWithValues: input.tasks.map { ($0.id, $0) }),
                endRange: try ForecastEngine.endRange(input, in: calendar))
        }
    }

    /// End dates of the open tasks in view under the history of finished work. Saves nothing.
    public func prepareForecast() {
        let input = planInput()
        plan {
            let history = try database.estimateHistory(in: workspaceID)
            let result = try ForecastEngine.forecast(input, history: history, in: calendar)
            let visible = Set(snapshot.tasks.filter(\.isOpen).map(\.task.id))
            let spans = (result.scenario(.p50) ?? result.scenario(.likely))?.ends
            // The chain is read on the forecast's central scenario, so it matches the dates on the sheet.
            let central = Dictionary(
                uniqueKeysWithValues: input.tasks.compactMap { task in
                    spans?[task.id].map { end in (task.id, PlannedSpan(start: task.plannedDate ?? today, end: end)) }
                })
            forecast = ForecastPreview(
                forecast: result, tasks: Dictionary(uniqueKeysWithValues: input.tasks.map { ($0.id, $0) }),
                criticalPath: CriticalPath.chain(spans: central, dependencies: snapshot.dependencies)
                    .filter(visible.contains))
        }
    }

    // MARK: Weekly review

    /// The current week, Monday to Sunday or as the calendar starts it, for the whole workspace.
    public func prepareReview() {
        let week = PlannedSpan(start: startOfWeek(today), end: today.endOfWeek(in: calendar))
        attempt {
            let input = try database.reviewInput(in: workspaceID)
            let stored = try database.weeklyReviews(in: workspaceID)
            review = ReviewPreview(
                summary: ReviewBuilder.summary(input, week: week, in: calendar),
                current: stored.first { $0.weekStart == week.start }
                    ?? WeeklyReview(workspaceId: workspaceID, weekStart: week.start, createdAt: now()),
                previous: stored.first { $0.weekStart < week.start })
        }
    }

    public func saveReview(_ current: WeeklyReview, evaluating previous: WeeklyReview?) {
        let changed = previous != review?.previous ? previous : nil
        if attempt({ try database.saveWeeklyReview(current, evaluating: changed, context: changes.context()) }) {
            review = nil
            notice = L("Revisão da semana guardada.")
        }
    }

    /// The open tasks in view, in the order replanning serves them, plus the rest of the workspace held fixed.
    private func planInput() -> PlanInput {
        let scoped = snapshot.tasks.filter(\.isOpen).map(\.task)
        let scopedIDs = Set(scoped.map(\.id))
        let outside = snapshot.plannedOpenTasks.filter { !scopedIDs.contains($0.id) }.map { task in
            var task = task
            task.isPlanFixed = true
            return task
        }
        let facts = RankingFacts(
            open: scopedIDs.union(snapshot.plannedOpenTasks.map(\.id)), dependencies: snapshot.dependencies,
            risks: snapshot.risks, projects: projects)
        let ordered = WorkRanking.sorted(scoped, facts: facts)
        return PlanInput(
            tasks: ordered + outside, dependencies: snapshot.dependencies, availability: availability,
            blocks: snapshot.blocks, start: today)
    }

    private func plan(_ operation: () throws -> Void) {
        do {
            try operation()
        } catch PlanError.noAvailability {
            notice =
                L("Informe quanto tempo você tem por dia da semana em Capacidade. Sem isso não há como calcular datas.")
        } catch PlanError.cycle {
            errorMessage = L("As dependências formam um ciclo. Desfaça uma delas em Atividades antes de replanejar.")
        } catch {
            report(error)
        }
    }

    public func applyReplan(reason: String) {
        guard let preview = replan else { return }
        replan = nil
        let planChanges = preview.proposal.changes
        guard !planChanges.isEmpty else { return }
        let ids = planChanges.map(\.taskId)
        let versions = Dictionary(
            uniqueKeysWithValues: ids.compactMap { id in preview.tasks[id].map { (id, $0.version) } })
        let workspaceID = workspaceID
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        // Undo and redo also leave a version behind, so the list of versions follows what the plan really was.
        let onReplay: @MainActor () throws -> Void = { [database, changes] in
            try database.recordPlanVersion(
                reason: L("Replanejamento desfeito ou refeito"), isBaseline: false, in: workspaceID,
                context: changes.context("undo"))
        }
        changes.perform(L("Replanejar"), on: ids, onReplay: onReplay) {
            try database.applyPlan(
                planChanges, reason: reason.isEmpty ? L("Replanejamento") : reason, expecting: versions,
                in: workspaceID,
                context: changes.context())
        }
    }

    /// Keeps the plan as it is now as the reference the timeline compares against.
    public func setBaseline() {
        attempt {
            try database.recordPlanVersion(
                reason: L("Baseline"), isBaseline: true, in: workspaceID, context: changes.context())
        }
    }

    public func clearBaseline() {
        attempt { try database.clearBaseline(in: workspaceID) }
    }

    // MARK: Saved views and export

    public func clearFilters() {
        activeViewID = nil
        filter = TaskFilter()
    }

    /// A view saved in Activities brings its filters; one saved here also brings mode, scale and layers.
    public func apply(_ view: SavedView) {
        activeViewID = view.id
        var next = state
        next.filter = view.filter
        if let layout = view.schedule { next.layout = layout }
        state = next
    }

    public func saveCurrentView(named name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let view = SavedView(
            workspaceId: workspaceID, name: name, filter: filter, sort: TaskSort(), mode: .list, schedule: layout,
            position: savedViews.count, createdAt: now())
        attempt {
            try database.save(view)
            activeViewID = view.id
        }
    }

    public func deleteView(_ id: SavedView.ID) {
        if activeViewID == id { activeViewID = nil }
        attempt { try database.deleteSavedView(id) }
    }

    /// The schedule in view as an iCalendar file.
    public func icsDocument() -> String {
        let tasks = snapshot.tasks.filter { $0.status != .canceled }.map(\.task)
        let visible = Set(tasks.map(\.id))
        let blocks = snapshot.blocks.filter { $0.taskId.map(visible.contains) ?? true }
        return ICSExporter.calendar(
            ICSExporter.events(tasks: tasks, milestones: milestones, blocks: blocks), now: now())
    }

    // MARK: Plumbing

    /// Milestones of the projects in the filter; all of them when no project is chosen.
    private var milestones: [Milestone] {
        guard !filter.projectIDs.isEmpty || filter.includesTasksWithoutProject else { return snapshot.milestones }
        return snapshot.milestones.filter { milestone in
            milestone.projectId.map(filter.projectIDs.contains) ?? filter.includesTasksWithoutProject
        }
    }

    private func startOfWeek(_ day: Day) -> Day { day.endOfWeek(in: calendar).adding(days: -6, in: calendar) }

    private func registerUndo(_ actionName: String, _ inverse: @escaping @MainActor (ScheduleModel) -> Void) {
        guard let undoManager else { return }
        undoManager.beginUndoGrouping()
        // The inverse goes through the same public action, which registers the redo.
        undoManager.registerUndo(withTarget: self) { model in MainActor.assumeIsolated { inverse(model) } }
        undoManager.setActionName(actionName)
        undoManager.endUndoGrouping()
    }

    @discardableResult
    private func attempt(_ operation: () throws -> Void) -> Bool {
        do {
            try operation()
            refresh()
            return true
        } catch {
            report(error)
            return false
        }
    }

    private func report(_ error: any Error) {
        Self.log.error("schedule failed: \(String(describing: error), privacy: .public)")
        errorMessage = describe(error)
    }

    private func persist() {
        defaults?.set(try? JSONEncoder().encode(state), forKey: Self.stateKey)
    }

    private func observe() {
        // "today" is fixed when the filters change.
        let today = today
        let query = ActivitiesQuery(
            workspaceID: workspaceID, filter: state.filter, sort: TaskSort(field: .number), today: today,
            endOfWeek: today.endOfWeek(in: calendar))
        self.query = query
        token = database.observeSchedule(
            query, onError: { [weak self] in self?.report($0) }, onChange: { [weak self] in self?.receive($0) })
    }

    /// Reads now instead of waiting for the observation: after the app's own writes, so a dropped bar never
    /// jumps back for a frame, and when the screen appears, since other screens may have changed the tasks.
    public func refresh() {
        guard let query else { return }
        do { receive(try database.schedule(query)) } catch { report(error) }
    }

    private func receive(_ new: ScheduleSnapshot) {
        snapshot = new
        recompute()
        var adjusted = state.filter
        if adjusted.removeMissingProjects(existing: Set(new.activities.projects.map(\.id))) {
            notice = L("O filtro citava um projeto que não existe mais e foi ajustado.")
            state.filter = adjusted
        }
    }

    private func recompute() {
        let tasks = snapshot.tasks.filter { $0.status != .canceled }
        days = period.days(in: calendar)
        groups = TimelineBuilder.groups(
            tasks: tasks, projects: projects, milestones: milestones, dependencies: snapshot.dependencies,
            baseline: snapshot.baseline, today: today, in: calendar, deliverables: snapshot.deliverables)
        unscheduled = TimelineBuilder.unscheduled(tasks: tasks, blocks: snapshot.blocks)
        collisions = CapacityEngine.collisions(among: snapshot.blocks)
        loads = CapacityEngine.loads(
            for: days, availability: availability, blocks: snapshot.blocks, tasks: snapshot.plannedOpenTasks,
            in: calendar)
        entries = CalendarBuilder.entries(
            for: days, tasks: tasks, milestones: milestones, blocks: snapshot.blocks, in: calendar)
        let open = tasks.filter(\.isOpen).compactMap { item in item.task.plannedDays.map { (item.task.id, $0) } }
        criticalPath = Set(
            CriticalPath.chain(spans: Dictionary(uniqueKeysWithValues: open), dependencies: snapshot.dependencies))
    }
}
