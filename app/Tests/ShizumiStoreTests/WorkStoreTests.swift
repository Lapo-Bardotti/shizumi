import Foundation
import ShizumiCore
import Testing

@testable import ShizumiStore

@Suite("Work store")
struct WorkStoreTests {
    let database: AppDatabase
    let workspace: Workspace
    let columns: [WorkflowColumn]
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let today = Day(iso: "2026-12-03")!

    var context: ChangeContext { ChangeContext(now: now, source: "test") }

    init() throws {
        database = try AppDatabase.inMemory()
        workspace = try database.loadOrCreateWorkspace(now: now)
        columns = try database.activities(
            ActivitiesQuery(
                workspaceID: workspace.id, filter: TaskFilter(), sort: TaskSort(), today: Day(iso: "2026-12-03")!,
                endOfWeek: Day(iso: "2026-12-05")!)
        ).columns
    }

    func snapshot(_ filter: TaskFilter = TaskFilter(), sort: TaskSort = TaskSort()) throws -> ActivitiesSnapshot {
        try database.activities(
            ActivitiesQuery(
                workspaceID: workspace.id, filter: filter, sort: sort, today: today, endOfWeek: Day(iso: "2026-12-05")!)
        )
    }

    func titles(_ filter: TaskFilter = TaskFilter(), sort: TaskSort = TaskSort()) throws -> [String] {
        try snapshot(filter, sort: sort).rows.map(\.task.title)
    }

    @discardableResult
    func add(_ title: String, _ configure: (inout TaskDraft) -> Void = { _ in }) throws -> TaskItem {
        var draft = TaskDraft(title: title)
        configure(&draft)
        return try database.createTask(draft, in: workspace.id, context: context)
    }

    @Test("a new workspace gets the standard workflow exactly once")
    func defaultWorkflow() throws {
        #expect(columns.map(\.name) == ["Backlog", "Pronto", "Em andamento", "Revisão", "Concluído"])
        let again = try database.defaultWorkflow(for: workspace.id, now: now)
        #expect(try snapshot().workflows == [again])
    }

    @Test("creating needs only a title and numbers tasks in sequence")
    func create() throws {
        let first = try add("  Escrever proposta  ")
        let second = try add("Revisar contrato")
        #expect(first.title == "Escrever proposta")
        #expect([first.number, second.number] == [1, 2] as [Int])
        #expect(first.columnId == columns[0].id)
        #expect(first.projectId == nil)
        #expect(second.rank > first.rank)
        #expect(throws: WorkError.emptyTitle) { try add("   ") }

        let detail = try #require(try database.taskDetail(first.id))
        #expect(detail.history.map(\.toColumnName) == ["Backlog"])
        #expect(detail.log.map(\.action) == ["task.create"])
    }

    @Test("an edit bumps the version, is audited and refuses a stale copy")
    func update() throws {
        let task = try add("Escrever proposta")
        let edited = try database.updateTask(task.id, expectedVersion: 1, context: context) {
            $0.title = "Enviar proposta"
            $0.priority = .p1
            $0.tags = [" cliente ", "Cliente", ""]
            $0.number = 99
            $0.columnId = WorkflowColumn.ID()
        }
        #expect(edited.version == 2)
        #expect(edited.tags == ["cliente"])
        #expect(edited.number == 1)
        #expect(edited.columnId == task.columnId)
        #expect(throws: WorkError.versionConflict) {
            try database.updateTask(task.id, expectedVersion: 1, context: context) { $0.title = "Outro" }
        }
        let log = try #require(try database.taskDetail(task.id)).log
        #expect(log.first?.diff?.contains("\"title\":[\"Escrever proposta\",\"Enviar proposta\"]") == true)

        // Saving without changing anything writes nothing.
        let same = try database.updateTask(task.id, context: context) { _ in }
        #expect(same.version == 2)
    }

    @Test("moving keeps the requested order, dates the lifecycle and records history")
    func move() throws {
        let a = try add("A")
        let b = try add("B")
        let c = try add("C")
        try database.moveTasks([c.id, a.id], to: columns[2].id, context: context)
        #expect(try titles() == ["B", "C", "A"])

        try database.moveTasks([b.id], to: columns[2].id, before: a.id, context: context)
        #expect(try titles() == ["C", "B", "A"])
        try database.moveTasks([a.id], to: columns[2].id, before: c.id, context: context)
        #expect(try titles() == ["A", "C", "B"])

        try database.moveTasks([a.id], to: columns[4].id, context: context)
        let done = try #require(try database.taskDetail(a.id))
        #expect(done.task.startedAt == now)
        #expect(done.task.finishedAt == now)
        #expect(done.history.count == 3)
        #expect(done.history.first?.toStatus == .finished)

        try database.moveTasks([a.id], to: columns[0].id, context: context)
        #expect(try #require(try database.taskDetail(a.id)).task.cycle == 2)
    }

    @Test("many drops between the same two cards never collide")
    func rankRenumbering() throws {
        let first = try add("primeiro")
        let last = try add("último")
        var previous = last
        for index in 0..<40 {
            let card = try add("meio \(index)")
            try database.moveTasks([card.id], to: columns[0].id, before: previous.id, context: context)
            previous = card
        }
        let rows = try snapshot().rows
        #expect(rows.first?.task.id == first.id)
        #expect(rows.last?.task.id == last.id)
        #expect(Set(rows.map(\.task.rank)).count == 42)
        #expect(rows.map(\.task.rank) == rows.map(\.task.rank).sorted())
    }

    @Test("a full column and unmet criteria warn before the move")
    func warnings() throws {
        let a = try add("A")
        let b = try add("B")
        let c = try add("C")
        try database.moveTasks([a.id, b.id], to: columns[2].id, context: context)
        #expect(
            try database.transitionWarnings(moving: c.id, to: columns[2].id) == [.wipLimitReached(limit: 2, current: 2)]
        )
        #expect(try database.transitionWarnings(moving: a.id, to: columns[2].id).isEmpty)

        try database.setCriteria(
            [AcceptanceCriterion(taskId: a.id, text: "Aprovado pelo cliente", position: 0)], for: a.id, context: context
        )
        #expect(
            try database.transitionWarnings(moving: a.id, to: columns[4].id) == [
                .acceptanceCriteriaIncomplete(unmet: 1)
            ])
    }

    @Test("filters combine and each one narrows the same canonical rows")
    func filters() throws {
        let site = try database.createProject(named: "Site", in: workspace.id, context: context)
        let book = try database.createProject(named: "Livro", in: workspace.id, context: context)
        let layout = try add("Layout da página inicial") {
            $0.projectId = site.id
            $0.priority = .p1
            $0.dueDate = Day(iso: "2026-12-03")
            $0.tags = ["design"]
        }
        try add("Capítulo 3") {
            $0.projectId = book.id
            $0.priority = .p3
            $0.dueDate = Day(iso: "2026-12-05")
        }
        let late = try add("Revisão ortográfica") {
            $0.projectId = book.id
            $0.dueDate = Day(iso: "2026-11-20")
            $0.tags = ["texto", "design"]
        }
        try add("Comprar domínio")
        try database.moveTasks([layout.id], to: columns[2].id, context: context)

        var filter = TaskFilter()
        filter.projectIDs = [book.id]
        #expect(try titles(filter) == ["Capítulo 3", "Revisão ortográfica"])
        filter.includesTasksWithoutProject = true
        #expect(try titles(filter).count == 3)

        filter = TaskFilter()
        filter.buckets = [.inProgress]
        #expect(try titles(filter) == ["Layout da página inicial"])
        filter.buckets = [.pending, .inProgress]
        #expect(try titles(filter).count == 4)

        filter = TaskFilter()
        filter.priorities = [.p1]
        #expect(try titles(filter) == ["Layout da página inicial"])
        filter.includesTasksWithoutPriority = true
        #expect(try titles(filter).count == 3)

        filter = TaskFilter()
        filter.due = .today
        #expect(try titles(filter) == ["Layout da página inicial"])
        filter.due = .thisWeek
        #expect(try titles(filter).count == 2)
        filter.due = .overdue
        #expect(try titles(filter) == ["Revisão ortográfica"])
        filter.due = .noDate
        #expect(try titles(filter) == ["Comprar domínio"])

        filter = TaskFilter()
        filter.tags = ["design"]
        #expect(try titles(filter).count == 2)
        filter.projectIDs = [book.id]
        #expect(try titles(filter) == ["Revisão ortográfica"])

        // A finished task is no longer overdue.
        try database.moveTasks([late.id], to: columns[4].id, context: context)
        filter = TaskFilter()
        filter.due = .overdue
        #expect(try titles(filter).isEmpty)
        #expect(try snapshot().tags == ["design", "texto"])
    }

    @Test("text search ignores accents and case, matches prefixes and finds by number")
    func search() throws {
        try add("Revisão do contrato") { $0.details = "Conferir cláusula de rescisão" }
        try add("Enviar orçamento")
        var filter = TaskFilter()
        for (text, expected) in [
            ("revisao", 1), ("REVIS", 1), ("clausula", 1), ("orçamento", 1), ("#2", 1), ("contrato revis", 1),
            ("inexistente", 0), ("\"", 0),
        ] {
            filter.text = text
            #expect(try titles(filter).count == expected, "search for \(text)")
        }
        // An edit is searchable right away and the old words stop matching.
        let id = try snapshot().rows[1].id
        try database.updateTask(id, context: context) { $0.title = "Enviar fatura" }
        filter.text = "fatura"
        #expect(try titles(filter) == ["Enviar fatura"])
        filter.text = "orcamento"
        #expect(try titles(filter).isEmpty)
    }

    @Test("indicators count the project scope before the status filter")
    func summary() throws {
        let site = try database.createProject(named: "Site", in: workspace.id, context: context)
        let a = try add("A") { $0.projectId = site.id }
        let b = try add("B") { $0.projectId = site.id }
        let c = try add("C")
        try add("D")
        try database.moveTasks([a.id], to: columns[2].id, context: context)
        try database.moveTasks([b.id], to: columns[3].id, context: context)
        try database.moveTasks([c.id], to: columns[4].id, context: context)

        var summary = try snapshot().summary
        #expect(
            [summary[.pending], summary[.inProgress], summary[.inReview], summary[.done]] == [1, 1, 1, 1] as [Int])

        var filter = TaskFilter()
        filter.buckets = [.done]
        filter.text = "nada"
        #expect(try snapshot(filter).summary == summary)

        filter.projectIDs = [site.id]
        summary = try snapshot(filter).summary
        #expect(
            [summary[.pending], summary[.inProgress], summary[.inReview], summary[.done]] == [0, 1, 1, 0] as [Int])
    }

    @Test("sorting puts missing values last in both directions")
    func sorting() throws {
        try add("Banana") { $0.priority = .p2 }
        try add("abacaxi")
        try add("Cereja") { $0.priority = .p1 }
        #expect(try titles(sort: TaskSort(field: .title)) == ["abacaxi", "Banana", "Cereja"])
        #expect(try titles(sort: TaskSort(field: .priority)) == ["Cereja", "Banana", "abacaxi"])
        #expect(try titles(sort: TaskSort(field: .priority, ascending: false)) == ["Banana", "Cereja", "abacaxi"])
        #expect(try titles(sort: TaskSort(field: .number, ascending: false)) == ["Cereja", "abacaxi", "Banana"])
    }

    @Test("checklist, criteria and dependencies show up as counts and as blocks")
    func children() throws {
        let design = try add("Design")
        let build = try add("Construir")
        let ship = try add("Publicar")
        try database.setChecklist(
            [
                ChecklistItem(taskId: build.id, text: "Cabeçalho", isDone: true, position: 0),
                ChecklistItem(taskId: build.id, text: "Rodapé", position: 1),
                ChecklistItem(taskId: build.id, text: "", position: 2),
            ], for: build.id, context: context)
        try database.addDependency(TaskDependency(predecessorId: design.id, successorId: build.id), context: context)
        try database.addDependency(TaskDependency(predecessorId: build.id, successorId: ship.id), context: context)
        #expect(throws: DependencyError.cycle) {
            try database.addDependency(TaskDependency(predecessorId: ship.id, successorId: design.id), context: context)
        }

        let row = try #require(try snapshot().rows.first { $0.id == build.id })
        #expect(
            [row.checklistDone, row.checklistTotal, row.openPredecessors, row.dependencyCount] == [1, 2, 1, 2] as [Int])
        #expect(row.task.version == 3)

        var filter = TaskFilter()
        filter.blockedOnly = true
        #expect(try titles(filter) == ["Construir", "Publicar"])
        try database.moveTasks([design.id], to: columns[4].id, context: context)
        #expect(try titles(filter) == ["Publicar"])
        try database.updateTask(design.id, context: context) { $0.blockedReason = "Aguardando resposta" }
        #expect(try titles(filter) == ["Publicar", "Design"])

        filter = TaskFilter()
        filter.withDependenciesOnly = true
        #expect(try titles(filter).count == 3)
        #expect(try database.transitionWarnings(moving: ship.id, to: columns[2].id) == [.openPredecessors(count: 1)])
        #expect(try database.dependencyCandidates(for: ship.id, matching: "des").map(\.title) == ["Design"])

        let detail = try #require(try database.taskDetail(build.id))
        #expect(detail.predecessors.map(\.title) == ["Design"])
        #expect(detail.successors.map(\.title) == ["Publicar"])
        try database.removeDependency(TaskDependency(predecessorId: design.id, successorId: build.id), context: context)
        #expect(try #require(try database.taskDetail(build.id)).predecessors.isEmpty)
    }

    @Test("undo restores a task as a new version and refuses when it changed in between")
    func undo() throws {
        let task = try add("Escrever proposta")
        try database.setChecklist(
            [ChecklistItem(taskId: task.id, text: "Rascunho", position: 0)], for: task.id, context: context)
        let before = try database.undoState(for: [task.id])

        try database.updateTask(task.id, context: context) { $0.title = "Outro título" }
        try database.setChecklist([], for: task.id, context: context)
        try database.moveTasks([task.id], to: columns[2].id, context: context)
        let after = try database.undoState(for: [task.id])

        try database.restore(before, expecting: after.versions, context: context)
        let restored = try #require(try database.taskDetail(task.id))
        #expect(restored.task.title == "Escrever proposta")
        #expect(restored.task.columnId == columns[0].id)
        #expect(restored.task.version == after.present[0].task.version + 1)
        #expect(restored.checklist.map(\.text) == ["Rascunho"])
        #expect(restored.history.count == 3)

        // The task moved on since `after` was read, so restoring against it is refused.
        #expect(throws: WorkError.versionConflict) {
            try database.restore(after, expecting: after.versions, context: context)
        }
    }

    @Test("undo of a creation deletes, undo of a deletion brings back the task and its links")
    func undoCreateAndDelete() throws {
        let other = try add("Outra")
        let task = try add("Temporária")
        try database.addDependency(TaskDependency(predecessorId: other.id, successorId: task.id), context: context)
        let existing = try database.undoState(for: [task.id])

        try database.deleteTasks([task.id], context: context)
        #expect(try titles() == ["Outra"])
        let deleted = try database.undoState(for: [task.id])
        #expect(deleted.absent == [task.id])

        try database.restore(existing, expecting: deleted.versions, context: context)
        #expect(try #require(try database.taskDetail(task.id)).predecessors.map(\.title) == ["Outra"])

        let recreated = try database.undoState(for: [task.id])
        try database.restore(deleted, expecting: recreated.versions, context: context)
        #expect(try titles() == ["Outra"])
    }

    @Test("a saved view keeps filters, order and mode and can be edited and removed")
    func savedViews() throws {
        let site = try database.createProject(named: "Site", in: workspace.id, context: context)
        var filter = TaskFilter()
        filter.projectIDs = [site.id]
        filter.buckets = [.pending, .inReview]
        filter.due = .thisWeek
        filter.tags = ["design"]
        var view = SavedView(
            workspaceId: workspace.id, name: "Site esta semana", filter: filter, sort: TaskSort(field: .dueDate),
            mode: .board, position: 0, createdAt: now)
        try database.save(view)
        #expect(try snapshot().savedViews == [view])

        view.name = "Site"
        view.mode = .list
        try database.save(view)
        #expect(try snapshot().savedViews.map(\.name) == ["Site"])
        try database.deleteSavedView(view.id)
        #expect(try snapshot().savedViews.isEmpty)
    }

    @Test("customising a project's workflow copies it and keeps every card in the same stage")
    func customWorkflow() throws {
        let site = try database.createProject(named: "Site", in: workspace.id, context: context)
        let card = try add("Layout") { $0.projectId = site.id }
        let loose = try add("Sem projeto")
        try database.moveTasks([card.id], to: columns[3].id, context: context)

        let own = try database.customWorkflow(for: site.id, context: context)
        #expect(!own.isDefault)
        #expect(try database.customWorkflow(for: site.id, context: context) == own)

        let all = try snapshot()
        let ownColumns = all.columns.filter { $0.workflowId == own.id }
        #expect(ownColumns.map(\.name) == columns.map(\.name))
        let moved = try #require(all.rows.first { $0.id == card.id })
        #expect(moved.task.columnId == ownColumns[3].id)
        #expect(moved.task.version == card.version + 1)
        #expect(all.rows.first { $0.id == loose.id }?.task.columnId == columns[0].id)

        // A card cannot be dropped in a column of another workflow.
        #expect(throws: WorkError.columnNotInWorkflow) {
            try database.moveTasks([loose.id], to: ownColumns[1].id, context: context)
        }
        // Leaving the project brings the card back to the matching stage of the default workflow.
        let back = try database.updateTask(card.id, context: context) { $0.projectId = nil }
        #expect(back.columnId == columns[3].id)
    }

    @Test("editing columns renames, reorders, adds, and migrates the cards of a removed column")
    func editColumns() throws {
        let workflow = try database.defaultWorkflow(for: workspace.id, now: now)
        let card = try add("Layout")
        try database.moveTasks([card.id], to: columns[1].id, context: context)

        var edited = columns
        edited[0].name = "Ideias"
        edited.remove(at: 1)
        edited.insert(
            WorkflowColumn(workflowId: workflow.id, name: "Cancelado", position: 0, semanticStatus: .canceled),
            at: edited.count)

        #expect(throws: WorkflowError.invalidMigrationTarget) {
            try database.saveColumns(edited, of: workflow.id, context: context)
        }
        try database.saveColumns(edited, of: workflow.id, migrating: [columns[1].id: columns[0].id], context: context)

        let all = try snapshot()
        #expect(all.columns.map(\.name) == ["Ideias", "Em andamento", "Revisão", "Concluído", "Cancelado"])
        #expect(all.columns.map(\.position) == [0, 1, 2, 3, 4])
        #expect(all.workflows.first?.version == 2)
        #expect(all.rows.first?.task.columnId == columns[0].id)
        // The history keeps the name the column had when the card was there.
        let history = try #require(try database.taskDetail(card.id)).history
        #expect(history.map(\.toColumnName).contains("Pronto"))

        #expect(throws: WorkflowError.missingStatus(.finished)) {
            try database.saveColumns(Array(edited.prefix(3)), of: workflow.id, context: context)
        }
    }

    @MainActor
    @Test("an observer gets the current content at once and again after a write")
    func observation() async throws {
        var received: [Int] = []
        let query = ActivitiesQuery(
            workspaceID: workspace.id, filter: TaskFilter(), sort: TaskSort(), today: today, endOfWeek: today)
        let token = database.observeActivities(
            query, onError: { _ in }, onChange: { received.append($0.rows.count) })
        #expect(received == [0])

        try add("Nova")
        for _ in 0..<100 where received.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(received == [0, 1])
        _ = token
    }

    @Test("assignees, decisions and attachments are stored, logged and come back with an undo of a delete")
    func taskDetails() throws {
        let task = try add("Contrato")
        try database.updateTask(task.id, context: context) { $0.assignees = [" Bia ", "bia", "Caio", ""] }
        try database.addDecision("Usar o modelo do cliente", to: task.id, context: context)
        #expect(throws: WorkError.emptyTitle) { try database.addDecision("  ", to: task.id, context: context) }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "briefing.txt")
        try Data("texto".utf8).write(to: file)
        let attachment = try database.attach(fileAt: file, to: task.id, context: context)

        var detail = try #require(try database.taskDetail(task.id))
        #expect(detail.task.assignees == ["Bia", "Caio"])
        #expect(detail.decisions.map(\.text) == ["Usar o modelo do cliente"])
        #expect(detail.attachments.map(\.name) == ["briefing.txt"])
        #expect(database.withAttachment(attachment) { $0.lastPathComponent } == "briefing.txt")
        #expect(Set(detail.log.map(\.action)).isSuperset(of: ["task.decision", "task.attachment.add", "task.update"]))

        let before = try database.undoState(for: [task.id])
        try database.deleteTasks([task.id], context: context)
        try database.restore(before, expecting: [:], context: context)
        detail = try #require(try database.taskDetail(task.id))
        #expect(detail.decisions.count == 1 && detail.attachments.count == 1)

        try database.removeAttachment(attachment.id, context: context)
        #expect(try database.taskDetail(task.id)?.attachments.isEmpty == true)
        try FileManager.default.removeItem(at: file)
        #expect(database.withAttachment(attachment) { $0 } == nil)
    }

    @Test("column rules are saved with the workflow and checked before a move")
    func columnRulesStored() throws {
        var edited = columns
        edited[2].entryRules = [.estimate, .checklistDone]
        edited[1].exitRules = [.unblocked]
        let workflow = try snapshot().workflows[0]
        try database.saveColumns(edited, of: workflow.id, context: context)
        let saved = try snapshot().columns
        #expect(saved[2].entryRules == [.estimate, .checklistDone])
        #expect(saved[1].exitRules == [.unblocked])

        let task = try add("Sem estimativa") { $0.columnId = columns[1].id }
        try database.setChecklist(
            [ChecklistItem(taskId: task.id, text: "Passo", position: 0)], for: task.id, context: context)
        #expect(
            try database.transitionWarnings(moving: task.id, to: columns[2].id) == [
                .entryRule(.estimate, column: "Em andamento"), .entryRule(.checklistDone, column: "Em andamento"),
            ])
        // A warning, not a refusal: the move goes through.
        try database.moveTasks([task.id], to: columns[2].id, context: context)
        #expect(try database.taskDetail(task.id)?.task.columnId == columns[2].id)
    }
}
