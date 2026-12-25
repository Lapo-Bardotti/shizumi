import AppKit
import Foundation
import OSLog
import Observation
import ShizumiCore
import ShizumiLocalization
import ShizumiStore

/// One destination row as the sidebar customization shows it.
public struct SidebarEntry: Identifiable, Equatable {
    public let descriptor: ModuleDescriptor
    public let isVisible: Bool
    public let isOperational: Bool

    public var id: ModuleID { descriptor.id }
}

/// Shell state shared by every window: workspace preferences, navigation layout and module states.
@MainActor
@Observable
public final class AppModel {
    public let registry: ModuleRegistry
    public private(set) var workspace: Workspace
    /// Model of the Activities destination. It lives as long as the app so filters survive navigation.
    public let activities: ActivitiesModel
    public let home: HomeModel
    public let schedule: ScheduleModel
    /// Outside calendars the schedule reads availability from.
    public let calendars: CalendarLinkModel
    public let projects: ProjectsModel
    public let finance: FinanceModel
    public let github: GitHubModel
    public let assistant: AssistantModel
    public let clients: ClientsModel
    /// The audit timeline of Settings > Log.
    public let audit: AuditTimelineModel
    public let sound: SoundModel
    /// Pomodoro and breathing.
    public let focus: FocusModel
    /// A destination another part of the app asks the window to open, such as Focus from the task inspector.
    /// The window takes it and clears it.
    public var requestedDestination: ModuleID?
    public private(set) var layout: NavigationLayout
    /// Saved sidebars, in the order they were saved.
    public private(set) var profiles: [NavigationProfile] = []
    private static let profilesKey = "navigation.profiles"
    /// The in-app "Reduzir movimento". It adds to the macOS setting and never turns it off.
    public var reducesMotion: Bool {
        didSet {
            guard reducesMotion != oldValue else { return }
            do {
                try database.saveSetting(reducesMotion, key: Self.reducedMotionKey, for: workspace.id)
            } catch {
                report(error, while: L("salvar a opção de movimento"))
            }
        }
    }
    private static let reducedMotionKey = "motion.reduced"
    /// The card in Settings > Profile.
    public var profileCard: ProfileCard {
        didSet {
            guard profileCard != oldValue else { return }
            do {
                try database.saveSetting(profileCard, key: Self.profileCardKey, for: workspace.id)
            } catch {
                report(error, while: L("salvar o cartão"))
            }
        }
    }
    private static let profileCardKey = "profile.card"
    public private(set) var moduleStates: [ModuleID: OperationalState]
    /// Last failure worth showing to the person. Cleared by the view once presented.
    public var errorMessage: String?
    /// The tab Settings shows. A route sets it before the window opens.
    public var settingsSection: SettingsSection = .profile
    /// Set by the active window so layout changes join the native Undo and Redo menus.
    /// The undo stack of the window showing the shell. One window at a time owns it.
    @ObservationIgnored public weak var undoManager: UndoManager? {
        didSet {
            observeUndoManager()
            activities.undoManager = undoManager
            home.undoManager = undoManager
            schedule.undoManager = undoManager
            calendars.undoManager = undoManager
            projects.undoManager = undoManager
            finance.undoManager = undoManager
            github.undoManager = undoManager
            clients.undoManager = undoManager
            assistant.undoManager = undoManager
        }
    }
    /// `UndoManager.canUndo` is not observable, so it is mirrored here for controls that depend on it.
    public private(set) var canUndo = false
    @ObservationIgnored private var undoObservers: [any NSObjectProtocol] = []
    @ObservationIgnored private var lastReturnSync: Date?
    /// Cuts client reports that come due while the app stays open. The real app sets the system one;
    /// tests set a fake. Opening the app and the Clients tab still catch up on their own.
    @ObservationIgnored public var reportTimer: (any ReportTimer)? {
        didSet {
            oldValue?.stop()
            reportTimer?.start { [weak self] in await self?.runReportSchedules() }
        }
    }

    private let database: AppDatabase
    private let now: () -> Date
    private static let log = Logger(subsystem: "app.shizumi.mac", category: "shell")

    /// - Parameter defaults: where per-screen view state is remembered; nil keeps it in memory only.
    public init(
        database: AppDatabase,
        registry: ModuleRegistry = .standard,
        defaults: UserDefaults? = .standard,
        weatherProvider: any WeatherProvider = NoWeatherProvider(),
        portalKeychain: PortalKeychain? = nil,
        now: @escaping () -> Date = Date.init
    ) throws {
        self.database = database
        self.registry = registry
        self.now = now
        let workspace = try database.loadOrCreateWorkspace(now: now())
        self.workspace = workspace
        // Deadlines are days in the person's own time zone (personal zone for agenda).
        var calendar = Calendar.current
        calendar.timeZone = TimeZone(identifier: workspace.timeZoneIdentifier) ?? .current
        activities = ActivitiesModel(
            database: database, workspaceID: workspace.id, calendar: calendar, defaults: defaults, now: now)
        home = HomeModel(
            database: database, workspace: workspace, calendar: calendar, weatherProvider: weatherProvider, now: now)
        schedule = ScheduleModel(
            database: database, workspaceID: workspace.id, calendar: calendar, defaults: defaults, now: now)
        calendars = CalendarLinkModel(database: database, workspaceID: workspace.id, calendar: calendar, now: now)
        projects = ProjectsModel(
            database: database, workspaceID: workspace.id, calendar: calendar, defaults: defaults, now: now)
        finance = FinanceModel(
            database: database, workspaceID: workspace.id, calendar: calendar, defaults: defaults, now: now)
        github = GitHubModel(database: database, workspaceID: workspace.id, defaults: defaults, now: now)
        assistant = AssistantModel(launchingWith: database, workspace: workspace, calendar: calendar, now: now)
        clients = ClientsModel(
            database: database, workspaceID: workspace.id, calendar: calendar, now: now, keychain: portalKeychain)
        audit = AuditTimelineModel(database: database, workspaceID: workspace.id)
        sound = SoundModel(database: database, workspaceID: workspace.id, now: now)
        focus = FocusModel(database: database, workspaceID: workspace.id, calendar: calendar, now: now)
        do {
            layout = try database.navigationLayout(for: workspace.id, registry: registry)
        } catch {
            // An unreadable sidebar never locks the person out of their data: the default layout opens.
            Self.log.fault("navigation layout unreadable: \(String(describing: error), privacy: .public)")
            layout = NavigationLayout(registry: registry)
        }
        profiles = try database.setting(Self.profilesKey, as: [NavigationProfile].self, for: workspace.id) ?? []
        profileCard =
            try database.setting(Self.profileCardKey, as: ProfileCard.self, for: workspace.id)
            ?? ProfileCard(for: workspace.id)
        reducesMotion = try database.setting(Self.reducedMotionKey, as: Bool.self, for: workspace.id) ?? false
        moduleStates = try database.moduleStates(for: workspace.id)
        assistant.isFinanceActive = registry.state(of: .finance, in: moduleStates) == .active
        assistant.isClientsActive = registry.state(of: .clients, in: moduleStates) == .active
        // Money in cards and conversation text is hidden while Finance's privacy mode is on.
        assistant.hidesAmounts = { [weak finance] in finance?.isPrivate ?? false }
        audit.query.includesFinance = assistant.isFinanceActive
        // Optional and off by default. Hardware without a haptic trackpad ignores it.
        activities.onTaskFinished = { [unowned self] in
            sound.play(.complete)
            if home.preferences.hapticsEnabled {
                NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .default)
            }
        }
        focus.logTime = { [weak activities] id, minutes in
            activities?.logTime(minutes: minutes, on: id, note: L("Pomodoro"))
        }
        activities.onFocusRequest = { [unowned self] link in
            guard visibleModules.contains(where: { $0.id == .focus }) else { return }
            focus.focus(on: link)
            requestedDestination = .focus
        }
        activities.isFocusAvailable = { [unowned self] in visibleModules.contains { $0.id == .focus } }
        github.evidenceSource = { [weak clients] in clients?.evidenceSource }
        clients.onPortalChange = { [weak github] in github?.resetConnectedCursors() }
        projects.isOnPortal = { [weak clients] id in clients?.link(of: id)?.state == .published }
        clients.reporter = { [weak assistant] in assistant?.provider }
    }

    // MARK: Reading

    /// Pinned projects for the sidebar, only while Projects is one of its destinations.
    public var sidebarFavorites: [Project] {
        visibleModules.contains { $0.id == .projects } ? projects.favorites : []
    }

    public var visibleModules: [ModuleDescriptor] {
        layout.visibleModules(in: registry, states: moduleStates).compactMap(registry.descriptor(for:))
    }

    public var sidebarEntries: [SidebarEntry] {
        layout.knownItems(in: registry).compactMap { item in
            registry.descriptor(for: item.moduleID).map {
                SidebarEntry(
                    descriptor: $0, isVisible: item.isVisible,
                    isOperational: registry.state(of: item.moduleID, in: moduleStates) == .active
                )
            }
        }
    }

    public var needsOnboarding: Bool { workspace.onboardingCompletedAt == nil }

    public func state(of id: ModuleID) -> OperationalState {
        registry.state(of: id, in: moduleStates)
    }

    /// Turns a restored selection into one that is still valid. A hidden destination is never reopened
    /// by window restoration; the first visible one takes its place. An older destination restores as
    /// its current home when that is a visible destination.
    public func resolvedSelection(_ restored: ModuleID?) -> ModuleID? {
        let visible = layout.visibleModules(in: registry, states: moduleStates)
        var restored = restored
        if let legacy = restored, registry.descriptor(for: legacy) == nil,
            case .module(let target, _) = Route.migrating(legacyID: legacy.rawValue)
        {
            restored = target
        }
        if let restored, visible.contains(restored) { return restored }
        return visible.first
    }

    /// A restored older route that now lives in Settings, such as the old "activity" audit timeline
    /// (Settings > Log): picks that tab and returns true, so the window opens Settings
    /// over the destination `resolvedSelection` chose.
    public func opensSettings(forRestored restored: ModuleID?) -> Bool {
        guard let legacy = restored, registry.descriptor(for: legacy) == nil,
            case .settings(let section) = Route.migrating(legacyID: legacy.rawValue)
        else { return false }
        settingsSection = section
        return true
    }

    // MARK: Navigation layout

    /// Hides or shows a destination. Returns the selection to use when the hidden one was `current`.
    @discardableResult
    public func setVisible(_ id: ModuleID, _ visible: Bool, current: ModuleID? = nil) -> ModuleID? {
        let fallback =
            !visible && current == id
            ? layout.selection(afterRemoving: id, in: registry, states: moduleStates)
            : current
        var next = layout
        next.setVisible(id, visible)
        commit(next, actionName: visible ? L("Mostrar destino") : L("Ocultar destino"))
        return fallback
    }

    /// Reorder coming from a drag in the sidebar, where only visible destinations are listed.
    public func moveVisible(fromOffsets source: IndexSet, toOffset destination: Int) {
        move(source, to: destination, within: layout.visibleModules(in: registry, states: moduleStates))
    }

    /// Reorder coming from the customization list, where every known destination is listed.
    public func moveEntry(fromOffsets source: IndexSet, toOffset destination: Int) {
        move(source, to: destination, within: layout.knownItems(in: registry).map(\.moduleID))
    }

    /// Keyboard alternative to dragging. `offset` is -1 for up and +1 for down.
    public func nudge(_ id: ModuleID, by offset: Int) {
        let known = layout.knownItems(in: registry).map(\.moduleID)
        guard let index = known.firstIndex(of: id), known.indices.contains(index + offset) else { return }
        var next = layout
        next.move(id, to: index + offset, in: registry)
        commit(next, actionName: L("Reordenar sidebar"))
    }

    public func apply(_ preset: NavigationPreset) {
        var next = layout
        next.apply(preset, in: registry)
        commit(next, actionName: L("Aplicar preset {1}", preset.title))
    }

    // MARK: Navigation profiles

    /// Saves the sidebar as it is now. A profile with the same name is replaced.
    public func saveProfile(named name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var next = profiles
        let profile = NavigationProfile(
            id: next.first { $0.name == name }?.id ?? UUID(), name: name, items: layout.knownItems(in: registry))
        if let index = next.firstIndex(where: { $0.id == profile.id }) {
            next[index] = profile
        } else {
            next.append(profile)
        }
        storeProfiles(next)
    }

    public func deleteProfile(_ id: NavigationProfile.ID) {
        storeProfiles(profiles.filter { $0.id != id })
    }

    /// Switches the sidebar to a profile, with undo like any other change of the sidebar.
    public func applyProfile(_ id: NavigationProfile.ID) {
        guard let profile = profiles.first(where: { $0.id == id }) else { return }
        var next = layout
        next.adopt(profile, in: registry)
        commit(next, actionName: L("Usar perfil {1}", profile.name))
    }

    /// The profile the sidebar matches now, if any.
    public var currentProfile: NavigationProfile? {
        let current = layout.knownItems(in: registry).map { [$0.moduleID.rawValue, "\($0.isVisible)"] }
        return profiles.first { profile in
            var copy = layout
            copy.adopt(profile, in: registry)
            return copy.knownItems(in: registry).map { [$0.moduleID.rawValue, "\($0.isVisible)"] } == current
        }
    }

    private func storeProfiles(_ next: [NavigationProfile]) {
        do {
            try database.saveSetting(next, key: Self.profilesKey, for: workspace.id)
            profiles = next
        } catch {
            report(error, while: L("salvar os perfis de navegação"))
        }
    }

    public func resetLayout() {
        var next = layout
        next.resetToDefault(in: registry)
        commit(next, actionName: L("Restaurar sidebar padrão"))
    }

    private func move(_ source: IndexSet, to destination: Int, within list: [ModuleID]) {
        guard let from = source.first, list.indices.contains(from) else { return }
        let anchor = destination < list.count ? list[destination] : nil
        var next = layout
        next.move(list[from], before: anchor, in: registry)
        commit(next, actionName: L("Reordenar sidebar"))
    }

    /// Persists first, then updates memory, so the screen never shows a layout the disk does not have.
    private func commit(_ next: NavigationLayout, actionName: String) {
        let previous = layout
        guard next != previous else { return }
        do {
            try database.save(next, for: workspace.id)
        } catch {
            report(error, while: L("salvar a sidebar"))
            return
        }
        layout = next

        guard let undoManager else { return }
        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated { model.commit(previous, actionName: actionName) }
        }
        undoManager.setActionName(actionName)
        undoManager.endUndoGrouping()
    }

    // MARK: Module state

    public func undo() {
        undoManager?.undo()
    }

    private func observeUndoManager() {
        undoObservers.forEach(NotificationCenter.default.removeObserver)
        undoObservers = []
        canUndo = undoManager?.canUndo ?? false
        guard let undoManager else { return }
        let changes: [Notification.Name] = [
            .NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange,
        ]
        undoObservers = changes.map { name in
            NotificationCenter.default.addObserver(forName: name, object: undoManager, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.canUndo = self?.undoManager?.canUndo ?? false }
            }
        }
    }

    public func setState(_ state: OperationalState, for id: ModuleID) {
        do {
            try registry.validateStateChange(id, to: state, states: moduleStates)
            try database.setModuleState(state, for: id, in: workspace.id, now: now())
            moduleStates[id] = state
            // A turned-off Finance takes its tools and scope away from the assistant.
            assistant.isFinanceActive = registry.state(of: .finance, in: moduleStates) == .active
            assistant.isClientsActive = registry.state(of: .clients, in: moduleStates) == .active
            audit.query.includesFinance = assistant.isFinanceActive
        } catch {
            report(error, while: L("alterar o módulo"))
        }
    }

    // MARK: Workspace

    public func updateWorkspace(_ mutate: (inout Workspace) -> Void) {
        var next = workspace
        mutate(&next)
        guard next != workspace else { return }
        do {
            try database.save(next)
            workspace = next
            home.workspace = next
            assistant.mode = next.aiMode
        } catch {
            report(error, while: L("salvar as preferências"))
        }
    }

    func reportCardNotSaved(_ error: any Error) { report(error, while: L("salvar a imagem do cartão")) }

    /// Finishes first launch. A nil preset means the person skipped the choice and keeps the default layout.
    public func completeOnboarding(preset: NavigationPreset?) {
        if let preset { apply(preset) }
        let finishedAt = now()
        updateWorkspace { $0.onboardingCompletedAt = finishedAt }
        undoManager?.removeAllActions(withTarget: self)
        canUndo = undoManager?.canUndo ?? false
    }

    // MARK: Returning to the app

    /// Reads GitHub and sends the portal queue when the app opens or comes back to the front, at most once
    /// per `minimumGap`. Nothing here changes a task: what GitHub shows arrives as evidence and proposals,
    /// and each screen shows when it last synced. Returns false when skipped as too soon.
    @discardableResult
    public func syncOnReturn(minimumGap: TimeInterval = 600) async -> Bool {
        let instant = now()
        if let last = lastReturnSync, instant.timeIntervalSince(last) < minimumGap { return false }
        // Set before awaiting, so a second window coming forward at the same time does not sync again.
        lastReturnSync = instant
        await github.syncAll()
        await github.syncConnected()
        if state(of: .clients) == .active, clients.isPortalConfigured, !clients.pendingOperations.isEmpty {
            await clients.deliver()
        }
        return true
    }

    /// One tick of the report timer: cuts what came due and, when something was published, sends it at once
    /// instead of waiting for the app to come forward. Nothing runs while Clients is off.
    public func runReportSchedules() async {
        guard state(of: .clients) == .active else { return }
        clients.runSchedules()
        if clients.isPortalConfigured, !clients.pendingOperations.isEmpty { await clients.deliver() }
    }

    // MARK: Citations

    /// Shows the record an answer cited where it is worked on: a task in Activities with its inspector, a file or
    /// a note in its project. Returns the destination to select, nil when the record is gone.
    public func reveal(_ target: Citation.Target) -> ModuleID? {
        let project: Project.ID?
        do { project = try database.project(citedBy: target) } catch {
            errorMessage = AssistantModel.message(for: error)
            return nil
        }
        switch target {
        case .task(let id):
            activities.selection = [id]
            activities.inspectedTaskID = id
            return .activities
        case .file, .note:
            projects.selectedProjectID = project
            if case .file = target { projects.section = .files } else { projects.section = .notes }
            return .projects
        }
    }

    // MARK: Privacy

    /// Rows per table, shown before an export or an erase so the person sees what is kept.
    public func ownedRowCounts() -> [String: Int] {
        (try? database.ownedRowCounts()) ?? [:]
    }

    /// Writes everything into a new folder inside `parent`. Nil when it failed; the reason is shown.
    public func exportEverything(into parent: URL) -> DataExport? {
        do {
            return try database.exportEverything(into: parent, now: now())
        } catch {
            report(error, while: L("exportar os dados"))
            return nil
        }
    }

    /// Deletes every record, file and derived index, then the keys this Mac keeps for GitHub, the portal and
    /// the remote model. Returns false when the database could not be erased; the keys are kept then.
    public func eraseEverything() -> Bool {
        do {
            let erased = try database.eraseEverything()
            github.forget(erased.credentialReferences)
            clients.saveOwnerToken("")
            assistant.setRemoteKey("")
            Self.log.notice("all data and keys erased")
            return true
        } catch {
            report(error, while: L("apagar os dados"))
            return false
        }
    }

    /// Writes a full backup folder inside `parent`. Nil when it failed; the reason is shown.
    public func backupEverything(into parent: URL) -> URL? {
        do {
            return try database.backupEverything(into: parent, now: now())
        } catch {
            report(error, while: L("fazer a cópia"))
            return nil
        }
    }

    /// What a backup folder holds, checked before the person confirms. Nil with the reason when it cannot be used.
    public func inspectBackup(at folder: URL) -> BackupSummary? {
        do {
            return try AppDatabase.inspectBackup(at: folder)
        } catch {
            report(error, while: L("ler a cópia"))
            return nil
        }
    }

    /// Replaces everything with a backup. What was here is kept first in a folder next to the database.
    /// - Returns: that safety copy, nil when nothing was replaced.
    public func restoreEverything(from folder: URL) -> URL? {
        let safety = database.filesDirectory.deletingLastPathComponent()
            .appending(path: "Cópias antes de restaurar", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: safety, withIntermediateDirectories: true)
            let copy = try database.restoreEverything(from: folder, safetyCopyInto: safety, now: now())
            Self.log.notice("everything restored from a backup")
            return copy
        } catch {
            report(error, while: L("restaurar a cópia"))
            return nil
        }
    }

    private func report(_ error: any Error, while activity: String) {
        if let error = error as? BackupError {
            errorMessage =
                switch error {
                case .notABackup: L("A pasta escolhida não é uma cópia do Shizumi. Nada foi alterado.")
                case .damaged: L("A cópia está danificada. Nada foi alterado.")
                case .newerVersion:
                    L(
                        "A cópia foi feita por uma versão mais nova do app. Atualize o app antes de restaurar; nada foi alterado."
                    )
                }
            return
        }
        Self.log.error("failed to \(activity, privacy: .public): \(String(describing: error), privacy: .public)")
        errorMessage = L("Não foi possível {1}. Nada foi alterado.", activity)
    }
}
