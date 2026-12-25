import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// Project > Integrations: which repositories serve the project, how far the integration may
/// go, the rules, and evidence that cites no task of the project. Self-contained, so the Projects screen
/// can mount it; the integrations centre opens it as a sheet meanwhile.
struct ProjectIntegrationsView: View {
    let model: GitHubModel
    let projectID: Project.ID
    @State private var editing: AutomationRule?
    @State private var pickingLocal = false

    private var policy: ProjectGitHubPolicy { model.policy(of: projectID) }

    var body: some View {
        Form {
            Section {
                Picker(L("Modo"), selection: binding(\.mode)) {
                    ForEach(ProjectGitHubPolicy.Mode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("project-mode")
                Toggle(L("Concluir só com todos os checks passando"), isOn: binding(\.requiresPassingChecks))
                Toggle(L("Concluir só com revisão aprovada"), isOn: binding(\.requiresApprovedReview))
                Picker(L("Conclusão automática"), selection: binding(\.autoConclusion)) {
                    ForEach(ProjectGitHubPolicy.AutoConclusion.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("project-auto-conclusion")
            } header: {
                Text(L("Autonomia"))
            } footer: {
                Group {
                    Text(policy.mode.explanation)
                    if policy.autoConclusion != .off {
                        Text(model.snapshot.evaluation(for: projectID).summary)
                    }

                }
                .foregroundStyle(.szSecondary)
            }
            repositories
            rules
            unlinked
            labelledSet
            PendingSection(model: model, proposals: model.snapshot.pendingProposals(in: projectID))
        }
        .szForm()
        .sheet(item: $editing) { rule in
            RuleEditor(model: model, rule: rule)
        }
        .fileImporter(isPresented: $pickingLocal, allowedContentTypes: [.folder]) { result in
            guard case .success(let folder) = result else { return }
            Task { await model.linkLocal(folder, to: projectID) }
        }
        // Opening the project reads its local repositories again, as opening the app does.
        .task(id: projectID) { await model.syncLocal() }
    }

    private var repositories: some View {
        Section {
            let bindings = model.bindings(of: projectID)
            if bindings.isEmpty {
                Text(L("Nenhum repositório ligado a este projeto.")).foregroundStyle(.szSecondary)
            }
            ForEach(bindings) { binding in
                if let repository = model.snapshot.repository(binding.repositoryId) {
                    BindingEditor(model: model, binding: binding, repository: repository)
                }
            }
            let available = model.bindableRepositories.filter { repository in
                !bindings.contains { $0.repositoryId == repository.id }
            }
            Menu(L("Ligar repositório")) {
                ForEach(available) { repository in
                    Button(repository.fullName) { model.bind(repository.id, to: projectID) }
                }
            }
            .disabled(available.isEmpty)
            .accessibilityIdentifier("bind-repository")
            Button(L("Ligar repositório local…")) { pickingLocal = true }
                .accessibilityIdentifier("bind-local-repository")
        } header: {
            Text(L("Repositórios"))
        } footer: {
            Group {
                Text(
                    L(
                        "Só aparecem os repositórios marcados para leitura na conta. Branches e paths vazios leem o branch padrão e o repositório inteiro. Um commit que só muda paths excluídos não é lido."
                    )
                )
                Text(
                    L(
                        "Um repositório local é uma pasta deste Mac lida pelo git, só leitura: nada é gravado, buscado ou enviado. Branches lidos são branches locais."
                    )
                )

            }
            .foregroundStyle(.szSecondary)
        }
    }

    private var rules: some View {
        Section {
            let rules = model.rules(of: projectID)
            if rules.isEmpty {
                Text(L("Nenhuma regra. Sem regra, nada muda sozinho: tudo vira proposta.")).foregroundStyle(
                    .szSecondary)
            }
            ForEach(rules) { rule in
                HStack {
                    Toggle(
                        isOn: Binding(
                            get: { rule.isEnabled },
                            set: { isOn in
                                var changed = rule
                                changed.isEnabled = isOn
                                model.save(changed)
                            })
                    ) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rule.name.isEmpty ? rule.trigger.title : rule.name)
                            Text("\(rule.trigger.title): \(rule.trigger.proposalKind.title.lowercased())")
                                .font(.szMeta)
                                .foregroundStyle(.szSecondary)
                        }
                    }
                    Button(L("Editar…")) { editing = rule }
                    Button {
                        model.deleteRule(rule.id)
                    } label: {
                        Label(L("Excluir regra"), systemImage: "trash")
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                }
            }
            Button(L("Nova regra…")) { editing = model.draftRule(for: projectID) }
                .accessibilityIdentifier("new-rule")
        } header: {
            Text(L("Regras de automação"))
        } footer: {
            Group {
                Text(
                    policy.mode == .autonomous
                        ? L(
                            "Regras ativas aplicam início, revisão e bloqueio. Concluir e reabrir nunca são automáticos."
                        )
                        : L("Regras só agem no modo Autônomo. Nos outros modos elas ficam guardadas.")
                )

            }
            .foregroundStyle(.szSecondary)
        }
    }

    /// Conclusions proposed with automatic conclusion on, for the person to say which tasks were really
    /// delivered. Hidden while there is none and the automation is off.
    @ViewBuilder private var labelledSet: some View {
        let verdicts = model.snapshot.shadowVerdicts(in: projectID)
        if policy.autoConclusion != .off || !verdicts.isEmpty {
            Section {
                if verdicts.isEmpty {
                    Text(L("Nenhuma conclusão proposta com a conclusão automática ligada.")).foregroundStyle(
                        .szSecondary)
                }
                ForEach(verdicts) { verdict in
                    Picker(
                        selection: Binding(get: { verdict.label }, set: { model.label(verdict.id, as: $0) })
                    ) {
                        Text(L("Sem rótulo")).tag(StatusProposal.Label?.none)
                        ForEach(StatusProposal.Label.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            if let task = model.task(verdict.taskId) {
                                Text(verbatim: "#\(task.number) \(task.title)").lineLimit(1)
                            }
                            Text(verdict.wouldAutoConclude ? L("Concluiria") : L("Não concluiria"))
                                .font(.szMeta)
                                .foregroundStyle(.szSecondary)
                        }
                    }
                    .accessibilityIdentifier("label-\(verdict.id)")
                }
            } header: {
                Text(L("Conjunto rotulado"))
            } footer: {
                Group { Text(AutoConclusionReport(verdicts).summary) }
                    .foregroundStyle(.szSecondary)
            }
        }
    }

    /// Evidence of the project's repositories that cites no task of it: linked by hand or left alone.
    private var unlinked: some View {
        let bound = Set(model.bindings(of: projectID).map(\.repositoryId))
        let items = Array(model.snapshot.unlinkedEvidence.filter { bound.contains($0.repositoryId) }.prefix(20))
        let tasks: [GitHubTaskRef] = model.snapshot.tasks.values.filter { $0.projectId == projectID }
            .sorted { $0.number < $1.number }
        return Section {
            if items.isEmpty {
                Text(L("Toda evidência lida cita uma tarefa.")).foregroundStyle(.szSecondary)
            }
            ForEach(items) { evidence in
                UnlinkedRow(model: model, evidence: evidence, tasks: tasks)
            }
        } header: {
            Text(L("Sem tarefa"))
        } footer: {
            Group {
                Text(
                    L(
                        "Cite a tarefa como {1} no branch, no título ou na mensagem para o vínculo ser automático.",
                        TaskReference.text(for: 12))
                )

            }
            .foregroundStyle(.szSecondary)
        }
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<ProjectGitHubPolicy, Value>) -> Binding<Value> {
        Binding(
            get: { policy[keyPath: keyPath] },
            set: { value in
                var changed = policy
                changed[keyPath: keyPath] = value
                model.setPolicy(changed, for: projectID)
            })
    }
}

/// Branches read, merge targets and paths of one repository in one project. Committed when a field loses focus.
private struct BindingEditor: View {
    let model: GitHubModel
    let binding: RepositoryBinding
    let repository: ExternalRepository
    @State private var branches = ""
    @State private var targets = ""
    @State private var paths = ""
    @State private var excluded = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack {
                Text(repository.fullName).font(.szBody.weight(.semibold))
                Spacer()
                Button(L("Desligar"), role: .destructive) { model.unbind(binding.id) }
                    .accessibilityIdentifier("unbind-\(repository.fullName)")
            }
            if repository.isLocal {
                Text(L("Local · {1}", repository.originPath ?? "")).font(.szMeta).foregroundStyle(.szSecondary)
                if let error = repository.lastError {
                    Text(error).font(.szMeta).foregroundStyle(.szSecondary)
                }
            }
            field(L("Branches lidos"), $branches, prompt: repository.defaultBranch)
            field(L("Branches de destino"), $targets, prompt: repository.defaultBranch)
            field(L("Paths"), $paths, prompt: L("Repositório inteiro"))
            field(L("Paths excluídos"), $excluded, prompt: L("Nenhum"))
        }
        .onAppear {
            branches = binding.branches.joined(separator: ", ")
            targets = binding.targetBranches.joined(separator: ", ")
            paths = binding.includePaths.joined(separator: ", ")
            excluded = binding.excludePaths.joined(separator: ", ")
        }
    }

    private func field(_ title: String, _ text: Binding<String>, prompt: String) -> some View {
        TextField(title, text: text, prompt: Text(prompt))
            .onSubmit(save)
            .accessibilityIdentifier("binding-\(title)")
    }

    private func save() {
        func list(_ text: String) -> [String] {
            text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        var changed = binding
        changed.branches = list(branches)
        changed.targetBranches = list(targets)
        changed.includePaths = list(paths)
        changed.excludePaths = list(excluded)
        model.save(changed)
    }
}

/// Event, filters, the one action the event allows, a preview with no effect, then activation.
struct RuleEditor: View {
    let model: GitHubModel
    @State var rule: AutomationRule
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let preview = model.preview(rule)
        VStack(alignment: .leading, spacing: 0) {
            Text(L("Regra de automação"))
                .font(.szSection)
                .padding([.horizontal, .top], Spacing.l)
                .accessibilityAddTraits(.isHeader)
            Form {
                Section(L("Quando")) {
                    TextField(L("Nome"), text: $rule.name, prompt: Text(L("Opcional")))
                    Picker(L("Evento"), selection: $rule.trigger) {
                        ForEach(AutomationRule.Trigger.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("rule-trigger")
                }
                Section(L("Filtros")) {
                    Picker(L("Repositório"), selection: $rule.repositoryId) {
                        Text(L("Qualquer um do projeto")).tag(ExternalRepository.ID?.none)
                        ForEach(model.bindings(of: rule.projectId)) { binding in
                            if let repository = model.snapshot.repository(binding.repositoryId) {
                                Text(repository.fullName).tag(ExternalRepository.ID?.some(repository.id))
                            }
                        }
                    }
                    TextField(
                        L("Branch"), text: $rule.branchPattern, prompt: Text(L("Qualquer; feat/* aceita prefixo")))
                    Toggle(
                        L("Não agir enquanto um check falha ou não pode ser lido"), isOn: $rule.requiresHealthyChecks)
                }
                Section {
                    ForEach(AutomationRule.filterableStates, id: \.self) { state in
                        Toggle(state.title, isOn: taskState(state))
                            .accessibilityIdentifier("rule-state-\(state.rawValue)")
                    }
                } header: {
                    Text(L("Estado da tarefa"))
                } footer: {
                    Text(L("Nenhum marcado aceita qualquer estado.")).foregroundStyle(.szSecondary)
                }
                Section {
                    LabeledContent(L("Ação"), value: rule.trigger.proposalKind.title)
                } footer: {
                    Group {
                        Text(
                            L(
                                "Cada evento só permite uma mudança que não encerra a tarefa. Concluir e reabrir ficam sempre para você."
                            )
                        )

                    }
                    .foregroundStyle(.szSecondary)
                }
                Section {
                    if preview.isEmpty {
                        Text(L("Hoje esta regra não mudaria nenhuma tarefa.")).foregroundStyle(.szSecondary)
                    }
                    ForEach(preview, id: \.idempotencyKey) { draft in
                        VStack(alignment: .leading, spacing: 2) {
                            if let task = model.task(draft.taskId) {
                                Text(verbatim: "#\(task.number) \(task.title)")
                            }
                            Text(draft.reason).font(.szMeta).foregroundStyle(.szSecondary)
                        }
                    }
                } header: {
                    Text(L("Prévia"))
                } footer: {
                    Group {
                        Text(L("Calculada com as evidências já lidas. Nada é alterado pela prévia."))

                    }
                    .foregroundStyle(.szSecondary)
                }
                Section {
                    Toggle(L("Regra ativa"), isOn: $rule.isEnabled)
                        .accessibilityIdentifier("rule-enabled")
                }
            }
            .szForm()
            HStack {
                Button(L("Cancelar"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(L("Salvar")) { if model.save(rule) { dismiss() } }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("rule-save")
            }
            .padding(Spacing.l)
        }
        .frame(width: 480, height: 620)
    }

    private func taskState(_ state: SummaryBucket) -> Binding<Bool> {
        Binding(
            get: { rule.taskStates.contains(state) },
            set: { isOn in
                rule.taskStates = AutomationRule.filterableStates.filter {
                    $0 == state ? isOn : rule.taskStates.contains($0)
                }
            })
    }
}

/// The integrations of one project, as a sheet.
struct ProjectIntegrationsSheet: View {
    let model: GitHubModel
    let projectID: Project.ID
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L("Integrações de {1}", model.projects.first { $0.id == projectID }?.name ?? L("projeto")))
                .font(.szSection)
                .padding([.horizontal, .top], Spacing.l)
                .accessibilityAddTraits(.isHeader)
            ProjectIntegrationsView(model: model, projectID: projectID)
            HStack {
                Spacer()
                Button(L("Fechar")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("project-integrations-close")
            }
            .padding(Spacing.l)
        }
        .frame(width: 560, height: 680)
    }
}

/// Offers only tasks GitHub already knows (linked or proposed); any task links from its own
/// inspector.
private struct UnlinkedRow: View {
    let model: GitHubModel
    let evidence: Evidence
    let tasks: [GitHubTaskRef]

    var body: some View {
        HStack {
            Label(evidence.line, systemImage: evidence.kind.systemImage).lineLimit(2)
            Spacer()
            Menu(L("Vincular")) {
                ForEach(tasks) { task in
                    Button {
                        model.link(evidence.id, to: task.id)
                    } label: {
                        Text(verbatim: "#\(task.number) \(task.title)")
                    }
                }
            }
            .disabled(tasks.isEmpty)
            .fixedSize()
        }
    }
}
