import AppKit
import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import ShizumiStore
import SwiftUI

/// Renders each screen to a PNG in an off-screen window, in light and dark.
/// It stands in for UI snapshot tests while the project builds without Xcode, and it never takes focus.
/// Known limit: system chrome drawn by the window server (sidebar glass, toolbar) comes out blank,
/// so the sidebar and toolbar are checked on the running app through accessibility instead.
@MainActor
public enum Snapshots {
    /// - Parameter only: renders just the scenes whose name starts with it, to check one screen quickly.
    public static func renderAll(to folder: URL, only: String? = nil) throws {
        BrandFont.register()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            for scene in try scenes() + projectScenes(window: CGSize(width: 1180, height: 760))
                + assistantScenes(window: CGSize(width: 1180, height: 760))
            where only.map(scene.name.hasPrefix) ?? true {
                let url = folder.appending(path: "\(scene.name)-\(scheme == .dark ? "dark" : "light").png")
                try render(scene.view, size: scene.size, scheme: scheme, to: url)
                print(url.lastPathComponent)
            }
        }
    }

    struct SnapshotScene {
        let name: String
        let size: CGSize
        let view: AnyView
    }

    private static func scenes() throws -> [SnapshotScene] {
        let window = CGSize(width: 1180, height: 760)
        let compact = CGSize(width: 760, height: 560)

        let ready = try model { $0.completeOnboarding(preset: nil) }
        let empty = try model {
            $0.completeOnboarding(preset: nil)
            for entry in $0.sidebarEntries { $0.setVisible(entry.id, false) }
        }
        let fresh = try model { _ in }

        return try activityScenes(window: window) + homeScenes(window: window) + scheduleScenes(window: window)
            + financeScenes(window: window) + githubScenes(window: window) + clientScenes(window: window)
            + focusScenes(window: window) + [
                SnapshotScene(name: "shell", size: window, view: AnyView(RootView().environment(ready))),
                SnapshotScene(name: "shell-compact", size: compact, view: AnyView(RootView().environment(ready))),
                SnapshotScene(name: "shell-all-hidden", size: window, view: AnyView(RootView().environment(empty))),
                // Rendered alone because the split view sidebar is window-server glass and comes out blank.
                SnapshotScene(
                    name: "sidebar", size: CGSize(width: SidebarView.expandedWidth, height: 620),
                    view: AnyView(
                        SidebarView(
                            selection: .constant(.activities), isCustomizing: .constant(false),
                            isCollapsed: .constant(false)
                        )
                        .environment(ready)
                    )
                ),
                SnapshotScene(
                    name: "sidebar-collapsed", size: CGSize(width: SidebarView.collapsedWidth, height: 620),
                    view: AnyView(
                        SidebarView(
                            selection: .constant(.activities), isCustomizing: .constant(false),
                            isCollapsed: .constant(true)
                        )
                        .environment(ready)
                    )
                ),
                SnapshotScene(
                    name: "customize-sidebar", size: CGSize(width: 480, height: 420),
                    view: AnyView(CustomizeSidebarView(selection: .constant(.home)).environment(ready))
                ),
                SnapshotScene(
                    name: "onboarding", size: CGSize(width: 520, height: 590),
                    view: AnyView(OnboardingView().environment(fresh))
                ),
            ]
            + (try SettingsSection.allCases.map { section in
                let app = try section == .log ? auditedModel() : model { $0.completeOnboarding(preset: nil) }
                app.updateWorkspace { $0.treatmentName = L("Ana") }
                app.settingsSection = section
                return SnapshotScene(
                    name: "settings-window-\(section.rawValue)", size: CGSize(width: 860, height: 640),
                    view: AnyView(SettingsView().environment(app)))
            })
    }

    /// Activities with a small made-up data set. It exists only inside this tool, never in the app.
    private static func activityScenes(window: CGSize) throws -> [SnapshotScene] {
        let empty = try model { $0.completeOnboarding(preset: nil) }.activities
        let filteredOut = try model { $0.completeOnboarding(preset: nil) }.activities
        filteredOut.createTask(TaskDraft(title: L("Exemplo")))
        filteredOut.filter.text = L("nada com esse texto")

        func seeded(_ mode: ActivitiesMode) throws -> ActivitiesModel {
            let activities = try model { $0.completeOnboarding(preset: nil) }.activities
            let site = activities.createProject(named: L("Site da clínica"))
            let book = activities.createProject(named: L("Livro"))
            let samples: [(String, Project?, Int, TaskItem.Priority?, Int?)] = [
                (L("Definir estrutura das páginas"), site, 4, .p2, nil),
                (L("Layout da página inicial"), site, 2, .p1, 2),
                (L("Revisar textos com o cliente"), site, 3, .p2, 5),
                (L("Formulário de contato"), site, 1, .p3, 9),
                (L("Configurar domínio e certificado"), site, 0, nil, nil),
                (L("Capítulo 3: primeira versão"), book, 2, .p2, -3),
                (L("Pesquisar referências sobre hábitos"), book, 0, .p4, nil),
                (L("Renovar seguro do carro"), nil, 1, .p1, 1),
                (L("Enviar nota fiscal de novembro"), nil, 0, nil, 0),
            ]
            let columns = activities.snapshot.columns
            for (title, project, column, priority, dueOffset) in samples {
                var draft = TaskDraft(title: title)
                draft.projectId = project?.id
                draft.columnId = columns[column].id
                draft.priority = priority
                draft.dueDate = dueOffset.map { activities.today.adding(days: $0, in: .current) }
                activities.createTask(draft)
            }
            if let layout = activities.rows.first(where: { $0.task.title == L("Layout da página inicial") }) {
                activities.setChecklist(
                    [
                        ChecklistItem(taskId: layout.id, text: L("Cabeçalho"), isDone: true, position: 0),
                        ChecklistItem(taskId: layout.id, text: L("Seção de serviços"), position: 1),
                        ChecklistItem(taskId: layout.id, text: L("Rodapé"), position: 2),
                    ], for: layout.id)
                activities.setCriteria(
                    [AcceptanceCriterion(taskId: layout.id, text: L("Aprovado pela cliente"), position: 0)],
                    for: layout.id
                )
                if let form = activities.rows.first(where: { $0.task.title == L("Formulário de contato") }) {
                    activities.addDependency(on: layout.id, to: form.id)
                    activities.update(form.id) { $0.blockedReason = L("Aguardando textos") }
                }
                activities.update(layout.id) {
                    $0.priority = .p1
                    $0.assignees = ["Bia"]
                }
                activities.addDecision(L("Seguir a paleta aprovada pela cliente em novembro"), to: layout.id)
                activities.inspectedTaskID = layout.id
            }
            activities.mode = mode
            return activities
        }

        let list = try seeded(.list)
        let board = try seeded(.board)
        let workflow = board.snapshot.workflows[0]
        var ruled = board.snapshot.columns.filter { $0.workflowId == workflow.id }
        ruled[2].entryRules = [.estimate, .unblocked]
        ruled[3].exitRules = [.criteriaMet]
        board.saveColumns(ruled, of: workflow, migrating: [:])
        let folded = try seeded(.board)
        folded.toggleCollapsed(folded.lanes[0])
        return [
            SnapshotScene(name: "activities-board-folded", size: window, view: AnyView(ActivitiesView(model: folded))),
            SnapshotScene(name: "activities-list", size: window, view: AnyView(ActivitiesView(model: list))),
            SnapshotScene(name: "activities-board", size: window, view: AnyView(ActivitiesView(model: board))),
            SnapshotScene(
                name: "activities-compact", size: CGSize(width: 640, height: 520),
                view: AnyView(ActivitiesView(model: list))),
            SnapshotScene(name: "activities-empty", size: window, view: AnyView(ActivitiesView(model: empty))),
            SnapshotScene(
                name: "activities-no-match", size: window, view: AnyView(ActivitiesView(model: filteredOut))),
            SnapshotScene(
                name: "task-inspector", size: CGSize(width: 360, height: 2100),
                view: AnyView(TaskInspectorView(model: list))),
            SnapshotScene(
                name: "new-task", size: CGSize(width: 480, height: 430), view: AnyView(NewTaskSheet(model: list))),
            SnapshotScene(
                name: "workflow-editor", size: CGSize(width: 640, height: 580),
                view: AnyView(WorkflowEditorView(model: board, workflow: workflow))),
        ]
    }

    /// The Home with made-up tasks and captures, on fixed scenarios so the pictures do not depend on the clock.
    private static func homeScenes(window: CGSize) throws -> [SnapshotScene] {
        func home(_ mode: SceneMode, seeded: Bool, planned: Bool = false) throws -> HomeModel {
            let app = try model {
                $0.completeOnboarding(preset: nil)
                $0.updateWorkspace { $0.treatmentName = L("Ana") }
            }
            let home = app.home
            home.preferences.sceneMode = mode
            guard seeded else { return home }
            // The visit before the tasks below, so the Home lists them as changes since then.
            if planned { home.leave() }
            let site = app.activities.createProject(named: L("Site da clínica"))
            let columns = app.activities.snapshot.columns
            let samples: [(String, Int, Int?, String?)] = [
                (L("Enviar proposta revisada"), 1, -2, nil), (L("Layout da página inicial"), 2, 3, nil),
                (L("Renovar seguro do carro"), 0, 0, nil), (L("Formulário de contato"), 1, nil, L("Aguardando textos")),
                (L("Organizar referências"), 0, nil, nil),
            ]
            for (title, column, due, blocked) in samples {
                var draft = TaskDraft(title: title)
                draft.projectId = site?.id
                draft.columnId = columns[column].id
                draft.dueDate = due.map { app.activities.today.adding(days: $0, in: .current) }
                if let task = app.activities.createTask(draft), let blocked {
                    app.activities.update(task.id) { $0.blockedReason = blocked }
                }
            }
            if planned,
                let task = app.activities.snapshot.rows.first(where: { $0.task.title == L("Organizar referências") })
            {
                let today = app.activities.today
                app.activities.update(task.id) {
                    $0.plannedDate = today
                    $0.estimateMinutes = 120
                }
                app.schedule.saveAvailability(Availability(minutesByWeekday: Array(repeating: 360, count: 7)))
                let start = Calendar.current.dateInterval(of: .hour, for: Date())!.end.addingTimeInterval(3600)
                var meeting = app.schedule.draftBlock(.commitment, on: app.activities.today)
                meeting.title = L("Reunião com a clínica")
                meeting.startsAt = start
                meeting.endsAt = start.addingTimeInterval(3600)
                app.schedule.save(meeting)
            }
            home.capture(L("Ideia: página de depoimentos com fotos reais da clínica"))
            home.capture("https://developer.apple.com/design/human-interface-guidelines")
            home.capture(L("Ligar para o contador sobre a nota de novembro"))
            home.visit()
            return home
        }

        /// A radar with one source and a few fixture items, stored directly: no feed is fetched.
        func radar() throws -> RadarModel {
            let database = try AppDatabase.inMemory()
            let now = Date()
            let workspace = try database.loadOrCreateWorkspace(now: now)
            var preferences = RadarPreferences()
            preferences.themes = [L("IA local"), "design", L("engenharia de software")]
            try database.saveRadarPreferences(preferences, for: workspace.id)
            let context = ChangeContext(now: now, source: "snapshot")
            let source = try database.saveFeedSource(
                FeedSource(
                    workspaceId: workspace.id, title: L("Blog de exemplo"), url: "https://example.com/feed",
                    kind: .primary, isPreferred: true, createdAt: now), context: context)
            let entries = [
                FeedEntry(
                    title: L("Rodando modelos de linguagem no próprio Mac"), link: "https://example.com/ia-local",
                    summary: L("Um passo a passo de IA local com quantização e limites de memória."),
                    published: now.addingTimeInterval(-86_400)),
                FeedEntry(
                    title: L("Interfaces calmas: menos ruído, mais foco"), link: "https://example.com/design-calmo",
                    summary: L("Notas de design sobre densidade, contraste e ritmo."),
                    published: now.addingTimeInterval(-3 * 86_400), isOpinion: true),
            ]
            try database.storeRadarEntries(
                RadarRanker.rank(entries, preferences: preferences, isPreferred: true, now: now), from: source, at: now)
            try database.recordFetch(of: source.id, etag: nil, lastModified: nil, error: nil, at: now)
            let broken = try database.saveFeedSource(
                FeedSource(
                    workspaceId: workspace.id, title: L("Revista técnica"), url: "https://example.org/rss",
                    createdAt: now),
                context: context)
            try database.recordFetch(
                of: broken.id, etag: nil, lastModified: nil, error: L("Fonte indisponível (HTTP 503)."), at: now)
            return RadarModel(
                database: database, workspaceID: workspace.id,
                collector: RadarCollector { _ in
                    throw URLError(.notConnectedToInternet)
                })
        }

        let open: (TaskItem.ID) -> Void = { _ in }
        /// The inbox with an assistant in `mode`, played by an empty script; only its availability shows.
        func inboxWithAI(_ mode: AIMode) throws -> AnyView {
            let home = try home(.chosen(.dusk), seeded: true)
            let database = try AppDatabase.inMemory()
            let workspace = try database.loadOrCreateWorkspace(now: Date())
            let assistant = AssistantModel(
                database: database, workspaceID: workspace.id, calendar: .current, secrets: MemorySecretStore(),
                providers: { _ in [ScriptedProvider(id: "local", turns: [])] })
            assistant.mode = mode
            return AnyView(InboxCard(model: home, assistant: assistant, openTask: open).padding(24))
        }
        return [
            SnapshotScene(
                name: "home", size: window,
                view: AnyView(HomeView(model: try home(.chosen(.dusk), seeded: true), openTask: open))),
            // Forest is always dark; its light render shows the same colours on purpose.
            SnapshotScene(
                name: "home-forest", size: window,
                view: AnyView(
                    HomeView(model: try home(.chosen(.dusk), seeded: true, planned: true), openTask: open)
                        .environment(\.palette, .forest).environment(\.colorScheme, .dark))),
            SnapshotScene(
                name: "home-schedule", size: window,
                view: AnyView(
                    HomeView(model: try home(.chosen(.dusk), seeded: true, planned: true), openTask: open))),
            SnapshotScene(
                name: "home-rain", size: window,
                view: AnyView(HomeView(model: try home(.chosen(.rain), seeded: true), openTask: open))),
            SnapshotScene(
                name: "home-empty", size: window,
                view: AnyView(HomeView(model: try home(.chosen(.clear), seeded: false), openTask: open))),
            SnapshotScene(
                name: "home-no-scene", size: window,
                view: AnyView(HomeView(model: try home(.off, seeded: true), openTask: open))),
            SnapshotScene(
                name: "home-compact", size: CGSize(width: 620, height: 700),
                view: AnyView(HomeView(model: try home(.chosen(.dusk), seeded: true), openTask: open))),
            SnapshotScene(
                name: "home-inbox-batch", size: CGSize(width: 720, height: 420),
                view: try {
                    let home = try home(.chosen(.dusk), seeded: true)
                    return AnyView(
                        InboxCard(model: home, openTask: open, chosen: Set(home.inbox.prefix(2).map(\.id)))
                            .padding(24))
                }()),
            // The AI triage button: ready with a local model, and disabled with its reason while AI is off.
            SnapshotScene(name: "home-inbox-ai", size: CGSize(width: 520, height: 420), view: try inboxWithAI(.local)),
            SnapshotScene(
                name: "home-inbox-ai-off", size: CGSize(width: 520, height: 440), view: try inboxWithAI(.off)),
            SnapshotScene(
                name: "home-triage", size: CGSize(width: 460, height: 420),
                view: try {
                    let home = try home(.chosen(.dusk), seeded: true)
                    return AnyView(home.inbox.last.map { TriageSheet(model: home, item: $0, openTask: open) })
                }()),
            SnapshotScene(
                name: "home-radar", size: CGSize(width: 720, height: 440),
                view: AnyView(RadarCard(model: try radar()).padding(24))),
            SnapshotScene(
                name: "settings-radar", size: CGSize(width: 520, height: 760),
                view: AnyView(RadarSettings(model: try radar()))),
            SnapshotScene(
                name: "menubar-capture", size: CGSize(width: 320, height: 150),
                view: AnyView(MenuBarCapture(model: try home(.off, seeded: false)))),
        ]
    }

    /// The schedule with made-up work placed around today, so every kind of mark appears at least once.
    private static func scheduleScenes(window: CGSize) throws -> [SnapshotScene] {
        func schedule(seeded: Bool, _ configure: (ScheduleModel) -> Void = { _ in }) throws -> ScheduleModel {
            let app = try model { $0.completeOnboarding(preset: nil) }
            let (activities, schedule) = (app.activities, app.schedule)
            defer {
                configure(schedule)
                schedule.refresh()
            }
            guard seeded else { return schedule }
            let today = schedule.today
            func day(_ offset: Int) -> Day { today.adding(days: offset, in: schedule.calendar) }
            let site = activities.createProject(named: L("Site da clínica"))
            let book = activities.createProject(named: L("Livro"))
            let columns = activities.snapshot.columns
            // Title, project, column, estimate, planned start and end, deadline.
            let samples: [(String, Project?, Int, Int?, Int?, Int?, Int?)] = [
                (L("Definir estrutura das páginas"), site, 4, 240, -3, -2, nil),
                (L("Layout da página inicial"), site, 2, 600, 0, 2, 4),
                (L("Revisar textos com o cliente"), site, 1, 240, 3, 4, nil),
                (L("Formulário de contato"), site, 0, 480, 5, 7, 6),
                (L("Capítulo 3: primeira versão"), book, 1, nil, 1, nil, 9),
                (L("Pesquisar referências sobre hábitos"), book, 0, 120, nil, nil, nil),
                (L("Renovar seguro do carro"), nil, 0, nil, nil, nil, 1),
                (L("Enviar nota fiscal de novembro"), nil, 0, 60, 0, nil, nil),
            ]
            var created: [TaskItem] = []
            for (title, project, column, estimate, start, end, due) in samples {
                var draft = TaskDraft(title: title)
                draft.projectId = project?.id
                draft.columnId = columns[column].id
                draft.estimateMinutes = estimate
                draft.plannedDate = start.map(day)
                draft.dueDate = due.map(day)
                guard let task = activities.createTask(draft) else { continue }
                if let endDay = end.map(day) { activities.update(task.id) { $0.plannedEndDate = endDay } }
                created.append(task)
            }
            if created.count == samples.count {
                activities.addDependency(on: created[1].id, to: created[2].id)
                activities.addDependency(on: created[2].id, to: created[3].id)
                activities.update(created[2].id) { $0.isPlanFixed = true }
                // Two of the site's tasks under a deliverable, so the timeline shows its subheadings.
                if let site {
                    var deliverable = app.projects.draftDeliverable(for: site.id)
                    deliverable.title = L("Primeira versão")
                    let id = deliverable.id
                    if app.projects.save(deliverable) {
                        for task in [created[1], created[3]] {
                            activities.update(task.id) { $0.deliverableId = id }
                        }
                    }
                }
            }
            schedule.saveAvailability(Availability(minutesByWeekday: [0, 360, 360, 360, 360, 360, 0]))
            schedule.refresh()
            schedule.setBaseline()
            // Moved after the baseline, so plan and baseline differ.
            if created.count == samples.count {
                schedule.shift(created[3].id, byDays: 1)
                schedule.confirmPendingEdit()
            }
            var milestone = schedule.draftMilestone(on: day(8))
            milestone.projectId = site?.id
            milestone.title = L("Entrega da primeira versão")
            milestone.isFixed = true
            schedule.save(milestone)
            func block(
                _ kind: TimeBlock.Kind, _ title: String, _ offset: Int, _ hour: Double, _ hours: Double,
                task: TaskItem? = nil
            ) {
                var block = schedule.draftBlock(kind, on: day(offset), taskID: task?.id)
                block.title = title
                block.startsAt = schedule.date(of: day(offset)).addingTimeInterval(hour * 3600)
                block.endsAt = block.startsAt?.addingTimeInterval(hours * 3600)
                schedule.save(block)
            }
            block(.commitment, L("Reunião com a cliente"), 1, 10, 1.5)
            block(.commitment, L("Dentista"), 1, 11, 1)
            block(.commitment, L("Aula de inglês"), 4, 8, 1)
            if created.count == samples.count { block(.execution, "", 0, 14, 2, task: created[1]) }
            return schedule
        }

        let open: (TaskItem.ID) -> Void = { _ in }
        func scene(
            _ name: String, size: CGSize? = nil, seeded: Bool = true, _ configure: @escaping (ScheduleModel) -> Void
        ) throws
            -> SnapshotScene
        {
            SnapshotScene(
                name: name, size: size ?? window,
                view: AnyView(ScheduleView(model: try schedule(seeded: seeded, configure), openTask: open)))
        }
        func calendar(_ scale: ScheduleScale) -> (ScheduleModel) -> Void {
            { model in
                model.layout.mode = .calendar
                model.layout.calendarScale = scale
            }
        }
        let forms = try schedule(seeded: true) { $0.prepareReplan() }
        let firstTask = forms.snapshot.tasks.first { $0.task.title == L("Layout da página inicial") }?.task
        let forecast = try schedule(seeded: true) { $0.prepareForecast() }
        let review = try schedule(seeded: true) { $0.prepareReview() }
        let overloaded = try schedule(seeded: true) { model in
            model.simulation = Availability(minutesByWeekday: [0, 120, 120, 120, 120, 120, 0])
        }
        var scenes = [
            try scene("schedule-timeline") {
                $0.layout.timelineScale = .day
                $0.isUnscheduledOpen = true
            },
            try scene("schedule-timeline-weeks") { $0.layout.timelineScale = .week },
            try scene("schedule-timeline-months") { $0.layout.timelineScale = .month },
            // Between the scales: 25 days, past what the "2 semanas" and "8 semanas" presets show.
            try scene("schedule-timeline-zoomed") { model in
                model.zoom(in: true)
                model.zoom(in: true)
            },
            try scene("schedule-timeline-compact", size: CGSize(width: 760, height: 560)) { _ in },
            // A filter that only Activities offered before: tasks with dependencies.
            try scene("schedule-timeline-filtered") { $0.filter.withDependenciesOnly = true },
            try scene("schedule-empty", seeded: false) { $0.isUnscheduledOpen = true },
            try scene("schedule-calendar-week", calendar(.week)),
            try scene("schedule-calendar-day", calendar(.day)),
            try scene("schedule-calendar-month", calendar(.month)),
            SnapshotScene(
                name: "schedule-simulation", size: window,
                view: AnyView(ScheduleView(model: overloaded, openTask: open))),
            SnapshotScene(
                name: "schedule-replan", size: CGSize(width: 460, height: 620), view: AnyView(ReplanSheet(model: forms))
            ),
            SnapshotScene(
                name: "schedule-forecast", size: CGSize(width: 460, height: 760),
                view: AnyView(ForecastSheet(model: forecast))),
            SnapshotScene(
                name: "schedule-availability", size: CGSize(width: 460, height: 640),
                view: AnyView(AvailabilitySheet(model: forms))),
            SnapshotScene(
                name: "schedule-block", size: CGSize(width: 460, height: 420),
                view: AnyView(
                    BlockSheet(model: forms, block: forms.draftBlock(.commitment, on: forms.today), isNew: true))),
            SnapshotScene(
                name: "schedule-milestone", size: CGSize(width: 460, height: 360),
                view: AnyView(
                    MilestoneSheet(model: forms, milestone: forms.draftMilestone(on: forms.today), isNew: true))),
        ]
        var synced = forms.draftBlock(.external, on: forms.today)
        synced.title = L("Ocupado · Trabalho")
        synced.externalSource = "eventkit"
        synced.externalKey = "snapshot"
        scenes.append(
            SnapshotScene(
                name: "schedule-block-external", size: CGSize(width: 460, height: 420),
                view: AnyView(BlockSheet(model: forms, block: synced, isNew: false))))
        let links = try model { _ in }.calendars
        links.sources = [SnapshotCalendarSource()]
        scenes.append(
            SnapshotScene(
                name: "settings-calendars", size: CGSize(width: 520, height: 360),
                view: AnyView(CalendarSettings(model: links))))
        let writer = try model { _ in }.calendars
        writer.sources = [SnapshotCalendarSource(granted: .granted)]
        if let commitment = forms.snapshot.blocks.first(where: { $0.title == L("Reunião com a cliente") }) {
            scenes.append(
                SnapshotScene(
                    name: "schedule-calendar-write", size: CGSize(width: 460, height: 480),
                    view: AnyView(
                        CalendarWriteSheet(
                            links: writer, block: commitment, title: commitment.title, calendar: forms.calendar))))
        }
        if let preview = review.review {
            scenes.append(
                SnapshotScene(
                    name: "schedule-review", size: CGSize(width: 460, height: 900),
                    view: AnyView(ReviewSheet(model: review, preview: preview))))
        }
        if let firstTask {
            scenes.append(
                SnapshotScene(
                    name: "schedule-dates", size: CGSize(width: 460, height: 460),
                    view: AnyView(DatesSheet(model: forms, taskID: firstTask.id))))
        }
        return scenes
    }

    /// Focus: the pomodoro waiting and halfway through a cycle on a task, the techniques, and a breath in progress.
    private static func focusScenes(window: CGSize) throws -> [SnapshotScene] {
        final class Clock { var date = Date() }
        func focus(_ configure: (FocusModel, Clock) throws -> Void) throws -> FocusModel {
            let database = try AppDatabase.inMemory()
            let workspace = try database.loadOrCreateWorkspace(now: Date())
            let context = ChangeContext(now: Date(), source: "activities")
            for title in [L("Escrever a proposta do site"), L("Revisar o contrato"), L("Responder a Ana")] {
                _ = try database.createTask(TaskDraft(title: title), in: workspace.id, context: context)
            }
            let clock = Clock()
            let model = FocusModel(
                database: database, workspaceID: workspace.id, calendar: .current, resources: nil
            ) { clock.date }
            try configure(model, clock)
            return model
        }
        let idle = try focus { model, _ in model.task = model.candidates.first }
        let running = try focus { model, clock in
            model.task = model.candidates.first
            model.start()
            clock.date += 11 * 60 + 18
            model.checkClock()
        }
        let pause = try focus { model, clock in
            model.start()
            clock.date += 25 * 60
            model.checkClock()
        }
        let techniques = try focus { model, _ in model.tab = .breathe }
        let breathing = try focus { model, clock in
            clock.date -= 2
            model.startBreathing(.box)
        }
        return [
            SnapshotScene(name: "focus-pomodoro", size: window, view: AnyView(FocusView(model: idle))),
            SnapshotScene(name: "focus-running", size: window, view: AnyView(FocusView(model: running))),
            SnapshotScene(name: "focus-break", size: window, view: AnyView(FocusView(model: pause))),
            SnapshotScene(name: "focus-techniques", size: window, view: AnyView(FocusView(model: techniques))),
            SnapshotScene(name: "focus-breathing", size: window, view: AnyView(FocusView(model: breathing))),
        ]
    }

    /// Made-up history for the Registro pane: manual edits, a GitHub link with its reason and pending proposals.
    private static func auditedModel() throws -> AppModel {
        let database = try AppDatabase.inMemory()
        let app = try AppModel(database: database, defaults: nil)
        app.completeOnboarding(preset: nil)
        let context = ChangeContext(now: Date(), source: "activities")
        let task = try database.createTask(
            TaskDraft(title: L("Layout da página inicial")), in: app.workspace.id, context: context)
        try database.updateTask(task.id, context: context) { $0.priority = .p1 }
        try database.record(
            ActionLogEntry(
                workspaceId: app.workspace.id, occurredAt: Date(), actor: .automation, source: "github",
                entityType: "task", entityId: task.id.description, action: "github.evidence.link",
                reason: L("PR #42 cita #1 na descrição")))
        for (title, warnings) in [
            (L("Escrever briefing do site"), [String]()), (L("Revisar contrato"), [L("Parece duplicada")]),
        ] {
            try database.save(
                AgentProposal(
                    workspaceId: app.workspace.id, payload: .task(.init(title: title)), reason: "", warnings: warnings,
                    createdAt: Date()), context: context)
        }
        app.assistant.refresh()
        app.audit.refresh()
        return app
    }

    static func model(_ configure: (AppModel) -> Void) throws -> AppModel {
        let model = try AppModel(database: .inMemory(), defaults: nil)
        configure(model)
        return model
    }

    private static func render(_ view: AnyView, size: CGSize, scheme: ColorScheme, to url: URL) throws {
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let host = NSHostingView(
            rootView:
                view
                .frame(width: size.width, height: size.height)
                // The off-screen window does not paint its own backdrop.
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, scheme)
                .labeledContentStyle(.pos)
        )
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // SwiftUI finishes layout and async state over a few run loop turns.
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))

        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            throw CocoaError(.fileWriteUnknown)
        }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try png.write(to: url)
    }
}

/// A calendar that is never read or written: screens drawn without touching the person's calendars.
private struct SnapshotCalendarSource: ExternalCalendarSource {
    let id = "eventkit"
    let name = L("Calendários do Mac")
    var granted = CalendarAccess.notDetermined

    func access() -> CalendarAccess { granted }
    func requestAccess() async -> Bool { false }
    func busy(in window: DateInterval) async throws -> [BusyInterval] { [] }
    func writableCalendars() -> [WritableCalendar] {
        granted == .granted ? [WritableCalendar(id: "work", title: L("Trabalho"))] : []
    }
    func write(_ draft: CalendarEventDraft) async throws -> String { "" }
    func removeEvent(_ id: String) async throws {}
}
