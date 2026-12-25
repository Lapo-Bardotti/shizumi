import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// Edits the columns of one workflow: names, order, stage, limits, colour and icon.
/// Works on a copy; nothing changes until "Salvar".
struct WorkflowEditorView: View {
    let model: ActivitiesModel
    @State var workflow: Workflow
    @Environment(\.dismiss) private var dismiss
    @State private var columns: [WorkflowColumn] = []
    @State private var original: [WorkflowColumn] = []
    @State private var counts: [WorkflowColumn.ID: Int] = [:]
    @State private var migrating: [WorkflowColumn.ID: WorkflowColumn.ID] = [:]
    @State private var selected: WorkflowColumn.ID?

    /// Symbol and the name VoiceOver reads for it: a bare symbol is announced by its identifier.
    private static let icons: KeyValuePairs = [
        "tray": L("Bandeja"), "list.bullet.clipboard": L("Prancheta"), "hammer": L("Martelo"), "eye": L("Olho"),
        "checkmark.circle": L("Visto"), "xmark.circle": "X", "pause.circle": L("Pausa"), "flag": L("Bandeira"),
        "clock": L("Relógio"), "paperplane": L("Avião de papel"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(workflow.name).font(.szSection)
                Text(
                    L(
                        "Salvar cria a versão {1}. O histórico das tarefas guarda os nomes que as colunas tinham.",
                        workflow.version + 1)
                )
                .font(.szMeta)
                .foregroundStyle(.szSecondary)
            }

            if workflow.isDefault, let project = model.soleScopedProject {
                InlineNotice(
                    L("Este fluxo é compartilhado com outros projetos e com tarefas sem projeto."),
                    systemImage: "person.2", actionTitle: L("Criar fluxo só de {1}", project.name)
                ) {
                    if let own = model.customiseWorkflowOfScopedProject() {
                        workflow = own
                        load()
                    }
                }
            }

            HStack(alignment: .top, spacing: Spacing.l) {
                columnList
                    .frame(width: 220)
                if let index = columns.firstIndex(where: { $0.id == selected }) {
                    columnForm($columns[index])
                } else {
                    ContentUnavailableView(L("Escolha uma coluna"), systemImage: "rectangle.split.3x1")
                }
            }
            .frame(height: 380)

            if !orphans.isEmpty { migrationSection }

            HStack {
                Spacer()
                Button(L("Cancelar"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L("Salvar")) {
                    if model.saveColumns(columns, of: workflow, migrating: migrating) { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(columns == original)
            }
        }
        .padding(Spacing.xl)
        .frame(width: 640).szSurface()
        .onAppear(perform: load)
    }

    private var columnList: some View {
        VStack(spacing: 0) {
            List(selection: $selected) {
                ForEach(columns) { column in
                    Label {
                        Text(column.name.isEmpty ? L("Sem nome") : column.name)
                    } icon: {
                        Image(systemName: column.systemImage ?? column.bucket.systemImage)
                            .foregroundStyle(column.tint?.color ?? column.bucket.color)
                    }
                    .tag(column.id)
                }
                .onMove { columns.move(fromOffsets: $0, toOffset: $1) }
            }
            .listStyle(.bordered)

            HStack(spacing: Spacing.xs) {
                Button {
                    let column = WorkflowColumn(
                        workflowId: workflow.id, name: L("Nova coluna"), position: columns.count,
                        semanticStatus: .notStarted)
                    columns.append(column)
                    selected = column.id
                } label: {
                    Label(L("Adicionar coluna"), systemImage: "plus")
                }
                .accessibilityIdentifier("column-add")
                Button {
                    columns.removeAll { $0.id == selected }
                    selected = columns.first?.id
                } label: {
                    Label(L("Remover coluna"), systemImage: "minus")
                }
                .accessibilityIdentifier("column-remove")
                .disabled(selected == nil || columns.count <= 1)
                Spacer()
                // Keyboard alternative to dragging rows.
                Button {
                    shift(-1)
                } label: {
                    Label(L("Mover coluna para cima"), systemImage: "chevron.up")
                }
                .accessibilityIdentifier("column-up")
                .disabled(selectedIndex == nil || selectedIndex == 0)
                Button {
                    shift(1)
                } label: {
                    Label(L("Mover coluna para baixo"), systemImage: "chevron.down")
                }
                .accessibilityIdentifier("column-down")
                .disabled(selectedIndex == nil || selectedIndex == columns.count - 1)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .padding(.top, Spacing.xs)
        }
    }

    private func columnForm(_ column: Binding<WorkflowColumn>) -> some View {
        Form {
            TextField(L("Nome"), text: column.name)
            Picker(L("Tipo"), selection: column.semanticStatus) {
                ForEach(SemanticStatus.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .help(L("O tipo define como a coluna entra nos indicadores e nas métricas. O nome é livre."))
            Toggle(L("Etapa de revisão"), isOn: column.isReviewStage)
                .disabled(column.wrappedValue.semanticStatus != .active)
            Toggle(
                L("Limitar trabalho em andamento"),
                isOn: Binding(
                    get: { column.wrappedValue.wipLimit != nil },
                    set: { column.wrappedValue.wipLimit = $0 ? 2 : nil }
                ))
            if let limit = column.wrappedValue.wipLimit {
                Stepper(
                    L("Limite: {1}", limit),
                    value: Binding(get: { limit }, set: { column.wrappedValue.wipLimit = $0 }), in: 1...50)
            }
            Picker(L("Cor"), selection: column.tint) {
                Text(L("Do tipo")).tag(ColumnTint?.none)
                ForEach(ColumnTint.allCases, id: \.self) { Text($0.title).tag(ColumnTint?.some($0)) }
            }
            Picker(L("Ícone"), selection: column.systemImage) {
                Text(L("Do tipo")).tag(String?.none)
                ForEach(Self.icons, id: \.key) { Label($0.value, systemImage: $0.key).tag(String?.some($0.key)) }
            }
            rules(L("Regras de entrada"), column.entryRules, id: "column-entry-rules")
            rules(L("Regras de saída"), column.exitRules, id: "column-exit-rules")
        }
        .szForm()
        .onChange(of: column.wrappedValue.semanticStatus) { _, status in
            if status != .active { column.wrappedValue.isReviewStage = false }
        }
    }

    /// A menu of the conditions to check. They warn before a move and never block it.
    private func rules(_ title: String, _ rules: Binding<[ColumnRequirement]>, id: String) -> some View {
        LabeledContent(title) {
            Menu(rules.wrappedValue.isEmpty ? L("Nenhuma") : L("{1} regra(s)", rules.wrappedValue.count)) {
                ForEach(ColumnRequirement.allCases, id: \.self) { rule in
                    Toggle(
                        rule.title,
                        isOn: Binding(
                            get: { rules.wrappedValue.contains(rule) },
                            set: { on in
                                rules.wrappedValue = ColumnRequirement.allCases.filter {
                                    $0 == rule ? on : rules.wrappedValue.contains($0)
                                }
                            }))
                }
            }
            .fixedSize()
            .accessibilityIdentifier(id)
        }
        .help(L("Avisam antes de mover um cartão que não cumpre a regra. Não impedem o movimento."))
    }

    private var migrationSection: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text(L("Tarefas das colunas removidas")).font(.szBody.weight(.semibold))
            ForEach(orphans) { removed in
                Picker(
                    L("{1} de \"{2}\" vão para", counts[removed.id] ?? 0, removed.name),
                    selection: Binding(get: { migrating[removed.id] }, set: { migrating[removed.id] = $0 })
                ) {
                    Text(L("Escolha")).tag(WorkflowColumn.ID?.none)
                    ForEach(columns) { Text($0.name).tag(WorkflowColumn.ID?.some($0.id)) }
                }
            }
        }
    }

    /// Removed columns that still hold cards and so need a destination.
    private var orphans: [WorkflowColumn] {
        let kept = Set(columns.map(\.id))
        return original.filter { !kept.contains($0.id) && (counts[$0.id] ?? 0) > 0 }
    }

    private var selectedIndex: Int? { columns.firstIndex { $0.id == selected } }

    private func shift(_ offset: Int) {
        guard let index = selectedIndex, columns.indices.contains(index + offset) else { return }
        columns.swapAt(index, index + offset)
    }

    private func load() {
        original = model.snapshot.columns.filter { $0.workflowId == workflow.id }
        columns = original
        counts = model.cardCounts(in: workflow)
        migrating = [:]
        selected = columns.first?.id
    }
}
