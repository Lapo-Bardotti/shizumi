import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// Creates a task starting from the context on screen. Every field can be reviewed before confirming.
struct NewTaskSheet: View {
    let model: ActivitiesModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft = TaskDraft()
    @State private var hasDueDate = false
    @State private var dueDate = Date()
    @FocusState private var isTitleFocused: Bool

    var body: some View {
        SheetFrame(title: L("Nova tarefa"), width: 480) {
            TextField(L("Título"), text: $draft.title, prompt: Text(L("O que precisa ser feito")))
                .focused($isTitleFocused)
            SZSelect(
                L("Projeto"), selection: $draft.projectId,
                value: model.snapshot.projects.first { $0.id == draft.projectId }?.name ?? L("Sem projeto")
            ) {
                Text(L("Sem projeto")).tag(Project.ID?.none)
                ForEach(model.snapshot.projects) { Text($0.name).tag(Project.ID?.some($0.id)) }
            }
            SZSelect(
                L("Coluna"), selection: $draft.columnId,
                value: columns.first { $0.id == draft.columnId }?.name ?? L("Escolha uma coluna")
            ) {
                ForEach(columns) { Text($0.name).tag(WorkflowColumn.ID?.some($0.id)) }
            }
            SZSelect(L("Prioridade"), selection: $draft.priority, value: draft.priority?.title ?? L("Sem prioridade")) {
                Text(L("Sem prioridade")).tag(TaskItem.Priority?.none)
                ForEach(TaskItem.Priority.allCases, id: \.self) { Text($0.title).tag(TaskItem.Priority?.some($0)) }
            }
            Toggle(L("Tem prazo combinado"), isOn: $hasDueDate)
            if hasDueDate {
                DatePicker(L("Prazo"), selection: $dueDate, displayedComponents: .date)
            }
            TextField(L("Descrição"), text: $draft.details, prompt: Text(L("Opcional")), axis: .vertical)
                .lineLimit(3...6)
        } actions: {
            Spacer()
            Button(L("Cancelar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(L("Criar tarefa")) { create() }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.title.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .frame(minHeight: 430)
        .onAppear {
            draft = model.draftForContext()
            draft.columnId = columns.first?.id
            isTitleFocused = true
        }
        // A different project may bring a different workflow, so the column starts over.
        .onChange(of: draft.projectId) { draft.columnId = columns.first?.id }
    }

    /// Columns of the workflow the chosen project uses, or of the default workflow without a project.
    private var columns: [WorkflowColumn] {
        let project = model.snapshot.projects.first { $0.id == draft.projectId }
        let workflow = project?.workflowId ?? model.snapshot.workflows.first(where: \.isDefault)?.id
        return model.snapshot.columns.filter { $0.workflowId == workflow }
    }

    private func create() {
        draft.dueDate = hasDueDate ? model.day(of: dueDate) : nil
        guard let task = model.createTask(draft) else { return }
        model.selection = [task.id]
        dismiss()
    }
}
