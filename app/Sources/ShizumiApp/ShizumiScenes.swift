import OSLog
import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import ShizumiStore
import SwiftUI

/// Every scene of the app. The executable only instantiates this.
public struct ShizumiScenes: Scene {
    @State private var bootstrap = Bootstrap()
    @AppStorage(MenuBarCapture.visibilityKey) private var showsMenuBarCapture = true

    public init() {
        BrandFont.register()
    }

    public var body: some Scene {
        WindowGroup {
            switch bootstrap.result {
            case .success(let model):
                RootView().environment(model).labeledContentStyle(.pos)
            case .failure(let error):
                ContentUnavailableView {
                    Label(L("Não foi possível abrir seus dados"), systemImage: "externaldrive.badge.exclamationmark")
                } description: {
                    Text(L("O banco local não abriu. Nada foi apagado.\n{1}", error.localizedDescription))
                }
                .frame(minWidth: 480, minHeight: 320)
            }
        }
        .defaultSize(width: 1180, height: 760)
        .commands { NavigationCommands(model: try? bootstrap.result.get()) }

        Settings {
            if case .success(let model) = bootstrap.result {
                SettingsView().environment(model).labeledContentStyle(.pos)
            }
        }

        // A window-style menu bar extra, so the field can take focus and text.
        // macOS 26.5 writes `true` back into isInserted on every scene update; writing it to UserDefaults
        // again invalidates the scene and loops at 100% CPU. Only real changes reach the stored value.
        let isInserted = Binding(
            get: { showsMenuBarCapture },
            set: { if $0 != showsMenuBarCapture { showsMenuBarCapture = $0 } })
        MenuBarExtra(isInserted: isInserted) {
            if case .success(let model) = bootstrap.result {
                MenuBarCapture(model: model.home, focus: model.focus)
            }
        } label: {
            MenuBarLabel(focus: try? bootstrap.result.get().focus)
        }
        .menuBarExtraStyle(.window)
    }
}

/// The menu bar icon, with the pomodoro clock beside it while a phase runs.
private struct MenuBarLabel: View {
    let focus: FocusModel?

    var body: some View {
        if let status = focus?.shortStatus {
            Label {
                Text(verbatim: status).monospacedDigit()
            } icon: {
                Image(systemName: "wind")
            }
            .labelStyle(.titleAndIcon)
            .accessibilityLabel(L("Foco, {1} restantes", status))
        } else {
            Label(L("Captura rápida"), systemImage: "tray.and.arrow.down")
        }
    }
}

/// Opens the database once per launch and keeps the outcome, success or failure.
@MainActor
private struct Bootstrap {
    let result: Result<AppModel, any Error>

    init() {
        // Launching with `-profile name` (make run, make smoke) keeps data and view state apart from the real ones.
        let profile = UserDefaults.standard.string(forKey: "profile")
        let defaults = profile.flatMap { UserDefaults(suiteName: "app.shizumi.mac.\($0)") } ?? .standard
        result = Result {
            try AppModel(
                database: AppDatabase.open(at: AppDatabase.url(profile: profile)), registry: .standard,
                defaults: defaults, weatherProvider: OpenMeteoProvider(),
                // A profile has its own portal key, so a test run never reads the real one.
                portalKeychain: PortalKeychain(
                    service: PortalKeychain.defaultService + (profile.map { ".\($0)" } ?? "")))
        }
        // Only the real app talks to the notification center; tests and snapshots have no bundle for it.
        if case .success(let model) = result {
            // The sound is read at launch; a change in Settings reaches reminders after a relaunch.
            model.finance.reminderScheduler = SystemReminderScheduler(soundName: model.sound.notificationSound)
            model.calendars.sources = [EventKitCalendarSource()]
            model.reportTimer = SystemReportTimer()
            model.focus.notifier = SystemFocusNotifier(soundName: "focus-bell.caf")
        }
        if case .failure(let error) = result {
            Logger(subsystem: "app.shizumi.mac", category: "shell")
                .fault("bootstrap failed: \(String(describing: error), privacy: .public)")
        }
    }
}

/// "Ir" menu: the sidebar destinations in the user's order, reachable by keyboard.
/// Hidden and disabled destinations stay out, the same as in the sidebar.
private struct NavigationCommands: Commands {
    let model: AppModel?
    @FocusedBinding(\.selectedModule) private var selection
    @FocusedBinding(\.isCustomizingSidebar) private var isCustomizing
    @FocusedBinding(\.isSidebarCollapsed) private var isSidebarCollapsed
    @FocusedBinding(\.isCreatingTask) private var isCreatingTask
    @FocusedBinding(\.isSearching) private var isSearching

    var body: some Commands {
        // ⌘N creates in context, so opening another window moves to ⇧⌘N.
        CommandGroup(replacing: .newItem) {
            Button(L("Nova Tarefa")) {
                selection = .activities
                isCreatingTask = true
            }
            .keyboardShortcut("n")
            .disabled(isCreatingTask == nil && selection == nil)
            // The system action behind the stock "New Window" item. Giving the window group an id to use
            // openWindow(id:) stopped the first window from opening at launch (measured on macOS 26.5.2).
            Button(L("Nova Janela")) {
                NSApp.sendAction(#selector(NSResponder.newWindowForTab(_:)), to: nil, from: nil)
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
        }
        // The sidebar collapses to a rail instead of hiding; the stock item would hide the whole column.
        CommandGroup(replacing: .sidebar) {
            Button(isSidebarCollapsed == true ? L("Expandir Barra Lateral") : L("Recolher Barra Lateral")) {
                isSidebarCollapsed?.toggle()
            }
            .keyboardShortcut("s", modifiers: [.control, .command])
            .disabled(isSidebarCollapsed == nil)
        }
        CommandGroup(after: .textEditing) {
            Button(L("Buscar Tarefas")) { isSearching = true }
                .keyboardShortcut("k")
                .disabled(isSearching == nil)
        }
        CommandMenu(L("Ir")) {
            ForEach(Array((model?.visibleModules ?? []).enumerated()), id: \.element.id) { index, module in
                Button(module.title) { selection = module.id }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                    .disabled(isCustomizing == nil)
            }
            if let profiles = model?.profiles, !profiles.isEmpty {
                Divider()
                ForEach(Array(profiles.prefix(9).enumerated()), id: \.element.id) { index, profile in
                    Button(L("Perfil {1}", profile.name)) { model?.applyProfile(profile.id) }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command, .control])
                }
            }
            Divider()
            Button(L("Personalizar Sidebar…")) { isCustomizing = true }
                .disabled(isCustomizing == nil)
        }
    }
}
