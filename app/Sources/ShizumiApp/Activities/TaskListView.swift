import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// Tasks as a table: title and number, project, status, priority and deadline.
struct TaskListView: View {
    @Bindable var model: ActivitiesModel
    @State private var deleting: Set<TaskItem.ID> = []

    var body: some View {
        Table(model.rows, selection: $model.selection) {
            TableColumn(L("Tarefa")) { row in
                HStack(spacing: Spacing.s) {
                    TaskNumber(number: row.task.number)
                    Text(row.task.title).lineLimit(1)
                    HStack(spacing: Spacing.s) { TaskMarks(row: row) }
                        .font(.szMeta)
                        .foregroundStyle(.szSecondary)
                        .labelStyle(.titleAndIcon)
                }
            }
            .width(min: 240, ideal: 380)

            TableColumn(L("Projeto")) { row in
                // No project is shown as nothing, not as a made-up name.
                Text(model.project(of: row.task)?.name ?? "")
                    .foregroundStyle(.szSecondary)
                    .lineLimit(1)
            }
            .width(min: 90, ideal: 140)

            TableColumn(L("Status")) { row in
                if let column = model.column(of: row.task) {
                    StatusBadge(
                        column.name, systemImage: column.systemImage ?? column.bucket.systemImage,
                        tint: column.tint?.color ?? column.bucket.color)
                }
            }
            .width(min: 110, ideal: 140)

            TableColumn(L("Prioridade")) { row in
                if let priority = row.task.priority {
                    StatusBadge(priority.title, systemImage: "flag.fill", tint: priority.color)
                        .font(.szMeta.weight(.medium))
                }
            }
            .width(min: 70, ideal: 84)

            TableColumn(L("Prazo")) { row in
                DueLabel(model: model, task: row.task)
            }
            .width(min: 90, ideal: 130)
        }
        // The stripes are system grey, so they break the theme; rows sit on the page like the other lists.
        .alternatingRowBackgrounds(.disabled)
        .contextMenu(forSelectionType: TaskItem.ID.self) { ids in
            if !ids.isEmpty {
                TaskActions(model: model, ids: ids) { deleting = ids }
            }
        } primaryAction: { ids in
            // Double-click or Return opens the inspector on that task.
            if let first = ids.first { model.inspectedTaskID = first }
        }
        .onDeleteCommand { deleting = model.selection }
        .confirmationDialog(
            deleting.count == 1 ? L("Excluir esta tarefa?") : L("Excluir {1} tarefas?", deleting.count),
            isPresented: .constant(!deleting.isEmpty)
        ) {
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

/// Actions on one or more tasks, shared by the list and the board menus.
struct TaskActions: View {
    let model: ActivitiesModel
    let ids: Set<TaskItem.ID>
    let onDelete: () -> Void

    var body: some View {
        if ids.count == 1, let id = ids.first {
            Button(L("Abrir detalhes")) { model.inspectedTaskID = id }
            Divider()
        }
        Menu(L("Mover para")) {
            let columns = model.commonColumns(for: ids)
            if columns.isEmpty {
                // Tasks from different workflows: move by stage, each within its own workflow.
                ForEach([SummaryBucket.pending, .inProgress, .inReview, .done], id: \.self) { bucket in
                    Button(bucket.title) { model.requestMove(Array(ids), to: BoardLane(kind: .group(bucket))) }
                }
            } else {
                ForEach(columns) { column in
                    Button(column.name) { model.requestMove(Array(ids), to: BoardLane(kind: .column(column))) }
                }
            }
        }
        Menu(L("Prioridade")) {
            ForEach(TaskItem.Priority.allCases, id: \.self) { priority in
                Button(priority.title) { for id in ids { model.update(id) { $0.priority = priority } } }
            }
            Button(L("Sem prioridade")) { for id in ids { model.update(id) { $0.priority = nil } } }
        }
        Divider()
        Button(
            ids.count == 1 ? L("Excluir…") : L("Excluir {1} tarefas…", ids.count), role: .destructive, action: onDelete)
    }
}
