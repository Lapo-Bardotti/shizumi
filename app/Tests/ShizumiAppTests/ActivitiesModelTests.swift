import Foundation
import ShizumiCore
import ShizumiStore
import Testing

@testable import ShizumiApp

@MainActor
@Suite("Activities model")
struct ActivitiesModelTests {
    let database: AppDatabase
    let workspace: Workspace
    let model: ActivitiesModel
    let undoManager = UndoManager()
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        database = try AppDatabase.inMemory()
        workspace = try database.loadOrCreateWorkspace(now: now)
        model = ActivitiesModel(database: database, workspaceID: workspace.id, defaults: nil, now: { [now] in now })
        undoManager.groupsByEvent = false
        model.undoManager = undoManager
    }

    var titles: [String] { model.rows.map(\.task.title) }
    var columns: [WorkflowColumn] { model.snapshot.columns.filter { $0.workflowId == model.snapshot.workflows[0].id } }

    @discardableResult
    func add(_ title: String, project: Project? = nil) throws -> TaskItem {
        var draft = TaskDraft(title: title)
        draft.projectId = project?.id
        return try #require(model.createTask(draft))
    }

    func lane(_ column: WorkflowColumn) -> BoardLane { BoardLane(kind: .column(column)) }

    @Test("creating shows the task at once; undo removes it and redo brings it back")
    func createUndoRedo() throws {
        try add("Escrever proposta")
        #expect(titles == ["Escrever proposta"])
        undoManager.undo()
        #expect(titles.isEmpty)
        undoManager.redo()
        #expect(titles == ["Escrever proposta"])
        #expect(model.createTask(TaskDraft(title: " ")) == nil)
        #expect(model.errorMessage == "Dê um título antes de salvar.")
    }

    @Test("an edit is undone as a new version; a change made in between blocks the undo")
    func editUndo() throws {
        let task = try add("Escrever proposta")
        model.update(task.id) { $0.title = "Enviar proposta" }
        #expect(titles == ["Enviar proposta"])
        undoManager.undo()
        #expect(titles == ["Escrever proposta"])
        #expect(model.rows[0].task.version == 3)

        model.update(task.id) { $0.priority = .p1 }
        try database.updateTask(task.id, context: ChangeContext(now: now, actor: .agent, source: "assistant")) {
            $0.title = "Mudou por fora"
        }
        undoManager.undo()
        #expect(model.errorMessage?.contains("mudou depois") == true)
        #expect(try #require(try database.taskDetail(task.id)).task.title == "Mudou por fora")
    }

    @Test("filters narrow the rows, indicators toggle a status and clearing restores everything")
    func filters() throws {
        let a = try add("Alfa")
        try add("Beta")
        model.requestMove([a.id], to: lane(columns[2]))
        #expect(model.snapshot.summary[.inProgress] == 1)

        model.toggle(.inProgress)
        #expect(titles == ["Alfa"])
        // The indicators keep counting the whole scope while a status filter is on.
        #expect(model.snapshot.summary[.pending] == 1)
        model.filter.text = "inexistente"
        #expect(titles.isEmpty)
        #expect(!model.filter.isEmpty)
        model.clearFilters()
        #expect(titles.count == 2)
    }

    @Test("one workflow shows real columns; a second workflow groups the board by stage")
    func boardLayout() throws {
        model.mode = .board
        try add("Solta")
        #expect(model.lanes.map(\.title) == ["Backlog", "Pronto", "Em andamento", "Revisão", "Concluído"])

        let site = try #require(model.createProject(named: "Site"))
        try add("Layout", project: site)
        #expect(model.lanes.count == 5)

        model.filter.projectIDs = [site.id]
        #expect(model.soleScopedProject == site)
        let own = try #require(model.customiseWorkflowOfScopedProject())
        #expect(model.editableWorkflow == own)
        #expect(model.lanes.flatMap(\.rows).map(\.task.title) == ["Layout"])

        model.clearFilters()
        #expect(model.editableWorkflow == nil)
        #expect(model.lanes.map(\.title) == ["Pendentes", "Em andamento", "Em revisão", "Concluídas"])
        #expect(model.lanes[0].rows.count == 2)
    }

    @Test("a move with warnings waits for confirmation and then happens")
    func warnings() throws {
        let a = try add("A")
        let b = try add("B")
        let c = try add("C")
        model.requestMove([a.id, b.id], to: lane(columns[2]))
        #expect(model.pendingMove == nil)

        model.requestMove([c.id], to: lane(columns[2]))
        #expect(model.pendingMove?.warnings == [.wipLimitReached(limit: 2, current: 2)])
        #expect(model.rows.first { $0.id == c.id }?.task.columnId == columns[0].id)

        model.confirmPendingMove()
        #expect(model.pendingMove == nil)
        #expect(model.rows.first { $0.id == c.id }?.task.columnId == columns[2].id)
        undoManager.undo()
        #expect(model.rows.first { $0.id == c.id }?.task.columnId == columns[0].id)
    }

    @Test("dropping on a stage uses the card's own workflow and asks when there are two columns")
    func groupedMoves() throws {
        let site = try #require(model.createProject(named: "Site"))
        let card = try add("Layout", project: site)
        let loose = try add("Solta")
        model.filter.projectIDs = [site.id]
        let own = try #require(model.customiseWorkflowOfScopedProject())
        model.clearFilters()
        model.mode = .board
        let ownColumns = model.snapshot.columns.filter { $0.workflowId == own.id }

        // One column plays "Em revisão" in each workflow: the card goes to its own.
        model.requestMove([card.id, loose.id], to: BoardLane(kind: .group(.inReview)))
        #expect(model.rows.first { $0.id == card.id }?.task.columnId == ownColumns[3].id)
        #expect(model.rows.first { $0.id == loose.id }?.task.columnId == columns[3].id)

        // Two columns play "Pendentes": the app asks instead of choosing.
        model.requestMove([card.id], to: BoardLane(kind: .group(.pending)))
        let choice = try #require(model.columnChoice)
        #expect(choice.options.map(\.name) == ["Backlog", "Pronto"])
        model.choose(choice.options[1], for: choice)
        #expect(model.rows.first { $0.id == card.id }?.task.columnId == ownColumns[1].id)

        // No column plays "Canceladas": nothing moves and the reason is shown.
        model.requestMove([card.id], to: BoardLane(kind: .group(.canceled)))
        #expect(model.notice?.contains("Canceladas") == true)
        #expect(model.rows.first { $0.id == card.id }?.task.columnId == ownColumns[1].id)
    }

    @Test("the keyboard alternative moves a card one step and stops at the edges")
    func nudge() throws {
        let a = try add("A")
        let b = try add("B")
        let c = try add("C")
        model.nudge(c.id, by: -1)
        #expect(titles == ["A", "C", "B"])
        model.nudge(a.id, by: 1)
        #expect(titles == ["C", "A", "B"])
        model.nudge(a.id, by: 1)
        #expect(titles == ["C", "B", "A"])
        model.nudge(a.id, by: 1)
        model.nudge(c.id, by: -1)
        #expect(titles == ["C", "B", "A"])
        _ = b
    }

    @Test("batch moves offer real columns only when the selection shares a workflow")
    func commonColumns() throws {
        let site = try #require(model.createProject(named: "Site"))
        let card = try add("Layout", project: site)
        let loose = try add("Solta")
        #expect(model.commonColumns(for: [card.id, loose.id]).count == 5)
        model.filter.projectIDs = [site.id]
        _ = model.customiseWorkflowOfScopedProject()
        model.clearFilters()
        #expect(model.commonColumns(for: [card.id, loose.id]).isEmpty)
        #expect(model.commonColumns(for: [card.id]).count == 5)
    }

    @Test("a saved view restores filters, order and mode, and tracks later changes")
    func savedViews() throws {
        try add("Alfa")
        model.filter.buckets = [.pending]
        model.sort = TaskSort(field: .title, ascending: false)
        model.mode = .board
        model.saveCurrentView(named: "Pendentes no quadro")
        let saved = try #require(model.activeView)
        #expect(!model.isActiveViewModified)

        model.clearFilters()
        model.mode = .list
        #expect(model.activeView == nil)
        model.apply(saved)
        #expect(model.filter.buckets == [.pending])
        #expect(model.mode == .board)
        #expect(model.sort.field == .title)

        model.filter.blockedOnly = true
        #expect(model.isActiveViewModified)
        model.updateActiveView()
        #expect(!model.isActiveViewModified)
        model.renameView(saved.id, to: "Travadas")
        #expect(model.snapshot.savedViews.map(\.name) == ["Travadas"])
        model.deleteView(saved.id)
        #expect(model.snapshot.savedViews.isEmpty)
        #expect(model.activeViewID == nil)
        // Saving a view never created or changed a task.
        #expect(
            try database.activities(
                ActivitiesQuery(
                    workspaceID: workspace.id, filter: TaskFilter(), sort: TaskSort(), today: model.today,
                    endOfWeek: model.today)
            ).rows.count == 1)
    }

    @Test("a filter that names a removed project is adjusted and says so")
    func missingProject() throws {
        try add("Alfa")
        model.filter.projectIDs = [Project.ID()]
        #expect(model.filter.projectIDs.isEmpty)
        #expect(model.notice?.contains("projeto que não existe mais") == true)
        #expect(titles == ["Alfa"])
    }

    @Test("filters, order and mode survive a relaunch")
    func persistence() throws {
        let suite = "activities-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = ActivitiesModel(database: database, workspaceID: workspace.id, defaults: defaults)
        first.mode = .board
        first.filter.due = .overdue
        let second = ActivitiesModel(database: database, workspaceID: workspace.id, defaults: defaults)
        #expect(second.mode == .board)
        #expect(second.filter.due == .overdue)
    }

    @Test("the inspector follows the task, sees edits and closes when the task is deleted")
    func inspector() throws {
        let task = try add("Escrever proposta")
        let other = try add("Revisar contrato")
        model.inspectedTaskID = task.id
        #expect(model.detail?.task.title == "Escrever proposta")

        model.setChecklist([ChecklistItem(taskId: task.id, text: "Rascunho", position: 0)], for: task.id)
        model.addDependency(on: other.id, to: task.id)
        #expect(model.rows.first { $0.id == task.id }?.checklistTotal == 1)
        // A task it already depends on is not offered again.
        #expect(model.dependencyCandidates(for: task.id, matching: "").isEmpty)
        model.addDependency(on: task.id, to: other.id)
        #expect(model.errorMessage == "Essa dependência fecharia um ciclo entre as tarefas.")

        // With the inspector open, selecting another row switches it.
        model.selection = [other.id]
        #expect(model.inspectedTaskID == other.id)
        model.delete([other.id])
        #expect(model.inspectedTaskID == nil)
        #expect(titles == ["Escrever proposta"])
        undoManager.undo()
        #expect(titles.count == 2)
    }

    @Test("logged time is listed on the task and removing an entry takes it out; the estimate does not change")
    func loggedTime() throws {
        var draft = TaskDraft(title: "Revisar contrato")
        draft.estimateMinutes = 90
        let task = try #require(model.createTask(draft))
        model.inspectedTaskID = task.id
        model.logTime(minutes: 45, on: task.id)
        model.logTime(minutes: 30, on: task.id)
        let entries = try #require(try database.taskDetail(task.id)).timeEntries
        let logged: [Int] = entries.map(\.minutes)
        #expect(logged.sorted() == [30, 45])
        model.deleteTimeEntry(entries[0].id)
        let detail = try #require(try database.taskDetail(task.id))
        #expect(detail.timeEntries.count == 1)
        #expect(detail.task.estimateMinutes == 90)
    }

    @Test("finishing a repeating task creates the next one; undo removes it and redo brings it back")
    func recurrenceUndo() throws {
        let task = try add("Pagar contador")
        model.update(task.id) { $0.recurrence = TaskRecurrence(cadence: .monthly) }
        let done = try #require(columns.first { $0.semanticStatus == .finished })
        model.requestMove([task.id], to: lane(done))
        #expect(titles.filter { $0 == "Pagar contador" }.count == 2)

        undoManager.undo()
        #expect(titles == ["Pagar contador"])
        #expect(model.rows.first?.task.recurrence != nil)
        undoManager.redo()
        #expect(titles.filter { $0 == "Pagar contador" }.count == 2)
    }

    @Test("a decision is added to the inspector and undone; an attachment that moved is reported, not dropped")
    func decisionsAndAttachments() throws {
        let task = try add("Contrato")
        model.inspectedTaskID = task.id
        model.addDecision("Prazo combinado por e-mail", to: task.id)
        model.addDecision("   ", to: task.id)
        #expect(model.detail?.decisions.map(\.text) == ["Prazo combinado por e-mail"])
        undoManager.undo()
        #expect(model.detail?.decisions.isEmpty == true)

        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).txt")
        try Data("x".utf8).write(to: file)
        model.attach([file], to: task.id)
        let attachment = try #require(model.detail?.attachments.first)
        try FileManager.default.removeItem(at: file)
        model.open(attachment) { _ in Issue.record("a missing file must not open") }
        #expect(model.errorMessage?.contains("não foi encontrado") == true)
        #expect(model.detail?.attachments.count == 1)
    }

    @Test("a lane folds and unfolds, and stays folded for the next model on the same defaults")
    func collapseLanes() throws {
        let suite = "test.collapse.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = ActivitiesModel(
            database: database, workspaceID: workspace.id, defaults: defaults, now: { [now] in now })
        model.mode = .board
        let lane = try #require(model.lanes.first)
        model.toggleCollapsed(lane)
        #expect(model.collapsedLanes == [lane.id])
        let again = ActivitiesModel(
            database: database, workspaceID: workspace.id, defaults: defaults, now: { [now] in now })
        #expect(again.collapsedLanes == [lane.id])
        again.toggleCollapsed(lane)
        #expect(again.collapsedLanes.isEmpty)
    }

    @Test("a move that breaks a column rule asks first, and goes through when confirmed")
    func ruleAsksBeforeMove() throws {
        var edited = columns
        edited[2].entryRules = [.estimate]
        #expect(model.saveColumns(edited, of: model.snapshot.workflows[0], migrating: [:]))
        let task = try add("Sem estimativa")
        let destination = try #require(model.snapshot.columns.first { $0.id == columns[2].id })
        model.requestMove([task.id], to: lane(destination))
        #expect(model.pendingMove?.warnings == [.entryRule(.estimate, column: "Em andamento")])
        model.confirmPendingMove()
        #expect(model.rows.first?.task.columnId == destination.id)
    }
}
