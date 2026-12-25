import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// Maps days to horizontal positions. The period always fits the width; navigation moves the period.
struct TimelineMetrics {
    let days: [Day]
    let dayWidth: CGFloat
    /// Width of the column with task titles. It gives way in a narrow window so the chart keeps room.
    let titleWidth: CGFloat
    let calendar: Calendar

    init(days: [Day], width: CGFloat, calendar: Calendar) {
        self.days = days
        self.calendar = calendar
        titleWidth = min(248, max(150, width * 0.3))
        dayWidth = days.isEmpty ? 1 : max(width - titleWidth, 120) / CGFloat(days.count)
    }

    /// Days from the first day on screen; negative before it.
    func offset(of day: Day) -> Int {
        guard let first = days.first else { return 0 }
        return calendar.dateComponents([.day], from: first.date(in: calendar), to: day.date(in: calendar)).day ?? 0
    }

    func x(_ day: Day) -> CGFloat { CGFloat(offset(of: day)) * dayWidth }

    func width(_ span: PlannedSpan) -> CGFloat {
        CGFloat(offset(of: span.end) - offset(of: span.start) + 1) * dayWidth
    }

    func day(atX x: CGFloat) -> Day? {
        guard let first = days.first, dayWidth > 0 else { return nil }
        return first.adding(days: Int((x / dayWidth).rounded(.down)), in: calendar)
    }

    func days(for translation: CGFloat) -> Int { Int((translation / dayWidth).rounded()) }
}

/// A bar being dragged. Nothing is saved until the drag ends, and then only through the model.
private struct BarDrag: Equatable {
    enum Mode { case move, resize }
    var taskID: TaskItem.ID
    var mode: Mode
    var days: Int
}

private enum TimelineLine: Identifiable {
    case group(TimelineGroup)
    case milestones(TimelineGroup)
    case section(TimelineSection, group: String)
    case row(TimelineRow)

    var id: String {
        switch self {
        case .group(let group): "group-\(group.id)"
        case .milestones(let group): "milestones-\(group.id)"
        case .section(let section, let group): "section-\(group)-\(section.id)"
        case .row(let row): "row-\(row.id)"
        }
    }
}

/// Gantt-style view: groups by project, bars for planned work, and what happened next to what was planned.
struct TimelineChart: View {
    @Bindable var model: ScheduleModel
    let openTask: (TaskItem.ID) -> Void
    let open: (ScheduleSheet) -> Void
    @State private var drag: BarDrag?
    /// The row that takes the keyboard. Tab reaches it without Full Keyboard Access.
    @FocusState private var focusedRow: TaskItem.ID?

    static let rowHeight: CGFloat = 36
    static let groupHeight: CGFloat = 30
    static let sectionHeight: CGFloat = 24

    private var layers: ScheduleLayers { model.layout.layers }

    private var lines: [TimelineLine] {
        guard layers.showsTasks || layers.showsMilestones else { return [] }
        var result: [TimelineLine] = []
        for group in model.groups {
            let rows = layers.showsTasks ? group.rows : []
            let marks = layers.showsMilestones ? group.milestones : []
            guard !rows.isEmpty || !marks.isEmpty else { continue }
            result.append(.group(group))
            guard !model.isCollapsed(group) else { continue }
            if !marks.isEmpty { result.append(.milestones(group)) }
            if rows.isEmpty || group.sections.isEmpty {
                result += rows.map(TimelineLine.row)
            } else {
                for section in group.sections {
                    result.append(.section(section, group: group.id))
                    result += section.rows.map(TimelineLine.row)
                }
            }
        }
        return result
    }

    var body: some View {
        GeometryReader { proxy in
            let metrics = TimelineMetrics(days: model.days, width: proxy.size.width, calendar: model.calendar)
            let lines = lines
            VStack(spacing: 0) {
                TimelineScale(model: model, metrics: metrics)
                Divider()
                if lines.isEmpty {
                    empty
                } else {
                    ScrollView {
                        rows(lines, metrics)
                    }
                    .overlay(alignment: .top) { preview }
                }
                if layers.showsCapacity {
                    Divider()
                    CapacityStrip(model: model, metrics: metrics) { open(.availability) }
                }
                TimelineLegend(
                    layers: layers, hasBaseline: model.snapshot.baseline != nil,
                    hasCriticalPath: !model.criticalPath.isEmpty)
            }
        }
        // A pinch past a quarter in or out is one zoom step.
        .simultaneousGesture(
            MagnifyGesture().onEnded { value in
                if value.magnification > 1.25 { model.zoom(in: true) }
                if value.magnification < 0.8 { model.zoom(in: false) }
            })
    }

    private var empty: some View {
        ContentUnavailableView {
            Label(L("Nada com data neste recorte"), systemImage: "calendar.day.timeline.left")
        } description: {
            Text(
                model.unscheduled.isEmpty
                    ? L("Tarefas nascem em Atividades e aparecem aqui quando ganham um dia planejado.")
                    : L(
                        "Há tarefas sem data na lista ao lado. Arraste uma para um dia ou escolha as datas pelo menu dela."
                    )
            )
        } actions: {
            if !model.filter.isEmpty { Button(L("Limpar filtros")) { model.clearFilters() } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func rows(_ lines: [TimelineLine], _ metrics: TimelineMetrics) -> some View {
        ZStack(alignment: .topLeading) {
            TimelineGrid(model: model, metrics: metrics)
                .padding(.leading, metrics.titleWidth)
            VStack(spacing: 0) {
                ForEach(lines) { line in
                    switch line {
                    case .group(let group): GroupLine(model: model, group: group, metrics: metrics)
                    case .milestones(let group): MilestoneLine(model: model, group: group, metrics: metrics, open: open)
                    case .section(let section, _): SectionLine(section: section, metrics: metrics)
                    case .row(let row):
                        TaskLine(
                            model: model, row: row, metrics: metrics, drag: $drag, focus: $focusedRow,
                            step: { offset in
                                let ids = lines.compactMap { line -> TaskItem.ID? in
                                    if case .row(let other) = line { other.id } else { nil }
                                }
                                guard let index = ids.firstIndex(of: row.id), ids.indices.contains(index + offset)
                                else { return }
                                focusedRow = ids[index + offset]
                            }, openTask: openTask, open: open)
                    }
                }
            }
            if layers.showsDependencies {
                DependencyLines(lines: lines, metrics: metrics)
                    .padding(.leading, metrics.titleWidth)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        // Dropping an undated task on the chart plans it for that day, as a point.
        .dropDestination(for: String.self) { items, location in
            guard let id = items.first.flatMap(UUID.init(uuidString:)).map({ TaskItem.ID($0) }),
                let day = metrics.day(atX: location.x - metrics.titleWidth)
            else { return false }
            model.requestDates(for: id, start: day, end: nil)
            return true
        }
    }

    /// What the bar being dragged would become, said before the mouse is released.
    @ViewBuilder
    private var preview: some View {
        if let drag, let task = model.task(drag.taskID), let span = Self.span(of: task, after: drag, in: model) {
            let impact = model.impact(of: task.id, start: span.start, end: span.end)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Prévia: {1}", ScheduleText.span(span, in: model))).font(.szMeta.weight(.semibold))
                ForEach(ScheduleText.sentences(impact, for: task, in: model), id: \.self) { sentence in
                    Text(sentence).font(.szMeta)
                }
            }
            .padding(Spacing.s)
            .background(.regularMaterial, in: .rect(cornerRadius: Radius.control))
            .padding(.top, Spacing.xs)
            .allowsHitTesting(false)
        }
    }

    fileprivate static func span(of task: TaskItem, after drag: BarDrag, in model: ScheduleModel) -> PlannedSpan? {
        guard let days = task.plannedDays else { return nil }
        switch drag.mode {
        case .move: return days.shifted(by: drag.days, in: model.calendar)
        case .resize:
            return PlannedSpan(
                start: days.start, end: max(days.end.adding(days: drag.days, in: model.calendar), days.start))
        }
    }
}

// MARK: - Scale, grid and legend

private struct TimelineScale: View {
    let model: ScheduleModel
    let metrics: TimelineMetrics

    var body: some View {
        HStack(spacing: 0) {
            Text(L("Tarefa"))
                .font(.szMeta)
                .foregroundStyle(.szSecondary)
                .padding(.leading, Spacing.l)
                .frame(width: metrics.titleWidth, alignment: .leading)
            ZStack(alignment: .topLeading) {
                ForEach(ticks, id: \.day) { tick in
                    Text(tick.label)
                        .font(.szMeta.monospacedDigit())
                        .fontWeight(tick.day == model.today ? .bold : .regular)
                        .foregroundStyle(tick.day == model.today ? Color.primary : Color.szSecondary)
                        .lineLimit(1)
                        .fixedSize()
                        .offset(x: metrics.x(tick.day) + 3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .clipped()
        }
        .frame(height: 24)
        .accessibilityHidden(true)
    }

    /// Every day at the finest scale, week starts at the middle one, month starts at the widest.
    private var ticks: [(day: Day, label: String)] {
        let calendar = metrics.calendar
        let all: [(day: Day, label: String)] = metrics.days.compactMap { day in
            let date = day.date(in: calendar)
            switch model.layout.timelineScale {
            case .day:
                return (day, date.formatted(.dateTime.weekday(.narrow).day()))
            case .week:
                guard day == day.endOfWeek(in: calendar).adding(days: -6, in: calendar) else { return nil }
                return (day, date.formatted(.dateTime.day().month(.abbreviated)))
            case .month:
                guard calendar.component(.day, from: date) == 1 else { return nil }
                return (day, date.formatted(.dateTime.month(.abbreviated).year(.twoDigits)))
            }
        }
        // Labels that would run into each other are thinned out, never squeezed.
        guard all.count > 1 else { return all }
        let gap = (metrics.x(all[all.count - 1].day) - metrics.x(all[0].day)) / CGFloat(all.count - 1)
        let room: CGFloat = model.layout.timelineScale == .day ? 30 : 70
        let step = max(1, Int((room / max(gap, 1)).rounded(.up)))
        return all.enumerated().filter { $0.offset % step == 0 }.map(\.element)
    }
}

/// Days without availability shaded, and the line of today.
private struct TimelineGrid: View {
    let model: ScheduleModel
    let metrics: TimelineMetrics

    var body: some View {
        let calendar = metrics.calendar
        let availability = model.availability
        let off = metrics.days.map { day in
            availability.isConfigured
                ? availability.grossMinutes(on: day, in: calendar) == 0
                : calendar.isDateInWeekend(day.date(in: calendar))
        }
        let today = metrics.days.firstIndex(of: model.today)
        Canvas { context, size in
            for (index, isOff) in off.enumerated() where isOff {
                let rect = CGRect(
                    x: CGFloat(index) * metrics.dayWidth, y: 0, width: metrics.dayWidth, height: size.height)
                context.fill(Path(rect), with: .color(.primary.opacity(0.04)))
            }
            if let today {
                let x = (CGFloat(today) + 0.5) * metrics.dayWidth
                var line = Path()
                line.move(to: CGPoint(x: x, y: 0))
                line.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(line, with: .style(.tint), lineWidth: 1.5)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct TimelineLegend: View {
    let layers: ScheduleLayers
    let hasBaseline: Bool
    let hasCriticalPath: Bool

    var body: some View {
        FlowLayout(spacing: Spacing.l) {
            item(L("Planejado")) {
                RoundedRectangle(cornerRadius: 3).fill(.tint.opacity(0.4)).frame(width: 22, height: 10)
            }
            item(L("Datas fixas")) {
                RoundedRectangle(cornerRadius: 3).fill(.tint).frame(width: 22, height: 10)
                    .overlay { Image(systemName: "lock.fill").font(.system(size: 7)).foregroundStyle(.white) }
            }
            if layers.showsActual {
                item(L("Realizado")) { Capsule().fill(.primary.opacity(0.6)).frame(width: 22, height: 4) }
            }
            if layers.showsBaseline, hasBaseline {
                item(L("Baseline")) {
                    RoundedRectangle(cornerRadius: 2)
                        .strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                        .frame(width: 22, height: 7)
                }
            }
            if layers.showsDependencies, hasCriticalPath {
                item(L("Caminho crítico")) {
                    RoundedRectangle(cornerRadius: 3).fill(.tint.opacity(0.4)).frame(width: 22, height: 10)
                        .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(.primary, lineWidth: 2) }
                }
            }
            item(L("Dia planejado, sem duração")) {
                Circle().strokeBorder(.tint, lineWidth: 2).frame(width: 9, height: 9)
            }
            item(L("Prazo")) { Image(systemName: "flag.fill").font(.system(size: 9)) }
            item(L("Marco")) { Image(systemName: "diamond.fill").font(.system(size: 9)) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(.szMeta)
        .foregroundStyle(.szSecondary)
        .lineLimit(1)
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.s)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L("Legenda da timeline"))
    }

    private func item(_ title: String, @ViewBuilder mark: () -> some View) -> some View {
        HStack(spacing: Spacing.xs) {
            mark()
            Text(title)
        }
    }
}

// MARK: - Lines

private struct GroupLine: View {
    let model: ScheduleModel
    let group: TimelineGroup
    let metrics: TimelineMetrics

    var body: some View {
        let collapsed = model.isCollapsed(group)
        HStack(spacing: 0) {
            Button {
                model.toggle(group)
            } label: {
                HStack(spacing: Spacing.xs) {
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(collapsed ? 0 : 90))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.szSecondary)
                    Text(group.project?.name ?? L("Sem projeto")).font(.szBody.weight(.semibold)).lineLimit(1)
                    Text(group.rows.count, format: .number).font(.szMeta.monospacedDigit()).foregroundStyle(
                        .szSecondary)
                    Spacer(minLength: 0)
                }
                .padding(.leading, Spacing.l)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .frame(width: metrics.titleWidth, alignment: .leading)
            .accessibilityLabel(L("{1}, {2} tarefas", group.project?.name ?? L("Sem projeto"), group.rows.count))
            .accessibilityValue(collapsed ? "recolhido" : "expandido")
            .accessibilityIdentifier("timeline-group-\(group.id)")
            ZStack(alignment: .leading) {
                // The stretch of time the group's planned work covers.
                if let extent {
                    Capsule().fill(.secondary.opacity(0.35))
                        .frame(width: max(metrics.width(extent), 3), height: 3)
                        .offset(x: metrics.x(extent.start))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
            .accessibilityHidden(true)
        }
        .frame(height: TimelineChart.groupHeight)
        .background(.quaternary.opacity(0.35))
        .motion(Motion.content, value: collapsed)
    }

    private var extent: PlannedSpan? {
        let spans = group.rows.compactMap { $0.planned ?? $0.plannedPoint.map { PlannedSpan(start: $0, end: $0) } }
        guard let start = spans.map(\.start).min(), let end = spans.map(\.end).max() else { return nil }
        return PlannedSpan(start: start, end: end)
    }
}

/// The deliverable a run of rows belongs to, under its project.
private struct SectionLine: View {
    let section: TimelineSection
    let metrics: TimelineMetrics

    var body: some View {
        let title = section.deliverable?.title ?? L("Sem entregável")
        HStack(spacing: Spacing.xs) {
            Image(systemName: section.deliverable == nil ? "tray" : "shippingbox")
                .accessibilityHidden(true)
            Text(title).lineLimit(1)
            Text(section.rows.count, format: .number).monospacedDigit()
        }
        .font(.szMeta.weight(.medium))
        .foregroundStyle(.szSecondary)
        .padding(.leading, Spacing.xl)
        .frame(width: metrics.titleWidth, height: TimelineChart.sectionHeight, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            L(
                "{1}, {2} tarefas", section.deliverable.map { L("Entregável {1}", $0.title) } ?? title,
                section.rows.count)
        )
        .accessibilityAddTraits(.isHeader)
    }
}

private struct MilestoneLine: View {
    let model: ScheduleModel
    let group: TimelineGroup
    let metrics: TimelineMetrics
    let open: (ScheduleSheet) -> Void

    var body: some View {
        HStack(spacing: 0) {
            Text(L("Marcos"))
                .font(.szMeta)
                .foregroundStyle(.szSecondary)
                .padding(.leading, Spacing.xl + Spacing.s)
                .frame(width: metrics.titleWidth, alignment: .leading)
            ZStack(alignment: .leading) {
                ForEach(group.milestones) { milestone in
                    // Past the middle of the period the title goes before the mark, so it is not cut by the edge.
                    let middle = metrics.x(milestone.day) + metrics.dayWidth / 2
                    let leads = metrics.offset(of: milestone.day) * 2 > metrics.days.count
                    Button {
                        open(.milestone(milestone, isNew: false))
                    } label: {
                        HStack(spacing: 3) {
                            if leads { Text(milestone.title).lineLimit(1) }
                            Image(systemName: milestone.isFixed ? "diamond.fill" : "diamond")
                            if !leads { Text(milestone.title).lineLimit(1) }
                        }
                        .font(.szMeta.weight(.medium))
                        .fixedSize()
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("timeline-milestone")
                    .frame(width: leads ? max(middle + 6, 0) : nil, alignment: .trailing)
                    .offset(x: leads ? 0 : middle - 6)
                    .help(
                        milestone.isFixed
                            ? L("Marco com data fixa. Clique para editar.") : L("Marco. Clique para editar.")
                    )
                    .accessibilityLabel(
                        L(
                            "Marco {1}, {2}{3}", milestone.title, ScheduleText.day(model.date(of: milestone.day)),
                            milestone.isFixed ? L(", data fixa") : "")
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
        }
        .frame(height: TimelineChart.rowHeight)
    }
}

private struct TaskLine: View {
    let model: ScheduleModel
    let row: TimelineRow
    let metrics: TimelineMetrics
    @Binding var drag: BarDrag?
    var focus: FocusState<TaskItem.ID?>.Binding
    /// Moves the focus to the row above or below.
    let step: (Int) -> Void
    let openTask: (TaskItem.ID) -> Void
    let open: (ScheduleSheet) -> Void

    private var task: TaskItem { row.task }
    private var layers: ScheduleLayers { model.layout.layers }
    private var isDragging: Bool { drag?.taskID == task.id }
    private var isCritical: Bool { layers.showsDependencies && model.criticalPath.contains(task.id) }

    var body: some View {
        HStack(spacing: 0) {
            title
            chart
        }
        .frame(height: TimelineChart.rowHeight)
        .contextMenu { actions }
        // The keyboard path of dragging: arrows move the plan a day, with Shift they move its end,
        // up and down change row, Return opens the task.
        .focusable(interactions: .edit)
        .focused(focus, equals: task.id)
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            let days = press.key == .leftArrow ? -1 : 1
            if press.modifiers.contains(.shift) {
                model.extend(task.id, byDays: days)
            } else {
                model.shift(task.id, byDays: days)
            }
            return .handled
        }
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
            step(press.key == .upArrow ? -1 : 1)
            return .handled
        }
        .onKeyPress(.return) {
            openTask(task.id)
            return .handled
        }
    }

    private var title: some View {
        Button {
            openTask(task.id)
        } label: {
            HStack(spacing: Spacing.s) {
                TaskNumber(number: task.number)
                Text(task.title)
                    .font(.szBody)
                    .lineLimit(1)
                    .strikethrough(row.status == .finished, color: .secondary)
                Spacer(minLength: 0)
                if task.isBlocked { Image(systemName: "hand.raised").foregroundStyle(.orange) }
                if row.hasDependencyConflict { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange) }
            }
            .padding(.leading, Spacing.xl + Spacing.s)
            .padding(.trailing, Spacing.s)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .frame(width: metrics.titleWidth, alignment: .leading)
        .help(L("Abrir detalhes"))
        // Name in the label, dates and state in the value: the same split VoiceOver expects of a control.
        .accessibilityLabel(L("Tarefa {1}, {2}", task.number, task.title))
        .accessibilityValue(summary)
        .accessibilityIdentifier("timeline-row-\(task.number)")
        .accessibilityActions { actions }
    }

    private var chart: some View {
        ZStack(alignment: .topLeading) {
            if layers.showsBaseline, let baseline = row.baseline {
                RoundedRectangle(cornerRadius: 2)
                    .strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                    .frame(width: max(metrics.width(baseline), 3), height: 7)
                    .offset(x: metrics.x(baseline.start), y: 26)
            }
            if layers.showsActual, let actual = row.actual {
                Capsule().fill(.primary.opacity(0.6))
                    .frame(width: max(metrics.width(actual), 3), height: 4)
                    .offset(x: metrics.x(actual.start), y: 21)
            }
            if let planned = shown {
                bar(planned)
            } else if let point = row.plannedPoint {
                Circle().strokeBorder(.tint, lineWidth: 2)
                    .frame(width: 11, height: 11)
                    .offset(x: metrics.x(point) + metrics.dayWidth / 2 - 5.5, y: 6)
            }
            if let due = task.dueDate {
                Image(systemName: "flag.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(row.isLate ? AnyShapeStyle(.red) : AnyShapeStyle(Color.szSecondary))
                    .offset(x: metrics.x(due) + max(metrics.dayWidth - 11, 0), y: 1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        .accessibilityHidden(true)
    }

    /// The saved plan, or where the drag would put it.
    private var shown: PlannedSpan? {
        guard let planned = row.planned else { return nil }
        guard let drag, drag.taskID == task.id else { return planned }
        return TimelineChart.span(of: task, after: drag, in: model) ?? planned
    }

    private func bar(_ span: PlannedSpan) -> some View {
        let width = max(metrics.width(span), 6)
        return RoundedRectangle(cornerRadius: 4)
            .fill(.tint.opacity(task.isPlanFixed ? 1 : 0.4))
            .overlay {
                // A proposal being dragged is outlined, so it is not read as the saved plan.
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(
                        .tint, style: StrokeStyle(lineWidth: isDragging ? 2 : 1, dash: isDragging ? [4, 3] : []))
            }
            .overlay {
                // Told apart by a heavier outline, not by color alone.
                if isCritical { RoundedRectangle(cornerRadius: 4).strokeBorder(.primary, lineWidth: 2) }
            }
            .overlay(alignment: .leading) {
                if task.isPlanFixed, width >= 18 {
                    Image(systemName: "lock.fill").font(.system(size: 8)).foregroundStyle(.white).padding(.leading, 4)
                }
            }
            .overlay(alignment: .trailing) { handle }
            .frame(width: width, height: 15)
            .offset(x: metrics.x(span.start), y: 4)
            .pointerStyle(.grabIdle)
            .gesture(dragGesture(.move))
            .motion(Motion.manipulation, value: row.planned)
    }

    /// Trailing edge: drag to change the end only.
    private var handle: some View {
        Color.clear
            .frame(width: 8)
            .contentShape(.rect)
            .pointerStyle(.frameResize(position: .trailing))
            .gesture(dragGesture(.resize))
    }

    private func dragGesture(_ mode: BarDrag.Mode) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                drag = BarDrag(taskID: task.id, mode: mode, days: metrics.days(for: value.translation.width))
            }
            .onEnded { _ in
                defer { drag = nil }
                guard let drag, drag.days != 0, let span = TimelineChart.span(of: task, after: drag, in: model) else {
                    return
                }
                model.requestDates(for: task.id, start: span.start, end: span.end)
            }
    }

    /// The same moves as dragging, for keyboard, menu and VoiceOver.
    @ViewBuilder
    private var actions: some View {
        Button(L("Abrir detalhes")) { openTask(task.id) }
        Button(L("Editar datas…")) { open(.dates(task.id)) }
        if task.plannedDate != nil {
            Divider()
            Button(L("Adiar 1 dia")) { model.shift(task.id, byDays: 1) }
            Button(L("Antecipar 1 dia")) { model.shift(task.id, byDays: -1) }
            Button(L("Estender 1 dia")) { model.extend(task.id, byDays: 1) }
            if row.planned.map({ $0.start < $0.end }) == true {
                Button(L("Encurtar 1 dia")) { model.extend(task.id, byDays: -1) }
            }
            Divider()
            Button(L("Reservar bloco de execução…")) {
                open(
                    .block(
                        model.draftBlock(.execution, on: task.plannedDate ?? model.today, taskID: task.id), isNew: true)
                )
            }
            Button(L("Tirar do cronograma")) { model.requestDates(for: task.id, start: nil, end: nil) }
        }
    }

    /// Everything the bar shows besides the name, in words.
    private var summary: String {
        var parts: [String] = []
        if let planned = row.planned {
            parts.append(
                L(
                    "planejada de {1}{2}", ScheduleText.span(planned, in: model),
                    task.isPlanFixed ? L(", datas fixas") : ""))
        } else if let point = row.plannedPoint {
            parts.append(L("planejada para {1}, sem duração definida", ScheduleText.day(model.date(of: point))))
        }
        if let actual = row.actual { parts.append(L("realizado de {1}", ScheduleText.span(actual, in: model))) }
        if let baseline = row.baseline { parts.append(L("baseline de {1}", ScheduleText.span(baseline, in: model))) }
        if let due = task.dueDate {
            parts.append(
                L(
                    "prazo {1}{2}", ScheduleText.day(model.date(of: due)),
                    row.isLate ? L(", o plano passa do prazo") : ""))
        }
        if task.isBlocked { parts.append(L("bloqueada")) }
        if isCritical { parts.append(L("no caminho crítico")) }
        if row.hasDependencyConflict { parts.append(L("começa antes do fim de uma tarefa de que depende")) }
        return parts.joined(separator: "; ")
    }
}

/// Lines from the end of a task to the start of the tasks that wait for it.
private struct DependencyLines: View {
    let lines: [TimelineLine]
    let metrics: TimelineMetrics

    var body: some View {
        // The vertical middle of each visible task row, from the fixed heights of the lines above it.
        var middles: [TaskItem.ID: CGFloat] = [:]
        var rows: [TimelineRow] = []
        var y: CGFloat = 0
        for line in lines {
            switch line {
            case .group: y += TimelineChart.groupHeight
            case .milestones: y += TimelineChart.rowHeight
            case .section: y += TimelineChart.sectionHeight
            case .row(let row):
                middles[row.id] = y + 11
                rows.append(row)
                y += TimelineChart.rowHeight
            }
        }
        let spans = Dictionary(
            uniqueKeysWithValues: rows.compactMap { row in row.task.plannedDays.map { (row.id, $0) } })
        return Canvas { context, _ in
            for row in rows {
                guard let to = spans[row.id], let toY = middles[row.id] else { continue }
                for other in row.predecessors {
                    guard let from = spans[other], let fromY = middles[other] else { continue }
                    let startX = metrics.x(from.end) + metrics.dayWidth
                    let endX = metrics.x(to.start)
                    var path = Path()
                    path.move(to: CGPoint(x: startX, y: fromY))
                    path.addLine(to: CGPoint(x: startX + 5, y: fromY))
                    path.addLine(to: CGPoint(x: startX + 5, y: toY))
                    path.addLine(to: CGPoint(x: endX, y: toY))
                    // Dashed when the order is broken; the row also says it with an icon and in words.
                    let broken = from.end >= to.start
                    context.stroke(
                        path, with: .color(.secondary),
                        style: StrokeStyle(lineWidth: 1, lineJoin: .round, dash: broken ? [3, 3] : []))
                }
            }
        }
        .frame(height: y)
    }
}

// MARK: - Capacity

/// Per day at the finest scale, per week otherwise. Says so when no availability was entered.
struct CapacityStrip: View {
    let model: ScheduleModel
    let metrics: TimelineMetrics
    let configure: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                Text(L("Capacidade")).font(.szMeta.weight(.semibold))
                Text(
                    model.layout.timelineScale == .day
                        ? L("por dia, todos os projetos") : L("por semana, todos os projetos")
                )
                .font(.system(size: 10))
                .foregroundStyle(.szSecondary)
            }
            .padding(.leading, Spacing.l)
            .frame(width: metrics.titleWidth, alignment: .leading)
            if model.availability.isConfigured {
                cells
            } else {
                HStack(spacing: Spacing.s) {
                    Text(L("Disponibilidade não informada, então não há capacidade para comparar."))
                        .font(.szMeta)
                        .foregroundStyle(.szSecondary)
                    Button(L("Informar…"), action: configure).controlSize(.small)
                    Spacer(minLength: 0)
                }
            }
        }
        .frame(height: 46)
    }

    private var cells: some View {
        HStack(spacing: 0) {
            if model.layout.timelineScale == .day {
                ForEach(model.loads) { load in
                    CapacityCell(
                        planned: load.plannedMinutes, net: load.netMinutes, unknown: load.unknownEffortTasks,
                        description: "\(ScheduleText.day(model.date(of: load.day))): \(ScheduleText.load(load))"
                    )
                    .frame(width: metrics.dayWidth)
                }
            } else {
                ForEach(model.weekLoads, id: \.days.first?.day) { week in
                    CapacityCell(
                        planned: week.plannedMinutes, net: week.netMinutes, unknown: week.unknownEffortTasks,
                        description: describe(week)
                    )
                    .frame(width: metrics.dayWidth * CGFloat(week.days.count))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
    }

    /// A week with room can still hold a day over capacity, and the sentence says which.
    private func describe(_ week: WeekLoad) -> String {
        guard let first = week.days.first else { return "" }
        var text = L("Semana de {1}: ", ScheduleText.day(model.date(of: first.day)))
        text +=
            L(
                "{1} planejadas de {2} livres", ScheduleText.duration(week.plannedMinutes),
                ScheduleText.duration(max(week.netMinutes, 0)))
        if !week.overloadedDays.isEmpty {
            let days = week.overloadedDays.map { ScheduleText.day(model.date(of: $0)) }.joined(separator: ", ")
            text += L(". Dias acima da capacidade: {1}", days)
        }
        if week.unknownEffortTasks > 0 { text += L(". Há tarefas sem estimativa") }
        return text
    }
}
