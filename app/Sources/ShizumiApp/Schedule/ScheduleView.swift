import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// Forms the schedule opens. One at a time.
enum ScheduleSheet: Identifiable {
    case dates(TaskItem.ID)
    case block(TimeBlock, isNew: Bool)
    case milestone(Milestone, isNew: Bool)
    case availability

    var id: String {
        switch self {
        case .dates(let id): "dates-\(id)"
        case .block(let block, _): "block-\(block.id)"
        case .milestone(let milestone, _): "milestone-\(milestone.id)"
        case .availability: "availability"
        }
    }
}

/// Schedule: the same tasks as Activities, placed in time.
struct ScheduleView: View {
    @Bindable var model: ScheduleModel
    /// Set while Clients is on: a commitment's detail then logs work from it.
    var clients: ClientsModel? = nil
    /// Outside calendars a saved block can be written to after a preview.
    var calendars: CalendarLinkModel? = nil
    let openTask: (TaskItem.ID) -> Void
    @State private var sheet: ScheduleSheet?
    @State private var isExporting = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Spacing.m) {
                PeriodBar(model: model)
                ScheduleFilterBar(model: model)
                if model.simulation != nil {
                    InlineNotice(
                        L("Simulação de capacidade: os números abaixo usam valores que não foram salvos."),
                        systemImage: "flask", actionTitle: L("Encerrar simulação")
                    ) { model.simulation = nil }
                }
                if let notice = model.notice {
                    InlineNotice(notice, actionTitle: L("Entendi")) { model.notice = nil }
                }
            }
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.m)
            Divider()
            HStack(spacing: 0) {
                Group {
                    if model.layout.mode == .timeline {
                        TimelineChart(model: model, openTask: openTask) { sheet = $0 }
                    } else if model.scale == .month {
                        MonthGrid(model: model, openTask: openTask) { sheet = $0 }
                    } else {
                        TimeGrid(model: model, openTask: openTask) { sheet = $0 }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if model.isUnscheduledOpen {
                    Divider()
                    UnscheduledDrawer(model: model, openTask: openTask) { sheet = $0 }
                        .frame(width: 264)
                }
            }
        }
        .buttonStyle(SZActionStyle())
        .toolbar { toolbar }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .dates(let id): DatesSheet(model: model, taskID: id)
            case .block(let block, let isNew):
                BlockSheet(model: model, block: block, isNew: isNew, clients: clients, calendars: calendars)
            case .milestone(let milestone, let isNew): MilestoneSheet(model: model, milestone: milestone, isNew: isNew)
            case .availability: AvailabilitySheet(model: model)
            }
        }
        .sheet(isPresented: Binding(get: { model.replan != nil }, set: { if !$0 { model.replan = nil } })) {
            ReplanSheet(model: model)
        }
        .sheet(isPresented: Binding(get: { model.forecast != nil }, set: { if !$0 { model.forecast = nil } })) {
            ForecastSheet(model: model)
        }
        .sheet(isPresented: Binding(get: { model.review != nil }, set: { if !$0 { model.review = nil } })) {
            if let review = model.review { ReviewSheet(model: model, preview: review) }
        }
        .confirmationDialog(
            L("Mover mesmo assim?"), isPresented: .constant(model.pendingEdit != nil), presenting: model.pendingEdit
        ) { _ in
            Button(L("Mover")) { model.confirmPendingEdit() }
            Button(L("Cancelar"), role: .cancel) { model.pendingEdit = nil }
        } message: { edit in
            Text(ScheduleText.sentences(edit.impact, for: edit.task, in: model).joined(separator: "\n"))
        }
        .alert(L("Não foi possível concluir"), isPresented: .constant(model.errorMessage != nil)) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .fileExporter(
            isPresented: $isExporting, document: CalendarFile(text: model.icsDocument()),
            contentType: .calendarEvent, defaultFilename: "cronograma"
        ) { result in
            if case .failure(let error) = result { model.errorMessage = error.localizedDescription }
        }
        .onAppear { model.refresh() }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem {
            SZSegments(L("Visualização"), values: ScheduleMode.allCases, selection: $model.layout.mode) { $0.title }
                .help(L("Alternar entre timeline e calendário"))
        }.sharedBackgroundVisibility(.hidden)
        ToolbarItem {
            Menu {
                Button(L("Capacidade e disponibilidade…")) { sheet = .availability }
                Button(L("Replanejar tarefas em vista…")) { model.prepareReplan() }
                Button(L("Previsão e caminho crítico…")) { model.prepareForecast() }
                Button(L("Revisão semanal…")) { model.prepareReview() }
                Divider()
                Button(L("Guardar o plano atual como baseline")) { model.setBaseline() }
                if model.snapshot.baseline != nil {
                    Button(L("Remover baseline")) { model.clearBaseline() }
                }
                Divider()
                Button(L("Exportar .ics…")) { isExporting = true }
            } label: {
                Label(L("Planejar"), systemImage: "calendar.badge.clock")
            }
            // Without it the toolbar announces the symbol's own name instead of the menu's.
            .accessibilityLabel(L("Planejar"))
            .help(L("Capacidade, replanejamento, previsão, revisão semanal, baseline e exportação"))
        }
        ToolbarItem {
            Menu {
                Button(L("Compromisso…")) {
                    sheet = .block(model.draftBlock(.commitment, on: model.anchor), isNew: true)
                }
                Button(L("Marco…")) { sheet = .milestone(model.draftMilestone(on: model.anchor), isNew: true) }
            } label: {
                Label(L("Novo item do cronograma"), systemImage: "plus")
            }
            .accessibilityLabel(L("Novo item do cronograma"))
            .help(L("Novo compromisso ou marco"))
        }
    }
}

/// Where in time the screen is: previous, today, next, the period in words, and the scale.
private struct PeriodBar: View {
    @Bindable var model: ScheduleModel

    var body: some View {
        HStack(spacing: Spacing.s) {
            HStack(spacing: Spacing.xs) {
                Button {
                    model.step(-1)
                } label: {
                    Label(L("Período anterior"), systemImage: "chevron.left").labelStyle(.iconOnly)
                }
                .accessibilityIdentifier("period-previous")
                Button(L("Hoje")) { model.goToToday() }
                    .accessibilityIdentifier("period-today")
                Button {
                    model.step(1)
                } label: {
                    Label(L("Próximo período"), systemImage: "chevron.right").labelStyle(.iconOnly)
                }
                .accessibilityIdentifier("period-next")
            }
            .fixedSize()
            Text(ScheduleText.period(model))
                .font(.szSection)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
                .accessibilityLabel(L("Período"))
                .accessibilityValue(ScheduleText.period(model))
                .accessibilityIdentifier("period-title")
            Spacer(minLength: Spacing.m)
            SZSegments(L("Escala"), values: ScheduleScale.allCases.map(Optional.some), selection: scale) {
                $0?.title(in: model.layout.mode) ?? ""
            }
            if model.layout.mode == .timeline {
                HStack(spacing: Spacing.xs) {
                    Button {
                        model.zoom(in: false)
                    } label: {
                        Label(L("Afastar"), systemImage: "minus.magnifyingglass").labelStyle(.iconOnly)
                    }
                    .keyboardShortcut("-")
                    .disabled(!model.layout.canZoom(in: false))
                    .accessibilityIdentifier("zoom-out")
                    Button {
                        model.zoom(in: true)
                    } label: {
                        Label(L("Aproximar"), systemImage: "plus.magnifyingglass").labelStyle(.iconOnly)
                    }
                    .keyboardShortcut("+")
                    .disabled(!model.layout.canZoom(in: true))
                    .accessibilityIdentifier("zoom-in")
                }
                .fixedSize()
                .help(L("Aproximar ou afastar a timeline (⌘+ e ⌘−, ou pinça no trackpad)"))
            }
        }
        .controlSize(.small)
        .motion(Motion.content, value: model.period)
    }

    /// No segment is selected while the timeline is zoomed between two scales.
    private var scale: Binding<ScheduleScale?> {
        Binding(
            get: { model.layout.mode == .timeline && model.layout.timelineDays != nil ? nil : model.scale },
            set: { new in
                guard let new else { return }
                if model.layout.mode == .timeline {
                    // Picking a scale returns to its own period; zoom starts again from there.
                    model.layout.timelineDays = nil
                    model.layout.timelineScale = new
                } else {
                    model.layout.calendarScale = new
                }
            })
    }
}

private struct ScheduleFilterBar: View {
    @Bindable var model: ScheduleModel
    @State private var isNamingView = false
    @State private var name = ""

    var body: some View {
        // One row when it fits; in a narrow window the second group drops below instead of truncating.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Spacing.s) {
                filters
                Spacer(minLength: Spacing.m)
                controls
            }
            VStack(alignment: .leading, spacing: Spacing.s) {
                FlowLayout(spacing: Spacing.s) { filters }
                FlowLayout(spacing: Spacing.s) { controls }
            }
        }
        .menuStyle(.button)
        .buttonStyle(SZActionStyle())
        .controlSize(.small)
        .alert(L("Salvar visualização"), isPresented: $isNamingView) {
            TextField(L("Nome"), text: $name)
            Button(L("Salvar")) { model.saveCurrentView(named: name) }
            Button(L("Cancelar"), role: .cancel) {}
        } message: {
            Text(L("Guarda filtros, modo, escala e camadas. Não copia tarefas."))
        }
    }

    @ViewBuilder
    private var filters: some View {
        Group {
            TaskFilterMenus(filter: $model.filter, projects: model.projects, tags: model.snapshot.activities.tags)
            Menu {
                Toggle(L("Tarefas"), isOn: $model.layout.layers.showsTasks)
                Toggle(L("Marcos"), isOn: $model.layout.layers.showsMilestones)
                Toggle(L("Compromissos"), isOn: $model.layout.layers.showsCommitments)
                Toggle(L("Dependências"), isOn: $model.layout.layers.showsDependencies)
                Divider()
                Toggle(L("Realizado"), isOn: $model.layout.layers.showsActual)
                Toggle(L("Baseline"), isOn: $model.layout.layers.showsBaseline)
                Toggle(L("Capacidade"), isOn: $model.layout.layers.showsCapacity)
            } label: {
                Text(L("Camadas"))
            }
            .help(L("Mostrar ou ocultar camadas. Nenhum registro muda."))
            if !model.filter.isEmpty {
                Button(L("Limpar filtros")) { model.clearFilters() }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("schedule-clear-filters")
            }
        }
        .fixedSize()
    }

    @ViewBuilder
    private var controls: some View {
        Group {
            Menu {
                ForEach(model.savedViews) { view in
                    Toggle(
                        view.name,
                        isOn: Binding(get: { model.activeViewID == view.id }, set: { _ in model.apply(view) }))
                }
                if !model.savedViews.isEmpty { Divider() }
                Button(L("Salvar visualização atual…")) {
                    name = ""
                    isNamingView = true
                }
                if let id = model.activeViewID {
                    Button(L("Excluir visualização"), role: .destructive) { model.deleteView(id) }
                }
            } label: {
                Text(L("Visualizações"))
            }
            Toggle(isOn: $model.isUnscheduledOpen) {
                Text(verbatim: L("Não agendadas ({1})", model.unscheduled.count))
            }
            .toggleStyle(.button)
            .accessibilityIdentifier("unscheduled-toggle")
            .help(L("Mostrar ou recolher as tarefas sem data"))
        }
        .fixedSize()
    }
}

/// Open tasks with no date. Drag one onto a day, or use its menu.
private struct UnscheduledDrawer: View {
    let model: ScheduleModel
    let openTask: (TaskItem.ID) -> Void
    let open: (ScheduleSheet) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L("Não agendadas"))
                .font(.szSection)
                .padding(Spacing.m)
                .accessibilityAddTraits(.isHeader)
            if model.unscheduled.isEmpty {
                Text(
                    model.snapshot.tasks.contains(where: \.isOpen)
                        ? L("Toda tarefa aberta em vista já tem um dia planejado.")
                        : L("Nenhuma tarefa aberta neste recorte.")
                )
                .font(.szMeta)
                .foregroundStyle(.szSecondary)
                .padding(.horizontal, Spacing.m)
                Spacer()
            } else {
                Text(L("Arraste para um dia ou use o menu de cada tarefa."))
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
                    .padding(.horizontal, Spacing.m)
                    .padding(.bottom, Spacing.s)
                List(model.unscheduled) { task in
                    UnscheduledRow(model: model, task: task, openTask: openTask, open: open)
                        .draggable(task.id.description)
                }
                .listStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.quaternary.opacity(0.35))
    }
}

private struct UnscheduledRow: View {
    let model: ScheduleModel
    let task: TaskItem
    let openTask: (TaskItem.ID) -> Void
    let open: (ScheduleSheet) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text(task.title).font(.szBody).lineLimit(2)
                Text(caption).font(.szMeta).foregroundStyle(.szSecondary)
            }
            Spacer(minLength: 0)
            if task.isBlocked {
                Image(systemName: "hand.raised").foregroundStyle(.orange).accessibilityLabel(L("Bloqueada"))
            }
            Menu {
                actions
            } label: {
                Label(L("Ações para {1}", task.title), systemImage: "ellipsis.circle")
            }
            .labelStyle(.iconOnly)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .contextMenu { actions }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("unscheduled-\(task.number)")
        .accessibilityActions { actions }
    }

    @ViewBuilder
    private var actions: some View {
        Button(L("Agendar para hoje")) { model.requestDates(for: task.id, start: model.today, end: nil) }
        Button(L("Escolher datas…")) { open(.dates(task.id)) }
        Button(L("Abrir detalhes")) { openTask(task.id) }
    }

    /// Project, known effort and deadline. Unknown effort is said, not shown as zero.
    private var caption: String {
        var parts: [String] = ["#\(task.number)"]
        if let project = model.project(of: task) { parts.append(project.name) }
        parts.append(task.estimateMinutes.map(ScheduleText.duration) ?? L("sem estimativa"))
        if let due = task.dueDate { parts.append(L("prazo {1}", ScheduleText.day(model.date(of: due)))) }
        return parts.joined(separator: " · ")
    }
}

/// Capacity against planned effort, per day or per week, in words and in a bar.
struct CapacityCell: View {
    let planned: Int
    let net: Int
    let unknown: Int
    let description: String

    var body: some View {
        let over = planned > net
        VStack(spacing: 2) {
            ViewThatFits(in: .horizontal) {
                if net <= 0, planned == 0 {
                    Text(L("folga"))
                } else {
                    Text(verbatim: "\(ScheduleText.duration(planned)) / \(ScheduleText.duration(max(net, 0)))")
                    Text(verbatim: "\(ScheduleText.hours(planned))/\(ScheduleText.hours(max(net, 0))) h")
                    Text(verbatim: "\(ScheduleText.hours(planned))/\(ScheduleText.hours(max(net, 0)))")
                }
                Color.clear.frame(height: 1)
            }
            .font(.szMeta.monospacedDigit())
            .lineLimit(1)
            GeometryReader { proxy in
                let share = net > 0 ? min(CGFloat(planned) / CGFloat(net), 1) : (planned > 0 ? 1 : 0)
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(over ? AnyShapeStyle(.orange) : AnyShapeStyle(.tint))
                        .frame(width: proxy.size.width * share)
                }
            }
            .frame(height: 4)
            HStack(spacing: 2) {
                if over { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange) }
                if unknown > 0 { Image(systemName: "questionmark.circle") }
            }
            .font(.system(size: 9))
            .frame(height: 10)
        }
        .padding(.horizontal, 2)
        .foregroundStyle(over ? Color.primary : Color.szSecondary)
        .help(description)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(description)
    }
}
