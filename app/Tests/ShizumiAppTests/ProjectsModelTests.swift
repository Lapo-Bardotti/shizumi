import Foundation
import ShizumiCore
import ShizumiStore
import Testing

@testable import ShizumiApp

@MainActor
@Suite("Projects model")
struct ProjectsModelTests {
    let database: AppDatabase
    let workspace: Workspace
    let model: ProjectsModel
    let undoManager = UndoManager()
    /// Database, managed library and the "originals" of each test.
    let folder: URL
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
        folder = FileManager.default.temporaryDirectory.appending(path: "pos-projects-model-\(UUID())")
        database = try AppDatabase.open(at: folder.appending(path: "shizumi.sqlite"))
        let start = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 9))!
        now = start
        workspace = try database.loadOrCreateWorkspace(now: start)
        model = ProjectsModel(
            database: database, workspaceID: workspace.id, calendar: calendar, defaults: nil, now: { start })
        undoManager.groupsByEvent = false
        model.undoManager = undoManager
    }

    func day(_ iso: String) -> Day { Day(iso: iso)! }

    func project(_ name: String = "Site da clínica", template: ProjectTemplate = .blank) throws -> Project {
        try #require(model.createProject(ProjectDraft(name: name, template: template)))
    }

    @discardableResult
    func task(_ title: String, in project: Project, estimate: Int? = nil, due: String? = nil) throws -> TaskItem {
        var draft = TaskDraft(title: title)
        draft.projectId = project.id
        draft.estimateMinutes = estimate
        draft.dueDate = due.map(day)
        defer { model.refresh() }
        return try database.createTask(draft, in: workspace.id, context: context)
    }

    @discardableResult
    func original(_ name: String, _ text: String) throws -> URL {
        let url = folder.appending(path: name)
        try Data(text.utf8).write(to: url)
        return url
    }

    var names: [String] { model.portfolio.map(\.project.name) }

    // MARK: Portfolio and detail

    @Test("the portfolio lists active projects by default, and a new project is opened with what its template proposes")
    func portfolio() throws {
        let site = try project(template: .software)
        let idea = try #require(model.createProject(ProjectDraft(name: "Curso", status: .idea)))
        let expected: [String] = ["Curso", "Site da clínica"]
        #expect(names == expected)
        #expect(model.statuses == [.active, .idea])
        #expect(model.selectedProjectID == idea.id)

        model.statuses = [.active]
        #expect(names == ["Site da clínica"])
        model.selectedProjectID = site.id
        let detail = try #require(model.detail)
        #expect(detail.deliverables.map(\.title) == ProjectTemplate.software.deliverableTitles)
        #expect(detail.notes.count == 1)
        #expect(detail.entry.progress.fraction == 0)
        #expect(model.createProject(ProjectDraft(name: " ")) == nil)
        #expect(model.errorMessage == "Dê um título antes de salvar.")
    }

    @Test(
        "the detail joins what the project owns with its tasks, and the shortcuts open the other destinations filtered")
    func detail() throws {
        let site = try project()
        let layout = try task("Layout", in: site, due: "2026-12-10")
        try task("Formulário", in: site)
        let active = try #require(
            try database.activities(
                ActivitiesQuery(
                    workspaceID: workspace.id, filter: TaskFilter(), sort: TaskSort(), today: day("2026-12-07"),
                    endOfWeek: day("2026-12-13"))
            ).columns.first { $0.semanticStatus == .active })
        try database.moveTasks([layout.id], to: active.id, context: context)
        try database.saveMilestone(
            Milestone(
                workspaceId: workspace.id, projectId: site.id, title: "Entrega", day: day("2026-12-18"), createdAt: now),
            context: context)
        model.refresh()

        let detail = try #require(model.detail)
        #expect(detail.summary[.pending] == 1)
        #expect(detail.summary[.inProgress] == 1)
        #expect(detail.entry.nextAction?.title == "Layout")
        #expect(detail.entry.nextMilestone?.title == "Entrega")
        #expect(detail.milestones.count == 1)
        #expect(detail.metrics.wip == 1)
        #expect(detail.metrics.window.duration == Double(ProjectsModel.metricsWindowDays) * 86_400)
        #expect(detail.metrics.workflows.map(\.name) == ["Fluxo padrão"])
        #expect(detail.timeline.count == 4)

        var opened: [TaskFilter] = []
        model.openActivities = { opened.append($0) }
        model.openSchedule = { opened.append($0) }
        model.showActivities(for: site.id)
        model.showSchedule(for: site.id)
        let cuts: [Set<Project.ID>] = opened.map(\.projectIDs)
        let expectedCuts: [Set<Project.ID>] = [[site.id], [site.id]]
        #expect(cuts == expectedCuts)
        #expect(opened.allSatisfy { !$0.includesTasksWithoutProject && $0.buckets.isEmpty })
    }

    @Test("archiving a project on a portal asks first; elsewhere it archives at once")
    func archiveAsks() throws {
        let site = try project("Site")
        let book = try project("Livro")
        model.isOnPortal = { $0 == site.id }
        model.setStatus(.archived, for: book.id)
        #expect(model.archiveChoice == nil)
        #expect(model.snapshot.projects.first { $0.id == book.id }?.status == .archived)

        model.setStatus(.archived, for: site.id)
        #expect(model.archiveChoice == site.id)
        #expect(model.snapshot.projects.first { $0.id == site.id }?.status != .archived)
        model.archive(site.id, keepOnPortal: true)
        #expect(model.archiveChoice == nil)
        #expect(model.snapshot.projects.first { $0.id == site.id }?.status == .archived)
        undoManager.undo()
        #expect(model.snapshot.projects.first { $0.id == site.id }?.status == .active)
    }

    @Test("an edit is undone as a new version that restores the old values, and redone")
    func editUndoRedo() throws {
        let site = try project()
        model.update(site.id) {
            $0.objective = "Publicar o site"
            $0.status = .paused
        }
        #expect(model.snapshot.projects.first?.objective == "Publicar o site")
        // Paused projects leave the default portfolio and stay one filter away.
        #expect(names.isEmpty)
        #expect(model.detail?.project.status == .paused)

        undoManager.undo()
        let restored = try #require(model.snapshot.projects.first)
        #expect(restored.objective == nil)
        #expect(restored.status == .active)
        #expect(restored.version == 3)
        undoManager.redo()
        #expect(model.snapshot.projects.first?.status == .paused)
        model.setStatus(.archived, for: site.id)
        #expect(model.snapshot.projects.first?.status == .archived)
    }

    // MARK: Deliverables

    @Test("accepting a deliverable moves the progress, and a removed one comes back with its tasks")
    func deliverables() throws {
        let site = try project()
        var first = model.draftDeliverable(for: site.id)
        first.title = "Protótipo"
        #expect(model.save(first))
        var second = model.draftDeliverable(for: site.id)
        second.title = "Versão inicial"
        #expect(model.save(second))
        model.setState(.accepted, for: first.id)
        #expect(model.detail?.entry.progress == ProjectProgress(accepted: 1, total: 2))

        let work = try task("Montar telas", in: site)
        let firstID = first.id
        try database.updateTask(work.id, context: context) { $0.deliverableId = firstID }
        model.refresh()
        model.deleteDeliverable(first.id)
        #expect(model.detail?.entry.progress == ProjectProgress(accepted: 0, total: 1))
        #expect(model.snapshot.tasks.first?.task.deliverableId == nil)

        undoManager.undo()
        #expect(model.detail?.entry.progress == ProjectProgress(accepted: 1, total: 2))
        #expect(model.snapshot.tasks.first?.task.deliverableId == first.id)
        undoManager.redo()
        #expect(model.detail?.deliverables.map(\.title) == ["Versão inicial"])

        var blank = model.draftDeliverable(for: site.id)
        blank.title = "  "
        #expect(!model.save(blank))
    }

    // MARK: Risks

    @Test("a rewritten scope shows as a signal and drafts a risk with its evidence")
    func scopeChangeSignal() throws {
        let site = try project()
        try database.updateProject(site.id, context: context) { $0.scopeIncluded = "Cinco páginas" }
        try database.updateProject(site.id, context: context) { $0.scopeIncluded = "Seis páginas e um blog" }
        model.refresh()
        let signal = try #require(model.detail?.entry.signals.first { $0.id.hasPrefix("scope-") })
        #expect(ProjectText.signalTitle(signal) == "Mudança de escopo")
        #expect(ProjectText.sentence(signal, in: model).hasPrefix("O escopo incluído mudou 1 vez"))
        let risk = try #require(model.draftRisk(from: signal))
        #expect(risk.title == "Mudança de escopo")
        #expect(risk.evidence.contains("2026-12-07"))
        #expect(risk.probability == nil)
    }

    @Test("a signal becomes a draft with its evidence; registering it is the person's act and can be undone")
    func riskFromSignal() throws {
        let site = try project()
        try task("Layout", in: site, estimate: 480, due: "2026-12-11")
        try task("Textos", in: site, estimate: 240, due: "2026-12-11")
        try database.saveAvailability(Availability(minutesByWeekday: [0, 72, 72, 72, 72, 72, 0]), for: workspace.id)
        model.refresh()

        let signal = try #require(model.detail?.entry.signals.first)
        #expect(model.portfolio.first?.signals == [signal])
        // The signal alone registers nothing and moves no date.
        #expect(model.detail?.risks.isEmpty == true)
        #expect(model.snapshot.tasks.map(\.task.dueDate) == [day("2026-12-11"), day("2026-12-11")])

        var risk = try #require(model.draftRisk(from: signal))
        #expect(risk.title == "Esforço acima da capacidade até 2026-12-11")
        #expect(risk.evidence.contains("720 min"))
        #expect(risk.evidence.contains("360 min"))
        #expect(risk.probability == nil)
        #expect(risk.horizon == day("2026-12-11"))
        risk.probability = 4
        risk.impact = 4
        #expect(model.save(risk))
        #expect(model.detail?.matrix[3][3] == [risk.id])
        #expect(model.detail?.entry.topRisk?.id == risk.id)

        undoManager.undo()
        #expect(model.detail?.risks.isEmpty == true)
        undoManager.redo()
        #expect(model.detail?.risks.count == 1)
        model.deleteRisk(risk.id)
        undoManager.undo()
        #expect(model.detail?.risks.first?.title == risk.title)

        risk.probability = 9
        #expect(!model.save(risk))
        #expect(model.errorMessage?.contains("1 a 5") == true)
    }

    @Test("each project keeps the words of its own risk scale")
    func riskScale() throws {
        let site = try project()
        #expect(model.detail?.scale == .standard)
        let custom = RiskScale(probability: ["Nunca vi", "Raro", "Às vezes", "Comum", "Sempre"], impact: [])
        model.saveScale(custom, for: site.id)
        #expect(model.detail?.scale == custom)
    }

    // MARK: Notes, files and search

    @Test("notes and files are searched together, a hit opens where it lives, and search can stay in one project")
    func search() throws {
        let site = try project()
        let book = try project("Livro")
        var note = model.draftNote(for: site.id)
        note.title = "Decisões"
        note.body = "# Fotos\n\nUsar fotografias reais."
        #expect(model.save(note))
        let source = try original("capitulo.md", "# Abertura\n\nFotografias antigas da cidade.\n")
        model.importFiles([source], mode: .linkedOriginal, into: book.id)

        model.searchText = "fotografias"
        let titles: [String] = model.searchResults.map(\.title).sorted()
        let expected: [String] = ["Decisões", "capitulo.md"]
        #expect(titles == expected)

        let hit = try #require(model.searchResults.first { $0.title == "Decisões" })
        model.reveal(hit)
        #expect(model.selectedProjectID == site.id)
        #expect(model.section == .notes)
        model.searchesOpenProjectOnly = true
        #expect(model.searchResults.map(\.title) == ["Decisões"])
        model.selectedProjectID = book.id
        #expect(model.searchResults.map(\.title) == ["capitulo.md"])

        // The index follows the note.
        model.deleteNote(note.id)
        model.searchesOpenProjectOnly = false
        #expect(model.searchResults.map(\.title) == ["capitulo.md"])
        undoManager.undo()
        #expect(model.searchResults.count == 2)
    }

    @Test("files go in as a copy or as a link, what search cannot cite is listed, and a missing original is said")
    func files() throws {
        let site = try project()
        let briefing = try original("briefing.txt", "Público: pacientes novos.")
        let photo = try original("fachada.png", "bytes de imagem")
        let missing = folder.appending(path: "nao-existe.pdf")
        model.importFiles([briefing, photo, missing], mode: .managedCopy, into: site.id, folder: "entrada")
        #expect(model.notice == "Não foi possível adicionar: nao-existe.pdf.")
        var detail = try #require(model.detail)
        #expect(detail.files.folders.map(\.path) == ["entrada"])
        #expect(detail.files.folders.first?.files.map(\.name) == ["briefing.txt", "fachada.png"])
        #expect(detail.unindexedFiles.map(\.name) == ["fachada.png"])
        #expect(detail.recentFiles.count == 2)

        let contract = try original("contrato.md", "Vigência de doze meses.")
        model.importFiles([contract], mode: .linkedOriginal, into: site.id)
        let linked = try #require(model.detail?.files.files.first)
        model.updateFile(linked.id) { $0.folder = "contratos" }
        #expect(model.detail?.files.folders.map(\.path) == ["contratos", "entrada"])

        var read = ""
        model.open(linked) { read = (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }
        #expect(read == "Vigência de doze meses.")

        try FileManager.default.removeItem(at: contract)
        model.reindex(site.id)
        #expect(model.notice == "3 arquivo(s) relido(s); 1 fora de alcance (movido, apagado ou sem acesso).")
        detail = try #require(model.detail)
        #expect(detail.unindexedFiles.map(\.name).sorted() == ["contrato.md", "fachada.png"])
        model.errorMessage = nil
        model.open(linked) { _ in read = "não deveria ler" }
        #expect(read == "Vigência de doze meses.")
        #expect(model.errorMessage?.contains("movido, apagado") == true)

        model.removeFile(linked.id)
        #expect(model.detail?.files.folders.map(\.path) == ["entrada"])
    }

    @Test("a dropped Finder folder is followed by link, even when copy was chosen, and can be let go")
    func finderFolder() throws {
        let site = try project()
        let chosen = folder.appending(path: "Referências", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        try Data("Sites com agendamento.".utf8).write(to: chosen.appending(path: "lista.txt"))
        let loose = try original("solto.txt", "Arquivo avulso.")
        model.importFiles([chosen, loose], mode: .managedCopy, into: site.id)
        #expect(model.notice == nil)
        let detail = try #require(model.detail)
        #expect(detail.folderLinks.map(\.name) == ["Referências"])
        #expect(detail.files.folders.first?.files.map(\.mode) == [.linkedOriginal])
        #expect(detail.files.files.map(\.mode) == [.managedCopy])

        model.unlinkFolder(try #require(detail.folderLinks.first).id)
        #expect(model.detail?.folderLinks.isEmpty == true)
        #expect(model.detail?.files.folders.isEmpty == true)
        #expect(FileManager.default.fileExists(atPath: chosen.appending(path: "lista.txt").path))
    }

    @Test("a web link goes into the hub, a bad address is refused with the reason, and removing it is undone")
    func links() throws {
        let site = try project()
        #expect(model.addLink("developer.apple.com/design", to: site.id))
        #expect(model.detail?.links.map(\.url) == ["https://developer.apple.com/design"])
        #expect(!model.addLink("javascript:alert(1)", to: site.id))
        #expect(model.errorMessage?.contains("http ou https") == true)

        let link = try #require(model.detail?.links.first)
        model.removeLink(link)
        #expect(model.detail?.links.isEmpty == true)
        undoManager.undo()
        #expect(model.detail?.links.map(\.url) == [link.url])
    }

    // MARK: Export

    @Test("an export writes the four files, copies managed files only when asked, and returns the manifest")
    func export() throws {
        let site = try project(template: .software)
        try task("Layout", in: site, estimate: 90)
        let briefing = try original("briefing.txt", "Público: pacientes novos.")
        let contract = try original("contrato.md", "Vigência de doze meses.")
        model.importFiles([briefing], mode: .managedCopy, into: site.id)
        model.importFiles([contract], mode: .linkedOriginal, into: site.id)

        let plain = folder.appending(path: "export-simples")
        let manifest = try #require(model.export(site.id, to: plain, includingManagedFiles: false))
        let written = try FileManager.default.contentsOfDirectory(atPath: plain.path).sorted()
        let expected: [String] = ["MANIFESTO.md", "projeto.json", "projeto.md", "tarefas.csv"]
        #expect(written == expected)
        let leftOut: [String] = Array(manifest.leftOut.map(\.item).prefix(2))
        let expectedLeftOut: [String] = ["briefing.txt", "contrato.md"]
        #expect(leftOut == expectedLeftOut)
        #expect(try String(contentsOf: plain.appending(path: "tarefas.csv"), encoding: .utf8).contains("Layout"))
        #expect(try String(contentsOf: plain.appending(path: "MANIFESTO.md"), encoding: .utf8).contains("contrato.md"))

        let full = folder.appending(path: "export-completo")
        let withFiles = try #require(model.export(site.id, to: full, includingManagedFiles: true))
        #expect(withFiles.included.contains("arquivos/briefing.txt"))
        #expect(FileManager.default.fileExists(atPath: full.appending(path: "arquivos/briefing.txt").path))
        // A linked original is cited, never copied.
        #expect(!FileManager.default.fileExists(atPath: full.appending(path: "arquivos/contrato.md").path))
        #expect(withFiles.leftOut.map(\.item).first == "contrato.md")
        #expect(model.export(Project.ID(), to: full, includingManagedFiles: false) == nil)
        #expect(model.errorMessage == "O projeto não existe mais.")
    }

    // MARK: Tabs and view state

    @Test("what was open survives a relaunch, and a project that no longer exists is not reopened")
    func viewState() throws {
        let suite = "pos-projects-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let start = now
        func launch() -> ProjectsModel {
            ProjectsModel(
                database: database, workspaceID: workspace.id, calendar: calendar, defaults: defaults, now: { start })
        }
        let first = launch()
        let site = try #require(first.createProject(ProjectDraft(name: "Site", status: .paused)))
        first.section = .risks
        let second = launch()
        #expect(second.selectedProjectID == site.id)
        #expect(second.section == .risks)
        #expect(second.statuses == [.active, .paused])
        #expect(second.detail?.project.name == "Site")

        // Stored state pointing at a project that is gone falls back to the portfolio.
        let other = try AppDatabase.open(at: folder.appending(path: "outro.sqlite"))
        let elsewhere = try other.loadOrCreateWorkspace(now: now)
        let third = ProjectsModel(
            database: other, workspaceID: elsewhere.id, calendar: calendar, defaults: defaults, now: { start })
        #expect(third.selectedProjectID == nil)
        #expect(third.detail == nil)
    }

    @Test("a late notice of an earlier change does not close the project opened after it")
    func staleObservation() async throws {
        // A serial in-memory queue reads for its observers right after each commit, so the notice of the
        // first write carries a state without the project and reaches the model after it was opened.
        let database = try AppDatabase.inMemory()
        let workspace = try database.loadOrCreateWorkspace(now: now)
        let model = ProjectsModel(
            database: database, workspaceID: workspace.id, calendar: calendar, defaults: nil, now: { [now] in now })
        try database.saveAvailability(
            Availability(minutesByWeekday: [0, 240, 240, 240, 240, 240, 0]), for: workspace.id)
        let site = try #require(model.createProject(ProjectDraft(name: "Site")))
        #expect(model.selectedProjectID == site.id)
        // Lets the main queue deliver the pending notices.
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.selectedProjectID == site.id)
        #expect(model.detail?.project.id == site.id)
    }
}
