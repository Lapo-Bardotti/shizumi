import Foundation
import ShizumiCore
import ShizumiStore
import Testing

@testable import ShizumiApp
@testable import ShizumiStore

/// Fired by hand: no system scheduler, no waiting.
@MainActor
private final class ManualReportTimer: ReportTimer {
    var fire: (@MainActor @Sendable () async -> Void)?
    private(set) var stops = 0

    func start(_ fire: @escaping @MainActor @Sendable () async -> Void) { self.fire = fire }

    func stop() {
        fire = nil
        stops += 1
    }
}

/// Accepts every operation and keeps its kind. Opens no socket.
private final class RecordingPortal: PortalTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var kinds: [WireKind] = []
    var sent: [WireKind] { lock.withLock { kinds } }

    func send(_ body: Data) async throws(PortalTransportError) -> WireAck {
        guard let operation = try? PortalWire.decode(WireOperation.self, from: body) else { throw .rejected("schema") }
        lock.withLock { kinds.append(operation.kind) }
        return WireAck.of(operation, at: Date(timeIntervalSince1970: 0))
    }

    func upload(_ attachment: WireAttachment, data: Data) async throws(PortalTransportError) {}
}

@MainActor
@Suite("Shell model")
struct AppModelTests {
    let database: AppDatabase
    let model: AppModel
    let undoManager = UndoManager()

    init() throws {
        database = try AppDatabase.inMemory()
        model = try AppModel(database: database, defaults: nil, now: { Date(timeIntervalSince1970: 1_800_000_000) })
        undoManager.groupsByEvent = false
        model.undoManager = undoManager
    }

    private var visible: [ModuleID] { model.visibleModules.map(\.id) }

    @Test("hiding the active destination moves the selection and keeps the others")
    func hideActive() {
        let next = model.setVisible(.schedule, false, current: .schedule)
        #expect(next == .projects)
        #expect(visible == [.home, .activities, .projects, .finance, .focus])
    }

    @Test("hiding a destination that is not active keeps the selection")
    func hideOther() {
        #expect(model.setVisible(.finance, false, current: .home) == .home)
    }

    @Test("with every destination hidden there is no selection and nothing to restore")
    func hideAll() {
        var current: ModuleID? = .home
        for id in [ModuleID.home, .activities, .schedule, .projects, .finance, .focus] {
            current = model.setVisible(id, false, current: current)
        }
        #expect(current == nil)
        #expect(model.resolvedSelection(.home) == nil)
        // Clients is listed too; it is off, so it was never in the sidebar to hide.
        #expect(model.sidebarEntries.count == 7)
    }

    @Test("window restoration never reopens a hidden destination")
    func restoration() {
        model.setVisible(.finance, false)
        #expect(model.resolvedSelection(.finance) == .home)
        #expect(model.resolvedSelection(.projects) == .projects)
        #expect(model.resolvedSelection(nil) == .home)
        #expect(model.resolvedSelection("removed-module") == .home)
    }

    @Test("a selection restored from an older version opens its current home, never a hidden one")
    func legacySelection() {
        #expect(model.resolvedSelection("agenda") == .schedule)
        #expect(model.resolvedSelection("inbox") == .home)
        #expect(model.resolvedSelection("chat") == .home)
        model.setVisible(.schedule, false)
        #expect(model.resolvedSelection("agenda") == .home)
    }

    @Test("the old \"activity\" route opens Configurações on Registro over the first visible destination")
    func legacyActivityRoute() {
        #expect(model.settingsSection == .profile)
        #expect(model.opensSettings(forRestored: "activity"))
        #expect(model.settingsSection == .log)
        #expect(model.resolvedSelection("activity") == .home)

        // Destinations that still exist, other older routes and unknown ones never open Settings.
        model.settingsSection = .general
        for restored: ModuleID? in [nil, "home", "agenda", "chat", "plugins"] {
            #expect(!model.opensSettings(forRestored: restored))
        }
        #expect(model.settingsSection == .general)
    }

    @Test("with Financeiro hidden and Clientes on, tasks work; showing it again after a relaunch keeps everything")
    func hiddenModulesKeepTasksWorking() throws {
        model.setState(.active, for: .clients)
        let orderBefore = model.sidebarEntries.map(\.id)
        // Clients, on and right after Finance, takes the selection.
        #expect(model.setVisible(.finance, false, current: .finance) == .clients)

        let activities = model.activities
        let task = try #require(activities.createTask(TaskDraft(title: "Revisar contrato")))
        activities.createTask(TaskDraft(title: "Outra tarefa"))
        activities.update(task.id) { $0.priority = .p1 }
        let done = try #require(activities.snapshot.columns.first { $0.semanticStatus == .finished })
        activities.requestMove([task.id], to: BoardLane(kind: .column(done)))
        activities.filter.text = "contrato"
        #expect(activities.rows.map(\.task.title) == ["Revisar contrato"])
        #expect(activities.rows.first?.task.columnId == done.id)
        #expect(activities.rows.first?.task.priority == .p1)

        let relaunched = try AppModel(database: database, defaults: nil)
        relaunched.setVisible(.finance, true)
        #expect(relaunched.sidebarEntries.map(\.id) == orderBefore)
        #expect(
            relaunched.visibleModules.map(\.id) == [
                .home, .activities, .schedule, .projects, .finance, .clients, .focus,
            ])
        #expect(relaunched.state(of: .clients) == .active)
        #expect(Set(relaunched.activities.rows.map(\.task.title)) == ["Revisar contrato", "Outra tarefa"])
    }

    @Test("after hiding every destination, undo and reset both bring the sidebar back")
    func hideAllRecovers() {
        for id in [ModuleID.home, .activities, .schedule, .projects, .finance, .focus] { model.setVisible(id, false) }
        #expect(visible.isEmpty)
        undoManager.undo()
        #expect(visible == [.focus])
        model.resetLayout()
        #expect(visible == [.home, .activities, .schedule, .projects, .finance, .focus])
    }

    @Test("a cancelled or out-of-range drag changes nothing and leaves no undo step")
    func cancelledDrag() {
        let before = visible
        model.moveVisible(fromOffsets: IndexSet(integer: 1), toOffset: 1)
        model.moveVisible(fromOffsets: IndexSet(integer: 9), toOffset: 0)
        model.nudge(.home, by: -1)
        #expect(visible == before)
        #expect(!undoManager.canUndo)
    }

    @Test("the Registro timeline leaves financial entries out while the Financeiro is off, and pages on")
    func timelineFollowsFinance() {
        #expect(model.audit.query.includesFinance)
        model.setState(.disabled, for: .finance)
        #expect(!model.audit.query.includesFinance)
        let limit = model.audit.query.limit
        model.audit.showMore()
        #expect(model.audit.query.limit == limit + AuditTimelineModel.pageSize)
        #expect("task.update".timelineTitle == "Tarefa alterada")
        #expect("project.update".timelineTitle == "Projeto alterado")
        #expect("task.decision".timelineTitle == "Tarefa com decisão registrada")
        #expect("unknown.thing".timelineTitle == "unknown.thing")
    }

    @Test("dragging in the sidebar reorders among visible destinations only")
    func dragVisible() {
        model.setVisible(.activities, false)
        // Visible: home, schedule, projects, finance, focus. Drag finance to the top.
        model.moveVisible(fromOffsets: [3], toOffset: 0)
        #expect(visible == [.finance, .home, .schedule, .projects, .focus])
    }

    @Test("keyboard reordering moves one step and stops at the edges")
    func nudge() {
        model.nudge(.finance, by: -1)
        #expect(visible == [.home, .activities, .schedule, .finance, .projects, .focus])
        model.nudge(.home, by: -1)
        #expect(visible.first == .home)
    }

    @Test("undo and redo walk through layout changes")
    func undoRedo() {
        model.setVisible(.finance, false)
        model.nudge(.home, by: 1)
        #expect(visible == [.activities, .home, .schedule, .projects, .focus])

        #expect(model.canUndo)
        model.undo()
        #expect(visible == [.home, .activities, .schedule, .projects, .focus])
        undoManager.undo()
        #expect(visible.contains(.finance))
        #expect(!model.canUndo)
        undoManager.redo()
        #expect(!visible.contains(.finance))
        #expect(model.canUndo)
    }

    @Test("a preset and a reset change presentation, never module state")
    func presetAndReset() {
        model.setState(.disabled, for: .finance)
        model.apply(.essential)
        #expect(visible == [.home, .activities, .schedule])
        model.resetLayout()
        #expect(visible == [.home, .activities, .schedule, .projects, .focus])
        #expect(model.state(of: .finance) == .disabled)
    }

    @Test("disabling an optional module removes it from the sidebar; core modules refuse")
    func moduleState() {
        model.setState(.disabled, for: .finance)
        #expect(!visible.contains(.finance))
        #expect(model.sidebarEntries.first { $0.id == .finance }?.isOperational == false)

        model.setState(.disabled, for: .activities)
        #expect(visible.contains(.activities))
        #expect(model.errorMessage != nil)
    }

    @Test("layout and module state survive a relaunch")
    func persistence() throws {
        model.setVisible(.projects, false)
        model.nudge(.finance, by: -1)
        model.setState(.active, for: .clients)

        let relaunched = try AppModel(database: database, defaults: nil)
        #expect(relaunched.visibleModules.map(\.id) == visible)
        #expect(relaunched.state(of: .clients) == .active)
    }

    @Test("an unreadable sidebar layout opens the default instead of failing the whole app")
    func unreadableLayout() throws {
        model.setVisible(.projects, false)
        try database.write("test.break") { try $0.execute(sql: "DROP TABLE navigationPreference") }
        let relaunched = try AppModel(database: database, defaults: nil)
        let fresh = try AppModel(database: AppDatabase.inMemory(), defaults: nil)
        #expect(relaunched.visibleModules.map(\.id) == fresh.visibleModules.map(\.id))
        #expect(relaunched.visibleModules.map(\.id).contains(.projects))
    }

    @Test("turning Financeiro off reaches the assistant, also after a relaunch")
    func financeOffReachesAssistant() throws {
        #expect(model.assistant.isFinanceActive)
        model.setState(.disabled, for: .finance)
        #expect(!model.assistant.isFinanceActive)
        #expect(try !AppModel(database: database, defaults: nil).assistant.isFinanceActive)
        model.setState(.active, for: .finance)
        #expect(model.assistant.isFinanceActive)
    }

    @Test("onboarding applies the chosen preset once and is not undoable")
    func onboarding() throws {
        #expect(model.needsOnboarding)
        model.updateWorkspace { $0.treatmentName = "Lia" }
        model.completeOnboarding(preset: .essential)

        #expect(!model.needsOnboarding)
        #expect(visible == [.home, .activities, .schedule])
        #expect(!undoManager.canUndo)
        #expect(try AppModel(database: database, defaults: nil).workspace.treatmentName == "Lia")
    }

    @Test("skipping onboarding keeps the complete default")
    func onboardingSkipped() {
        model.completeOnboarding(preset: nil)
        #expect(visible.count == 6)
        #expect(!model.needsOnboarding)
    }

    @Test("coming back to the app syncs once, then waits out the gap before syncing again")
    func syncOnReturnIsThrottled() async throws {
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let model = try AppModel(database: database, defaults: nil, now: { clock })
        #expect(await model.syncOnReturn(minimumGap: 600))
        clock += 30
        #expect(await model.syncOnReturn(minimumGap: 600) == false)
        clock += 600
        #expect(await model.syncOnReturn(minimumGap: 600))
    }

    @Test("the report timer cuts what came due while the app stays open and sends it, only with Clientes on")
    func reportTimer() async throws {
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let model = try AppModel(database: database, defaults: nil, now: { clock })
        let context = ChangeContext(now: clock, source: "test")
        let workspace = model.workspace.id
        let clinic = try database.saveClient(
            ClientOrganization(workspaceId: workspace, name: "Clínica", createdAt: clock), context: context)
        let site = try database.createProject(named: "Site", in: workspace, context: context)
        try database.linkProject(site.id, to: clinic.id, context: context)
        try database.savePolicy(
            PublicationPolicy(
                clientId: clinic.id, projectId: site.id, allowedFields: [.activities, .reports], updatedAt: clock),
            context: context)
        let activity = try database.saveActivity(
            WorkActivity(
                workspaceId: workspace, projectId: site.id, title: "Cadastro", kind: .implementation,
                publicDescription: "Cadastro novo", occurredAt: clock, timeZoneIdentifier: "America/Sao_Paulo",
                createdAt: clock), context: context)
        try database.setEditorial(.draft, of: activity.id, context: context)
        try database.setEditorial(.approved, of: activity.id, context: context)
        try database.publish(site.id, context: context)
        let ana = try database.saveMembership(
            PortalMembership(
                clientId: clinic.id, name: "Ana", email: "ana@example.com", projectIds: [site.id], createdAt: clock),
            context: context)
        try database.invite(ana.id, context: context)
        try database.saveReportSchedule(
            ReportSchedule(
                clientId: clinic.id, title: "Resumo", projectIds: [site.id], delivery: .automatic, createdAt: clock),
            context: context)
        try database.savePortalSettings(PortalSettings(baseURL: "https://portal.example.com"), for: workspace)
        let portal = RecordingPortal()
        model.clients.transport = portal
        model.clients.refresh()

        let timer = ManualReportTimer()
        model.reportTimer = timer
        let fire = try #require(timer.fire)
        // The week has not closed yet: nothing to cut, nothing sent.
        await fire()
        #expect(model.clients.snapshot.reports.isEmpty && portal.sent.isEmpty)

        // The week closed with the app open. With Clients off the timer leaves it alone.
        clock += 3 * 86400
        await fire()
        #expect(model.clients.snapshot.reports.isEmpty && portal.sent.isEmpty)

        model.setState(.active, for: .clients)
        await fire()
        let report = try #require(model.clients.snapshot.reports.first)
        #expect(report.editorial == .published)
        #expect(portal.sent.contains(.report) && model.clients.pendingOperations.isEmpty)
        // The period is cut once, however often the timer fires.
        await fire()
        #expect(model.clients.snapshot.reports.count == 1)

        // Replacing the timer stops the old one.
        model.reportTimer = ManualReportTimer()
        #expect(timer.stops == 1 && timer.fire == nil)
    }

    @Test("the launch benchmark reads when this process started")
    func processStart() throws {
        let started = try #require(LaunchBenchmark.processStart())
        let age = Date().timeIntervalSince1970 - started
        #expect(age > 0 && age < 3600)
    }

    // MARK: Navigation profiles

    @Test("a saved profile brings back its sidebar with undo, and touches neither module states nor data")
    func profiles() throws {
        let context = ChangeContext(now: Date(timeIntervalSince1970: 1_800_000_000), source: "test")
        let project = try database.createProject(named: "Site", in: model.workspace.id, context: context)
        model.projects.refresh()
        model.projects.toggleFavorite(project.id)
        model.setVisible(.finance, false)
        model.saveProfile(named: "Trabalho")
        model.saveProfile(named: "  ")
        #expect(model.profiles.map(\.name) == ["Trabalho"])
        model.resetLayout()
        let states = model.moduleStates
        #expect(visible.contains(.finance) && model.currentProfile == nil)

        model.applyProfile(try #require(model.profiles.first).id)
        #expect(!visible.contains(.finance) && model.currentProfile?.name == "Trabalho")
        #expect(model.moduleStates == states)
        #expect(model.projects.favorites.map(\.id) == [project.id])
        #expect(try database.projects(for: model.workspace.id).projects.map(\.id) == [project.id])
        undoManager.undo()
        #expect(visible.contains(.finance))

        // Saving under the same name replaces; profiles survive relaunch.
        model.saveProfile(named: "Trabalho")
        let relaunched = try AppModel(database: database, defaults: nil)
        #expect(relaunched.profiles.map(\.name) == ["Trabalho"])
        relaunched.deleteProfile(try #require(relaunched.profiles.first).id)
        #expect(relaunched.profiles.isEmpty)
    }

    @Test("favourite projects are kept per workspace and a deleted project leaves the list")
    func favourites() throws {
        let context = ChangeContext(now: Date(timeIntervalSince1970: 1_800_000_000), source: "test")
        let project = try database.createProject(named: "Site", in: model.workspace.id, context: context)
        model.projects.refresh()
        model.projects.toggleFavorite(project.id)
        // A pinned id with no project behind it is not listed.
        model.projects.toggleFavorite(Project.ID())
        #expect(model.projects.favorites.map(\.name) == ["Site"])
        #expect(model.sidebarFavorites.map(\.name) == ["Site"])
        // Hiding Projects hides its favourites from the sidebar, and showing it brings them back.
        _ = model.setVisible(.projects, false)
        #expect(model.sidebarFavorites.isEmpty)
        _ = model.setVisible(.projects, true)
        #expect(model.sidebarFavorites.map(\.name) == ["Site"])
        let relaunched = try AppModel(database: database, defaults: nil)
        relaunched.projects.refresh()
        #expect(relaunched.projects.isFavorite(project.id))
        relaunched.projects.open(project.id)
        #expect(relaunched.projects.selectedProjectID == project.id)
        relaunched.projects.toggleFavorite(project.id)
        #expect(relaunched.projects.favorites.isEmpty)
    }

    @Test("the assistant's money cards follow the Financeiro's privacy mode")
    func moneyPrivacy() {
        #expect(!model.assistant.hidesAmounts())
        model.finance.isPrivate = true
        #expect(model.assistant.hidesAmounts())
        model.finance.isPrivate = false
        #expect(!model.assistant.hidesAmounts())
    }

    @Test("backup and restore from Privacidade: what will be replaced is read first; a wrong folder says so")
    func backupAndRestore() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "pos-app-backup-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = ChangeContext(now: Date(timeIntervalSince1970: 1_800_000_000), source: "test")
        _ = try database.createTask(TaskDraft(title: "Antes"), in: model.workspace.id, context: context)
        let backup = try #require(model.backupEverything(into: folder))
        _ = try database.createTask(TaskDraft(title: "Depois"), in: model.workspace.id, context: context)

        let summary = try #require(model.inspectBackup(at: backup))
        #expect(summary.tables["task"] == 1 && model.ownedRowCounts()["task"] == 2)
        let safety = try #require(model.restoreEverything(from: backup))
        defer { try? FileManager.default.removeItem(at: safety) }
        #expect(safety.deletingLastPathComponent().lastPathComponent == "Cópias antes de restaurar")
        #expect(model.ownedRowCounts()["task"] == 1)

        #expect(model.inspectBackup(at: folder) == nil)
        #expect(model.errorMessage == "A pasta escolhida não é uma cópia do Shizumi. Nada foi alterado.")
    }

    @Test("a citation opens the task in Activities and a note in its project; a deleted record says so")
    func revealCitation() throws {
        let context = ChangeContext(now: Date(timeIntervalSince1970: 1_800_000_000), source: "test")
        let workspace = model.workspace.id
        let project = try database.createProject(named: "Site", in: workspace, context: context)
        let task = try database.createTask(TaskDraft(title: "Layout"), in: workspace, context: context)
        let note = try database.saveNote(
            ProjectNote(projectId: project.id, title: "Ata", createdAt: context.now), context: context)

        #expect(model.reveal(.task(task.id)) == .activities)
        #expect(model.activities.inspectedTaskID == task.id && model.activities.selection == [task.id])
        #expect(model.reveal(.note(note.id)) == .projects)
        #expect(model.projects.selectedProjectID == project.id && model.projects.section == .notes)
        #expect(model.reveal(.file(ProjectFile.ID())) == nil)
        #expect(model.errorMessage == "O registro citado não existe mais.")
    }
}
