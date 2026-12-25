import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// Side panel with everything about one task. Opening and closing it keeps the list or board as it was
///. Fields with no value stay empty; nothing is shown as zero.
struct TaskInspectorView: View {
    let model: ActivitiesModel
    /// Evidence and proposals from GitHub. Nil where the integration is not wired, as in snapshots.
    var github: GitHubModel?
    @Environment(\.playSound) private var playSound
    @State private var isConfirmingDelete = false
    @State private var isPickingDependency = false
    @State private var isPickingAttachment = false
    @State private var newDecision = ""

    var body: some View {
        if let detail = model.detail {
            Form {
                fields(detail.task)
                dates(detail.task)
                description(detail.task)
                ItemList(
                    id: "checklist", title: L("Checklist"), addPrompt: L("Novo item"),
                    items: detail.checklist.map { ItemEntry(id: $0.id.description, text: $0.text, isOn: $0.isDone) }
                ) { edited in
                    model.setChecklist(
                        edited.enumerated().map {
                            // Existing lines keep their ID, so a field being edited does not lose focus.
                            let entry = $1
                            let id = detail.checklist.first { $0.id.description == entry.id }?.id ?? ChecklistItem.ID()
                            return ChecklistItem(
                                id: id, taskId: detail.task.id, text: entry.text, isDone: entry.isOn, position: $0)
                        }, for: detail.task.id)
                }
                ItemList(
                    id: "criteria", title: L("Critérios de aceite"), addPrompt: L("Novo critério"),
                    items: detail.criteria.map { ItemEntry(id: $0.id.description, text: $0.text, isOn: $0.isMet) }
                ) { edited in
                    model.setCriteria(
                        edited.enumerated().map {
                            let entry = $1
                            let id =
                                detail.criteria.first { $0.id.description == entry.id }?.id ?? AcceptanceCriterion.ID()
                            return AcceptanceCriterion(
                                id: id, taskId: detail.task.id, text: entry.text, isMet: entry.isOn, position: $0)
                        }, for: detail.task.id)
                }
                dependencies(detail)
                decisions(detail)
                attachments(detail)
                if let github { TaskEvidenceSection(model: github, task: detail.task) }
                loggedTime(detail)
                history(detail)
                Section {
                    Button(L("Excluir tarefa…"), role: .destructive) { isConfirmingDelete = true }
                        .accessibilityIdentifier("delete-task")
                } footer: {
                    Group {
                        Text(
                            L(
                                "Criada em {1}. Alterada em {2}.",
                                detail.task.createdAt.formatted(date: .abbreviated, time: .shortened),
                                detail.task.updatedAt.formatted(date: .abbreviated, time: .shortened))
                        )

                    }
                    .foregroundStyle(.szSecondary)
                }
            }
            .szForm()
            .onExitCommand { model.inspectedTaskID = nil }
            .confirmationDialog(L("Excluir esta tarefa?"), isPresented: $isConfirmingDelete) {
                Button(L("Excluir"), role: .destructive) {
                    model.delete([detail.task.id])
                    playSound(.destructive)
                }
                Button(L("Cancelar"), role: .cancel) {}
            } message: {
                Text(L("Dá para desfazer com ⌘Z enquanto o app estiver aberto."))
            }
        } else {
            ContentUnavailableView(L("Nenhuma tarefa aberta"), systemImage: "sidebar.right")
        }
    }

    // MARK: Sections

    @ViewBuilder
    private func fields(_ task: TaskItem) -> some View {
        Section {
            CommittedField(L("Título"), text: task.title) { title in model.update(task.id) { $0.title = title } }
                .accessibilityIdentifier("inspector-title")
            SZSelect(
                L("Status"),
                selection: Binding(
                    get: { task.columnId },
                    set: { id in
                        if let column = model.columns(inWorkflowOf: task).first(where: { $0.id == id }) {
                            model.requestMove([task.id], to: BoardLane(kind: .column(column)))
                        }
                    }),
                value: model.columns(inWorkflowOf: task).first { $0.id == task.columnId }?.name ?? L("Sem coluna")
            ) {
                ForEach(model.columns(inWorkflowOf: task)) { Text($0.name).tag($0.id) }
            }
            .accessibilityIdentifier("inspector-status")
            SZSelect(
                L("Projeto"), selection: value(task, \.projectId),
                value: model.snapshot.projects.first { $0.id == task.projectId }?.name ?? L("Sem projeto")
            ) {
                Text(L("Sem projeto")).tag(Project.ID?.none)
                ForEach(model.snapshot.projects) { Text($0.name).tag(Project.ID?.some($0.id)) }
            }
            .accessibilityIdentifier("inspector-project")
            if let deliverables = model.detail?.deliverables, !deliverables.isEmpty {
                // Progress of a project is counted on accepted deliverables, so the link is explicit.
                SZSelect(
                    L("Entregável"), selection: value(task, \.deliverableId),
                    value: deliverables.first { $0.id == task.deliverableId }?.title ?? L("Nenhum")
                ) {
                    Text(L("Nenhum")).tag(Deliverable.ID?.none)
                    ForEach(deliverables) { Text($0.title).tag(Deliverable.ID?.some($0.id)) }
                }
                .accessibilityIdentifier("inspector-deliverable")
            }
            SZSelect(
                L("Prioridade"), selection: value(task, \.priority), value: task.priority?.title ?? L("Sem prioridade")
            ) {
                Text(L("Sem prioridade")).tag(TaskItem.Priority?.none)
                ForEach(TaskItem.Priority.allCases, id: \.self) { Text($0.title).tag(TaskItem.Priority?.some($0)) }
            }
            .accessibilityIdentifier("inspector-priority")
            SZSelect(L("Tipo"), selection: value(task, \.kind), value: task.kind?.title ?? L("Sem tipo")) {
                Text(L("Sem tipo")).tag(TaskItem.Kind?.none)
                ForEach(TaskItem.Kind.allCases, id: \.self) { Text($0.title).tag(TaskItem.Kind?.some($0)) }
            }
            .accessibilityIdentifier("inspector-kind")
            SZSelect(L("Evidência"), selection: value(task, \.evidenceState), value: task.evidenceState.title) {
                ForEach(TaskItem.EvidenceState.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("inspector-evidence")
            CommittedField(L("Tags"), text: task.tags.joined(separator: ", "), prompt: L("Separadas por vírgula")) {
                text in
                let tags = text.split(separator: ",").map(String.init)
                model.update(task.id) { $0.tags = tags }
            }
            .accessibilityIdentifier("inspector-tags")
            CommittedField(L("Responsáveis"), text: task.assignees.joined(separator: ", "), prompt: L("Você")) { text in
                let names = text.split(separator: ",").map(String.init)
                model.update(task.id) { $0.assignees = names }
            }
            .help(L("Nomes separados por vírgula. Vazio quer dizer você."))
            .accessibilityIdentifier("inspector-assignees")
        } header: {
            HStack {
                Text(verbatim: "Tarefa #\(task.number)")
                Spacer()
                // The panel had no way out other than deleting the task.
                Button {
                    model.inspectedTaskID = nil
                } label: {
                    Label(L("Fechar detalhes da tarefa"), systemImage: "xmark")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help(L("Fechar detalhes (Esc)"))
                .accessibilityIdentifier("close-inspector")
            }
        }
    }

    @ViewBuilder
    private func dates(_ task: TaskItem) -> some View {
        Section(L("Datas e esforço")) {
            DayField(id: "due", title: L("Prazo combinado"), day: task.dueDate, model: model) { day in
                model.update(task.id) { $0.dueDate = day }
            }
            DayField(id: "planned-start", title: L("Início planejado"), day: task.plannedDate, model: model) { day in
                model.update(task.id) {
                    $0.plannedDate = day
                    // The end never comes before the start, and has no meaning without one.
                    if let end = $0.plannedEndDate, day.map({ end < $0 }) ?? true { $0.plannedEndDate = day }
                }
            }
            if let start = task.plannedDate {
                DayField(id: "planned-end", title: L("Fim planejado"), day: task.plannedEndDate, model: model) { day in
                    model.update(task.id) { $0.plannedEndDate = day.map { max($0, start) } }
                }
                Toggle(L("Datas planejadas fixas"), isOn: value(task, \.isPlanFixed))
                    .help(L("O replanejamento não move datas fixas, e mudá-las à mão pede confirmação"))
                    .accessibilityIdentifier("plan-fixed")
            }
            SZSelect(
                L("Repetir"), selection: value(task, \.recurrence), value: task.recurrence?.title ?? L("Não repete")
            ) {
                Text(L("Não repete")).tag(TaskRecurrence?.none)
                ForEach(
                    TaskRecurrence.choices
                        + [task.recurrence].compactMap { $0 }.filter { !TaskRecurrence.choices.contains($0) },
                    id: \.self
                ) { rule in
                    Text(rule.title).tag(TaskRecurrence?.some(rule))
                }
            }
            .help(L("Ao concluir, a próxima ocorrência é criada com as datas um período adiante"))
            .accessibilityIdentifier("inspector-recurrence")
            MinutesField(L("Estimativa (min)"), minutes: task.estimateMinutes, prompt: L("Sem estimativa")) {
                minutes in
                model.update(task.id) { $0.estimateMinutes = minutes }
            }
            .accessibilityIdentifier("estimate")
            MinutesField(L("Mínimo (min)"), minutes: task.estimateLowMinutes, prompt: L("Opcional")) { minutes in
                model.update(task.id) { $0.estimateLowMinutes = minutes }
            }
            .accessibilityIdentifier("estimate-low")
            MinutesField(L("Máximo (min)"), minutes: task.estimateHighMinutes, prompt: L("Opcional")) { minutes in
                model.update(task.id) { $0.estimateHighMinutes = minutes }
            }
            .accessibilityIdentifier("estimate-high")
            CommittedField(
                L("Bloqueada por"), text: task.blockedReason ?? "", prompt: L("Nada impede")
            ) { reason in
                model.update(task.id) { $0.blockedReason = reason.trimmingCharacters(in: .whitespaces) }
            }
            .accessibilityIdentifier("blocked-reason")
        }
    }

    private func description(_ task: TaskItem) -> some View {
        Section(L("Descrição")) {
            CommittedField(L("Descrição"), text: task.details, prompt: L("Contexto, links, decisões"), multiline: true)
            {
                text in
                model.update(task.id) { $0.details = text }
            }
            .labelsHidden()
            .accessibilityIdentifier("inspector-description")
        }
    }

    private func dependencies(_ detail: TaskDetail) -> some View {
        Section(L("Dependências")) {
            ForEach(detail.predecessors) { link in
                HStack {
                    Label {
                        Text(verbatim: Self.text(of: link, from: detail.task)).lineLimit(1)
                    } icon: {
                        Image(systemName: link.isOpen ? "hourglass" : "checkmark.circle")
                    }
                    .help(link.isOpen ? L("Depende desta tarefa, ainda aberta") : L("Dependência já resolvida"))
                    Spacer()
                    Button {
                        model.removeDependency(on: link.id, from: detail.task.id)
                    } label: {
                        Label(L("Remover dependência de {1}", link.title), systemImage: "minus.circle")
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("dependency-remove-\(link.number)")
                }
            }
            // A menu cannot hold a text field that takes typing on macOS, so the search lives in a popover.
            Button(L("Adicionar tarefa de que esta depende…")) { isPickingDependency = true }
                .accessibilityIdentifier("dependency-add")
                .popover(isPresented: $isPickingDependency, arrowEdge: .leading) {
                    DependencyPicker(model: model, task: detail.task) { isPickingDependency = false }
                }
            if !detail.successors.isEmpty {
                LabeledContent(L("Tarefas que esperam por esta")) {
                    VStack(alignment: .trailing) {
                        ForEach(detail.successors) { link in
                            Text(verbatim: Self.text(of: link, from: detail.task)).lineLimit(1)
                        }
                    }
                }
            }
        }
    }

    private func decisions(_ detail: TaskDetail) -> some View {
        Section {
            ForEach(detail.decisions) { decision in
                VStack(alignment: .leading, spacing: 2) {
                    Text(decision.text).font(.szBody)
                    Text(
                        "\(decision.decidedAt.formatted(date: .abbreviated, time: .shortened)) · \(decision.actor.title)"
                    )
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
                }
            }
            TextField(L("Nova decisão"), text: $newDecision, prompt: Text(L("O que foi decidido e por quê")))
                .labelsHidden()
                .accessibilityIdentifier("decision-add")
                .onSubmit {
                    model.addDecision(newDecision, to: detail.task.id)
                    newDecision = ""
                }
        } header: {
            Text(detail.decisions.isEmpty ? L("Decisões") : L("Decisões ({1})", detail.decisions.count))
        } footer: {
            Text(L("Cada decisão fica registrada com data e autor. Para corrigir, registre outra."))
                .foregroundStyle(.szSecondary)
        }
    }

    private func attachments(_ detail: TaskDetail) -> some View {
        Section {
            ForEach(detail.attachments) { attachment in
                HStack {
                    Button {
                        model.open(attachment) { NSWorkspace.shared.open($0) }
                    } label: {
                        Label(attachment.name, systemImage: "paperclip").lineLimit(1)
                    }
                    .buttonStyle(.borderless)
                    .help(attachment.originPath)
                    Spacer()
                    Button {
                        model.open(attachment) { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
                    } label: {
                        Label(L("Mostrar {1} no Finder", attachment.name), systemImage: "folder")
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    Button {
                        model.removeAttachment(attachment)
                    } label: {
                        Label(L("Remover anexo {1}", attachment.name), systemImage: "minus.circle")
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("attachment-remove")
                }
            }
            Button(L("Anexar arquivo…")) { isPickingAttachment = true }
                .accessibilityIdentifier("attachment-add")
                .fileImporter(
                    isPresented: $isPickingAttachment, allowedContentTypes: [.item], allowsMultipleSelection: true
                ) { result in
                    if case .success(let urls) = result { model.attach(urls, to: detail.task.id) }
                }
        } header: {
            Text(L("Anexos"))
        } footer: {
            Text(L("O arquivo fica onde está; a tarefa guarda o caminho até ele. Também dá para soltar arquivos aqui."))
                .foregroundStyle(.szSecondary)
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            if !files.isEmpty { model.attach(files, to: detail.task.id) }
            return !files.isEmpty
        }
    }

    /// "#12 Title", plus the project when the other task belongs to a different one.
    static func text(of link: TaskLink, from task: TaskItem) -> String {
        let base = "#\(link.number) \(link.title)"
        guard link.projectId != task.projectId else { return base }
        return "\(base) · \(link.projectName ?? L("sem projeto"))"
    }

    private func loggedTime(_ detail: TaskDetail) -> some View {
        Section {
            ForEach(detail.timeEntries) { entry in
                LabeledContent {
                    HStack {
                        Text(verbatim: "\(entry.minutes) min")
                        Button {
                            model.deleteTimeEntry(entry.id)
                        } label: {
                            Label(L("Remover registro"), systemImage: "xmark.circle")
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("time-remove")
                    }
                } label: {
                    HStack(spacing: Spacing.xs) {
                        Text(model.date(of: entry.day), format: .dateTime.day().month(.abbreviated))
                        if !entry.note.isEmpty { Text(verbatim: "· \(entry.note)").foregroundStyle(.szSecondary) }
                    }
                }
            }
            MinutesField(L("Registrar minutos de hoje"), minutes: nil, prompt: L("Ex.: 45"), clearsOnCommit: true) {
                minutes in
                if let minutes { model.logTime(minutes: minutes, on: detail.task.id) }
            }
            .accessibilityIdentifier("time-add")
            // Focus logs each finished cycle here by itself.
            if detail.task.finishedAt == nil, model.isFocusAvailable() {
                Button {
                    let task = detail.task
                    model.onFocusRequest?(
                        TaskLink(
                            id: task.id, number: task.number, title: task.title, status: .active,
                            projectId: task.projectId))
                } label: {
                    Label(L("Focar nesta tarefa"), systemImage: "wind")
                }
                .accessibilityIdentifier("task-focus")
            }
        } header: {
            let total = detail.timeEntries.map(\.minutes).reduce(0, +)
            Text(total == 0 ? L("Tempo registrado") : L("Tempo registrado: {1} min", total))
        } footer: {
            Group {
                Text(
                    L("Só o que você registra à mão ou um pomodoro que você roda nesta tarefa. ")
                        + L("A estimativa é uma hipótese e não muda com o registro."))

            }
            .foregroundStyle(.szSecondary)
        }
    }

    /// Column moves and field changes together, newest first (history of every field).
    private func history(_ detail: TaskDetail) -> some View {
        let moves = detail.history.map { change in
            HistoryLine(
                id: "move-\(change.id)", date: change.occurredAt, actor: change.actor,
                text: change.fromColumnName.map { L("{1} para {2}", $0, change.toColumnName) }
                    ?? L("Criada em {1}", change.toColumnName))
        }
        let fields = TaskHistory.fieldChanges(detail.log).map { change in
            HistoryLine(
                id: change.id, date: change.occurredAt, actor: change.actor,
                text: change.text { field, value in
                    field == "projectId"
                        ? model.snapshot.projects.first { $0.id.description == value }?.name
                        : detail.deliverables.first { $0.id.description == value }?.title
                })
        }
        // Stable sort keeps the store's order between changes made in the same instant.
        let lines = (moves + fields).enumerated().sorted {
            ($0.element.date, -$0.offset) > ($1.element.date, -$1.offset)
        }
        .map(\.element)
        return Section(detail.task.cycle > 1 ? L("Histórico (ciclo {1}, reaberta)", detail.task.cycle) : L("Histórico"))
        {
            ForEach(lines) { line in
                LabeledContent {
                    Text(line.date, format: .dateTime.day().month(.abbreviated).hour().minute())
                } label: {
                    Text(line.actor == .user ? line.text : "\(line.text) · \(line.actor.title)")
                }
                .font(.szMeta)
            }
        }
    }

    private struct HistoryLine: Identifiable {
        let id: String
        let date: Date
        let actor: ActionLogEntry.Actor
        let text: String
    }

    /// A binding that writes one field of the task through the model, so the change is audited and undoable.
    private func value<T: Sendable>(_ task: TaskItem, _ keyPath: WritableKeyPath<TaskItem, T> & Sendable) -> Binding<T>
    {
        Binding(
            get: { task[keyPath: keyPath] },
            set: { new in model.update(task.id) { $0[keyPath: keyPath] = new } })
    }
}

/// A text field that saves when the person finishes, not on every key, so undo steps stay meaningful.
/// A whole number of minutes; anything else, or zero, reads as "none".
private struct MinutesField: View {
    let title: String
    let minutes: Int?
    let prompt: String
    var clearsOnCommit = false
    let commit: (Int?) -> Void
    @State private var generation = 0

    init(
        _ title: String, minutes: Int?, prompt: String, clearsOnCommit: Bool = false, commit: @escaping (Int?) -> Void
    ) {
        self.title = title
        self.minutes = minutes
        self.prompt = prompt
        self.clearsOnCommit = clearsOnCommit
        self.commit = commit
    }

    var body: some View {
        CommittedField(title, text: minutes.map(String.init) ?? "", prompt: prompt) { text in
            commit(Int(text.trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? $0 : nil })
            if clearsOnCommit { generation += 1 }
        }
        // A new identity empties the field after an entry is logged.
        // Unique per field: three siblings with the same id were drawn as one field repeated.
        .id("\(title)-\(generation)")
    }
}

private struct CommittedField: View {
    let title: String
    let text: String
    var prompt = ""
    var multiline = false
    let commit: (String) -> Void
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    init(
        _ title: String, text: String, prompt: String = "", multiline: Bool = false, commit: @escaping (String) -> Void
    ) {
        self.title = title
        self.text = text
        self.prompt = prompt
        self.multiline = multiline
        self.commit = commit
    }

    var body: some View {
        TextField(title, text: $draft, prompt: Text(prompt), axis: multiline ? .vertical : .horizontal)
            .lineLimit(multiline ? 3...12 : 1...1)
            .focused($isFocused)
            .onAppear { draft = text }
            // The stored value changed elsewhere (undo, another window): show it unless the person is typing.
            .onChange(of: text) { if !isFocused { draft = text } }
            .onChange(of: isFocused) { if !isFocused { save() } }
            .onSubmit { save() }
    }

    private func save() {
        if draft != text { commit(draft) }
    }
}

/// An optional day: a date picker when set, a button to set it when not. Never a default date.
private struct DayField: View {
    /// Prefix of the accessibility identifiers of its two buttons.
    let id: String
    let title: String
    let day: Day?
    let model: ActivitiesModel
    let commit: (Day?) -> Void

    var body: some View {
        if let day {
            HStack {
                DatePicker(
                    title,
                    selection: Binding(get: { model.date(of: day) }, set: { commit(model.day(of: $0)) }),
                    displayedComponents: .date)
                Button {
                    commit(nil)
                } label: {
                    Label(L("Remover {1}", title.lowercased()), systemImage: "xmark.circle")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .accessibilityIdentifier("\(id)-remove")
            }
        } else {
            LabeledContent(title) {
                Button(L("Definir")) { commit(model.today) }
                    .accessibilityIdentifier("\(id)-set")
            }
        }
    }
}

/// One line of a checklist or of the acceptance criteria.
private struct ItemEntry: Identifiable, Equatable {
    var id: String
    var text: String
    var isOn: Bool
}

/// Checklist and acceptance criteria share this: tick, rename, remove and add, with a progress count.
private struct ItemList: View {
    /// Prefix of the accessibility identifiers of its controls.
    let id: String
    let title: String
    let addPrompt: String
    let items: [ItemEntry]
    let save: ([ItemEntry]) -> Void
    @State private var newText = ""

    var body: some View {
        Section {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                HStack {
                    Toggle(
                        item.text, isOn: Binding(get: { item.isOn }, set: { isOn in edit { $0[index].isOn = isOn } })
                    )
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .accessibilityIdentifier("\(id)-toggle-\(index)")
                    CommittedField(item.text, text: item.text) { text in edit { $0[index].text = text } }
                        .labelsHidden()
                    Button {
                        edit { $0.remove(at: index) }
                    } label: {
                        Label(L("Remover {1}", item.text), systemImage: "minus.circle")
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("\(id)-remove-\(index)")
                }
            }
            TextField(addPrompt, text: $newText, prompt: Text(addPrompt))
                .labelsHidden()
                .accessibilityIdentifier("\(id)-add")
                .onSubmit {
                    let text = newText.trimmingCharacters(in: .whitespaces)
                    guard !text.isEmpty else { return }
                    edit { $0.append(ItemEntry(id: "", text: text, isOn: false)) }
                    newText = ""
                }
        } header: {
            let done = items.filter(\.isOn).count
            Text(items.isEmpty ? title : L("{1} ({2} de {3})", title, done, items.count))
        }
    }

    private func edit(_ change: (inout [ItemEntry]) -> Void) {
        var edited = items
        change(&edited)
        save(edited)
    }
}

/// Search and choose a task this one waits for. Typing filters by title or number; Return picks the first.
private struct DependencyPicker: View {
    let model: ActivitiesModel
    let task: TaskItem
    let done: () -> Void
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        let candidates = model.dependencyCandidates(for: task.id, matching: text)
        VStack(alignment: .leading, spacing: Spacing.s) {
            TextField(L("Buscar por título ou número"), text: $text)
                .textFieldStyle(SZInputStyle())
                .focused($isFocused)
                .accessibilityIdentifier("dependency-search")
                .onSubmit { if let first = candidates.first { pick(first) } }
            if candidates.isEmpty {
                Text(text.isEmpty ? L("Nenhuma outra tarefa aberta.") : L("Nenhuma tarefa encontrada."))
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
                    .padding(.vertical, Spacing.s)
            } else {
                List(candidates) { link in
                    Button {
                        pick(link)
                    } label: {
                        Text(verbatim: TaskInspectorView.text(of: link, from: task)).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("dependency-candidate-\(link.number)")
                }
                .listStyle(.plain)
                .frame(height: min(CGFloat(candidates.count) * 28 + 8, 240))
            }
        }
        .padding(Spacing.m)
        .frame(width: 320)
        .onAppear { isFocused = true }
        .onExitCommand(perform: done)
    }

    private func pick(_ link: TaskLink) {
        model.addDependency(on: link.id, to: task.id)
        done()
    }
}
