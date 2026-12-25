import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// The Activities destination: every task of every project in one working area.
struct ActivitiesView: View {
    @Bindable var model: ActivitiesModel
    /// For the development panel. Nil leaves the panel out.
    var github: GitHubModel?
    @State private var isCreatingTask = false
    @State private var showsDevelopment = false
    @State private var editedWorkflow: Workflow?
    /// The window's one search field, owned by DestinationView; this view only offers it to ⌘F.
    var isSearching: Binding<Bool> = .constant(false)

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Spacing.m) {
                SummaryBar(model: model)
                FilterBar(model: model, editedWorkflow: $editedWorkflow)
                if let notice = model.notice {
                    InlineNotice(notice, actionTitle: L("Entendi")) { model.notice = nil }
                }
            }
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.m)
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(SZActionStyle())
        .toolbar {
            ToolbarItem {
                SZSegments(L("Modo"), values: ActivitiesMode.allCases, selection: $model.mode) { $0.title }
                    .help(L("Alternar entre lista e Kanban"))
            }.sharedBackgroundVisibility(.hidden)
            if github != nil {
                ToolbarItem {
                    Button {
                        showsDevelopment = true
                    } label: {
                        Label(L("Desenvolvimento"), systemImage: "point.3.connected.trianglepath.dotted")
                    }
                    .help(L("Painel de desenvolvimento: commits, PRs e revisões"))
                    .accessibilityLabel(L("Desenvolvimento"))
                    .accessibilityIdentifier("open-dev-dashboard")
                }
            }
            ToolbarItem {
                Button {
                    isCreatingTask = true
                } label: {
                    Label(L("Nova tarefa"), systemImage: "plus")
                }
                .help(L("Nova tarefa (⌘N)"))
            }
        }
        .sheet(isPresented: $isCreatingTask) { NewTaskSheet(model: model) }
        .task(id: model.requestsNewTask) {
            guard model.requestsNewTask else { return }
            model.requestsNewTask = false
            isCreatingTask = true
        }
        .sheet(isPresented: $showsDevelopment) {
            if let github {
                DevDashboardView(model: github) { model.inspectedTaskID = $0 }
            }
        }
        .sheet(item: $editedWorkflow) { workflow in WorkflowEditorView(model: model, workflow: workflow) }
        .confirmationDialog(
            L("Mover mesmo assim?"), isPresented: .constant(model.pendingMove != nil), presenting: model.pendingMove
        ) { move in
            Button(L("Mover para {1}", move.column.name)) { model.confirmPendingMove() }
            Button(L("Cancelar"), role: .cancel) { model.pendingMove = nil }
        } message: { move in
            Text(move.warnings.map(\.message).joined(separator: "\n"))
        }
        .confirmationDialog(
            L("Para qual coluna?"), isPresented: .constant(model.columnChoice != nil), presenting: model.columnChoice
        ) { choice in
            ForEach(choice.options) { column in
                Button(column.name) { model.choose(column, for: choice) }
            }
            Button(L("Cancelar"), role: .cancel) { model.columnChoice = nil }
        } message: { _ in
            Text(L("O fluxo desta tarefa tem mais de uma coluna nesta etapa."))
        }
        .alert(L("Não foi possível concluir"), isPresented: .constant(model.errorMessage != nil)) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .focusedSceneValue(\.isCreatingTask, $isCreatingTask)
        .focusedSceneValue(\.isSearching, isSearching)
    }

    @ViewBuilder
    private var content: some View {
        if model.rows.isEmpty {
            if model.filter.isEmpty {
                ContentUnavailableView {
                    Label(L("Nenhuma tarefa ainda"), systemImage: "checklist")
                } description: {
                    Text(L("Uma tarefa precisa só de um título. O resto pode vir depois."))
                } actions: {
                    Button(L("Nova tarefa")) { isCreatingTask = true }.buttonStyle(SZActionStyle(prominent: true))
                        .accessibilityIdentifier("empty-new-task")
                }
            } else {
                ContentUnavailableView {
                    Label(L("Nenhuma tarefa com esses filtros"), systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text(L("As tarefas continuam guardadas. Ajuste ou limpe os filtros para vê-las."))
                } actions: {
                    Button(L("Limpar filtros")) { model.clearFilters() }
                        .accessibilityIdentifier("clear-filters")
                }
            }
        } else if model.mode == .list {
            TaskListView(model: model)
        } else {
            BoardView(model: model)
        }
    }
}

/// The four indicators. Each one is also a shortcut to filter by that stage.
private struct SummaryBar: View {
    let model: ActivitiesModel

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(spacing: Spacing.s) {
                ForEach([SummaryBucket.pending, .inProgress, .inReview, .done], id: \.self) { bucket in
                    let isOn = model.filter.buckets.contains(bucket)
                    Button {
                        model.toggle(bucket)
                    } label: {
                        MetricTile(
                            bucket.title, value: model.snapshot.summary[bucket], systemImage: bucket.systemImage,
                            tint: bucket.color, isSelected: isOn)
                    }
                    .buttonStyle(.plain)
                    .help(isOn ? L("Parar de filtrar por {1}", bucket.title) : L("Filtrar por {1}", bucket.title))
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                    .accessibilityIdentifier("summary-\(bucket.rawValue)")
                }
            }
            Text(scopeCaption)
                .font(.szMeta)
                .foregroundStyle(.szSecondary)
        }
    }

    /// Says what the numbers count, so they are not read as progress or as the filtered rows.
    private var scopeCaption: String {
        var scope: String
        let names = model.snapshot.projects.filter { model.filter.projectIDs.contains($0.id) }.map(\.name)
        switch (names.count, model.filter.includesTasksWithoutProject) {
        case (0, false): scope = L("Contagem de tarefas em todos os projetos")
        case (0, true): scope = L("Contagem de tarefas sem projeto")
        case (1, false): scope = L("Contagem de tarefas em {1}", names[0])
        case (let count, false): scope = L("Contagem de tarefas em {1} projetos", count)
        case (let count, true): scope = L("Contagem de tarefas em {1} projetos e sem projeto", count)
        }
        let canceled = model.snapshot.summary[.canceled]
        if canceled > 0 { scope += canceled == 1 ? L(", mais 1 cancelada") : L(", mais {1} canceladas", canceled) }
        return scope + L(". Não mede esforço.")
    }
}

private struct FilterBar: View {
    @Bindable var model: ActivitiesModel
    @Binding var editedWorkflow: Workflow?
    @State private var isNamingProject = false
    @State private var isNamingView = false
    @State private var isRenamingView = false
    @State private var name = ""

    var body: some View {
        // One row when it fits; in a narrow window the controls drop to a second row instead of truncating.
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
        .alert(L("Novo projeto"), isPresented: $isNamingProject) {
            TextField(L("Nome do projeto"), text: $name)
            Button(L("Criar")) {
                if let project = model.createProject(named: name) { model.filter.projectIDs.insert(project.id) }
            }
            Button(L("Cancelar"), role: .cancel) {}
        } message: {
            Text(L("Os demais dados do projeto podem ser preenchidos depois."))
        }
        .alert(L("Salvar visualização"), isPresented: $isNamingView) {
            TextField(L("Nome"), text: $name)
            Button(L("Salvar")) { model.saveCurrentView(named: name) }
            Button(L("Cancelar"), role: .cancel) {}
        } message: {
            Text(L("Guarda os filtros, a ordem e o modo atuais. Não copia tarefas."))
        }
        .alert(L("Renomear visualização"), isPresented: $isRenamingView) {
            TextField(L("Nome"), text: $name)
            Button(L("Renomear")) { if let id = model.activeViewID { model.renameView(id, to: name) } }
            Button(L("Cancelar"), role: .cancel) {}
        }
    }

    @ViewBuilder
    private var filters: some View {
        Group {
            TaskFilterMenus(filter: $model.filter, projects: model.snapshot.projects, tags: model.snapshot.tags) {
                Divider()
                Button(L("Novo projeto…")) {
                    name = ""
                    isNamingProject = true
                }
            }

            if !model.filter.isEmpty {
                Button(L("Limpar filtros")) { model.clearFilters() }
                    .accessibilityIdentifier("clear-filters")
                    .buttonStyle(.borderless)
            }
        }
        .fixedSize()
    }

    @ViewBuilder
    private var controls: some View {
        Group {
            if model.mode == .list {
                Menu {
                    Picker(L("Ordenar por"), selection: $model.sort.field) {
                        ForEach(TaskSort.Field.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                    Picker(L("Direção"), selection: $model.sort.ascending) {
                        Text(L("Crescente")).tag(true)
                        Text(L("Decrescente")).tag(false)
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label(L("Ordenar: {1}", model.sort.field.title), systemImage: "arrow.up.arrow.down")
                }
            } else if let workflow = model.editableWorkflow {
                Button {
                    editedWorkflow = workflow
                } label: {
                    Label(L("Editar fluxo…"), systemImage: "rectangle.split.3x1")
                }
                .accessibilityIdentifier("edit-workflow")
                .help(L("Colunas, limites e etapas do fluxo {1}", workflow.name))
            }

            viewsMenu
        }
        .fixedSize()
    }

    private var viewsMenu: some View {
        Menu {
            ForEach(model.snapshot.savedViews) { view in
                Toggle(
                    view.name,
                    isOn: Binding(
                        get: { model.activeViewID == view.id },
                        set: { isOn in if isOn { model.apply(view) } else { model.activeViewID = nil } }
                    ))
            }
            if !model.snapshot.savedViews.isEmpty { Divider() }
            Button(L("Salvar visualização atual…")) {
                name = ""
                isNamingView = true
            }
            if let active = model.activeView {
                Button(L("Atualizar \"{1}\" com os filtros atuais", active.name)) { model.updateActiveView() }
                    .disabled(!model.isActiveViewModified)
                Button(L("Renomear \"{1}\"…", active.name)) {
                    name = active.name
                    isRenamingView = true
                }
                Button(L("Excluir \"{1}\"", active.name), role: .destructive) { model.deleteView(active.id) }
            }
        } label: {
            Label(viewsTitle, systemImage: "bookmark")
        }
    }

    private var viewsTitle: String {
        guard let active = model.activeView else { return L("Visualizações") }
        return model.isActiveViewModified ? L("{1} (alterada)", active.name) : active.name
    }
}

// MARK: - Shared pieces of a task row

/// "#12" in tabular digits, so numbers line up in the list.
struct TaskNumber: View {
    let number: Int

    var body: some View {
        Text(verbatim: "#\(number)")
            .font(.szMeta.monospacedDigit())
            .foregroundStyle(.szSecondary)
    }
}

/// Deadline with a word and an icon when it is late. Colour stays on the icon, so the text keeps its contrast.
struct DueLabel: View {
    let model: ActivitiesModel
    let task: TaskItem

    var body: some View {
        if let due = task.dueDate {
            let late = model.isOverdue(task)
            Label {
                Text(model.date(of: due), format: .dateTime.day().month(.abbreviated))
                    + Text(late ? L(" · atrasada") : "")
            } icon: {
                Image(systemName: late ? "exclamationmark.circle" : "calendar")
                    .foregroundStyle(late ? AnyShapeStyle(.red) : AnyShapeStyle(Color.szSecondary))
            }
            .font(.szMeta)
            .foregroundStyle(late ? Color.primary : Color.szSecondary)
        }
    }
}

/// Small marks under a title: blocked, waiting on other tasks, checklist progress.
struct TaskMarks: View {
    let row: TaskRow

    var body: some View {
        if row.task.isBlocked {
            StatusBadge(L("Bloqueada"), systemImage: "hand.raised", tint: .orange)
                .foregroundStyle(.primary)
        } else if row.openPredecessors > 0 {
            Label(
                row.openPredecessors == 1 ? L("Espera 1 tarefa") : L("Espera {1} tarefas", row.openPredecessors),
                systemImage: "hourglass")
        }
        if row.checklistTotal > 0 {
            Label("\(row.checklistDone)/\(row.checklistTotal)", systemImage: "checklist")
                .accessibilityLabel(L("{1} de {2} itens feitos", row.checklistDone, row.checklistTotal))
        }
    }
}

// MARK: - Values shared with the menu bar

private struct IsCreatingTaskKey: FocusedValueKey {
    typealias Value = Binding<Bool>
}

private struct IsSearchingKey: FocusedValueKey {
    typealias Value = Binding<Bool>
}

extension FocusedValues {
    var isCreatingTask: Binding<Bool>? {
        get { self[IsCreatingTaskKey.self] }
        set { self[IsCreatingTaskKey.self] = newValue }
    }

    var isSearching: Binding<Bool>? {
        get { self[IsSearchingKey.self] }
        set { self[IsSearchingKey.self] = newValue }
    }
}
