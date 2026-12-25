import Foundation
import OSLog
import Observation
import ShizumiCore
import ShizumiLocalization
import ShizumiStore

/// What a project shows here. Its board, list and schedule are the Activities and Schedule destinations,
/// opened filtered; they are not repeated inside the project.
public enum ProjectSection: String, Codable, Sendable, CaseIterable {
    case overview, files, risks, notes, finance, integrations
}

/// Everything the detail of one project shows.
public struct ProjectDetail: Equatable, Sendable {
    /// Project, progress, next action, next milestone and the signals found in its data.
    public var entry: PortfolioEntry
    public var deliverables: [Deliverable]
    public var milestones: [Milestone]
    /// The same four indicators as Activities, counted on this project only.
    public var summary: TaskSummary
    /// Risks, issues and opportunities, the ones that ask for attention first.
    public var risks: [RiskItem]
    /// Open, assessed risks by cell: `matrix[probability - 1][impact - 1]`.
    public var matrix: [[[RiskItem.ID]]]
    public var scale: RiskScale
    public var files: FileFolder
    public var recentFiles: [ProjectFile]
    /// Files whose text search cannot cite: format not read, unreadable, or original out of reach.
    public var unindexedFiles: [ProjectFile]
    public var notes: [ProjectNote]
    /// Web addresses of the hub, oldest first.
    public var links: [ProjectLink]
    /// Finder folders the hub follows, by name.
    public var folderLinks: [ProjectFolderLink]
    public var timeline: [ProjectEvent]
    public var metrics: FlowMetrics

    public var project: Project { entry.project }
}

/// State and actions of the Projects destination: portfolio, project detail, risks, files, notes,
/// search and export. Execution stays in Activities and in the schedule, on the same records.
@MainActor
@Observable
public final class ProjectsModel {
    struct ViewState: Codable, Equatable {
        var statuses: Set<Project.Status> = [.active]
        var selectedProjectID: Project.ID?
        var section = ProjectSection.overview
    }

    public private(set) var snapshot = ProjectsSnapshot()
    /// Projects in the chosen states, by name.
    public private(set) var portfolio: [PortfolioEntry] = []
    public private(set) var detail: ProjectDetail?
    public private(set) var searchResults: [SearchHit] = []
    public var searchText = "" {
        didSet { if searchText != oldValue { search() } }
    }
    /// Search only inside the open project. Off searches every project of the workspace.
    public var searchesOpenProjectOnly = false {
        didSet { if searchesOpenProjectOnly != oldValue { search() } }
    }
    public var notice: String?
    public var errorMessage: String?
    @ObservationIgnored public weak var undoManager: UndoManager?

    /// Set by the shell: open Activities or the schedule cut to a filter, or a task in its inspector.
    /// Whether a project is published on a client's portal. Wired by the app to the clients model.
    @ObservationIgnored public var isOnPortal: (Project.ID) -> Bool = { _ in false }
    /// A project waiting for the owner to say whether it stays on the portal once archived.
    public var archiveChoice: Project.ID?
    @ObservationIgnored public var openActivities: (TaskFilter) -> Void = { _ in }
    @ObservationIgnored public var openSchedule: (TaskFilter) -> Void = { _ in }
    @ObservationIgnored public var openTask: (TaskItem.ID) -> Void = { _ in }

    private var state: ViewState {
        didSet {
            guard state != oldValue else { return }
            persist()
            recompute()
            if state.selectedProjectID != oldValue.selectedProjectID, searchesOpenProjectOnly { search() }
        }
    }
    @ObservationIgnored private var token: ObservationToken?

    private let database: AppDatabase
    private let workspaceID: Workspace.ID
    private let now: () -> Date
    public let calendar: Calendar
    private let defaults: UserDefaults?
    private static let stateKey = "projects.viewState"
    private static let favoritesKey = "navigation.favorites"
    /// Projects pinned to the sidebar, in the order they were pinned. Kept per workspace.
    public private(set) var favoriteIDs: [Project.ID] = []
    private static let log = Logger(subsystem: "app.shizumi.mac", category: "projects")
    /// Flow figures of a project look at this many days back.
    public static let metricsWindowDays = 30

    public init(
        database: AppDatabase, workspaceID: Workspace.ID, calendar: Calendar = .current,
        defaults: UserDefaults? = .standard, now: @escaping () -> Date = Date.init
    ) {
        self.database = database
        self.workspaceID = workspaceID
        self.calendar = calendar
        self.defaults = defaults
        self.now = now
        state =
            defaults?.data(forKey: Self.stateKey).flatMap { try? JSONDecoder().decode(ViewState.self, from: $0) }
            ?? ViewState()
        favoriteIDs = (try? database.setting(Self.favoritesKey, as: [Project.ID].self, for: workspaceID)) ?? []
        token = database.observeProjects(
            for: workspaceID, onError: { [weak self] in self?.report($0) },
            // The delivered value may be older than what this model already read after its own writes:
            // applying it would, for one, drop the selection of a project created in the same turn.
            onChange: { [weak self] _ in self?.refresh() })
    }

    // MARK: Favourites

    /// Pinned projects that still exist. A deleted one drops out of the sidebar by itself.
    public var favorites: [Project] {
        favoriteIDs.compactMap { id in snapshot.projects.first { $0.id == id } }
    }

    public func isFavorite(_ id: Project.ID) -> Bool { favoriteIDs.contains(id) }

    public func toggleFavorite(_ id: Project.ID) {
        let next = isFavorite(id) ? favoriteIDs.filter { $0 != id } : favoriteIDs + [id]
        do {
            try database.saveSetting(next, key: Self.favoritesKey, for: workspaceID)
            favoriteIDs = next
        } catch {
            report(error)
        }
    }

    /// Opens a project from outside the screen, such as a favourite in the sidebar.
    public func open(_ id: Project.ID) {
        selectedProjectID = id
    }

    // MARK: What is on screen

    public var today: Day { Day(now(), in: calendar) }

    /// Set by another screen (the Home) to open the new-project sheet when Projects appears.
    public var requestsNewProject = false

    /// Project states the portfolio lists. Active ones by default.
    public var statuses: Set<Project.Status> {
        get { state.statuses }
        set { state.statuses = newValue }
    }

    public var selectedProjectID: Project.ID? {
        get { state.selectedProjectID }
        set { state.selectedProjectID = newValue }
    }

    public var section: ProjectSection {
        get { state.section }
        set { state.section = newValue }
    }

    public func date(of day: Day) -> Date { day.date(in: calendar) }

    // MARK: Shortcuts to the other destinations

    /// The cut of Activities and of the schedule that shows one project.
    public static func filter(for projectID: Project.ID) -> TaskFilter {
        var filter = TaskFilter()
        filter.projectIDs = [projectID]
        return filter
    }

    public func showActivities(for projectID: Project.ID) { openActivities(Self.filter(for: projectID)) }

    public func showSchedule(for projectID: Project.ID) { openSchedule(Self.filter(for: projectID)) }

    // MARK: Projects

    /// Creates the project with what its template proposes and opens it.
    @discardableResult
    public func createProject(_ draft: ProjectDraft) -> Project? {
        var created: Project?
        attempt { created = try database.createProject(draft, in: workspaceID, context: context()) }
        if let created {
            // A project created in a state the portfolio is not listing would vanish from it.
            state.statuses.insert(created.status)
            state.selectedProjectID = created.id
        }
        return created
    }

    public func update(_ id: Project.ID, _ mutate: @escaping @Sendable (inout Project) -> Void) {
        guard let old = snapshot.projects.first(where: { $0.id == id }) else { return }
        attempt {
            let new = try database.updateProject(id, context: context(), mutate)
            guard new != old else { return }
            registerUndo(L("Editar projeto")) { model in
                // A new versioned write that puts the previous values back.
                model.update(id) { project in project = old }
            }
        }
    }

    /// Archiving a project that is on a client's portal asks first whether it stays there.
    public func setStatus(_ status: Project.Status, for id: Project.ID) {
        if status == .archived, isOnPortal(id) {
            archiveChoice = id
            return
        }
        update(id) { $0.status = status }
    }

    /// Archives a project shown on a portal, keeping it there marked archived or withdrawing it.
    public func archive(_ id: Project.ID, keepOnPortal: Bool) {
        archiveChoice = nil
        guard let old = snapshot.projects.first(where: { $0.id == id }) else { return }
        attempt {
            try database.archiveProject(id, keepOnPortal: keepOnPortal, context: context())
            // Undo brings the status back; a withdrawal stays until the project is published again.
            registerUndo(L("Arquivar projeto")) { model in model.update(id) { $0.status = old.status } }
        }
    }

    // MARK: Deliverables

    public func draftDeliverable(for projectID: Project.ID) -> Deliverable {
        Deliverable(projectId: projectID, title: "", createdAt: now())
    }

    @discardableResult
    public func save(_ deliverable: Deliverable) -> Bool {
        let old = snapshot.deliverables.first { $0.id == deliverable.id }
        return attempt {
            let saved = try database.saveDeliverable(deliverable, context: context())
            guard saved != old else { return }
            registerUndo(old == nil ? L("Criar entregável") : L("Editar entregável")) { model in
                if let old { model.save(old) } else { model.deleteDeliverable(saved.id) }
            }
        }
    }

    public func setState(_ state: Deliverable.State, for id: Deliverable.ID) {
        guard var deliverable = snapshot.deliverables.first(where: { $0.id == id }) else { return }
        deliverable.state = state
        save(deliverable)
    }

    public func deleteDeliverable(_ id: Deliverable.ID) {
        let linked = snapshot.tasks.filter { $0.task.deliverableId == id }.map(\.id)
        attempt {
            let removed = try database.deleteDeliverable(id, context: context())
            registerUndo(L("Excluir entregável")) { model in
                guard model.save(removed) else { return }
                // The tasks that pointed at it point at it again.
                model.attempt {
                    for task in linked {
                        try model.database.updateTask(task, context: model.context("undo")) { $0.deliverableId = id }
                    }
                }
            }
        }
    }

    // MARK: Risks

    public func draftRisk(_ kind: RiskItem.Kind = .risk, for projectID: Project.ID) -> RiskItem {
        RiskItem(projectId: projectID, kind: kind, title: "", createdAt: now())
    }

    /// A risk ready for the form, filled with what the signal found. Nothing is saved, no number is
    /// guessed, and no date is moved: the person decides what to register and how to respond.
    public func draftRisk(from signal: RiskSignal) -> RiskItem? {
        guard let projectID = signal.projectId else { return nil }
        var risk = draftRisk(for: projectID)
        func name(_ id: TaskItem.ID) -> String {
            snapshot.tasks.first { $0.id == id }.map { "#\($0.task.number) \($0.task.title)" } ?? L("tarefa")
        }
        switch signal.kind {
        case .blockedDependency(let task, let blockedBy, let reason):
            risk.title = L("Dependência bloqueada: {1}", name(blockedBy))
            risk.cause = L("{1} está bloqueada: {2}", name(blockedBy), reason)
            risk.consequence = L("{1} não pode começar enquanto o bloqueio durar.", name(task))
            risk.evidence = risk.cause
        case .effortAboveCapacity(let due, let effort, let capacity, _, let unknown):
            risk.title = L("Esforço acima da capacidade até {1}", due.iso)
            risk.horizon = due
            risk.evidence =
                L(
                    "Esforço estimado de {1} min com prazo até {2}; tempo disponível até lá: {3} min.", effort, due.iso,
                    capacity)
                + (unknown > 0 ? L(" Há {1} tarefa(s) no período sem estimativa, fora da soma.", unknown) : "")
            risk.consequence = L("As entregas com prazo até {1} podem atrasar.", due.iso)
            risk.responsePlan = L("Opções: reduzir o escopo, renegociar a data ou reorganizar a capacidade.")
        case .agedItem(let task, let age, let expected, let sample):
            risk.title = L("Item em andamento há {1} dias: {2}", age, name(task))
            risk.evidence =
                L("{1} está em andamento há {2} dias; 85% das {3} tarefas concluídas ", name(task), age, sample)
                + L("nos últimos {1} dias levaram até {2} dias.", RiskTriggers.historyDays, expected)
        case .scopeChanged(let fields, let changes, let last, _):
            risk.title = L("Mudança de escopo")
            risk.evidence =
                L(
                    "{1} mudou {2} vez(es) nos últimos {3} dias; ", ProjectText.scopeNames(fields), changes,
                    RiskTriggers.nearDays)
                + L("última mudança em {1}.", Day(last, in: calendar).iso)
            risk.consequence = L("Prazo, esforço e entregáveis combinados podem não valer mais.")
            risk.responsePlan = L(
                "Opções: rever as entregas e a data com o cliente ou registrar a mudança como aceita.")
        }
        return risk
    }

    @discardableResult
    public func save(_ risk: RiskItem) -> Bool {
        let old = snapshot.risks.first { $0.id == risk.id }
        return attempt {
            let saved = try database.saveRisk(risk, context: context())
            guard saved != old else { return }
            registerUndo(old == nil ? L("Registrar risco") : L("Editar risco")) { model in
                if let old { model.save(old) } else { model.deleteRisk(saved.id) }
            }
        }
    }

    public func deleteRisk(_ id: RiskItem.ID) {
        attempt {
            let removed = try database.deleteRisk(id, context: context())
            registerUndo(L("Excluir risco")) { $0.save(removed) }
        }
    }

    public func saveScale(_ scale: RiskScale, for projectID: Project.ID) {
        attempt { try database.saveRiskScale(scale, for: projectID, in: workspaceID) }
    }

    // MARK: Notes

    public func draftNote(for projectID: Project.ID) -> ProjectNote {
        ProjectNote(projectId: projectID, title: "", createdAt: now())
    }

    @discardableResult
    public func save(_ note: ProjectNote) -> Bool {
        let old = snapshot.notes.first { $0.id == note.id }
        return attempt {
            let saved = try database.saveNote(note, context: context())
            guard saved != old else { return }
            registerUndo(old == nil ? L("Criar nota") : L("Editar nota")) { model in
                if let old { model.save(old) } else { model.deleteNote(saved.id) }
            }
        }
    }

    public func deleteNote(_ id: ProjectNote.ID) {
        attempt {
            let removed = try database.deleteNote(id, context: context())
            registerUndo(L("Excluir nota")) { $0.save(removed) }
        }
    }

    // MARK: Files

    /// Adds files picked or dropped by the person. Each one is copied or linked, as chosen; a Finder folder
    /// is always followed by link, never copied. One that cannot be added is named in the notice and the
    /// others still go in.
    public func importFiles(_ urls: [URL], mode: ProjectFile.Mode, into projectID: Project.ID, folder: String = "") {
        var failed: [String] = []
        for url in urls {
            // A dropped or picked URL carries a grant that must be claimed before reading in the sandbox.
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                if url.hasDirectoryPath || (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    try database.linkFolder(at: url, into: projectID, context: context())
                    continue
                }
                try database.importFile(at: url, mode: mode, into: projectID, folder: folder, context: context())
            } catch {
                Self.log.error("import failed: \(String(describing: error), privacy: .public)")
                failed.append(url.lastPathComponent)
            }
        }
        refresh()
        if !failed.isEmpty { notice = L("Não foi possível adicionar: {1}.", failed.joined(separator: ", ")) }
    }

    /// Renames the entry, moves it to another logical folder or changes its tags. The file itself stays put.
    public func updateFile(_ id: ProjectFile.ID, _ mutate: @escaping @Sendable (inout ProjectFile) -> Void) {
        attempt { try database.updateFile(id, context: context(), mutate) }
    }

    /// Takes the file out of the library. Not undoable: a managed copy is deleted from disk, so the view
    /// asks first. A linked original is left exactly where it is.
    public func removeFile(_ id: ProjectFile.ID) {
        attempt { try database.removeFile(id, context: context()) }
    }

    /// Stops following the folder; its entries leave the library, the folder stays where it is.
    public func unlinkFolder(_ id: ProjectFolderLink.ID) {
        attempt { try database.unlinkFolder(id, context: context()) }
    }

    /// Keeps a web address in the hub. False, with the reason said, when it is not an http or https address.
    @discardableResult
    public func addLink(_ text: String, title: String = "", to projectID: Project.ID) -> Bool {
        attempt { try database.addLink(text, title: title, to: projectID, context: context()) }
    }

    /// Takes the address out of the hub; undo puts it back.
    public func removeLink(_ link: ProjectLink) {
        attempt {
            try database.removeLink(link.id, context: context())
            registerUndo(L("Remover link")) { $0.addLink(link.url, title: link.title, to: link.projectId) }
        }
    }

    /// Runs `body` with a readable URL of the file, for preview, Quick Look or "show in Finder".
    /// A file that cannot be reached is marked unavailable and said so; nothing else changes.
    public func open(_ file: ProjectFile, _ body: (URL) -> Void) {
        do {
            try database.withFile(file, body)
        } catch {
            refresh()
            report(error)
        }
    }

    /// Reads again the files of the project, so changed originals are searched by their current text.
    public func reindex(_ projectID: Project.ID) {
        attempt {
            let files = try database.reindexFiles(in: projectID, context: context())
            let unavailable = files.filter { $0.indexStatus == .unavailable }.count
            notice =
                unavailable == 0
                ? L("{1} arquivo(s) relido(s).", files.count)
                : L(
                    "{1} arquivo(s) relido(s); {2} fora de alcance (movido, apagado ou sem acesso).", files.count,
                    unavailable)
        }
    }

    // MARK: Search

    /// Opens what a search result cites: the project, in the area where the note or file lives.
    public func reveal(_ hit: SearchHit) {
        state.selectedProjectID = hit.projectId
        switch hit.source {
        case .file: state.section = .files
        case .note: state.section = .notes
        }
    }

    // MARK: Export

    /// Writes the export of the project into `folder` and returns the manifest of what went and what did
    /// not. Managed copies go along only when asked; linked originals are never copied.
    @discardableResult
    public func export(_ projectID: Project.ID, to folder: URL, includingManagedFiles: Bool) -> ExportManifest? {
        do {
            let input = try database.exportInput(for: projectID)
            let manager = FileManager.default
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            var copied: Set<ProjectFile.ID> = []
            if includingManagedFiles {
                let destination = folder.appending(path: ProjectExport.filesFolder, directoryHint: .isDirectory)
                try manager.createDirectory(at: destination, withIntermediateDirectories: true)
                for file in input.files where file.mode == .managedCopy {
                    // A copy that fails stays out, and the manifest says so.
                    let done: Bool? = try? database.withFile(file) { source in
                        try manager.copyItem(at: source, to: destination.appending(path: file.name))
                        return true
                    }
                    if done == true { copied.insert(file.id) }
                }
            }
            let export = try ProjectExporter.export(input, copiedFiles: copied, now: now())
            try Data(export.markdown.utf8).write(to: folder.appending(path: ProjectExport.markdownName))
            try export.json.write(to: folder.appending(path: ProjectExport.jsonName))
            try Data(export.tasksCSV.utf8).write(to: folder.appending(path: ProjectExport.tasksName))
            try Data(export.manifestText.utf8).write(to: folder.appending(path: ProjectExport.manifestName))
            return export.manifest
        } catch {
            report(error)
            return nil
        }
    }

    // MARK: Plumbing

    private func context(_ source: String = "projects") -> ChangeContext {
        ChangeContext(now: now(), source: source)
    }

    private func registerUndo(_ actionName: String, _ inverse: @escaping @MainActor (ProjectsModel) -> Void) {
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
        Self.log.error("projects failed: \(String(describing: error), privacy: .public)")
        errorMessage = describeProjectFailure(error)
    }

    private func persist() {
        defaults?.set(try? JSONEncoder().encode(state), forKey: Self.stateKey)
    }

    /// Reads now instead of waiting for the observation: after the model's own writes, and when the
    /// screen appears, since tasks change in the other destinations.
    public func refresh() {
        do { receive(try database.projects(for: workspaceID)) } catch { report(error) }
    }

    private func receive(_ new: ProjectsSnapshot) {
        snapshot = new
        if let selected = state.selectedProjectID, !new.projects.contains(where: { $0.id == selected }) {
            state.selectedProjectID = nil
        }
        recompute()
        if !searchText.isEmpty { search() }
    }

    private func recompute() {
        let entries = PortfolioBuilder.entries(snapshot, now: now(), in: calendar)
        portfolio = entries.filter { state.statuses.contains($0.project.status) }
        detail = entries.first { $0.id == state.selectedProjectID }.flatMap(detail(of:))
    }

    private func detail(of entry: PortfolioEntry) -> ProjectDetail? {
        let id = entry.id
        let now = now()
        let files = snapshot.files.filter { $0.projectId == id }
        let risks = RiskRules.ordered(snapshot.risks.filter { $0.projectId == id })
        let window = DateInterval(start: now.addingTimeInterval(-Double(Self.metricsWindowDays) * 86_400), end: now)
        do {
            let today = today
            let activities = try database.activities(
                ActivitiesQuery(
                    workspaceID: workspaceID, filter: Self.filter(for: id), sort: TaskSort(field: .number),
                    today: today, endOfWeek: today.endOfWeek(in: calendar)))
            return ProjectDetail(
                entry: entry,
                deliverables: snapshot.deliverables.filter { $0.projectId == id },
                milestones: snapshot.milestones.filter { $0.projectId == id },
                summary: activities.summary, risks: risks, matrix: RiskRules.matrix(risks),
                scale: try database.riskScale(for: id, in: workspaceID), files: FileFolder.tree(of: files),
                recentFiles: Array(files.sorted { $0.addedAt > $1.addedAt }.prefix(5)),
                unindexedFiles: files.filter { $0.indexStatus != .indexed },
                notes: snapshot.notes.filter { $0.projectId == id },
                links: snapshot.links.filter { $0.projectId == id },
                folderLinks: snapshot.folderLinks.filter { $0.projectId == id },
                timeline: try database.projectTimeline(id),
                metrics: FlowRules.metrics(
                    tasks: snapshot.tasks.filter { $0.task.projectId == id }, window: window, now: now,
                    workflows: snapshot.workflows.filter { $0.id == entry.project.workflowId }))
        } catch {
            report(error)
            return nil
        }
    }

    private func search() {
        do {
            searchResults = try database.search(
                searchText, in: workspaceID, project: searchesOpenProjectOnly ? state.selectedProjectID : nil)
        } catch {
            report(error)
        }
    }
}

/// Failures of the Projects destination in words, falling back to the shared descriptions.
func describeProjectFailure(_ error: any Error) -> String {
    switch error {
    case ProjectError.deliverableNotFound: L("Esse entregável não existe mais.")
    case ProjectError.riskNotFound: L("Esse registro de risco não existe mais.")
    case ProjectError.noteNotFound: L("Essa nota não existe mais.")
    case ProjectError.fileNotFound: L("Esse arquivo não está mais na biblioteca.")
    case ProjectError.invalidLink: L("Só endereços da web (http ou https) com um domínio, como exemplo.com/pagina.")
    case ProjectError.linkNotFound: L("Esse link não está mais no projeto.")
    case ProjectError.folderNotFound: L("Essa pasta não é mais seguida por este projeto.")
    case ProjectError.invalidAssessment:
        L("Probabilidade e impacto vão de 1 a 5. Deixe em branco o que não foi avaliado.")
    case ProjectError.fileUnavailable:
        L(
            "O arquivo não pôde ser lido: foi movido, apagado ou o acesso foi revogado. A entrada continua na biblioteca; vincule de novo ou remova."
        )
    default: describe(error)
    }
}
