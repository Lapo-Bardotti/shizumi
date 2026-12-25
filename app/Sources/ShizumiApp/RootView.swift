import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// The window: sidebar, content area and one collapsible right panel.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openSettings) private var openSettings
    /// Per-window selection, restored by the system between launches.
    @SceneStorage("selectedModule") private var storedSelection: String?
    @State private var selection: ModuleID?
    @State private var isCustomizingSidebar = false
    /// The sidebar as a rail of icons; kept between launches.
    @AppStorage("sidebarCollapsed") private var isSidebarCollapsed = false
    @State private var isAssistantOpen = false
    @State private var isFullScreen = false
    @State private var logging: LogActivityTarget?

    var body: some View {
        @Bindable var model = model

        // The window is a row: the app's own bar, then the page. No NavigationSplitView: on macOS 26 its
        // sidebar column floats at a width of its own and only shows or hides, and even hidden it kept a title
        // and a band over the bar. Here the bar's width is plain layout, so a
        // spring moves the bar and the page together, frame by frame.
        HStack(spacing: 0) {
            SidebarView(selection: $selection, isCustomizing: $isCustomizingSidebar, isCollapsed: $isSidebarCollapsed)
                // The landscape is wider than the page (SceneVideo) and runs on under the bar; the bar covers it.
                .zIndex(1)
            DestinationView(selection: $selection, isCustomizing: $isCustomizingSidebar)
                .environment(\.isFullScreen, isFullScreen)
                // Tables and lists sit on the theme, not on the system grey.
                .scrollContentBackground(.hidden)
                .frame(minWidth: 380, maxWidth: .infinity, minHeight: 300, maxHeight: .infinity)
                .background(ThemeBackground())
                // The page's name sits in the toolbar row at the page's own leading edge, so it moves with the
                // page while the bar slides instead of staying over the bar. Home has its greeting instead.
                .overlay(alignment: .topLeading) {
                    if selection != .home { ToolbarPageTitle(title: title) }
                }
                // One right panel for both uses, so two auxiliary columns never squeeze the content.
                // The assistant takes it while open; closing it gives the panel back to the task being inspected.
                .inspector(isPresented: isPanelOpen) {
                    Group {
                        if isAssistantOpen {
                            AssistantPanel(model: model.assistant)
                        } else if isInspectingCharge {
                            ChargeInspectorView(model: model.finance)
                        } else {
                            TaskInspectorView(model: model.activities, github: model.github)
                        }
                    }
                    .inspectorColumnWidth(min: 300, ideal: 360, max: 480)
                }
        }
        // The width is saved with @AppStorage, whose change reaches the view outside the withAnimation that made it,
        // so the bar jumped in one frame. Animating on the value covers the button and ⌃⌘S.
        .motion(SidebarView.animation, value: isSidebarCollapsed)
        .background(FullScreenToolbarSurface(isFullScreen: $isFullScreen))
        // The window keeps its name for the Window menu and Mission Control, but the toolbar's own title is
        // removed: AppKit puts it after the window buttons, over the bar. The page shows it (ToolbarPageTitle).
        .navigationTitle(title)
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbar {
            // Without a title nothing pushes the buttons to the right: they lined up after the window buttons,
            // over the bar. A leading flexible space keeps every page's buttons at the right.
            ToolbarSpacer(.flexible, placement: .navigation)
            // The work log belongs to Clients; the button follows the module.
            if model.state(of: .clients) == .active {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        logging = LogActivityTarget()
                    } label: {
                        Label(L("Registrar atividade"), systemImage: "text.badge.plus")
                    }
                    .help(L("Registrar trabalho, reunião ou treinamento"))
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    isAssistantOpen.toggle()
                } label: {
                    Label(L("Assistente"), systemImage: "bubble.left.and.text.bubble.right")
                }
                .help(isAssistantOpen ? L("Recolher o assistente") : L("Abrir o assistente"))
            }
            if model.workspace.aiMode != .off {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        model.assistant.setPaused(!model.assistant.isPaused)
                    } label: {
                        Label(
                            model.assistant.isPaused ? L("Retomar agentes") : L("Pausar agentes"),
                            systemImage: model.assistant.isPaused ? "play.circle" : "pause.circle")
                    }
                    .help(model.assistant.isPaused ? L("Retomar os agentes") : L("Pausar todos os agentes"))
                }
            }
        }
        .sheet(item: $logging) { target in
            LogActivitySheet(model: model.clients, project: target.project)
        }
        .sheet(isPresented: $isCustomizingSidebar) {
            CustomizeSidebarView(selection: $selection)
        }
        .sheet(isPresented: .constant(model.needsOnboarding)) {
            OnboardingView()
                .interactiveDismissDisabled()
        }
        .alert(L("Algo não foi salvo"), isPresented: .constant(model.errorMessage != nil)) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .focusedSceneValue(\.selectedModule, $selection)
        .focusedSceneValue(\.isCustomizingSidebar, $isCustomizingSidebar)
        .focusedSceneValue(\.isSidebarCollapsed, $isSidebarCollapsed)
        .modifier(PaletteReader(isForest: model.workspace.appearance == .forest))
        .environment(\.playSound, model.sound.play)
        .environment(\.homeOnScreen, model.sound.homeOnScreen)
        .preferredColorScheme(model.workspace.appearance.colorScheme)
        .environment(\.prefersReducedMotion, model.reducesMotion)
        // Local mode reconciles with GitHub and the portal when the app opens or returns.
        .task { await model.syncOnReturn() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.syncOnReturn() }
            // A sleeping Mac can wake past the end of a pomodoro phase.
            model.focus.checkClock()
        }
        .onChange(of: model.requestedDestination) { _, requested in
            guard let requested else { return }
            selection = requested
            model.requestedDestination = nil
        }
        .task { await model.calendars.syncAll() }
        .onAppear {
            LaunchBenchmark.markInteractive()
            model.undoManager = undoManager
            let restored = storedSelection.map(ModuleID.init(rawValue:))
            selection = model.resolvedSelection(restored)
            if model.opensSettings(forRestored: restored) { openSettings() }
            // The last window to appear opens the panel and citations.
            model.assistant.openPanel = { isAssistantOpen = true }
            model.assistant.openCitation = { target in
                guard let destination = model.reveal(target) else { return }
                // A task opens in the inspector, which shares the right panel with the assistant.
                if case .task = target { isAssistantOpen = false }
                selection = destination
            }
        }
        .onChange(of: selection) { old, new in
            storedSelection = new?.rawValue
            if old != nil, new != nil { model.sound.play(.navigate) }
        }
        // Another window may hide or disable the destination this one is showing.
        .onChange(of: model.visibleModules.map(\.id)) { _, visible in
            if let current = selection, !visible.contains(current) {
                selection = visible.first
            } else if selection == nil {
                selection = visible.first
            }
        }
    }

    private var isInspectingTask: Bool {
        (selection == .activities || selection == .schedule) && model.activities.inspectedTaskID != nil
    }

    /// The same panel shows a charge while Finance is on screen.
    private var isInspectingCharge: Bool { selection == .finance && model.finance.inspectedChargeID != nil }

    private var isPanelOpen: Binding<Bool> {
        Binding(
            get: { isAssistantOpen || isInspectingTask || isInspectingCharge },
            set: { isOpen in
                guard !isOpen else { return }
                if isAssistantOpen {
                    isAssistantOpen = false
                } else if isInspectingCharge {
                    model.finance.inspectedChargeID = nil
                } else {
                    model.activities.inspectedTaskID = nil
                }
            })
    }

    private var title: String {
        selection.flatMap(model.registry.descriptor(for:))?.title ?? L("Shizumi")
    }
}

/// The page's name in the toolbar row, above the page's top edge. Clicks go through to the title bar, so the window
/// still drags from there.
private struct ToolbarPageTitle: View {
    let title: String
    @Environment(\.palette) private var palette

    var body: some View {
        GeometryReader { proxy in
            let row = proxy.safeAreaInsets.top
            Text(title)
                .font(.brand(size: 17))
                .foregroundStyle(palette.title)
                .lineLimit(1)
                .padding(.leading, Spacing.l)
                .frame(height: row, alignment: .center)
                .offset(y: -row)
                .opacity(row > 0 ? 1 : 0)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension Appearance {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark, .forest: .dark
        }
    }

    var title: String {
        switch self {
        case .system: L("Automática")
        case .light: L("Clara")
        case .dark: L("Escura")
        case .forest: L("Floresta")
        }
    }
}

/// Puts the theme in the environment and tints controls with its accent.
struct PaletteReader: ViewModifier {
    let isForest: Bool

    func body(content: Content) -> some View {
        let palette = isForest ? Palette.forest : .standard
        content
            .environment(\.palette, palette)
            .tint(palette.accent)
    }
}

extension AIMode {
    var title: String {
        switch self {
        case .off: L("Desligada")
        case .local: L("Local")
        case .cloud: L("Nuvem")
        }
    }
}

// MARK: - Values shared with the menu bar

// Written by hand because the @Entry macro ships only with Xcode, not with the Command Line Tools.
private struct SelectedModuleKey: FocusedValueKey {
    typealias Value = Binding<ModuleID?>
}

private struct IsCustomizingSidebarKey: FocusedValueKey {
    typealias Value = Binding<Bool>
}

private struct IsSidebarCollapsedKey: FocusedValueKey {
    typealias Value = Binding<Bool>
}

extension FocusedValues {
    var selectedModule: Binding<ModuleID?>? {
        get { self[SelectedModuleKey.self] }
        set { self[SelectedModuleKey.self] = newValue }
    }

    var isCustomizingSidebar: Binding<Bool>? {
        get { self[IsCustomizingSidebarKey.self] }
        set { self[IsCustomizingSidebarKey.self] = newValue }
    }

    var isSidebarCollapsed: Binding<Bool>? {
        get { self[IsSidebarCollapsedKey.self] }
        set { self[IsSidebarCollapsedKey.self] = newValue }
    }
}
