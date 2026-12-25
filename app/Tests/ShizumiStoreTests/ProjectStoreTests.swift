import CoreGraphics
import CoreText
import Foundation
import GRDB
import ShizumiCore
import Testing

@testable import ShizumiStore

@Suite("Project store")
struct ProjectStoreTests {
    let database: AppDatabase
    let workspace: Workspace
    /// Holds the managed library and the "originals" of each test, so tests never share files.
    let folder: URL
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    var context: ChangeContext { ChangeContext(now: now, source: "test") }
    var later: ChangeContext { ChangeContext(now: now.addingTimeInterval(3600), source: "test") }

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "pos-projects-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        database = try AppDatabase(DatabaseQueue(), filesDirectory: folder.appending(path: "data"))
        workspace = try database.loadOrCreateWorkspace(now: now)
    }

    func project(_ name: String = "Site da clínica", template: ProjectTemplate = .blank) throws -> Project {
        try database.createProject(ProjectDraft(name: name, template: template), in: workspace.id, context: context)
    }

    func snapshot() throws -> ProjectsSnapshot { try database.projects(for: workspace.id) }

    @discardableResult
    func original(_ name: String, _ text: String) throws -> URL {
        let url = folder.appending(path: name)
        try Data(text.utf8).write(to: url)
        return url
    }

    func titles(_ hits: [SearchHit]) -> [String] { hits.map(\.title) }

    func search(_ text: String, in project: Project.ID? = nil) throws -> [SearchHit] {
        try database.search(text, in: workspace.id, project: project)
    }

    // MARK: Projects and deliverables

    @Test("the snapshot carries the project changes that touched the scope, and only those")
    func scopeLog() throws {
        let site = try project()
        try database.updateProject(site.id, context: context) { $0.scopeIncluded = "Cinco páginas" }
        try database.updateProject(site.id, context: later) { $0.scopeIncluded = "Seis páginas e um blog" }
        try database.updateProject(site.id, context: later) { $0.name = "Site novo" }
        let log = try snapshot().scopeLog
        #expect(log.count == 2)
        let signals = RiskTriggers.scopeChanges(in: log, now: now.addingTimeInterval(7200))
        #expect(signals.map(\.projectId) == [site.id])
    }

    @Test("a template proposes deliverables and a note; a blank project starts empty; a name is required")
    func templates() throws {
        let research = try project("Pesquisa de hábitos", template: .research)
        let blank = try project("Em branco")
        let stored = try snapshot()
        let proposed: [String] = stored.deliverables.filter { $0.projectId == research.id }.map(\.title)
        #expect(proposed == ProjectTemplate.research.deliverableTitles)
        #expect(stored.notes.map(\.projectId) == [research.id])
        #expect(stored.deliverables.filter { $0.projectId == blank.id }.isEmpty)
        // The outline of the note is searchable from the start.
        #expect(titles(try search("objetivo")) == ["Visão do projeto"])
        #expect(try search("escopo").count == 2)
        #expect(throws: WorkError.emptyTitle) {
            try database.createProject(ProjectDraft(name: "  "), in: workspace.id, context: context)
        }
    }

    @Test("editing a project bumps the version, audits the fields and refuses a stale edit")
    func updateProject() throws {
        let created = try project()
        let edited = try database.updateProject(created.id, expectedVersion: 1, context: later) {
            $0.objective = "  Publicar o site  "
            $0.details = "   "
            $0.status = .paused
            $0.targetDate = Day(iso: "2027-01-15")
            $0.workflowId = Workflow.ID()
        }
        #expect(edited.version == 2)
        #expect(edited.objective == "Publicar o site")
        #expect(edited.details == nil)
        #expect(edited.status == .paused)
        #expect(edited.workflowId == created.workflowId)
        #expect(edited.updatedAt == later.now)
        // Saving the same values again writes nothing.
        #expect(try database.updateProject(created.id, context: later) { $0.status = .paused }.version == 2)
        #expect(throws: WorkError.versionConflict) {
            try database.updateProject(created.id, expectedVersion: 1, context: later) { $0.name = "Outro" }
        }
        let log = try database.actionLog(entityType: "project", entityId: created.id.description)
        let actions: [String] = log.map(\.action).sorted()
        let expected: [String] = ["project.create", "project.update"]
        #expect(actions == expected)
        let diff = try #require(log.first { $0.action == "project.update" }?.diff)
        #expect(diff.contains("\"status\":[\"active\",\"paused\"]"))
        #expect(diff.contains("\"targetDate\":[null,\"2027-01-15\"]"))
        #expect(!diff.contains("Publicar"))
    }

    @Test("deliverables keep their order, acceptance is dated once, and removing one frees its tasks")
    func deliverables() throws {
        let owner = try project()
        let first = try database.saveDeliverable(
            Deliverable(projectId: owner.id, title: " Protótipo ", createdAt: now), context: context)
        var second = try database.saveDeliverable(
            Deliverable(projectId: owner.id, title: "Versão inicial", createdAt: now), context: context)
        #expect(first.title == "Protótipo")
        #expect(first.position == 0)
        #expect(second.position == 1)

        second.state = .accepted
        second = try database.saveDeliverable(second, context: context)
        #expect(second.acceptedAt == now)
        #expect(second.version == 2)
        second.details = "Aprovada pela cliente"
        second = try database.saveDeliverable(second, context: later)
        #expect(second.acceptedAt == now)
        second.state = .delivered
        #expect(try database.saveDeliverable(second, context: later).acceptedAt == nil)
        #expect(try database.saveDeliverable(first, context: later).version == 1)

        var draft = TaskDraft(title: "Montar telas")
        draft.projectId = owner.id
        let task = try database.createTask(draft, in: workspace.id, context: context)
        let linked = try database.updateTask(task.id, context: context) { $0.deliverableId = first.id }
        #expect(linked.deliverableId == first.id)
        #expect(try database.deleteDeliverable(first.id, context: later) == first)
        #expect(try #require(try database.taskDetail(task.id)).task.deliverableId == nil)
        #expect(throws: ProjectError.deliverableNotFound) { try database.deleteDeliverable(first.id, context: later) }
        #expect(throws: WorkError.projectNotFound) {
            try database.saveDeliverable(
                Deliverable(projectId: Project.ID(), title: "Solto", createdAt: now), context: context)
        }
    }

    @Test("a task only points at a deliverable of its own project")
    func deliverableBelongsToProject() throws {
        let site = try project()
        let book = try project("Livro")
        let chapter = try database.saveDeliverable(
            Deliverable(projectId: book.id, title: "Capítulo 1", createdAt: now), context: context)
        var draft = TaskDraft(title: "Revisar")
        draft.projectId = site.id
        let task = try database.createTask(draft, in: workspace.id, context: context)
        #expect(
            try database.updateTask(task.id, context: context) { $0.deliverableId = chapter.id }.deliverableId == nil)
        let moved = try database.updateTask(task.id, context: context) {
            $0.projectId = book.id
            $0.deliverableId = chapter.id
        }
        #expect(moved.deliverableId == chapter.id)
        // Leaving the project leaves the deliverable behind.
        #expect(try database.updateTask(task.id, context: later) { $0.projectId = site.id }.deliverableId == nil)
    }

    // MARK: Risks

    @Test("the register validates the assessment, treats an issue as something that happened, and versions edits")
    func risks() throws {
        let owner = try project()
        var risk = try database.saveRisk(
            RiskItem(projectId: owner.id, title: " Atraso do fornecedor ", probability: 4, impact: 4, createdAt: now),
            context: context)
        #expect(risk.title == "Atraso do fornecedor")
        #expect(risk.version == 1)
        #expect(risk.level == .critical)
        #expect(try database.saveRisk(risk, context: later).version == 1)

        risk.response = .mitigate
        risk.responsePlan = "Pedir o material com duas semanas de folga"
        risk.residualProbability = 2
        risk.residualImpact = 4
        risk = try database.saveRisk(risk, context: later)
        #expect(risk.version == 2)
        #expect(risk.updatedAt == later.now)
        #expect(risk.residualScore == 8)

        risk.kind = .issue
        risk = try database.saveRisk(risk, context: later)
        #expect(risk.probability == nil)
        #expect(risk.residualProbability == nil)
        #expect(risk.impact == 4)

        #expect(throws: ProjectError.invalidAssessment) {
            try database.saveRisk(
                RiskItem(projectId: owner.id, title: "Fora", probability: 7, createdAt: now), context: context)
        }
        #expect(throws: WorkError.emptyTitle) {
            try database.saveRisk(RiskItem(projectId: owner.id, title: " ", createdAt: now), context: context)
        }
        #expect(try snapshot().risks == [risk])
        #expect(try database.deleteRisk(risk.id, context: later) == risk)
        #expect(try snapshot().risks.isEmpty)
        #expect(throws: ProjectError.riskNotFound) { try database.deleteRisk(risk.id, context: later) }
    }

    @Test("the words of the scales are kept per project and start from the standard ones")
    func riskScale() throws {
        let site = try project()
        let book = try project("Livro")
        #expect(try database.riskScale(for: site.id, in: workspace.id) == .standard)
        let custom = RiskScale(
            probability: ["Nunca vi", "Raro", "Às vezes", "Comum", "Sempre"], impact: RiskScale.standard.impact)
        try database.saveRiskScale(custom, for: site.id, in: workspace.id)
        #expect(try database.riskScale(for: site.id, in: workspace.id) == custom)
        #expect(try database.riskScale(for: book.id, in: workspace.id) == .standard)
    }

    // MARK: Notes and search

    @Test("a note is searchable by section, ignoring accents; edits replace its text and deleting removes it")
    func notes() throws {
        let owner = try project()
        var note = try database.saveNote(
            ProjectNote(
                projectId: owner.id, title: "Decisões", body: "# Fotos\n\nUsar fotografias reais da clínica.\n",
                createdAt: now),
            context: context)
        let hits = try search("fotografia clinica")
        #expect(hits.count == 1)
        #expect(hits.first?.source == .note(note.id))
        #expect(hits.first?.title == "Decisões")
        #expect(hits.first?.location == .section("Fotos"))
        #expect(hits.first?.revision == 1)
        #expect(hits.first?.snippet.contains("fotografias reais") == true)

        note.body = "# Fotos\n\nUsar ilustrações.\n"
        note = try database.saveNote(note, context: later)
        #expect(note.version == 2)
        #expect(try search("fotografias").isEmpty)
        #expect(try search("ilustracoes").first?.revision == 2)

        #expect(try database.deleteNote(note.id, context: later) == note)
        #expect(try search("ilustracoes").isEmpty)
        #expect(throws: ProjectError.noteNotFound) { try database.deleteNote(note.id, context: later) }
        // Nothing to look for is not an error and matches nothing.
        #expect(try search("  ").isEmpty)
        #expect(try search("\"").isEmpty)
    }

    @Test("search stays inside the workspace and can be narrowed to one project")
    func searchScope() throws {
        let site = try project()
        let book = try project("Livro")
        for owner in [site, book] {
            try database.saveNote(
                ProjectNote(
                    projectId: owner.id, title: "Nota de \(owner.name)", body: "Prazo combinado em dezembro.",
                    createdAt: now),
                context: context)
        }
        #expect(try search("prazo").count == 2)
        #expect(titles(try search("prazo", in: book.id)) == ["Nota de Livro"])
        #expect(try database.search("prazo", in: Workspace.ID()).isEmpty)
    }

    // MARK: Files

    @Test("a managed copy is read and cited by line; the original is never touched, and removing deletes only the copy")
    func managedCopy() throws {
        let owner = try project()
        let text = "Público: pacientes novos.\n\nTom: acolhedor e direto.\n"
        let source = try original("briefing.txt", text)
        let file = try database.importFile(
            at: source, mode: .managedCopy, into: owner.id, folder: " briefing // inicial ", context: context)
        #expect(file.indexStatus == .indexed)
        #expect(file.revision == 1)
        #expect(file.byteSize == text.utf8.count)
        #expect(file.checksum?.count == 64)
        #expect(file.folder == "briefing/inicial")
        #expect(file.originPath == source.path)
        let copy = database.libraryDirectory.appending(path: try #require(file.storedFileName))
        #expect(FileManager.default.fileExists(atPath: copy.path))

        // The copy is what is read from now on.
        try FileManager.default.removeItem(at: source)
        #expect(try database.withFile(file) { try String(contentsOf: $0, encoding: .utf8) }.hasPrefix("Público"))
        let hit = try #require(try search("acolhedor").first)
        #expect(hit.source == .file(file.id))
        #expect(hit.title == "briefing.txt")
        #expect(hit.location == .line(1))

        let renamed = try database.updateFile(file.id, context: later) {
            $0.name = "Briefing inicial.txt"
            $0.tags = ["cliente", "Cliente", " "]
            $0.checksum = "adulterado"
        }
        #expect(renamed.name == "Briefing inicial.txt")
        #expect(renamed.tags == ["cliente"])
        #expect(renamed.checksum == file.checksum)

        #expect(try database.removeFile(file.id, context: later).id == file.id)
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        #expect(try search("acolhedor").isEmpty)
        #expect(try snapshot().files.isEmpty)
    }

    @Test("a linked original is re-read when it changes, marked unavailable when it disappears, and never deleted")
    func linkedOriginal() throws {
        let owner = try project()
        let source = try original("ata.md", "# Reunião\n\nAprovado o orçamento.\n")
        var file = try database.importFile(at: source, mode: .linkedOriginal, into: owner.id, context: context)
        #expect(file.storedFileName == nil)
        #expect(file.bookmark != nil)
        #expect(file.revision == 1)
        #expect(try search("orcamento").first?.location == .section("Reunião"))
        #expect(!FileManager.default.fileExists(atPath: database.libraryDirectory.path))

        // Unchanged content: same revision, nothing rewritten.
        #expect(try database.reindex(file.id, context: later) == file)

        try original("ata.md", "# Reunião\n\nAdiada para janeiro.\n")
        file = try database.reindexFiles(in: owner.id, context: later)[0]
        #expect(file.revision == 2)
        #expect(file.indexedAt == later.now)
        #expect(try search("orcamento").isEmpty)
        #expect(try search("janeiro").first?.revision == 2)

        try FileManager.default.removeItem(at: source)
        file = try database.reindex(file.id, context: later)
        #expect(file.indexStatus == .unavailable)
        #expect(try search("janeiro").isEmpty)
        #expect(throws: ProjectError.fileUnavailable) { try database.withFile(file) { $0 } }
        // The entry stays, so the person can see what is missing and relink or remove it.
        #expect(try snapshot().files.map(\.id) == [file.id])

        // Back in place: readable again, and removing the entry leaves the original alone.
        try original("ata.md", "# Reunião\n\nRemarcada.\n")
        file = try database.reindex(file.id, context: later)
        #expect(file.indexStatus == .indexed)
        #expect(file.revision == 3)
        try database.removeFile(file.id, context: later)
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test("a Finder folder is followed through its bookmark: new files join, gone ones are marked, unlink keeps it")
    func finderFolder() throws {
        let owner = try project()
        let chosen = folder.appending(path: "Clínica", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: chosen.appending(path: "atas", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try Data("# Briefing\n\nAgendamento online.\n".utf8).write(to: chosen.appending(path: "briefing.md"))
        try Data("Reunião sobre o orçamento.".utf8).write(to: chosen.appending(path: "atas/janeiro.txt"))
        try Data("oculto".utf8).write(to: chosen.appending(path: ".DS_Store"))

        let link = try database.linkFolder(at: chosen, into: owner.id, context: context)
        #expect(link.name == "Clínica")
        var files = try snapshot().files.sorted { $0.name < $1.name }
        #expect(files.map(\.name) == ["briefing.md", "janeiro.txt"])
        #expect(files.map(\.folder) == ["Clínica", "Clínica/atas"])
        #expect(files.allSatisfy { $0.mode == .linkedOriginal && $0.folderLinkId == link.id && $0.bookmark != nil })
        #expect(files.allSatisfy { $0.indexStatus == .indexed })
        #expect(try search("orcamento").first?.title == "janeiro.txt")
        #expect(try snapshot().folderLinks == [link])

        // A file added in the Finder joins on the next reading, and nothing is added twice.
        try Data("Contrato assinado.".utf8).write(to: chosen.appending(path: "contrato.txt"))
        try FileManager.default.removeItem(at: chosen.appending(path: "briefing.md"))
        files = try database.reindexFiles(in: owner.id, context: later)
        #expect(files.map(\.name).sorted() == ["briefing.md", "contrato.txt", "janeiro.txt"])
        #expect(files.first { $0.name == "briefing.md" }?.indexStatus == .unavailable)
        #expect(try snapshot().files.count == 3)
        #expect(try database.syncFolder(link.id, context: later).isEmpty)

        // Unlinking takes the entries and their text out; the folder and its files stay on disk.
        try database.unlinkFolder(link.id, context: later)
        #expect(try snapshot().files.isEmpty && snapshot().folderLinks.isEmpty)
        #expect(try search("contrato").isEmpty)
        #expect(FileManager.default.fileExists(atPath: chosen.appending(path: "contrato.txt").path))
        #expect(throws: ProjectError.folderNotFound) { try database.syncFolder(link.id, context: later) }
    }

    @Test("a followed folder that is gone or not a folder is refused, and the files already in stay")
    func finderFolderOutOfReach() throws {
        let owner = try project()
        let chosen = folder.appending(path: "Pasta", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        try Data("Texto.".utf8).write(to: chosen.appending(path: "nota.txt"))
        let link = try database.linkFolder(at: chosen, into: owner.id, context: context)
        try FileManager.default.removeItem(at: chosen)
        #expect(throws: ProjectError.fileUnavailable) { try database.syncFolder(link.id, context: later) }
        let files = try database.reindexFiles(in: owner.id, context: later)
        #expect(files.map(\.indexStatus) == [.unavailable])
    }

    @Test("a web link is kept once per project, refused unless http or https, exported, and removed alone")
    func links() throws {
        let owner = try project()
        let other = try project("Livro")
        let link = try database.addLink("example.com/guia", title: " Guia ", to: owner.id, context: context)
        #expect(link.url == "https://example.com/guia")
        #expect(link.title == "Guia")
        #expect(try database.addLink("https://example.com/guia", to: owner.id, context: later).id == link.id)
        try database.addLink("https://example.org", to: other.id, context: context)
        #expect(throws: ProjectError.invalidLink) {
            try database.addLink("file:///Users/ana/segredo.txt", to: owner.id, context: context)
        }
        #expect(try snapshot().links.filter { $0.projectId == owner.id } == [link])
        #expect(try database.exportInput(for: owner.id).links == [link])

        #expect(try database.removeLink(link.id, context: later) == link)
        #expect(try snapshot().links.map(\.url) == ["https://example.org"])
        #expect(throws: ProjectError.linkNotFound) { try database.removeLink(link.id, context: later) }
    }

    @Test("formats that are not read say so, and text that is not text is reported as unreadable")
    func unsupportedAndUnreadable() throws {
        let owner = try project()
        let image = try original("foto.png", "não é uma imagem de verdade")
        let picture = try database.importFile(at: image, mode: .linkedOriginal, into: owner.id, context: context)
        #expect(picture.indexStatus == .notSupported)
        #expect(picture.checksum != nil)
        #expect(try search("imagem").isEmpty)

        let broken = folder.appending(path: "quebrado.txt")
        try Data([0xFF, 0xFE, 0xC3, 0x28]).write(to: broken)
        #expect(
            try database.importFile(at: broken, mode: .managedCopy, into: owner.id, context: context).indexStatus
                == .unreadable)
        #expect(throws: WorkError.projectNotFound) {
            try database.importFile(at: image, mode: .managedCopy, into: Project.ID(), context: context)
        }
        // A refused import leaves no copy behind.
        let copies = (try? FileManager.default.contentsOfDirectory(atPath: database.libraryDirectory.path)) ?? []
        #expect(copies.count == 1)
    }

    @Test("a PDF is read page by page and cited by page")
    func pdf() throws {
        let owner = try project()
        let url = folder.appending(path: "contrato.pdf")
        try writePDF(pages: ["Primeira pagina do contrato", "Clausula de rescisao"], to: url)
        let file = try database.importFile(at: url, mode: .managedCopy, into: owner.id, context: context)
        #expect(file.indexStatus == .indexed)
        let hit = try #require(try search("rescisao").first)
        #expect(hit.location == .page(2))
        #expect(hit.title == "contrato.pdf")
    }

    func writePDF(pages: [String], to url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: 400, height: 300)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        for text in pages {
            context.beginPDFPage(nil)
            let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
            let attributed = NSAttributedString(
                string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            context.textPosition = CGPoint(x: 40, y: 200)
            CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
            context.endPDFPage()
        }
        context.closePDF()
    }

    // MARK: Snapshot, history and export

    @Test("the snapshot holds the tasks of projects with their status, and the history joins changes and moves")
    func snapshotAndTimeline() throws {
        let owner = try project()
        var draft = TaskDraft(title: "Layout")
        draft.projectId = owner.id
        let task = try database.createTask(draft, in: workspace.id, context: context)
        try database.createTask(TaskDraft(title: "Sem projeto"), in: workspace.id, context: context)
        let columns = try database.activities(
            ActivitiesQuery(
                workspaceID: workspace.id, filter: TaskFilter(), sort: TaskSort(), today: Day(iso: "2026-12-07")!,
                endOfWeek: Day(iso: "2026-12-13")!)
        ).columns
        let active = try #require(columns.first { $0.semanticStatus == .active })
        try database.moveTasks([task.id], to: active.id, context: later)
        try database.saveRisk(RiskItem(projectId: owner.id, title: "Prazo", createdAt: now), context: later)
        try database.saveAvailability(Availability(minutesByWeekday: [0, 60, 60, 60, 60, 60, 0]), for: workspace.id)

        let stored = try snapshot()
        #expect(stored.projects.map(\.id) == [owner.id])
        #expect(stored.tasks.map(\.task.title) == ["Layout"])
        #expect(stored.tasks.first?.status == .active)
        #expect(stored.workflows.count == 1)
        #expect(stored.availability.isConfigured)

        let events = try database.projectTimeline(owner.id)
        let kinds: [String] = events.map { event in
            switch event {
            case .log(let entry): entry.action
            case .status(let change, let number, let title): "\(title) #\(number): \(change.toColumnName)"
            }
        }
        #expect(Set(kinds) == ["risk.create", "Layout #1: \(active.name)", "project.create", "Layout #1: Backlog"])
        #expect(events.map(\.occurredAt) == events.map(\.occurredAt).sorted(by: >))
        #expect(try database.projectTimeline(owner.id, limit: 1).count == 1)
    }

    @Test("the export reads one project only, with column names and dependencies")
    func exportInput() throws {
        let owner = try project(template: .software)
        let other = try project("Livro")
        func task(_ title: String, in project: Project) throws -> TaskItem {
            var draft = TaskDraft(title: title)
            draft.projectId = project.id
            return try database.createTask(draft, in: workspace.id, context: context)
        }
        let first = try task("Layout", in: owner)
        let second = try task("Formulário", in: owner)
        try task("Capítulo", in: other)
        try database.addDependency(TaskDependency(predecessorId: first.id, successorId: second.id), context: context)
        let input = try database.exportInput(for: owner.id)
        #expect(input.project.id == owner.id)
        #expect(input.tasks.map(\.task.title) == ["Layout", "Formulário"])
        #expect(input.columnNames[first.columnId] == "Backlog")
        #expect(input.dependencies.count == 1)
        #expect(input.deliverables.count == 3)
        #expect(input.notes.count == 1)
        #expect(throws: WorkError.projectNotFound) { try database.exportInput(for: Project.ID()) }
        let export = try ProjectExporter.export(input, now: now)
        #expect(export.tasksCSV.components(separatedBy: "\r\n").count == 4)
    }

    @Test("the detail of a task lists the deliverables of its project, in order, and none without a project")
    func taskDetailDeliverables() throws {
        let site = try project("Site", template: .software)
        var draft = TaskDraft(title: "Montar protótipo")
        draft.projectId = site.id
        let inProject = try database.createTask(draft, in: workspace.id, context: context)
        let loose = try database.createTask(TaskDraft(title: "Solta"), in: workspace.id, context: context)
        let offered: [String] = try #require(try database.taskDetail(inProject.id)).deliverables.map(\.title)
        #expect(offered == ProjectTemplate.software.deliverableTitles)
        #expect(try #require(try database.taskDetail(loose.id)).deliverables.isEmpty)
    }
}
