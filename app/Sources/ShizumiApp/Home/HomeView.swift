import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// The Home: greeting over the landscape, capture, today's priorities and day, the inbox.
/// Layout: no cards, sections on the background.
struct HomeView: View {
    @Bindable var model: HomeModel
    /// Pending proposals of the assistant and of GitHub, decided right here. Nil leaves the block out.
    var assistant: AssistantModel? = nil
    var github: GitHubModel? = nil
    /// The optional finance summary; nil when the module is hidden or off.
    var finance: FinanceModel? = nil
    var openFinance: () -> Void = {}
    /// Quick actions; nil hides the one whose destination is not in the sidebar.
    var newTask: (() -> Void)? = {}
    var newProject: (() -> Void)? = {}
    var openCalendar: (() -> Void)? = {}
    var openProjects: (() -> Void)? = {}
    /// Opens a task in Activities.
    let openTask: (TaskItem.ID) -> Void
    /// Today's focus cycles, quietly beside the clock; nil while Focus is not in the sidebar.
    var focus: FocusModel? = nil
    var openFocus: () -> Void = {}

    @ReducedMotion private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.palette) private var palette
    @Environment(\.homeOnScreen) private var homeOnScreen
    @State private var isOnScreen = false
    /// False while the scene is scrolled out of the Home's own view.
    @State private var isSceneInView = true
    /// False while this window is covered, minimised, on another Space or the app is hidden.
    @State private var isWindowVisible = true
    @State private var isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    /// How far the Home is scrolled; only the scene layer reads it, so scrolling redraws only the scene.
    @State private var scroll = HomeScrollOffset()
    @FocusState private var isCapturing: Bool

    /// How far the landscape runs on behind the capture field. The river is the part that moves most, and it
    /// lies low in the picture; a header as tall as the greeting alone cuts it off.
    private static let sceneOverlap: CGFloat = 130

    var body: some View {
        GeometryReader { proxy in
            // A narrow area stacks the columns; the scene stays at every width so opening the sidebar or
            // the assistant never makes the landscape pop in and out. Only a short window drops it.
            let isNarrow = proxy.size.width < 760
            let margin = min(52, max(16, proxy.size.width * 0.043))
            let showsScene = !model.preferences.isCompact && proxy.size.height >= 520
            let toolbarInset = proxy.safeAreaInsets.top
            let sceneHeight = max(280, proxy.size.height * 0.4)
            ScrollView {
                VStack(spacing: 0) {
                    TimelineView(.everyMinute) { timeline in
                        ZStack(alignment: .bottom) {
                            // The scene is drawn behind the scroll view (below); this keeps its place.
                            // Its caption scrolls here, so it fades under the toolbar with the rest of the content.
                            if showsScene, let scene = model.scene(at: timeline.date) {
                                Color.clear
                                    .frame(height: sceneHeight)
                                    .overlay(alignment: .topTrailing) {
                                        SceneCaption(
                                            model: model, scene: scene, isAnimating: isAnimating)
                                    }
                                    .onScrollVisibilityChange(threshold: 0.01) { isSceneInView = $0 }
                            }
                            GreetingHeader(
                                model: model, date: timeline.date, isNarrow: isNarrow, focus: focus,
                                openFocus: openFocus
                            )
                            // A halo in the page's colour keeps the small text readable over leaves and stones.
                            .shadow(color: palette.background.opacity(showsScene ? 0.9 : 0), radius: 3)
                            .shadow(color: palette.background.opacity(showsScene ? 0.8 : 0), radius: 16)
                            .padding(.horizontal, margin)
                            .padding(.top, showsScene ? 0 : Spacing.xl)
                            .frame(maxWidth: 1180, alignment: .leading)
                        }
                        .onChange(of: timeline.date) { model.tick() }
                    }
                    content(isNarrow: isNarrow)
                        .padding(.horizontal, margin)
                        .padding(.vertical, Spacing.xl)
                        .frame(maxWidth: 1180)
                }
                .frame(maxWidth: .infinity)
                .motion(Motion.structural, value: isNarrow)
            }
            // Content fades under the toolbar; a hard edge would be a frosted bar over the landscape.
            .scrollEdgeEffectStyle(.soft, for: .top)
            .onScrollGeometryChange(for: CGFloat.self) {
                $0.contentOffset.y + $0.contentInsets.top
            } action: {
                scroll.offset = $1
            }
            .modifier(FullScreenToolbarFade())
            // Scroll content cannot draw above its own top, so the landscape sits behind the scroll view and
            // extends under the toolbar and on under the bar. Only the video ignores their insets.
            .background(alignment: .top) {
                if showsScene {
                    SceneLayer(
                        model: model, scroll: scroll, isAnimating: isAnimating,
                        height: toolbarInset + sceneHeight + Self.sceneOverlap
                    )
                    .ignoresSafeArea(.container, edges: [.top, .horizontal])
                }
            }
            .background(palette.background)
        }
        .toolbar {
            ToolbarItem {
                SceneMenu(model: model)
            }
        }
        .onAppear {
            isOnScreen = true
            model.visit()
        }
        .onDisappear {
            isOnScreen = false
            model.leave()
        }
        // The ambience plays only while the Home is in front of the person (pausa ao ocultar).
        .onChange(of: isOnScreen && isWindowVisible && scenePhase == .active, initial: true) { _, visible in
            homeOnScreen(visible)
        }
        // Checks on open and about every quarter hour while the Home is up; the model decides if a call is due.
        .task(id: model.workspace.city) {
            while !Task.isCancelled {
                await model.refreshWeather()
                try? await Task.sleep(for: .seconds(15 * 60))
            }
        }
        // The radar collects at most once per the interval set in Settings; most visits only read.
        .task { await model.radar.collectIfDue() }
        .background(WindowVisibilityReader { isWindowVisible = $0 })
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .alert(L("Não foi possível concluir"), isPresented: .constant(model.errorMessage != nil)) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    @ViewBuilder
    private func content(isNarrow: Bool) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xl) {
            VStack(alignment: .leading, spacing: Spacing.m) {
                CaptureField(model: model, isFocused: $isCapturing)
                QuickActions(
                    newTask: newTask, newProject: newProject, note: { isCapturing = true }, openCalendar: openCalendar)
            }
            // One layout that changes shape, so the two cards keep their identity and slide into place
            // instead of being rebuilt when the area crosses the narrow width.
            let columns =
                isNarrow
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.xl))
                : AnyLayout(HStackLayout(alignment: .top, spacing: Spacing.xxl * 2))
            columns {
                TodayCard(model: model, openTask: openTask)
                DayColumn(model: model)
                    .frame(maxWidth: isNarrow ? .infinity : 460, alignment: .leading)
            }
            InboxCard(model: model, assistant: assistant, openTask: openTask)
            if assistant?.pending.isEmpty == false || github?.snapshot.pendingProposals().isEmpty == false {
                ProposalsCard(assistant: assistant, github: github)
            }
            if let summary = finance?.homeSummary, let finance {
                FinanceSummaryCard(model: finance, summary: summary, open: openFinance)
            }
            RadarCard(model: model.radar)
            Divider().overlay(palette.divider)
            HomeFooter(model: model, github: github, openProjects: openProjects)
        }
    }

    private var isAnimating: Bool {
        SceneAnimation.isRunning(
            isVisible: isOnScreen && isSceneInView && isWindowVisible && scenePhase == .active,
            reduceMotion: reduceMotion,
            lowPower: isLowPower,
            isFrozen: model.preferences.isSceneFrozen)
    }
}

/// Date and greeting on the left; weather and the local time in one line on the right.
private struct GreetingHeader: View {
    let model: HomeModel
    let date: Date
    let isNarrow: Bool
    var focus: FocusModel?
    var openFocus: () -> Void = {}
    @Environment(\.palette) private var palette

    var body: some View {
        let layout =
            isNarrow
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.m))
            : AnyLayout(HStackLayout(alignment: .center, spacing: Spacing.l))
        layout {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(date, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated))
                    .font(.szBody)
                Text(model.salutation)
                    .font(isNarrow ? .szPageTitle : .szGreeting)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(palette.title)
                    .accessibilityAddTraits(.isHeader)
                if let line = model.line {
                    Text(line)
                        .font(.szBody)
                        .foregroundStyle(palette.secondary)
                }
            }
            if !isNarrow { Spacer(minLength: Spacing.l) }
            HStack(spacing: Spacing.l) {
                if let focus, focus.cyclesToday > 0 || focus.shortStatus != nil {
                    FocusToday(focus: focus, open: openFocus)
                    Divider().frame(height: 24).overlay(palette.divider)
                }
                if let weather = model.weather, model.preferences.sceneMode == .automatic {
                    WeatherLine(model: model, weather: weather)
                    Divider().frame(height: 24).overlay(palette.divider)
                }
                Text(date, format: .dateTime.hour().minute())
                    .font(.szMetric)
                    .accessibilityLabel(L("Agora, {1}", date.formatted(date: .omitted, time: .shortened)))
            }
            .foregroundStyle(palette.title)
        }
    }
}

/// Focus on the Home: the phase running now, or how many cycles today. A link to the page, never a control.
private struct FocusToday: View {
    let focus: FocusModel
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            Label {
                if let status = focus.shortStatus {
                    Text(verbatim: "\(focus.statusTitle) · \(status)").monospacedDigit()
                } else {
                    Text(focus.cyclesToday == 1 ? L("1 ciclo hoje") : L("{1} ciclos hoje", focus.cyclesToday))
                }
            } icon: {
                Image(systemName: "wind").accessibilityHidden(true)
            }
            .font(.szBody)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(L("Abrir o Foco"))
        .accessibilityIdentifier("home-focus")
    }
}

/// The observed weather in one line: symbol, city, temperature, condition. Only what the provider gave.
private struct WeatherLine: View {
    let model: HomeModel
    let weather: WeatherSnapshot
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
            Image(systemName: weather.condition.systemImage)
                .symbolRenderingMode(.multicolor)
                .font(.title2)
                .accessibilityHidden(true)
            if let city = model.workspace.city { Text(city) }
            if let temperature = weather.temperatureCelsius {
                Text("\(temperature.formatted(.number.precision(.fractionLength(0))))°")
                    .font(.szMetric)
            }
            Text(weather.condition.title)
                .font(.szMeta)
                .foregroundStyle(palette.secondary)
        }
        .font(.szBody)
        .accessibilityElement(children: .combine)
    }
}

/// The Home's scroll offset, kept apart from the Home so a scroll frame redraws only the scene.
@Observable
private final class HomeScrollOffset {
    var offset: CGFloat = 0
}

/// The scene behind the Home's scroll view, moved up as the Home scrolls.
private struct SceneLayer: View {
    let model: HomeModel
    let scroll: HomeScrollOffset
    let isAnimating: Bool
    let height: CGFloat

    var body: some View {
        TimelineView(.everyMinute) { timeline in
            if let scene = model.scene(at: timeline.date) {
                SceneBackdrop(video: model.video(for: scene, at: timeline.date), isAnimating: isAnimating)
                    .frame(height: height)
                    .offset(y: -scroll.offset)
            }
        }
    }
}

/// The landscape at the top of the Home, fading into the background.
private struct SceneBackdrop: View {
    let video: URL?
    let isAnimating: Bool

    var body: some View {
        ZStack {
            if let video { SceneVideo(url: video, isAnimating: isAnimating) }
        }
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0.41),
                    .init(color: .black.opacity(0.78), location: 0.55),
                    .init(color: .black.opacity(0.25), location: 0.77),
                    .init(color: .clear, location: 1),
                ],
                startPoint: .top, endPoint: .bottom)
        }
        .accessibilityHidden(true)
    }
}

/// What the scene is based on, in the scene's top corner.
private struct SceneCaption: View {
    let model: HomeModel
    let scene: SceneState
    @Environment(\.accessibilityReduceTransparency) private var opaque
    let isAnimating: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(model.sceneCaption(for: scene))
            Text(footnote)
        }
        .font(.szMeta)
        .foregroundStyle(palette.secondary)
        .multilineTextAlignment(.trailing)
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.s)
        .background(palette.background.opacity(opaque ? 1 : 0.85), in: .rect(cornerRadius: Radius.card))
        .padding(Spacing.m)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L("Cena ambiente. {1}", model.sceneCaption(for: scene)))
    }

    private var footnote: String {
        var parts = [L("Paisagem pintada")]
        if !isAnimating { parts.append(L("movimento pausado")) }
        if scene.basis == .weather, !model.weatherAttribution.isEmpty { parts.append(model.weatherAttribution) }
        return parts.joined(separator: " · ")
    }
}

/// Choices for the scene: follow the weather, pick a scenario, freeze, turn off, compact Home.
private struct SceneMenu: View {
    @Bindable var model: HomeModel

    var body: some View {
        Menu {
            Picker(L("Cena"), selection: $model.preferences.sceneMode) {
                Text(L("Automática")).tag(SceneMode.automatic)
                ForEach(Scenery.allCases, id: \.self) { Text($0.title).tag(SceneMode.chosen($0)) }
                Divider()
                Text(L("Desligada")).tag(SceneMode.off)
            }
            .pickerStyle(.inline)
            Toggle(L("Congelar movimento"), isOn: $model.preferences.isSceneFrozen)
            Toggle(L("Início compacto, sem cena"), isOn: $model.preferences.isCompact)
        } label: {
            Label(L("Cena"), systemImage: "photo")
        }
        // Without this the toolbar item is announced by its symbol name.
        .accessibilityLabel(L("Cena ambiente"))
        .help(L("Cena ambiente do Início"))
    }
}

/// The four shortcuts under the capture field, as icon and text without a button frame.
private struct QuickActions: View {
    let newTask: (() -> Void)?
    let newProject: (() -> Void)?
    let note: () -> Void
    let openCalendar: (() -> Void)?

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 146, maximum: 176), alignment: .leading)], alignment: .leading,
            spacing: Spacing.s
        ) {
            if let newTask { action(L("Nova tarefa"), "checkmark.square", newTask) }
            if let newProject { action(L("Novo projeto"), "square.stack.3d.up", newProject) }
            action(L("Anotar ideia"), "pencil", note)
            if let openCalendar { action(L("Abrir agenda"), "calendar", openCalendar) }
        }
        .buttonStyle(.plain)
        .font(.szBody)
    }

    private func action(_ title: String, _ systemImage: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Label {
                Text(title)
            } icon: {
                Image(systemName: systemImage).font(.system(size: 18, weight: .light))
            }
            .padding(.horizontal, Spacing.xs)
            .frame(minHeight: 32)
            .contentShape(.rect)
        }
        .accessibilityIdentifier("home-quick-\(systemImage)")
    }
}

/// A Home section: a title with its symbol, then the content, straight on the background.
private struct HomeCard<Content: View>: View {
    @Environment(\.palette) private var palette
    let title: String
    var systemImage: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Group {
                if let systemImage {
                    Label(title, systemImage: systemImage)
                } else {
                    Text(title)
                }
            }
            .font(.szHomeTitle)
            .foregroundStyle(palette.title)
            .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        // One group per section: an identifier given to it names the group instead of overwriting its children's.
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Day (Schedule of today)

/// Today's timed blocks as a short timeline: hour, a dot on the line, the block.
private struct DayColumn: View {
    let model: HomeModel
    @Environment(\.palette) private var palette

    var body: some View {
        HomeCard(title: L("Hoje no cronograma"), systemImage: "calendar") {
            if let load = model.dayLoad {
                VStack(alignment: .leading, spacing: Spacing.s) {
                    Text(
                        load.isOverloaded
                            ? L("Acima da capacidade em {1}", ScheduleText.duration(-load.slackMinutes))
                            : L(
                                "Planejado {1} · Livre {2}", ScheduleText.duration(load.plannedMinutes),
                                ScheduleText.duration(load.slackMinutes))
                    )
                    .font(.szBody)
                    .foregroundStyle(load.isOverloaded ? Color.orange : palette.secondary)
                    GeometryReader { proxy in
                        let fraction = min(1, CGFloat(load.plannedMinutes) / CGFloat(load.netMinutes))
                        Capsule().fill(palette.track)
                            .overlay(alignment: .leading) {
                                Capsule().fill(load.isOverloaded ? Color.orange : palette.accent)
                                    .frame(width: proxy.size.width * fraction)
                            }
                    }
                    .frame(height: 8)
                    .accessibilityHidden(true)
                }
                .accessibilityElement(children: .combine)
            }
            let blocks = model.todayBlocks
            if blocks.isEmpty {
                Text(L("Nada marcado com hora para hoje."))
                    .font(.szBody)
                    .foregroundStyle(palette.secondary)
            } else {
                VStack(alignment: .leading, spacing: Spacing.s) {
                    ForEach(blocks) { block in
                        row(block)
                    }
                }
            }
        }
        .accessibilityIdentifier("home-day")
    }

    private func row(_ block: TimeBlock) -> some View {
        let isTask = block.kind == .execution
        return HStack(spacing: Spacing.m) {
            Text(block.startsAt ?? .now, format: .dateTime.hour().minute())
                .font(.szBody.monospacedDigit())
                .frame(width: 52, alignment: .leading)
            Circle()
                .fill(isTask ? palette.dotBlue : palette.dotGreen)
                .frame(width: 10, height: 10)
                .background {
                    Rectangle().fill(palette.keycap).frame(width: 1, height: 48)
                }
                .accessibilityHidden(true)
            Label(model.title(of: block), systemImage: block.kind.homeSymbol)
                .font(.szBody)
                .lineLimit(1)
                .padding(.horizontal, Spacing.m)
                .padding(.vertical, Spacing.s + 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(isTask ? palette.blockBlue : palette.blockGreen, in: .rect(cornerRadius: Radius.card))
        }
        .accessibilityElement(children: .combine)
    }
}

extension TimeBlock.Kind {
    fileprivate var homeSymbol: String {
        switch self {
        case .execution: "laptopcomputer"
        case .commitment: "video"
        case .external: "calendar"
        }
    }
}

// MARK: - Footer

/// One line of shortcuts: active projects, GitHub's last sync, what changed since the last visit.
private struct HomeFooter: View {
    let model: HomeModel
    let github: GitHubModel?
    let openProjects: (() -> Void)?
    @Environment(\.palette) private var palette
    @Environment(\.openSettings) private var openSettings
    @State private var showsChanges = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(spacing: Spacing.xl) {
                if let openProjects {
                    link(L("Projetos ativos, {1}", model.activeProjectCount), action: openProjects) {
                        Label(L("Projetos ativos"), systemImage: "square.stack.3d.up")
                        badge("\(model.activeProjectCount)")
                    }
                    .accessibilityIdentifier("home-active-projects")
                }
                if let lastSync = github?.snapshot.connections.compactMap(\.lastSyncAt).max() {
                    separator
                    link(
                        L("GitHub, sincronizado {1}", lastSync.formatted(.relative(presentation: .named))),
                        action: { openSettings() }
                    ) {
                        Label("GitHub", systemImage: "chevron.left.forwardslash.chevron.right")
                        Label(
                            L("Sincronizado {1}", lastSync.formatted(.relative(presentation: .named))),
                            systemImage: "checkmark"
                        )
                        .font(.szMeta)
                        .foregroundStyle(palette.ok)
                    }
                    .accessibilityIdentifier("home-github")
                }
                if let changes = model.changes, !changes.isEmpty {
                    separator
                    // A button, not a disclosure: the blocked list stays the Home's only disclosure.
                    link(L("Atualizações recentes"), action: { showsChanges.toggle() }) {
                        Label(L("Atualizações recentes"), systemImage: "bolt")
                    }
                    .accessibilityIdentifier("changes-since-visit")
                }
            }
            if showsChanges, let changes = model.changes {
                ChangeDetails(model: model, changes: changes)
            }
        }
        .font(.szBody)
    }

    private var separator: some View {
        Divider().frame(height: 22).overlay(palette.divider)
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.szMeta.monospacedDigit())
            .padding(.horizontal, Spacing.s)
            .padding(.vertical, 2)
            .background(palette.field, in: .capsule)
    }

    /// The spoken name says what the line shows, count or state included.
    private func link(_ name: String, action: @escaping () -> Void, @ViewBuilder label: () -> some View)
        -> some View
    {
        Button(action: action) {
            HStack(spacing: Spacing.s) {
                label()
                Image(systemName: "chevron.right")
                    .font(.szMeta)
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }
}

/// The changes since the last visit, newest first, with how many more there were.
private struct ChangeDetails: View {
    let model: HomeModel
    let changes: ChangeSummary
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(changes.details) { event in
                HStack(alignment: .firstTextBaseline) {
                    Text(ProjectText.sentence(event)).lineLimit(1)
                    Spacer()
                    Text(event.occurredAt.formatted(.relative(presentation: .named)))
                        .foregroundStyle(palette.secondary)
                }
            }
            let shown = changes.details.count
            let total = changes.created + changes.finished + changes.moved
            if total > shown {
                Text(total - shown == 1 ? L("E mais 1.") : L("E mais {1}.", total - shown))
                    .foregroundStyle(palette.secondary)
            }
        }
        .font(.szMeta)
        .accessibilityIdentifier("change-details")
    }
}

// MARK: - Today

private struct TodayCard: View {
    let model: HomeModel
    let openTask: (TaskItem.ID) -> Void
    @State private var showsBlocked = false

    var body: some View {
        HomeCard(title: L("Foco de hoje"), systemImage: "scope") {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(model.briefing.sentence)
                if let block = model.nextCommitment {
                    // Redrawn each minute, so "Próximo" turns into "Agora" when the commitment starts.
                    TimelineView(.everyMinute) { _ in
                        Label(model.commitmentLine(block), systemImage: "clock")
                            .accessibilityIdentifier("next-commitment")
                    }
                }
                if let changes = model.changes, !changes.isEmpty {
                    // The detail opens from "Atualizações recentes" at the foot of the Home.
                    Text(
                        L("Desde {1}: {2}.", changes.since.formatted(.relative(presentation: .named)), changes.sentence)
                    )
                    .foregroundStyle(.szSecondary)
                }
            }
            .font(.szBody)

            if model.priorities.isEmpty {
                // Nothing is suggested without a reason, and no work is made up.
                Text(
                    model.briefing.open == 0
                        ? L("Guarde uma ideia no campo acima ou crie uma tarefa em Atividades.")
                        : L("Nenhuma tarefa tem prazo próximo ou está em andamento. Escolha as de hoje.")
                )
                .font(.szBody)
                .foregroundStyle(.szSecondary)
            } else {
                VStack(spacing: Spacing.s) {
                    ForEach(model.priorities) { priority in
                        PriorityRow(model: model, priority: priority, openTask: openTask)
                    }
                }
                .motion(Motion.content, value: model.priorities.map(\.id))
            }

            HStack(spacing: Spacing.s) {
                if model.priorities.count < TodayEngine.limit, !model.addable.isEmpty {
                    Menu(L("Adicionar prioridade")) {
                        ForEach(model.addable) { row in
                            Button {
                                model.choose(row.id)
                            } label: {
                                Text(verbatim: "#\(row.task.number) \(row.task.title)")
                            }
                        }
                    }
                    .fixedSize()
                }
                if model.hasEditedToday {
                    Button(L("Voltar às sugestões")) { model.resetToday() }
                        .accessibilityIdentifier("reset-today")
                }
            }
            .controlSize(.small)

            if !model.blocked.isEmpty {
                DisclosureGroup(isExpanded: $showsBlocked) {
                    VStack(alignment: .leading, spacing: Spacing.s) {
                        ForEach(model.blocked.prefix(5)) { row in
                            Button {
                                openTask(row.id)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: "#\(row.task.number) \(row.task.title)").lineLimit(1)
                                    Text(reason(of: row))
                                        .font(.szMeta)
                                        .foregroundStyle(.szSecondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("blocked-\(row.task.number)")
                        }
                        if model.blocked.count > 5 {
                            Text(
                                L("E mais {1}. Veja todas em Atividades, no filtro Bloqueios.", model.blocked.count - 5)
                            )
                            .font(.szMeta)
                            .foregroundStyle(.szSecondary)
                        }
                    }
                    .padding(.top, Spacing.xs)
                } label: {
                    StatusBadge(
                        model.blocked.count == 1 ? L("1 tarefa parada") : L("{1} tarefas paradas", model.blocked.count),
                        systemImage: "hand.raised", tint: .orange)
                }
                .font(.szBody)
            }
        }
    }

    private func reason(of row: TaskRow) -> String {
        if let reason = row.task.blockedReason, !reason.isEmpty { return L("Bloqueada: {1}", reason) }
        return row.openPredecessors == 1 ? L("Espera 1 tarefa") : L("Espera {1} tarefas", row.openPredecessors)
    }
}

private struct PriorityRow: View {
    let model: HomeModel
    let priority: TodayPriority
    let openTask: (TaskItem.ID) -> Void

    var body: some View {
        HStack(spacing: Spacing.s) {
            Button {
                openTask(priority.id)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(priority.row.task.title)
                        .font(.szBody.weight(.medium))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: Spacing.s) {
                        Text(verbatim: "#\(priority.row.task.number)").monospacedDigit()
                        StatusBadge(
                            priority.reason.title, systemImage: priority.reason.systemImage, tint: priority.reason.tint)
                    }
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("priority-\(priority.row.task.number)")
            .help(L("Abrir em Atividades"))

            Button {
                model.dismiss(priority.id)
            } label: {
                Label(L("Tirar {1} de hoje", priority.row.task.title), systemImage: "xmark")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .accessibilityIdentifier("priority-dismiss-\(priority.row.task.number)")
            .help(L("Tirar de hoje"))
        }
        .padding(.vertical, Spacing.xs)
    }
}

// MARK: - Inbox

struct InboxCard: View {
    let model: HomeModel
    /// Asks for an AI triage (proposals only). Nil leaves the button out.
    var assistant: AssistantModel? = nil
    let openTask: (TaskItem.ID) -> Void
    @State private var showsAll = false
    @State private var triaged: InboxItem?
    /// Nil outside batch triage; the chosen items while it is on.
    @State var chosen: Set<InboxItem.ID>?
    @State private var batchProject: Project.ID?
    @State private var notice: String?
    @Environment(\.playSound) private var playSound

    private static let preview = 4

    var body: some View {
        HomeCard(
            title: model.inbox.isEmpty ? L("Caixa de entrada") : L("Caixa de entrada ({1})", model.inbox.count),
            systemImage: "tray"
        ) {
            if model.inbox.isEmpty {
                Text(L("Nada para triar. O que você guardar no campo acima espera aqui até virar tarefa."))
                    .font(.szBody)
                    .foregroundStyle(.szSecondary)
                if let notice { Text(notice).font(.szMeta).foregroundStyle(.szSecondary) }
            } else {
                batchBar
                VStack(spacing: Spacing.s) {
                    ForEach(chosen != nil || showsAll ? model.inbox : Array(model.inbox.prefix(Self.preview))) { item in
                        HStack(spacing: Spacing.s) {
                            if let selection = chosen {
                                Toggle(
                                    L("Selecionar {1}", item.text),
                                    isOn: Binding(
                                        get: { selection.contains(item.id) },
                                        set: { _ in chosen?.formSymmetricDifference([item.id]) })
                                )
                                .toggleStyle(.checkbox)
                                .labelsHidden()
                            }
                            InboxRow(model: model, item: item) { triaged = item }
                        }
                    }
                }
                .motion(Motion.content, value: model.inbox.map(\.id))
                if model.inbox.count > Self.preview, chosen == nil {
                    Button(showsAll ? L("Mostrar menos") : L("Mostrar todos os {1}", model.inbox.count)) {
                        showsAll.toggle()
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("inbox-show-all")
                }
            }
        }
        .sheet(item: $triaged) { item in
            TriageSheet(model: model, item: item, openTask: openTask)
        }
    }

    /// Batch triage: choose items, then turn them into tasks in one project or discard them.
    @ViewBuilder private var batchBar: some View {
        if let selection = chosen {
            let items = model.inbox.filter { selection.contains($0.id) }
            HStack(spacing: Spacing.s) {
                Button(selection.count == model.inbox.count ? L("Desmarcar todos") : L("Marcar todos")) {
                    chosen = selection.count == model.inbox.count ? [] : Set(model.inbox.map(\.id))
                }
                Picker(L("Projeto"), selection: $batchProject) {
                    Text(L("Sem projeto")).tag(Project.ID?.none)
                    ForEach(model.projects) { Text($0.name).tag(Project.ID?.some($0.id)) }
                }
                .labelsHidden()
                .fixedSize()
                Spacer()
                Button(L("Descartar ({1})", items.count), role: .destructive) {
                    model.discard(items)
                    playSound(.destructive)
                    notice = L("{1} item(ns) descartado(s). Desfazer traz de volta.", items.count)
                    chosen = nil
                }
                .accessibilityIdentifier("inbox-batch-discard")
                Button(L("Virar tarefas ({1})", items.count)) {
                    let skipped = model.convert(items, projectID: batchProject)
                    notice =
                        skipped.isEmpty
                        ? L("{1} tarefa(s) criada(s).", items.count)
                        : L(
                            "{1} tarefa(s) criada(s). {2} ficou(aram) na caixa: ", items.count - skipped.count,
                            skipped.count)
                            + L("já existe tarefa aberta com o mesmo título.")
                    chosen = nil
                }
                .accessibilityIdentifier("inbox-batch-convert")
                .buttonStyle(.borderedProminent)
                aiTriage(items)
                Button(L("Concluir")) { chosen = nil }
            }
            .controlSize(.small)
            .disabled(model.inbox.isEmpty)
        } else {
            HStack {
                if let notice { Text(notice).font(.szMeta).foregroundStyle(.szSecondary) }
                Spacer()
                aiTriage(model.inbox).controlSize(.small)
                if model.inbox.count > 1 {
                    Button(L("Triar em lote")) {
                        notice = nil
                        chosen = []
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("inbox-batch")
                }
            }
            // Why the AI triage is off, in words next to the button.
            if let blocker = assistant?.triageBlocker {
                Text(L("Triar com IA indisponível: {1}", blocker))
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    /// Asks the assistant to propose where the items go. Proposals wait in the panel; nothing
    /// leaves the inbox until the person applies one.
    @ViewBuilder private func aiTriage(_ items: [InboxItem]) -> some View {
        if let assistant {
            Button(chosen == nil ? L("Triar com IA") : L("Triar com IA ({1})", items.count), systemImage: "sparkles") {
                assistant.proposeTriage(of: items)
                notice =
                    items.count > AssistantPrompt.triageLimit
                    ? L(
                        "Triagem pedida para os primeiros {1} itens. Nada muda até você aplicar.",
                        AssistantPrompt.triageLimit)
                    : L("Propostas de triagem no assistente. Nada muda até você aplicar.")
                chosen = nil
            }
            .disabled(assistant.triageBlocker != nil || items.isEmpty)
            .help(
                assistant.triageBlocker.map { L("Indisponível: {1}", $0) }
                    ?? L("O assistente propõe o destino de cada item; nada muda sem você")
            )
            .accessibilityIdentifier("inbox-ai-triage")
        }
    }
}

private struct InboxRow: View {
    let model: HomeModel
    let item: InboxItem
    let triage: () -> Void
    @Environment(\.playSound) private var playSound

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.s) {
            Image(systemName: item.kind.systemImage)
                .foregroundStyle(.szSecondary)
                .frame(width: 18)
                .accessibilityLabel(item.kind.title)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.text)
                    .font(.szBody)
                    .lineLimit(2)
                Text(item.createdAt, format: .relative(presentation: .named))
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Button(L("Virar tarefa…"), action: triage)
                if item.kind == .url, let url = URL(string: item.text) {
                    Link(L("Abrir link"), destination: url)
                }
                if let file = model.fileURL(of: item) {
                    Link(L("Abrir arquivo"), destination: file)
                }
                Divider()
                Button(L("Descartar"), role: .destructive) {
                    model.discard(item)
                    playSound(.destructive)
                }
            } label: {
                Label(L("Ações para {1}", item.text), systemImage: "ellipsis.circle")
            }
            .labelStyle(.iconOnly)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(L("Ações para {1}", item.text))
            .help(L("Triar este item"))
        }
        .padding(.vertical, Spacing.xs)
    }
}

/// Review before an inbox item becomes a task: title, project, category, effort, next step and a warning
/// for a likely duplicate.
struct TriageSheet: View {
    let model: HomeModel
    let item: InboxItem
    let openTask: (TaskItem.ID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var projectID: Project.ID?
    @State private var kind: TaskItem.Kind?
    @State private var estimate = ""
    @State private var nextStep = ""

    /// Whole minutes; anything else reads as no estimate, never as zero.
    private var estimateMinutes: Int? {
        Int(estimate.trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? $0 : nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text(L("Virar tarefa")).font(.szSection)
            Form {
                TextField(L("Título"), text: $title)
                Picker(L("Projeto"), selection: $projectID) {
                    Text(L("Sem projeto")).tag(Project.ID?.none)
                    ForEach(model.projects) { Text($0.name).tag(Project.ID?.some($0.id)) }
                }
                Picker(L("Categoria"), selection: $kind) {
                    Text(L("Sem categoria")).tag(TaskItem.Kind?.none)
                    ForEach(TaskItem.Kind.allCases, id: \.self) { Text($0.title).tag(TaskItem.Kind?.some($0)) }
                }
                TextField(L("Esforço (min)"), text: $estimate, prompt: Text(L("Sem estimativa")))
                    .accessibilityIdentifier("triage-estimate")
                TextField(L("Próximo passo"), text: $nextStep, prompt: Text(L("A primeira ação concreta")))
                    .accessibilityIdentifier("triage-next-step")
                if !item.suggestedDetails.isEmpty {
                    LabeledContent(L("Descrição")) {
                        Text(item.suggestedDetails).lineLimit(4)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)

            if let duplicate = model.duplicates(of: title).first {
                InlineNotice(
                    L("Já existe a tarefa aberta #{1} com esse título.", duplicate.number),
                    actionTitle: L("Abrir a existente")
                ) {
                    dismiss()
                    openTask(duplicate.id)
                }
            }

            HStack {
                Spacer()
                Button(L("Cancelar"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L("Criar tarefa")) {
                    let task = model.convert(
                        item, title: title, projectID: projectID, kind: kind, estimateMinutes: estimateMinutes,
                        nextStep: nextStep)
                    if task != nil { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(Spacing.xl)
        .frame(width: 460)
        .onAppear { title = item.suggestedTitle }
    }
}

// MARK: - Capture

private struct CaptureField: View {
    let model: HomeModel
    var isFocused: FocusState<Bool>.Binding
    @Environment(\.palette) private var palette
    @Environment(\.playSound) private var playSound
    @State private var text = ""
    @State private var isTargeted = false

    var body: some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: "tray.and.arrow.down").font(.system(size: 18, weight: .light))
                .foregroundStyle(palette.secondary)
                .accessibilityHidden(true)
            TextField(L("Captura"), text: $text, prompt: Text(L("Guarde uma ideia, um link, ou solte um arquivo aqui")))
                .textFieldStyle(.plain)
                .font(.szBody)
                .focused(isFocused)
                .onSubmit(save)
            Button(action: save) {
                Text(L("Guardar ↵"))
                    .font(.szMeta.weight(.medium))
                    .padding(.horizontal, Spacing.m)
                    .padding(.vertical, Spacing.xs)
                    .background(palette.keycap.opacity(0.52), in: .capsule)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("Guardar"))
            .accessibilityIdentifier("capture-save")
            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, Spacing.l + Spacing.xs)
        .padding(.vertical, Spacing.m)
        .background(palette.field, in: .capsule)
        .overlay {
            Capsule()
                .strokeBorder(
                    isTargeted || isFocused.wrappedValue
                        ? AnyShapeStyle(palette.accent) : AnyShapeStyle(palette.keycap.opacity(0.65)),
                    lineWidth: isTargeted ? 2 : 1)
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            for link in urls where !link.isFileURL { model.capture(link.absoluteString) }
            model.capture(files: files)
            return !urls.isEmpty
        } isTargeted: {
            isTargeted = $0
        }
        .motion(Motion.feedback, value: isTargeted)
    }

    private func save() {
        if model.capture(text) {
            text = ""
            playSound(.capture)
        }
    }
}

// MARK: - Proposals and finance

/// What agents and GitHub propose and nobody decided yet, with reason, evidence and the same actions as
/// where it was made. Shown only while something waits.
private struct ProposalsCard: View {
    let assistant: AssistantModel?
    let github: GitHubModel?
    @State private var editing: AgentProposal?

    var body: some View {
        HomeCard(title: L("Propostas pendentes"), systemImage: "sparkles") {
            if let assistant {
                ForEach(assistant.pending) { proposal in
                    ProposalCard(model: assistant, proposal: proposal) { editing = $0 }
                }
                // The same editor as the assistant panel's; "Editar…" here did nothing before.
                .sheet(item: $editing) { proposal in
                    ProposalEditor(model: assistant, proposal: proposal)
                }
            }
            if let github {
                ForEach(github.snapshot.pendingProposals()) { proposal in
                    ProposalRow(model: github, proposal: proposal, showsTask: true)
                }
            }
        }
        .accessibilityIdentifier("home-proposals")
    }
}

/// The finance summary the person chose to see on the Home. Privacy mode hides its amounts.
private struct FinanceSummaryCard: View {
    let model: FinanceModel
    let summary: HomeFinanceSummary
    let open: () -> Void

    var body: some View {
        HomeCard(title: L("Financeiro"), systemImage: "chart.bar") {
            VStack(spacing: Spacing.s) {
                row(L("Recebido no mês")) { value(summary.received) }
                row(L("A receber")) { value(summary.receivable) }
                row(L("Próximos recebimentos")) { Text("\(summary.upcomingCount)").monospacedDigit() }
            }
            .frame(maxWidth: 420)
            Button(L("Abrir o Financeiro"), action: open)
                .buttonStyle(.link)
                .accessibilityIdentifier("home-open-finance")
        }
        .font(.szBody)
        .accessibilityIdentifier("home-finance")
    }

    private func row(_ title: String, @ViewBuilder value: () -> some View) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: Spacing.m)
            value()
        }
        .accessibilityElement(children: .combine)
    }

    private func value(_ aggregate: Aggregate) -> some View {
        Text(model.display(aggregate)).monospacedDigit().hiddenValueLabel(model)
    }
}
