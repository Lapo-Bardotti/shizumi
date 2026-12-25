import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// Tasks as cards in lanes. Lanes are real columns, or stages when several workflows are in view.
struct BoardView: View {
    let model: ActivitiesModel
    @State private var deleting: Set<TaskItem.ID> = []

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: Spacing.m) {
                ForEach(model.lanes) { lane in
                    LaneView(model: model, lane: lane) { deleting = [$0] }
                }
            }
            .padding(Spacing.l)
        }
        .confirmationDialog(L("Excluir esta tarefa?"), isPresented: .constant(!deleting.isEmpty)) {
            Button(L("Excluir"), role: .destructive) {
                model.delete(Array(deleting))
                deleting = []
            }
            Button(L("Cancelar"), role: .cancel) { deleting = [] }
        } message: {
            Text(L("Dá para desfazer com ⌘Z enquanto o app estiver aberto."))
        }
    }
}

private struct LaneView: View {
    let model: ActivitiesModel
    let lane: BoardLane
    let onDelete: (TaskItem.ID) -> Void
    @State private var isTargeted = false
    @Environment(\.palette) private var palette

    private var isCollapsed: Bool { model.collapsedLanes.contains(lane.id) }

    var body: some View {
        Group {
            if isCollapsed { folded } else { open }
        }
        .padding(Spacing.s)
        .frame(maxHeight: .infinity, alignment: .top)
        // Soft lanes: a stone-coloured bed under the cards, no border.
        .background(
            isTargeted ? AnyShapeStyle(palette.sidebarSelected) : AnyShapeStyle(palette.lane),
            in: .rect(cornerRadius: Radius.panel)
        )
        .dropDestination(for: String.self) { items, _ in
            drop(items, before: nil)
        } isTargeted: {
            isTargeted = $0
        }
        .motion(Motion.feedback, value: isTargeted)
        .motion(Motion.content, value: lane.rows.map(\.id))
        .motion(Motion.content, value: isCollapsed)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("{1}, {2} tarefas{3}", lane.title, lane.rows.count, isCollapsed ? L(", recolhida") : ""))
        .accessibilityIdentifier("lane-\(lane.title)")
    }

    /// A narrow strip with the name and the count. Cards dropped on it still land in the lane.
    private var folded: some View {
        Button {
            model.toggleCollapsed(lane)
        } label: {
            VStack(spacing: Spacing.s) {
                Image(systemName: icon).foregroundStyle(tint)
                Text(lane.rows.count, format: .number).font(.szMeta.monospacedDigit())
                Text(lane.title)
                    .font(.szBody.weight(.semibold))
                    .fixedSize()
                    .rotationEffect(.degrees(90))
                    .frame(width: 24, height: 160)
            }
            .frame(width: 32)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(L("Expandir {1}", lane.title))
        .accessibilityLabel(L("Expandir {1}", lane.title))
        .accessibilityIdentifier("lane-expand-\(lane.title)")
    }

    private var open: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            header
            ScrollView {
                LazyVStack(spacing: Spacing.s) {
                    ForEach(lane.rows) { row in
                        CardView(model: model, row: row, lane: lane, onDelete: onDelete)
                            .draggable(row.id.description)
                            // Dropping on a card puts the dragged one just before it.
                            .dropDestination(for: String.self) { items, _ in
                                drop(items, before: row.id)
                            }
                    }
                }
                .padding(.bottom, Spacing.xl)
            }
        }
        .frame(width: 272)
    }

    private var header: some View {
        HStack(spacing: Spacing.s) {
            Label {
                Text(lane.title).font(.szBody.weight(.semibold))
            } icon: {
                Image(systemName: icon).foregroundStyle(tint)
            }
            Spacer()
            if let limit = lane.wipLimit {
                // The limit is a word and a number; orange on the icon only reinforces "over the limit".
                StatusBadge(
                    L("{1} de {2}", lane.rows.count, limit),
                    systemImage: lane.isOverLimit ? "exclamationmark.triangle" : "gauge.with.dots.needle.33percent",
                    tint: lane.isOverLimit ? .orange : .szSecondary
                )
                .foregroundStyle(lane.isOverLimit ? Color.primary : Color.szSecondary)
                .help(
                    lane.isOverLimit
                        ? L("Acima do limite de trabalho em andamento") : L("Limite de trabalho em andamento"))
            } else {
                Text(lane.rows.count, format: .number).foregroundStyle(.szSecondary)
            }
            Button {
                model.toggleCollapsed(lane)
            } label: {
                Label(L("Recolher {1}", lane.title), systemImage: "chevron.left.2")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help(L("Recolher a coluna"))
            .accessibilityIdentifier("lane-collapse-\(lane.title)")
        }
        .font(.szMeta.monospacedDigit())
        .padding(.horizontal, Spacing.xs)
        .padding(.top, Spacing.xs)
    }

    private var icon: String {
        if case .column(let column) = lane.kind, let custom = column.systemImage { return custom }
        return lane.bucket.systemImage
    }

    private var tint: Color {
        if case .column(let column) = lane.kind, let custom = column.tint { return custom.color }
        return lane.bucket.color
    }

    private func drop(_ items: [String], before anchor: TaskItem.ID?) -> Bool {
        let ids = items.compactMap { UUID(uuidString: $0) }.map { TaskItem.ID($0) }.filter { $0 != anchor }
        guard !ids.isEmpty else { return false }
        model.requestMove(ids, to: lane, before: anchor)
        return true
    }
}

private struct CardView: View {
    let model: ActivitiesModel
    let row: TaskRow
    let lane: BoardLane
    let onDelete: (TaskItem.ID) -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button {
            model.selection = [row.id]
            model.inspectedTaskID = row.id
        } label: {
            VStack(alignment: .leading, spacing: Spacing.s) {
                Text(row.task.title)
                    .font(.szBody.weight(.medium))
                    .multilineTextAlignment(.leading)
                    .lineLimit(3)
                HStack(spacing: Spacing.s) {
                    TaskNumber(number: row.task.number)
                    if let project = model.project(of: row.task) {
                        Text(project.name).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if let priority = row.task.priority {
                        StatusBadge(priority.title, systemImage: "flag.fill", tint: priority.color)
                            .fontWeight(.medium)
                    }
                }
                .font(.szMeta)
                .foregroundStyle(.szSecondary)
                if row.task.dueDate != nil || row.task.isBlocked || row.openPredecessors > 0 || row.checklistTotal > 0 {
                    HStack(spacing: Spacing.m) {
                        DueLabel(model: model, task: row.task)
                        TaskMarks(row: row)
                    }
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
                }
            }
            .padding(.horizontal, Spacing.m)
            .padding(.top, Spacing.m - 1)
            .padding(.bottom, Spacing.s + 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            // A sheet of paper on the lane: a hairline and a soft shadow instead of a frame; the open card gets
            // a moss ring.
            .background(palette.surface, in: .rect(cornerRadius: Radius.control))
            .overlay {
                RoundedRectangle(cornerRadius: Radius.control)
                    .strokeBorder(
                        isOpen ? AnyShapeStyle(palette.accent) : AnyShapeStyle(palette.title.opacity(0.07)),
                        lineWidth: isOpen ? 1.5 : 1)
            }
            .shadow(color: .black.opacity(isOpen ? 0.08 : 0.04), radius: isOpen ? 7 : 2, y: isOpen ? 3 : 1)
            .contentShape(.rect(cornerRadius: Radius.control))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("card-\(row.task.number)")
        .contextMenu {
            TaskActions(model: model, ids: [row.id]) { onDelete(row.id) }
            Divider()
            Button(L("Mover para cima")) { model.nudge(row.id, by: -1) }
            Button(L("Mover para baixo")) { model.nudge(row.id, by: 1) }
        }
        // The same moves as dragging, for VoiceOver and Full Keyboard Access.
        .accessibilityActions {
            ForEach(model.lanes.filter { $0.id != lane.id }) { other in
                Button(L("Mover para {1}", other.title)) { model.requestMove([row.id], to: other) }
            }
            Button(L("Mover para cima")) { model.nudge(row.id, by: -1) }
            Button(L("Mover para baixo")) { model.nudge(row.id, by: 1) }
        }
    }

    private var isOpen: Bool { model.inspectedTaskID == row.id }
}
