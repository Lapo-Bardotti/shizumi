import Foundation
import ShizumiCore
import Testing

@testable import ShizumiStore

@Suite("Home store")
struct HomeStoreTests {
    let database: AppDatabase
    let workspace: Workspace
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    var context: ChangeContext { ChangeContext(now: now, source: "test") }

    init() throws {
        database = try AppDatabase.inMemory()
        workspace = try database.loadOrCreateWorkspace(now: now)
    }

    func taskCount() throws -> Int {
        try database.activities(
            ActivitiesQuery(
                workspaceID: workspace.id, filter: TaskFilter(), sort: TaskSort(), today: Day(iso: "2026-12-03")!,
                endOfWeek: Day(iso: "2026-12-05")!)
        ).rows.count
    }

    @Test("a setting round-trips and an unknown key is nil")
    func settings() throws {
        var preferences = HomePreferences()
        preferences.sceneMode = .chosen(.rain)
        #expect(try database.setting("home", as: HomePreferences.self, for: workspace.id) == nil)
        try database.saveSetting(preferences, key: "home", for: workspace.id)
        try database.saveSetting(preferences, key: "home", for: workspace.id)
        #expect(try database.setting("home", as: HomePreferences.self, for: workspace.id) == preferences)
    }

    @Test("a setting that no longer decodes reads as absent")
    func staleSetting() throws {
        try database.saveSetting("not a preferences object", key: "home", for: workspace.id)
        #expect(try database.setting("home", as: HomePreferences.self, for: workspace.id) == nil)
    }

    @Test("capture keeps text and links without a project and creates no task")
    func capture() throws {
        try database.capture(text: "  Ideia de artigo  ", in: workspace.id, context: context)
        try database.capture(text: "https://example.org/post", in: workspace.id, context: context)
        let inbox = try database.inbox(for: workspace.id)
        #expect(inbox.map(\.text) == ["https://example.org/post", "Ideia de artigo"])
        #expect(inbox.map(\.kind) == [.url, .text])
        #expect(try taskCount() == 0)
        #expect(throws: InboxError.emptyCapture) {
            try database.capture(text: "  \n", in: workspace.id, context: context)
        }
    }

    @Test("a captured file is copied, so it survives the original going away")
    func captureFile() throws {
        let original = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
        try Data("conteúdo".utf8).write(to: original)
        let item = try database.capture(fileAt: original, in: workspace.id, context: context)
        try FileManager.default.removeItem(at: original)
        let copy = try #require(database.fileURL(of: item))
        #expect(try String(contentsOf: copy, encoding: .utf8) == "conteúdo")
        #expect(item.kind == .file)
        try FileManager.default.removeItem(at: copy)
    }

    @Test("converting twice returns the same task and the item leaves the inbox")
    func convertOnce() throws {
        let item = try database.capture(text: "Ligar para o contador", in: workspace.id, context: context)
        let first = try database.convert(item.id, draft: TaskDraft(title: item.suggestedTitle), context: context)
        let second = try database.convert(item.id, draft: TaskDraft(title: "Outro título"), context: context)
        #expect(first.id == second.id)
        #expect(first.origin == .inbox)
        #expect(try taskCount() == 1)
        #expect(try database.inbox(for: workspace.id).isEmpty)
    }

    @Test("triage sets category and effort, and the next step becomes the first checklist item")
    func triageDetails() throws {
        let item = try database.capture(text: "Ligar para o contador", in: workspace.id, context: context)
        var draft = TaskDraft(title: "Ligar para o contador")
        draft.kind = .administrative
        draft.estimateMinutes = 20
        draft.checklist = ["  Achar o telefone  ", " "]
        let task = try database.convert(item.id, draft: draft, context: context)
        let detail = try #require(try database.taskDetail(task.id))
        #expect(detail.task.kind == .administrative && detail.task.estimateMinutes == 20)
        #expect(detail.checklist.map(\.text) == ["Achar o telefone"])
    }

    @Test("focus candidates are the open tasks, nearest due date first, with their project (Foco)")
    func focusCandidates() throws {
        let project = try database.createProject(named: "Site", in: workspace.id, context: context)
        var later = TaskDraft(title: "Revisar textos")
        later.dueDate = Day(iso: "2026-12-20")
        later.projectId = project.id
        var sooner = TaskDraft(title: "Enviar proposta")
        sooner.dueDate = Day(iso: "2026-12-10")
        _ = try database.createTask(TaskDraft(title: "Sem prazo"), in: workspace.id, context: context)
        _ = try database.createTask(later, in: workspace.id, context: context)
        _ = try database.createTask(sooner, in: workspace.id, context: context)

        let candidates = try database.focusCandidates(in: workspace.id)
        #expect(candidates.map(\.title) == ["Enviar proposta", "Revisar textos", "Sem prazo"])
        #expect(candidates[1].projectName == "Site")
    }

    @Test("a conversion without a title changes nothing")
    func convertNeedsTitle() throws {
        let item = try database.capture(text: "x", in: workspace.id, context: context)
        #expect(throws: WorkError.emptyTitle) {
            try database.convert(item.id, draft: TaskDraft(title: " "), context: context)
        }
        #expect(try database.inbox(for: workspace.id).count == 1)
        #expect(try taskCount() == 0)
    }

    @Test("discard hides the item and can be reverted")
    func discard() throws {
        let item = try database.capture(text: "Rascunho", in: workspace.id, context: context)
        try database.setDiscarded(true, item: item.id, context: context)
        #expect(try database.inbox(for: workspace.id).isEmpty)
        try database.setDiscarded(false, item: item.id, context: context)
        #expect(try database.inbox(for: workspace.id).map(\.id) == [item.id])
    }

    @Test("open tasks with the same title are found whatever the case and accents")
    func duplicates() throws {
        let open = try database.createTask(TaskDraft(title: "Revisão do contrato"), in: workspace.id, context: context)
        let done = try database.createTask(TaskDraft(title: "revisao do contrato"), in: workspace.id, context: context)
        let columns = try database.activities(
            ActivitiesQuery(
                workspaceID: workspace.id, filter: TaskFilter(), sort: TaskSort(), today: Day(iso: "2026-12-03")!,
                endOfWeek: Day(iso: "2026-12-05")!)
        ).columns
        try database.moveTasks([done.id], to: columns[4].id, before: nil, context: context)
        #expect(try database.openTasks(titled: " REVISAO DO CONTRATO ", in: workspace.id).map(\.id) == [open.id])
        #expect(try database.openTasks(titled: "Outra coisa", in: workspace.id).isEmpty)
    }

    @Test("the change summary counts what happened after the last visit")
    func changeSummary() throws {
        let columns = try database.activities(
            ActivitiesQuery(
                workspaceID: workspace.id, filter: TaskFilter(), sort: TaskSort(), today: Day(iso: "2026-12-03")!,
                endOfWeek: Day(iso: "2026-12-05")!)
        ).columns
        let old = try database.createTask(TaskDraft(title: "Antiga"), in: workspace.id, context: context)
        let later = ChangeContext(now: now.addingTimeInterval(3600), source: "test")
        let fresh = try database.createTask(TaskDraft(title: "Nova"), in: workspace.id, context: later)
        try database.moveTasks([old.id], to: columns[4].id, before: nil, context: later)
        try database.moveTasks([fresh.id], to: columns[2].id, before: nil, context: later)
        let summary = try database.changeSummary(since: now.addingTimeInterval(60), in: workspace.id)
        let counts: [Int] = [summary.created, summary.finished, summary.moved]
        #expect(counts == [1, 1, 1])
        // Each change can be opened, newest first, with the column names it had then.
        let moves: [String] = summary.details.compactMap {
            guard case .status(let change, let number, let title) = $0 else { return nil }
            return "#\(number) \(title): \(change.fromColumnName ?? "-") > \(change.toColumnName)"
        }
        #expect(
            moves == [
                "#2 Nova: \(columns[0].name) > \(columns[2].name)",
                "#1 Antiga: \(columns[0].name) > \(columns[4].name)",
                "#2 Nova: - > \(columns[0].name)",
            ])
        #expect(try database.changeSummary(since: now.addingTimeInterval(7200), in: workspace.id).isEmpty)
    }

    @Test("the Home reads the Cronograma's blocks, availability, dependencies and open risks")
    func todaySchedule() throws {
        let project = try database.createProject(named: "Site", in: workspace.id, context: context)
        let first = try database.createTask(TaskDraft(title: "Antes"), in: workspace.id, context: context)
        let second = try database.createTask(TaskDraft(title: "Depois"), in: workspace.id, context: context)
        try database.addDependency(TaskDependency(predecessorId: first.id, successorId: second.id), context: context)
        try database.saveRisk(
            RiskItem(projectId: project.id, title: "Atraso", probability: 3, impact: 4, createdAt: now),
            context: context)
        let meeting = try database.saveBlock(
            .timed(
                workspaceId: workspace.id, kind: .commitment, title: "Reunião", from: now,
                to: now.addingTimeInterval(3600), timeZoneIdentifier: "America/Sao_Paulo", createdAt: now),
            context: context)
        let weekdays = Availability(minutesByWeekday: [0, 240, 240, 240, 240, 240, 0])
        try database.saveAvailability(weekdays, for: workspace.id)

        let schedule = try database.todaySchedule(for: workspace.id)
        #expect(schedule.blocks.map(\.id) == [meeting.id])
        #expect(schedule.dependencies.count == 1)
        #expect(schedule.risks.map(\.title) == ["Atraso"])
        #expect(schedule.availability == weekdays)
    }

    @MainActor
    @Test("an observer of the Home's schedule gets it at once and again when a block is added, moved or removed")
    func todayScheduleObservation() async throws {
        var received: [[String]] = []
        let token = database.observeTodaySchedule(
            for: workspace.id, onError: { _ in }, onChange: { received.append($0.blocks.map(\.title)) })
        #expect(received == [[]])

        var meeting = try database.saveBlock(
            .timed(
                workspaceId: workspace.id, kind: .commitment, title: "Reunião", from: now,
                to: now.addingTimeInterval(3600), timeZoneIdentifier: "America/Sao_Paulo", createdAt: now),
            context: context)
        for _ in 0..<100 where received.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        meeting.title = "Reunião movida"
        meeting = try database.saveBlock(meeting, context: context)
        for _ in 0..<100 where received.count < 3 { try await Task.sleep(for: .milliseconds(10)) }
        _ = try database.deleteBlock(meeting.id, context: context)
        for _ in 0..<100 where received.count < 4 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(received == [[], ["Reunião"], ["Reunião movida"], []])
        _ = token
    }
}
