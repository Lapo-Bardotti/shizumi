import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

extension ScheduleModel {
    /// Entries of a day with the hidden layers removed. Nothing is deleted; it is only not drawn.
    func visibleEntries(on day: Day) -> [CalendarEntry] {
        let layers = layout.layers
        return (entries[day] ?? []).filter { entry in
            switch entry.kind {
            case .planned, .deadline: layers.showsTasks
            case .milestone: layers.showsMilestones
            case .block(let block): block.kind == .execution ? layers.showsTasks : layers.showsCommitments
            }
        }
    }

    /// Opens the day in the day scale of the calendar.
    func open(day: Day) {
        anchor = day
        layout.calendarScale = .day
    }

    /// Plans a dragged task on `day`, as a point.
    func drop(_ items: [String], on day: Day) -> Bool {
        guard let id = items.first.flatMap(UUID.init(uuidString:)).map({ TaskItem.ID($0) }) else { return false }
        requestDates(for: id, start: day, end: nil)
        return true
    }
}

/// One calendar item: an icon for its kind, the title, and the kind in words for assistive technology.
private struct EntryChip: View {
    let model: ScheduleModel
    let entry: CalendarEntry
    let openTask: (TaskItem.ID) -> Void
    let open: (ScheduleSheet) -> Void
    var showsTime = false

    var body: some View {
        Button(action: activate) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Image(systemName: entry.systemImage)
                        .font(.system(size: 9))
                        .foregroundStyle(tint)
                    if isColliding {
                        Image(systemName: "exclamationmark.triangle").font(.system(size: 9)).foregroundStyle(.orange)
                    }
                    if showsTime, let time {
                        ViewThatFits(in: .horizontal) {
                            Text(time)
                            Text(time.prefix(5))
                            // Too narrow even for the start: the position on the grid already says it.
                            Color.clear.frame(width: 0, height: 0)
                        }
                        .lineLimit(1)
                        .foregroundStyle(.szSecondary)
                    } else {
                        title
                    }
                    Spacer(minLength: 0)
                }
                if showsTime { title }
            }
            .font(.szMeta)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, maxHeight: showsTime ? .infinity : nil, alignment: .topLeading)
            .background(fill, in: .rect(cornerRadius: 4))
            .overlay {
                // Reserved time is filled; planned days and deadlines are outlined: not the same thing.
                if !isBlock {
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(.separator, style: StrokeStyle(lineWidth: 1, dash: isDeadline ? [3, 2] : []))
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier(entry.id)
    }

    private var title: some View {
        Text(entry.title.isEmpty ? entry.kindTitle : entry.title).lineLimit(showsTime ? 2 : 1)
    }

    private var isBlock: Bool { if case .block = entry.kind { true } else { false } }
    private var isDeadline: Bool { if case .deadline = entry.kind { true } else { false } }

    private var isColliding: Bool {
        if case .block(let block) = entry.kind { model.collisions.contains(block.id) } else { false }
    }

    private var tint: AnyShapeStyle {
        switch entry.kind {
        case .block(let block) where block.kind == .execution: AnyShapeStyle(.tint)
        case .deadline: AnyShapeStyle(.red)
        default: AnyShapeStyle(Color.szSecondary)
        }
    }

    private var fill: AnyShapeStyle {
        guard case .block(let block) = entry.kind else { return AnyShapeStyle(.clear) }
        return block.kind == .execution ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.quaternary)
    }

    private var time: String? {
        guard let minutes = entry.minutes else { return nil }
        func clock(_ value: Int) -> String { String(format: "%02d:%02d", value / 60 % 24, value % 60) }
        return L("{1} a {2}", clock(minutes.lowerBound), clock(minutes.upperBound))
    }

    private var label: String {
        var parts = [entry.kindTitle, entry.title].filter { !$0.isEmpty }
        if let time { parts.append(time) }
        if isColliding { parts.append(L("no mesmo horário de outro bloco")) }
        return parts.joined(separator: ", ")
    }

    private func activate() {
        switch entry.kind {
        case .block(let block): open(.block(block, isNew: false))
        case .milestone(let milestone): open(.milestone(milestone, isNew: false))
        case .deadline(let task), .planned(let task): openTask(task.id)
        }
    }
}

/// Day number, with today said in words and marked by shape, not by colour alone.
private struct DayNumber: View {
    let model: ScheduleModel
    let day: Day
    var style: Date.FormatStyle = .dateTime.day()

    var body: some View {
        let isToday = day == model.today
        Text(model.date(of: day), format: style)
            .font(.szMeta.monospacedDigit().weight(isToday ? .bold : .regular))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background { if isToday { Capsule().strokeBorder(.tint, lineWidth: 1.5) } }
            .accessibilityLabel(
                model.date(of: day).formatted(.dateTime.weekday(.wide).day().month(.wide))
                    + (isToday ? L(", hoje") : ""))
    }
}

private struct DayMenu: View {
    let model: ScheduleModel
    let day: Day
    let open: (ScheduleSheet) -> Void

    var body: some View {
        Button(L("Novo compromisso neste dia…")) { open(.block(model.draftBlock(.commitment, on: day), isNew: true)) }
        Button(L("Novo marco neste dia…")) { open(.milestone(model.draftMilestone(on: day), isNew: true)) }
        if model.scale != .day { Button(L("Abrir o dia")) { model.open(day: day) } }
    }
}

// MARK: - Month

/// Whole weeks of the month. Each cell lists what the day holds; the rest is one click away.
struct MonthGrid: View {
    let model: ScheduleModel
    let openTask: (TaskItem.ID) -> Void
    let open: (ScheduleSheet) -> Void

    private static let visibleEntries = 3

    var body: some View {
        let weeks = stride(from: 0, to: model.days.count, by: 7).map {
            Array(model.days[$0..<min($0 + 7, model.days.count)])
        }
        let month = model.calendar.component(.month, from: model.date(of: model.anchor))
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(weeks.first ?? [], id: \.self) { day in
                    Text(model.date(of: day), format: .dateTime.weekday(.abbreviated))
                        .font(.szMeta)
                        .foregroundStyle(.szSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Spacing.s)
                }
            }
            .padding(.vertical, Spacing.xs)
            .accessibilityHidden(true)
            Divider()
            VStack(spacing: 0) {
                ForEach(weeks, id: \.first) { week in
                    HStack(spacing: 0) {
                        ForEach(week, id: \.self) { day in
                            cell(day, isOutside: model.calendar.component(.month, from: model.date(of: day)) != month)
                            Divider()
                        }
                    }
                    .frame(maxHeight: .infinity)
                    Divider()
                }
            }
        }
    }

    private func cell(_ day: Day, isOutside: Bool) -> some View {
        let entries = model.visibleEntries(on: day)
        let load = model.layout.layers.showsCapacity ? model.loads.first { $0.day == day } : nil
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: Spacing.xs) {
                DayNumber(model: model, day: day)
                Spacer(minLength: 0)
                if let load, load.isOverloaded {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                        .help(ScheduleText.load(load))
                        .accessibilityLabel(L("Acima da capacidade: {1}", ScheduleText.load(load)))
                }
            }
            ForEach(entries.prefix(Self.visibleEntries)) { entry in
                EntryChip(model: model, entry: entry, openTask: openTask, open: open)
            }
            if entries.count > Self.visibleEntries {
                Button {
                    model.open(day: day)
                } label: {
                    Text(verbatim: L("mais {1}", entries.count - Self.visibleEntries))
                        .font(.szMeta)
                        .foregroundStyle(.szSecondary)
                }
                .buttonStyle(.plain)
                .help(L("Abrir o dia para ver tudo"))
            }
            Spacer(minLength: 0)
        }
        .padding(Spacing.xs)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Dimmed, but its text still measures above 4.5:1.
        .opacity(isOutside ? 0.7 : 1)
        .background(isOutside ? AnyShapeStyle(.quaternary.opacity(0.25)) : AnyShapeStyle(.clear))
        .contentShape(.rect)
        .contextMenu { DayMenu(model: model, day: day, open: open) }
        .dropDestination(for: String.self) { items, _ in model.drop(items, on: day) }
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Day and week

/// A red line at the current time on today's column. Redrawn once a minute, only while on screen.
private struct NowLine: View {
    let model: ScheduleModel
    let hourHeight: CGFloat

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { _ in
            let minute = model.minuteOfDay
            HStack(spacing: 0) {
                Circle().fill(.red).frame(width: 7, height: 7)
                Rectangle().fill(.red).frame(height: 1.5)
            }
            .offset(x: -3.5, y: CGFloat(minute) / 60 * hourHeight - 3.5)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel(L("Agora, {1}", TimeGridLayout.clock(minute)))
            .accessibilityIdentifier("now-line")
        }
    }
}

/// A timed entry placed side by side with the ones it overlaps.
private struct PlacedEntry: Identifiable {
    let entry: CalendarEntry
    let lane: Int
    let lanes: Int
    var id: String { entry.id }
}

enum TimeGridLayout {
    /// Step of the hour grid when a block is dragged or a range is selected.
    static let step = 15

    /// Minutes from midnight at a height of the grid, on the step, inside the day.
    static func minute(atY y: CGFloat, hourHeight: CGFloat) -> Int {
        let minutes = Int((Double(y / hourHeight) * 60 / Double(step)).rounded()) * step
        return min(max(minutes, 0), 24 * 60)
    }

    /// The minutes between two heights, never shorter than one step and never past midnight.
    static func range(from start: CGFloat, to end: CGFloat, hourHeight: CGFloat) -> Range<Int> {
        let lower = min(minute(atY: min(start, end), hourHeight: hourHeight), 24 * 60 - step)
        return lower..<max(minute(atY: max(start, end), hourHeight: hourHeight), lower + step)
    }

    /// A vertical drag in minutes, on the step.
    static func minutes(for translation: CGFloat, hourHeight: CGFloat) -> Int {
        Int((Double(translation / hourHeight) * 60 / Double(step)).rounded()) * step
    }

    static func clock(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60 % 24, minutes % 60)
    }

    /// Greedy lanes: an entry takes the first lane free at its start; a run of overlapping entries shares the width.
    static func lanes(for ranges: [Range<Int>]) -> [(lane: Int, lanes: Int)] {
        var result = Array(repeating: (lane: 0, lanes: 1), count: ranges.count)
        var ends: [Int] = []
        var cluster: [Int] = []
        var clusterEnd = Int.min
        func close() {
            for index in cluster { result[index].lanes = ends.count }
        }
        for index in ranges.indices.sorted(by: { ranges[$0].lowerBound < ranges[$1].lowerBound }) {
            let range = ranges[index]
            if range.lowerBound >= clusterEnd {
                close()
                cluster = []
                ends = []
            }
            let lane = ends.firstIndex { $0 <= range.lowerBound } ?? ends.count
            if lane == ends.count { ends.append(range.upperBound) } else { ends[lane] = range.upperBound }
            result[index].lane = lane
            cluster.append(index)
            clusterEnd = max(clusterEnd, range.upperBound)
        }
        close()
        return result
    }
}

/// Day or week with hours: reserved blocks at their time, everything without a time above them.
struct TimeGrid: View {
    let model: ScheduleModel
    let openTask: (TaskItem.ID) -> Void
    let open: (ScheduleSheet) -> Void
    /// The range being selected on one day, as heights on its column.
    @State private var selection: (day: Day, start: CGFloat, end: CGFloat)?
    /// The block being dragged and how far, in days and minutes. Saved only when the mouse is released.
    @State private var moving: (id: TimeBlock.ID, days: Int, minutes: Int)?

    private static let gutter: CGFloat = 52
    private static let hourHeight: CGFloat = 44

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    HStack(alignment: .top, spacing: 0) {
                        hours
                        ForEach(model.days, id: \.self) { day in
                            Divider()
                            column(day)
                        }
                    }
                }
                // Opens on the working morning instead of midnight.
                .onAppear { proxy.scrollTo(7, anchor: .top) }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 0) {
            Text(L("Dia inteiro"))
                .font(.system(size: 10))
                .foregroundStyle(.szSecondary)
                .frame(width: Self.gutter, alignment: .trailing)
                .padding(.top, 24)
            ForEach(model.days, id: \.self) { day in
                Divider()
                VStack(alignment: .leading, spacing: 2) {
                    DayNumber(model: model, day: day, style: .dateTime.weekday(.abbreviated).day())
                    ForEach(model.visibleEntries(on: day).filter { !$0.isTimed }) { entry in
                        EntryChip(model: model, entry: entry, openTask: openTask, open: open)
                    }
                    if model.layout.layers.showsCapacity { capacity(day) }
                }
                .padding(Spacing.xs)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .contentShape(.rect)
                .contextMenu { DayMenu(model: model, day: day, open: open) }
                .dropDestination(for: String.self) { items, _ in model.drop(items, on: day) }
                .accessibilityElement(children: .contain)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func capacity(_ day: Day) -> some View {
        if !model.availability.isConfigured {
            if day == model.days.first {
                Button(L("Informar disponibilidade…")) { open(.availability) }
                    .buttonStyle(.link)
                    .font(.szMeta)
                    .help(L("Sem disponibilidade informada não há capacidade para comparar"))
            }
        } else if let load = model.loads.first(where: { $0.day == day }) {
            CapacityCell(
                planned: load.plannedMinutes, net: load.netMinutes, unknown: load.unknownEffortTasks,
                description: "\(ScheduleText.day(model.date(of: day))): \(ScheduleText.load(load))")
        }
    }

    private var hours: some View {
        VStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { hour in
                Text(verbatim: String(format: "%02d:00", hour))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.szSecondary)
                    .frame(width: Self.gutter - Spacing.xs, height: Self.hourHeight, alignment: .topTrailing)
                    .id(hour)
            }
        }
        .frame(width: Self.gutter)
        .accessibilityHidden(true)
    }

    /// A timed block this calendar may move. Blocks written by a calendar sync are moved at their source.
    private func movable(_ entry: CalendarEntry) -> TimeBlock? {
        guard case .block(let block) = entry.kind, !block.isAllDay, !block.isSynced else { return nil }
        return block
    }

    private func column(_ day: Day) -> some View {
        let timed = model.visibleEntries(on: day).filter(\.isTimed)
        let lanes = TimeGridLayout.lanes(for: timed.compactMap(\.minutes))
        let placed = zip(timed, lanes).map { PlacedEntry(entry: $0, lane: $1.lane, lanes: $1.lanes) }
        return GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    ForEach(0..<24, id: \.self) { _ in
                        Divider().frame(height: Self.hourHeight, alignment: .top)
                    }
                }
                .accessibilityHidden(true)
                // Dragging over free time selects a range and opens the form for a new commitment.
                Color.clear
                    .contentShape(.rect)
                    .gesture(
                        DragGesture(minimumDistance: 4)
                            .onChanged { selection = (day, $0.startLocation.y, $0.location.y) }
                            .onEnded { value in
                                selection = nil
                                let minutes = TimeGridLayout.range(
                                    from: value.startLocation.y, to: value.location.y, hourHeight: Self.hourHeight)
                                open(.block(model.draftBlock(.commitment, on: day, minutes: minutes), isNew: true))
                            })
                if let selection, selection.day == day {
                    let minutes = TimeGridLayout.range(
                        from: selection.start, to: selection.end, hourHeight: Self.hourHeight)
                    Text(
                        L(
                            "{1} a {2}", TimeGridLayout.clock(minutes.lowerBound),
                            TimeGridLayout.clock(minutes.upperBound))
                    )
                    .font(.szMeta.monospacedDigit())
                    .padding(4)
                    .frame(
                        width: proxy.size.width - 2,
                        height: CGFloat(minutes.count) / 60 * Self.hourHeight, alignment: .topLeading
                    )
                    .background(.tint.opacity(0.18), in: .rect(cornerRadius: 4))
                    .offset(x: 1, y: CGFloat(minutes.lowerBound) / 60 * Self.hourHeight)
                    .allowsHitTesting(false)
                }
                ForEach(placed) { item in
                    if let minutes = item.entry.minutes {
                        let width = (proxy.size.width - 2) / CGFloat(item.lanes)
                        let block = movable(item.entry)
                        let shift = block.flatMap { block in moving?.id == block.id ? moving : nil }
                        EntryChip(model: model, entry: item.entry, openTask: openTask, open: open, showsTime: true)
                            .frame(
                                width: max(width - 2, 8),
                                height: max(CGFloat(minutes.count) / 60 * Self.hourHeight - 2, 18)
                            )
                            .overlay(alignment: .bottomTrailing) {
                                if let shift {
                                    let start = minutes.lowerBound + shift.minutes
                                    Text(L("Prévia: {1}", TimeGridLayout.clock(start + 24 * 60)))
                                        .font(.szMeta.monospacedDigit())
                                        .padding(.horizontal, 4)
                                        .background(.regularMaterial, in: .capsule)
                                }
                            }
                            .offset(
                                x: 1 + CGFloat(item.lane) * width + CGFloat(shift?.days ?? 0) * proxy.size.width,
                                y: CGFloat(minutes.lowerBound + (shift?.minutes ?? 0)) / 60 * Self.hourHeight + 1
                            )
                            .zIndex(shift == nil ? 0 : 1)
                            .gesture(
                                DragGesture(minimumDistance: 4)
                                    .onChanged { value in
                                        guard let block else { return }
                                        moving = (
                                            block.id, Int((value.translation.width / proxy.size.width).rounded()),
                                            TimeGridLayout.minutes(
                                                for: value.translation.height, hourHeight: Self.hourHeight)
                                        )
                                    }
                                    .onEnded { _ in
                                        guard let moving else { return }
                                        self.moving = nil
                                        model.move(moving.id, byDays: moving.days, minutes: moving.minutes)
                                    },
                                including: block == nil ? .subviews : .all)
                    }
                }
                if day == model.today {
                    NowLine(model: model, hourHeight: Self.hourHeight)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.hourHeight * 24)
        .background(day == model.today ? AnyShapeStyle(.tint.opacity(0.04)) : AnyShapeStyle(.clear))
        .contextMenu { DayMenu(model: model, day: day, open: open) }
        .dropDestination(for: String.self) { items, _ in model.drop(items, on: day) }
    }
}
