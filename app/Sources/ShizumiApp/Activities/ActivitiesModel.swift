import Foundation
import OSLog
import Observation
import ShizumiCore
import ShizumiLocalization
import ShizumiStore

/// A move waiting for the person to read its warnings. Confirming is always allowed.
public struct PendingMove: Identifiable, Equatable {
    public let id = UUID()
    public var taskIDs: [TaskItem.ID]
    public var column: WorkflowColumn
    public var anchor: TaskItem.ID?
    public var warnings: [TransitionWarning]
}

/// A drop on a stage where the task's own workflow has more than one column.
/// The app asks instead of choosing silently.
public struct ColumnChoice: Identifiable, Equatable {
    public let id = UUID()
    public var taskID: TaskItem.ID
    public var options: [WorkflowColumn]
}

/// State and actions of the Activities destination. Views read it and call it; they hold no rules.
@MainActor
@Observable
public final class ActivitiesModel {
    struct ViewState: Codable, Equatable {
        var filter = TaskFilter()
        var sort = TaskSort()
        var mode = ActivitiesMode.list
    }

    public private(set) var snapshot = ActivitiesSnapshot()
    /// Board lanes, rebuilt only while the board is showing.
    public private(set) var lanes: [BoardLane] = []
    public private(set) var detail: TaskDetail?
    public var selection: Set<TaskItem.ID> = [] {
        didSet {
            // With the inspector open, it follows a single selection.
            if inspectedTaskID != nil, selection.count == 1, let only = selection.first { inspectedTaskID = only }
        }
    }
    public var inspectedTaskID: TaskItem.ID? {
        didSet { if inspectedTaskID != oldValue { observeDetail() } }
    }
    /// Set by another screen (the Home) to open the new-task sheet when Activities appears.
    public var requestsNewTask = false
    public var pendingMove: PendingMove?
    public var columnChoice: ColumnChoice?
    public var activeViewID: SavedView.ID?
    /// Something the person should know that is not a failure, such as a saved view that was adjusted.
    public var notice: String?
    public var errorMessage: String?
    /// Called after a move lands in a finished column, for optional feedback.
    @ObservationIgnored public var onTaskFinished: (() -> Void)?
    /// Opens Focus with this task chosen. Set by the shell; the inspector offers it only while Focus is
    /// in the sidebar.
    @ObservationIgnored public var onFocusRequest: ((TaskLink) -> Void)?
    @ObservationIgnored public var isFocusAvailable: () -> Bool = { false }

    @ObservationIgnored public weak var undoManager: UndoManager? {
        didSet { changes.undoManager = undoManager }
    }
    @ObservationIgnored private let changes: TaskChanges

    private var state: ViewState {
        didSet {
            guard state != oldValue else { return }
            persist()
            observe()
        }
    }
    @ObservationIgnored private var columnsByID: [WorkflowColumn.ID: WorkflowColumn] = [:]
    @ObservationIgnored private var projectsByID: [Project.ID: Project] = [:]
    @ObservationIgnored private var token: ObservationToken?
    @ObservationIgnored private var detailToken: ObservationToken?
    @ObservationIgnored private var query: ActivitiesQuery?

    private let database: AppDatabase
    private let workspaceID: Workspace.ID
    private let now: () -> Date
    private let calendar: Calendar
    private let defaults: UserDefaults?
    private static let stateKey = "activities.viewState"
    private static let collapsedKey = "activities.collapsedLanes"
    private static let log = Logger(subsystem: "app.shizumi.mac", category: "activities")

    public init(
        database: AppDatabase, workspaceID: Workspace.ID, calendar: Calendar = .current,
        defaults: UserDefaults? = .standard, now: @escaping () -> Date = Date.init
    ) {
        self.database = database
        self.workspaceID = workspaceID
        self.calendar = calendar
        self.defaults = defaults
        self.now = now
        changes = TaskChanges(database: database, source: "activities", now: now)
        state =
            defaults?.data(forKey: Self.stateKey).flatMap { try? JSONDecoder().decode(ViewState.self, from: $0) }
            ?? ViewState()
        collapsedLanes = Set(defaults?.stringArray(forKey: Self.collapsedKey) ?? [])
        changes.didChange = { [unowned self] in reload() }
        changes.didFail = { [unowned self] in report($0) }
        observe()
    }

    /// Board lanes shown folded, by lane ID. Remembered apart from the filters, so a saved view never folds one.
    public private(set) var collapsedLanes: Set<String> = []

    /// Folds or unfolds a lane of the board. Its cards stay where they are and it still takes drops.
    public func toggleCollapsed(_ lane: BoardLane) {
        if collapsedLanes.remove(lane.id) == nil { collapsedLanes.insert(lane.id) }
        defaults?.set(collapsedLanes.sorted(), forKey: Self.collapsedKey)
    }

    // MARK: What is on screen

    public var filter: TaskFilter {
        get { state.filter }
        set { state.filter = newValue }
    }

    public var sort: TaskSort {
        get { state.sort }
        set { state.sort = newValue }
    }

    public var mode: ActivitiesMode {
        get { state.mode }
        set { state.mode = newValue }
    }

    public var rows: [TaskRow] { snapshot.rows }
    public var today: Day { Day(now(), in: calendar) }

    public func column(of task: TaskItem) -> WorkflowColumn? { columnsByID[task.columnId] }
    public func project(of task: TaskItem) -> Project? { task.projectId.flatMap { projectsByID[$0] } }

    public func columns(inWorkflowOf task: TaskItem) -> [WorkflowColumn] {
        guard let workflow = column(of: task)?.workflowId else { return [] }
        return snapshot.columns.filter { $0.workflowId == workflow }
    }

    public func isOverdue(_ task: TaskItem) -> Bool {
        guard let due = task.dueDate, let status = column(of: task)?.semanticStatus else { return false }
        return due < today && (status == .notStarted || status == .active)
    }

    public func date(of day: Day) -> Date { day.date(in: calendar) }
    public func day(of date: Date) -> Day { Day(date, in: calendar) }

    /// Workflows the board has to represent. With a project filter, those of the chosen projects;
    /// without one, every workflow in use, so the layout does not change as other filters narrow the rows.
    public var workflowScope: Set<Workflow.ID> {
        let defaultID = snapshot.workflows.first(where: \.isDefault)?.id
        guard filter.hasProjectScope else {
            return Set(snapshot.projects.map(\.workflowId)).union([defaultID].compactMap { $0 })
        }
        var scope = Set(snapshot.projects.filter { filter.projectIDs.contains($0.id) }.map(\.workflowId))
        if filter.includesTasksWithoutProject, let defaultID { scope.insert(defaultID) }
        return scope
    }

    /// The workflow that "Editar fluxo" would open: only when the board shows a single one.
    public var editableWorkflow: Workflow? {
        let scope = workflowScope
        return scope.count == 1 ? snapshot.workflows.first { $0.id == scope.first } : nil
    }

    /// The one project in the filter, when the filter names exactly one and nothing else.
    public var soleScopedProject: Project? {
        guard filter.projectIDs.count == 1, !filter.includesTasksWithoutProject else { return nil }
        return filter.projectIDs.first.flatMap { projectsByID[$0] }
    }

    public var activeView: SavedView? { snapshot.savedViews.first { $0.id == activeViewID } }

    public var isActiveViewModified: Bool {
        guard let view = activeView else { return false }
        return view.filter != filter || view.sort != sort || view.mode != mode
    }

    // MARK: Filters and saved views

    public func clearFilters() {
        activeViewID = nil
        filter = TaskFilter()
    }

    public func toggle(_ bucket: SummaryBucket) {
        if filter.buckets.contains(bucket) { filter.buckets.remove(bucket) } else { filter.buckets.insert(bucket) }
    }

    public func apply(_ view: SavedView) {
        activeViewID = view.id
        state = ViewState(filter: view.filter, sort: view.sort, mode: view.mode)
    }

    public func saveCurrentView(named name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let view = SavedView(
            workspaceId: workspaceID, name: name, filter: filter, sort: sort, mode: mode,
            position: snapshot.savedViews.count, createdAt: now())
        attempt {
            try database.save(view)
            activeViewID = view.id
        }
    }

    public func updateActiveView() {
        guard var view = activeView else { return }
        view.filter = filter
        view.sort = sort
        view.mode = mode
        attempt { try database.save(view) }
    }

    public func renameView(_ id: SavedView.ID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, var view = snapshot.savedViews.first(where: { $0.id == id }) else { return }
        view.name = name
        attempt { try database.save(view) }
    }

    public func deleteView(_ id: SavedView.ID) {
        if activeViewID == id { activeViewID = nil }
        attempt { try database.deleteSavedView(id) }
    }

    // MARK: Tasks

    /// A draft that starts in the context on screen; the person reviews it before confirming.
    public func draftForContext() -> TaskDraft {
        var draft = TaskDraft()
        draft.projectId = soleScopedProject?.id
        return draft
    }

    @discardableResult
    public func createTask(_ draft: TaskDraft) -> TaskItem? {
        do {
            let task = try database.createTask(draft, in: workspaceID, context: context())
            let after = try database.undoState(for: [task.id])
            changes.registerUndo(
                L("Criar tarefa"), restoring: TaskUndoState(absent: [task.id]), expecting: after.versions)
            reload()
            return task
        } catch {
            report(error)
            return nil
        }
    }

    public func update(_ id: TaskItem.ID, _ mutate: @escaping @Sendable (inout TaskItem) -> Void) {
        perform(L("Editar tarefa"), on: [id]) { try database.updateTask(id, context: context(), mutate) }
    }

    public func delete(_ ids: [TaskItem.ID]) {
        if let inspected = inspectedTaskID, ids.contains(inspected) { inspectedTaskID = nil }
        perform(ids.count == 1 ? L("Excluir tarefa") : L("Excluir tarefas"), on: ids) {
            try database.deleteTasks(ids, context: context())
        }
    }

    /// Time the person says they spent, on today's date. Never inferred: a pomodoro logs only the
    /// cycle the person chose to run on this task, with "Pomodoro" as its note.
    public func logTime(minutes: Int, on id: TaskItem.ID, note: String = "") {
        attempt {
            try database.logTime(
                TimeEntry(taskId: id, day: today, minutes: minutes, note: note, createdAt: now()),
                context: context(note.isEmpty ? "activities" : "focus"))
        }
    }

    public func deleteTimeEntry(_ id: TimeEntry.ID) {
        attempt { try database.deleteTimeEntry(id, context: context()) }
    }

    public func setChecklist(_ items: [ChecklistItem], for id: TaskItem.ID) {
        perform(L("Editar checklist"), on: [id]) { try database.setChecklist(items, for: id, context: context()) }
    }

    public func setCriteria(_ items: [AcceptanceCriterion], for id: TaskItem.ID) {
        perform(L("Editar critérios de aceite"), on: [id]) {
            try database.setCriteria(items, for: id, context: context())
        }
    }

    /// Appends to the decision log of the task.
    public func addDecision(_ text: String, to id: TaskItem.ID) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        perform(L("Registrar decisão"), on: [id]) { try database.addDecision(text, to: id, context: context()) }
    }

    /// Attaches files by reference. A picked or dropped URL carries a grant that is claimed while bookmarking.
    public func attach(_ urls: [URL], to id: TaskItem.ID) {
        perform(urls.count == 1 ? L("Anexar arquivo") : L("Anexar arquivos"), on: [id]) {
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                try database.attach(fileAt: url, to: id, context: context())
            }
        }
    }

    public func removeAttachment(_ attachment: TaskAttachment) {
        perform(L("Remover anexo"), on: [attachment.taskId]) {
            try database.removeAttachment(attachment.id, context: context())
        }
    }

    /// Runs `body` with the attached file. Says so when the original was moved or deleted.
    public func open(_ attachment: TaskAttachment, _ body: (URL) -> Void) {
        if database.withAttachment(attachment, body) == nil {
            errorMessage = L(
                "O arquivo {1} não foi encontrado onde estava. O anexo continua na tarefa.", attachment.name)
        }
    }

    public func addDependency(on predecessor: TaskItem.ID, to successor: TaskItem.ID) {
        perform(L("Adicionar dependência"), on: [successor]) {
            try database.addDependency(
                TaskDependency(predecessorId: predecessor, successorId: successor), context: context())
        }
    }

    public func removeDependency(on predecessor: TaskItem.ID, from successor: TaskItem.ID) {
        perform(L("Remover dependência"), on: [successor]) {
            try database.removeDependency(
                TaskDependency(predecessorId: predecessor, successorId: successor), context: context())
        }
    }

    public func dependencyCandidates(for id: TaskItem.ID, matching text: String) -> [TaskLink] {
        let taken = Set((detail?.predecessors ?? []).map(\.id))
        return ((try? database.dependencyCandidates(for: id, matching: text)) ?? []).filter { !taken.contains($0.id) }
    }

    @discardableResult
    public func createProject(named name: String) -> Project? {
        do {
            let project = try database.createProject(named: name, in: workspaceID, context: context())
            reload()
            return project
        } catch {
            report(error)
            return nil
        }
    }

    // MARK: Moving

    /// Asks to move cards into a lane. Warnings pause the move until the person confirms.
    public func requestMove(_ ids: [TaskItem.ID], to lane: BoardLane, before anchor: TaskItem.ID? = nil) {
        switch lane.kind {
        case .column(let column):
            prepareMove(ids, to: column, before: anchor)
        case .group(let bucket):
            // Each card goes to the column of its own workflow that plays this stage.
            var batches: [(column: WorkflowColumn, ids: [TaskItem.ID])] = []
            for id in ids {
                guard let task = snapshot.rows.first(where: { $0.id == id })?.task, let current = column(of: task)
                else { continue }
                let options = BoardRules.destinations(for: bucket, in: columns(inWorkflowOf: task))
                let destination: WorkflowColumn
                if current.bucket == bucket {
                    destination = current
                } else if options.count == 1 {
                    destination = options[0]
                } else if options.isEmpty {
                    let owner = project(of: task)?.name ?? L("padrão")
                    notice = L(
                        "O fluxo {1} não tem uma coluna para \"{2}\". A tarefa não foi movida.", owner, bucket.title)
                    continue
                } else {
                    columnChoice = ColumnChoice(taskID: id, options: options)
                    continue
                }
                if let index = batches.firstIndex(where: { $0.column.id == destination.id }) {
                    batches[index].ids.append(id)
                } else {
                    batches.append((destination, [id]))
                }
            }
            for batch in batches {
                let anchorColumn = anchor.flatMap { id in snapshot.rows.first { $0.id == id }?.task.columnId }
                prepareMove(batch.ids, to: batch.column, before: anchorColumn == batch.column.id ? anchor : nil)
            }
        }
    }

    public func choose(_ column: WorkflowColumn, for choice: ColumnChoice) {
        columnChoice = nil
        prepareMove([choice.taskID], to: column, before: nil)
    }

    public func confirmPendingMove() {
        guard let move = pendingMove else { return }
        pendingMove = nil
        commitMove(move.taskIDs, to: move.column, before: move.anchor)
    }

    /// Keyboard and menu alternative to dragging: one step up or down inside the card's column.
    public func nudge(_ id: TaskItem.ID, by offset: Int) {
        guard let task = snapshot.rows.first(where: { $0.id == id })?.task, let column = column(of: task) else {
            return
        }
        let siblings = snapshot.rows.filter { $0.task.columnId == column.id }.sorted { $0.task.rank < $1.task.rank }
        guard let index = siblings.firstIndex(where: { $0.id == id }), siblings.indices.contains(index + offset)
        else { return }
        // Going down means landing before the card after the next one.
        let anchorIndex = offset < 0 ? index + offset : index + offset + 1
        let anchor = siblings.indices.contains(anchorIndex) ? siblings[anchorIndex].id : nil
        commitMove([id], to: column, before: anchor)
    }

    /// Columns every selected task can move to: those of their workflow when they share one.
    public func commonColumns(for ids: Set<TaskItem.ID>) -> [WorkflowColumn] {
        let tasks = snapshot.rows.filter { ids.contains($0.id) }.map(\.task)
        let workflows = Set(tasks.compactMap { column(of: $0)?.workflowId })
        guard workflows.count == 1, let first = tasks.first else { return [] }
        return columns(inWorkflowOf: first)
    }

    private func prepareMove(_ ids: [TaskItem.ID], to column: WorkflowColumn, before anchor: TaskItem.ID?) {
        do {
            var warnings: [TransitionWarning] = []
            for id in ids {
                for warning in try database.transitionWarnings(moving: id, to: column.id)
                where !warnings.contains(warning) {
                    warnings.append(warning)
                }
            }
            if warnings.isEmpty {
                commitMove(ids, to: column, before: anchor)
            } else {
                pendingMove = PendingMove(taskIDs: ids, column: column, anchor: anchor, warnings: warnings)
            }
        } catch {
            report(error)
        }
    }

    private func commitMove(_ ids: [TaskItem.ID], to column: WorkflowColumn, before anchor: TaskItem.ID?) {
        errorMessage = nil
        changes.perform(
            ids.count == 1 ? L("Mover tarefa") : L("Mover tarefas"), on: ids,
            creating: { try database.moveTasks(ids, to: column.id, before: anchor, context: context()) })
        if column.semanticStatus == .finished, errorMessage == nil { onTaskFinished?() }
    }

    // MARK: Workflow editing

    public func cardCounts(in workflow: Workflow) -> [WorkflowColumn.ID: Int] {
        (try? database.cardCounts(in: workflow.id)) ?? [:]
    }

    /// Gives the filtered project its own copy of the shared workflow and returns it.
    public func customiseWorkflowOfScopedProject() -> Workflow? {
        guard let project = soleScopedProject else { return nil }
        do {
            let workflow = try database.customWorkflow(for: project.id, context: context())
            reload()
            return workflow
        } catch {
            report(error)
            return nil
        }
    }

    /// Returns false, with the reason in `errorMessage`, when the edited set is not valid.
    public func saveColumns(
        _ columns: [WorkflowColumn], of workflow: Workflow, migrating: [WorkflowColumn.ID: WorkflowColumn.ID]
    ) -> Bool {
        do {
            try database.saveColumns(columns, of: workflow.id, migrating: migrating, context: context())
            // Column changes rewrite many cards at once; earlier task undos would no longer apply cleanly.
            undoManager?.removeAllActions(withTarget: self)
            reload()
            return true
        } catch {
            report(error)
            return false
        }
    }

    // MARK: Plumbing

    private func context(_ source: String = "activities") -> ChangeContext {
        ChangeContext(now: now(), source: source)
    }

    private func perform(_ actionName: String, on ids: [TaskItem.ID], _ operation: () throws -> Void) {
        changes.perform(actionName, on: ids, operation)
    }

    private func attempt(_ operation: () throws -> Void) {
        do {
            try operation()
            reload()
        } catch {
            report(error)
        }
    }

    private func report(_ error: any Error) {
        Self.log.error("activities failed: \(String(describing: error), privacy: .public)")
        errorMessage = describe(error)
    }

    private func persist() {
        defaults?.set(try? JSONEncoder().encode(state), forKey: Self.stateKey)
    }

    /// (Re)starts watching the database for the filters on screen.
    private func observe() {
        // "today" is fixed when the filters change.
        let today = today
        let query = ActivitiesQuery(
            workspaceID: workspaceID, filter: state.filter,
            // The board is always in its manual order; sorting belongs to the list.
            sort: state.mode == .board ? TaskSort() : state.sort, today: today, endOfWeek: today.endOfWeek(in: calendar)
        )
        self.query = query
        token = database.observeActivities(
            query, onError: { [weak self] in self?.report($0) }, onChange: { [weak self] in self?.receive($0) })
    }

    /// Reads right after the app's own writes, so the screen never shows a stale frame after a drop.
    private func reload() {
        guard let query else { return }
        do {
            receive(try database.activities(query))
            if let id = inspectedTaskID { detail = try database.taskDetail(id) }
        } catch {
            report(error)
        }
    }

    private func receive(_ new: ActivitiesSnapshot) {
        if new != snapshot {
            snapshot = new
            columnsByID = Dictionary(uniqueKeysWithValues: new.columns.map { ($0.id, $0) })
            projectsByID = Dictionary(uniqueKeysWithValues: new.projects.map { ($0.id, $0) })
            let visible = Set(new.rows.map(\.id))
            if !selection.isSubset(of: visible) { selection.formIntersection(visible) }
        }
        lanes = mode == .board ? BoardLayout.lanes(rows: new.rows, columns: new.columns, scope: workflowScope) : []

        // A filter or saved view may still name a project that was removed.
        var adjusted = state.filter
        if adjusted.removeMissingProjects(existing: Set(new.projects.map(\.id))) {
            notice = L("O filtro citava um projeto que não existe mais e foi ajustado.")
            state.filter = adjusted
        }
    }

    private func observeDetail() {
        detailToken = nil
        detail = nil
        guard let id = inspectedTaskID else { return }
        detailToken = database.observeTask(
            id, onError: { [weak self] in self?.report($0) },
            onChange: { [weak self] in
                self?.detail = $0
                // The task was deleted elsewhere: close the inspector instead of showing a ghost.
                if $0 == nil { self?.inspectedTaskID = nil }
            })
    }
}
