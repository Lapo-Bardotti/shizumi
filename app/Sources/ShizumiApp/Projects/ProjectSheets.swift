import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

extension ProjectsModel {
    /// Takes the pending error out of the model, so a form can show it in place.
    fileprivate func takeError() -> String? {
        defer { errorMessage = nil }
        return errorMessage
    }
}

/// An optional day: a date picker when set, a button to set it when not. Never a default date.
private struct OptionalDayField: View {
    let title: String
    @Binding var day: Day?
    let model: ProjectsModel

    var body: some View {
        if let current = day {
            HStack {
                DatePicker(
                    title,
                    selection: Binding(get: { model.date(of: current) }, set: { day = Day($0, in: model.calendar) }),
                    displayedComponents: .date)
                Button {
                    day = nil
                } label: {
                    Label(L("Remover {1}", title.lowercased()), systemImage: "xmark.circle")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
            }
        } else {
            LabeledContent(title) {
                Button(L("Definir")) { day = model.today }
            }
        }
    }
}

/// Optional text as a field: empty means absent.
private func optional(_ text: Binding<String?>) -> Binding<String> {
    Binding(get: { text.wrappedValue ?? "" }, set: { text.wrappedValue = $0.isEmpty ? nil : $0 })
}

/// "Este projeto é remunerado?". On, saving the project opens the contract form; off, nothing
/// financial is asked. A project that already has a contract shows where it is managed instead.
private struct PaidProjectSection: View {
    let finance: FinanceModel?
    var projectID: Project.ID?
    @Binding var isPaid: Bool

    var body: some View {
        if let finance, finance.isModuleActive {
            Section {
                if let projectID, finance.isPaid(projectID) {
                    LabeledContent(L("Remunerado"), value: L("Sim"))
                } else {
                    Toggle(L("Este projeto é remunerado?"), isOn: $isPaid)
                        .accessibilityIdentifier("project-paid")
                }
            } footer: {
                Group {
                    if let projectID, finance.isPaid(projectID) {
                        Text(L("Contratos e cobranças ficam na área Financeiro do projeto."))
                    } else {
                        Text(
                            isPaid
                                ? L("Ao salvar, abre o contrato: cliente, valor, moeda, parcelas e prévia da agenda.")
                                : L("Projeto gratuito não pede nenhum dado financeiro."))
                    }
                }
                .foregroundStyle(.szSecondary)
            }
        }
    }
}

// MARK: - Projects

struct NewProjectSheet: View {
    let model: ProjectsModel
    var finance: FinanceModel? = nil
    @Binding var paidProject: Project.ID?
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ProjectDraft()
    @State private var error: String?
    @State private var isPaid = false

    var body: some View {
        SheetFrame(title: L("Novo projeto"), error: error) {
            Section {
                TextField(L("Nome"), text: $draft.name, prompt: Text(L("Ex.: Site da clínica")))
                    .accessibilityIdentifier("project-name")
                TextField(
                    L("Objetivo"), text: optional($draft.objective), prompt: Text(L("O que este projeto entrega")),
                    axis: .vertical
                )
                .lineLimit(2...4)
                OptionalDayField(title: L("Data-alvo"), day: $draft.targetDate, model: model)
                SZSelect(L("Estado"), selection: $draft.status, value: draft.status.title) {
                    ForEach([Project.Status.active, .idea, .paused], id: \.self) { Text($0.title).tag($0) }
                }
            } footer: {
                Group {
                    Text(L("Só o nome é obrigatório. O resto pode ser preenchido depois."))

                }
                .foregroundStyle(.szSecondary)
            }
            Section {
                SZSelect(L("Modelo"), selection: $draft.template, value: draft.template.title) {
                    ForEach(ProjectTemplate.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } footer: {
                Group {
                    Text(draft.template.summary)

                }
                .foregroundStyle(.szSecondary)
            }
            PaidProjectSection(finance: finance, isPaid: $isPaid)
        } actions: {
            Button(L("Cancelar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Criar")) {
                if let created = model.createProject(draft) {
                    if isPaid { paidProject = created.id }
                    dismiss()
                } else {
                    error = model.takeError()
                }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(draft.name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .frame(minHeight: 440)
    }
}

/// The project's client. A project without one picks it here; changing it later happens on the client's
/// page, because unlinking takes what was published off the portal.
private struct ClientField: View {
    let clients: ClientsModel
    let projectID: Project.ID
    @Binding var client: ClientOrganization.ID?

    var body: some View {
        Section {
            if let linked = clients.link(of: projectID) {
                LabeledContent(L("Cliente")) {
                    Text(clients.clients.first { $0.id == linked.clientId }?.name ?? L("Cliente"))
                }
            } else {
                SZSelect(L("Cliente"), selection: $client, value: name) {
                    Text(L("Sem cliente")).tag(ClientOrganization.ID?.none)
                    ForEach(clients.clients) { Text($0.name).tag(ClientOrganization.ID?.some($0.id)) }
                }
                .accessibilityIdentifier("project-client")
            }
        } footer: {
            Text(
                clients.link(of: projectID) == nil
                    ? L("Ligar a um cliente não publica nada.")
                    : L("Para desligar, use a página do cliente em Clientes.")
            )
            .foregroundStyle(.szSecondary)
        }
    }

    private var name: String { clients.clients.first { $0.id == client }?.name ?? L("Sem cliente") }
}

struct EditProjectSheet: View {
    let model: ProjectsModel
    let finance: FinanceModel?
    /// The client the project belongs to. Nil while the Clients module is off.
    let clients: ClientsModel?
    @Binding var paidProject: Project.ID?
    @State private var project: Project
    @Environment(\.dismiss) private var dismiss
    @State private var tags: String
    @State private var isPaid = false
    @State private var client: ClientOrganization.ID?

    init(
        model: ProjectsModel, project: Project, finance: FinanceModel? = nil, clients: ClientsModel? = nil,
        paidProject: Binding<Project.ID?>
    ) {
        self.model = model
        self.finance = finance
        self.clients = clients
        _paidProject = paidProject
        _project = State(initialValue: project)
        _tags = State(initialValue: project.tags.joined(separator: ", "))
    }

    var body: some View {
        SheetFrame(title: L("Editar projeto")) {
            Section {
                TextField(L("Nome"), text: $project.name)
                TextField(L("Objetivo"), text: optional($project.objective), axis: .vertical).lineLimit(2...4)
                TextField(L("Descrição"), text: optional($project.details), axis: .vertical).lineLimit(2...6)
                OptionalDayField(title: L("Data-alvo"), day: $project.targetDate, model: model)
                SZSelect(L("Estado"), selection: $project.status, value: project.status.title) {
                    ForEach(Project.Status.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                TextField(L("Tags"), text: $tags, prompt: Text(L("Separadas por vírgula")))
            }
            Section(L("Escopo e sucesso")) {
                TextField(L("Escopo incluído"), text: optional($project.scopeIncluded), axis: .vertical).lineLimit(
                    2...6
                )
                .accessibilityIdentifier("project-scope-included")
                TextField(L("Escopo excluído"), text: optional($project.scopeExcluded), axis: .vertical).lineLimit(
                    2...6)
                TextField(L("Critério de sucesso"), text: optional($project.successCriterion), axis: .vertical)
                    .lineLimit(2...4)
            }
            if let clients { ClientField(clients: clients, projectID: project.id, client: $client) }
            PaidProjectSection(finance: finance, projectID: project.id, isPaid: $isPaid)
        } actions: {
            Button(L("Cancelar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Salvar")) {
                var withTags = project
                withTags.tags = tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                let edited = withTags
                // The fields of this form only; version and timestamps stay the store's.
                model.update(edited.id) { stored in
                    stored.name = edited.name
                    stored.objective = edited.objective
                    stored.details = edited.details
                    stored.targetDate = edited.targetDate
                    stored.status = edited.status
                    stored.tags = edited.tags
                    stored.scopeIncluded = edited.scopeIncluded
                    stored.scopeExcluded = edited.scopeExcluded
                    stored.successCriterion = edited.successCriterion
                }
                if let client, let clients, clients.link(of: edited.id) == nil { clients.link(edited.id, to: client) }
                if isPaid { paidProject = edited.id }
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(project.name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .frame(minHeight: 560)
    }
}

struct DeliverableSheet: View {
    let model: ProjectsModel
    @State var deliverable: Deliverable
    let isNew: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    var body: some View {
        SheetFrame(title: isNew ? L("Novo entregável") : L("Entregável"), error: error) {
            Section {
                TextField(L("Título"), text: $deliverable.title)
                TextField(
                    L("Descrição"), text: $deliverable.details,
                    prompt: Text(L("O que precisa existir para ser aceito")),
                    axis: .vertical
                )
                .lineLimit(2...6)
                SZSelect(L("Estado"), selection: $deliverable.state, value: deliverable.state.title) {
                    ForEach(Deliverable.State.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } footer: {
                Group {
                    Text(L("Aceitar é um ato seu. Entregue e ainda não aceito não conta no progresso."))

                }
                .foregroundStyle(.szSecondary)
            }
        } actions: {
            Button(L("Cancelar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Salvar")) {
                if model.save(deliverable) { dismiss() } else { error = model.takeError() }
            }
            .keyboardShortcut(.defaultAction)
        }
    }
}

// MARK: - Risks

struct RiskSheet: View {
    let model: ProjectsModel
    @State var risk: RiskItem
    let isNew: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    private var scale: RiskScale { model.detail?.scale ?? .standard }

    var body: some View {
        SheetFrame(title: isNew ? L("Novo registro") : risk.kind.title, error: error) {
            Section {
                SZSelect(L("Tipo"), selection: $risk.kind, value: risk.kind.title) {
                    ForEach(RiskItem.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                TextField(L("Título"), text: $risk.title)
                    .accessibilityIdentifier("risk-title")
                TextField(L("Causa"), text: $risk.cause, axis: .vertical).lineLimit(1...4)
                TextField(risk.kind == .issue ? L("O que aconteceu") : L("Evento"), text: $risk.event, axis: .vertical)
                    .lineLimit(1...4)
                TextField(L("Consequência"), text: $risk.consequence, axis: .vertical).lineLimit(1...4)
                TextField(L("Categoria"), text: $risk.category, prompt: Text(L("Ex.: prazo, escopo, técnica")))
            } footer: {
                Group {
                    Text(risk.kind.explanation)

                }
                .foregroundStyle(.szSecondary)
            }
            Section {
                if risk.kind != .issue {
                    step(L("Probabilidade"), $risk.probability, scale.probability, unknown: L("Não avaliada"))
                }
                step(L("Impacto"), $risk.impact, scale.impact, unknown: L("Não avaliado"))
                LabeledContent(L("Avaliação"), value: ProjectText.assessment(risk))
            } header: {
                Text(L("Avaliação"))
            } footer: {
                Group {
                    Text(
                        L(
                            "A pontuação orienta a triagem. Não é valor esperado nem probabilidade matemática, e o que não se sabe fica como não avaliado."
                        )
                    )

                }
                .foregroundStyle(.szSecondary)
            }
            Section(L("Resposta")) {
                SZSelect(
                    L("Resposta"), selection: $risk.response, value: risk.response?.title ?? L("Sem resposta definida")
                ) {
                    Text(L("Sem resposta definida")).tag(RiskItem.Response?.none)
                    ForEach(RiskItem.Response.allCases, id: \.self) { Text($0.title).tag(RiskItem.Response?.some($0)) }
                }
                TextField(L("Plano de resposta"), text: $risk.responsePlan, axis: .vertical).lineLimit(1...4)
                TextField(L("Contingência"), text: $risk.contingency, axis: .vertical).lineLimit(1...4)
                TextField(L("Responsável"), text: $risk.owner)
                TextField(L("Gatilho"), text: $risk.trigger, prompt: Text(L("O que mostraria que está para acontecer")))
                OptionalDayField(title: L("Horizonte"), day: $risk.horizon, model: model)
                OptionalDayField(title: L("Revisar em"), day: $risk.reviewAt, model: model)
            }
            Section {
                TextField(L("Evidências"), text: $risk.evidence, axis: .vertical).lineLimit(1...6)
                if risk.kind != .issue {
                    step(
                        L("Probabilidade residual"), $risk.residualProbability, scale.probability,
                        unknown: L("Não avaliada"))
                }
                step(L("Impacto residual"), $risk.residualImpact, scale.impact, unknown: L("Não avaliado"))
                Toggle(
                    L("Encerrado"),
                    isOn: Binding(get: { risk.status == .closed }, set: { risk.status = $0 ? .closed : .open }))
            } header: {
                Text(L("Evidências e risco residual"))
            } footer: {
                Group {
                    Text(L("Residual é o que se espera que reste depois da resposta."))

                }
                .foregroundStyle(.szSecondary)
            }
        } actions: {
            if !isNew {
                Button(L("Excluir"), role: .destructive) {
                    model.deleteRisk(risk.id)
                    dismiss()
                }
                .help(L("Excluir o registro. Dá para desfazer com ⌘Z."))
            }
            Spacer()
            Button(L("Cancelar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(L("Salvar")) {
                if model.save(risk) { dismiss() } else { error = model.takeError() }
            }
            .keyboardShortcut(.defaultAction)
        }
        .frame(minHeight: 620)
    }

    /// One of the two ordinal scales, each step with its definition in words.
    private func step(_ title: String, _ value: Binding<Int?>, _ words: [String], unknown: String) -> some View {
        Picker(title, selection: value) {
            Text(unknown).tag(Int?.none)
            ForEach(RiskScale.range, id: \.self) { level in
                Text(verbatim: "\(level), \(words[level - 1])").tag(Int?.some(level))
            }
        }
    }
}

/// What each step of the two scales means in this project.
struct RiskScaleSheet: View {
    let model: ProjectsModel
    let projectID: Project.ID
    @Environment(\.dismiss) private var dismiss
    @State private var probability = RiskScale.standard.probability
    @State private var impact = RiskScale.standard.impact

    var body: some View {
        SheetFrame(title: L("Escalas de risco")) {
            Section(L("Probabilidade")) {
                ForEach(RiskScale.range, id: \.self) { level in
                    TextField(L("Nível {1}", level), text: $probability[level - 1])
                }
            }
            Section {
                ForEach(RiskScale.range, id: \.self) { level in
                    TextField(L("Nível {1}", level), text: $impact[level - 1])
                }
            } header: {
                Text(L("Impacto"))
            } footer: {
                Group {
                    Text(L("Valem só para este projeto. Um nível deixado em branco volta à definição padrão."))

                }
                .foregroundStyle(.szSecondary)
            }
        } actions: {
            Button(L("Restaurar padrão")) {
                probability = RiskScale.standard.probability
                impact = RiskScale.standard.impact
            }
            Spacer()
            Button(L("Cancelar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(L("Salvar")) {
                model.saveScale(RiskScale(probability: probability, impact: impact), for: projectID)
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
        }
        .frame(minHeight: 560)
        .onAppear {
            if let scale = model.detail?.scale {
                probability = scale.probability
                impact = scale.impact
            }
        }
    }
}

// MARK: - Files

/// Name, logical folder and tags of a library entry. The file itself is never renamed or moved.
struct FileEntrySheet: View {
    let model: ProjectsModel
    let file: ProjectFile
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var folder: String
    @State private var tags: String

    init(model: ProjectsModel, file: ProjectFile) {
        self.model = model
        self.file = file
        _name = State(initialValue: file.name)
        _folder = State(initialValue: file.folder)
        _tags = State(initialValue: file.tags.joined(separator: ", "))
    }

    var body: some View {
        SheetFrame(title: L("Entrada da biblioteca")) {
            Section {
                TextField(L("Nome"), text: $name)
                TextField(L("Pasta"), text: $folder, prompt: Text(L("Ex.: contratos/2026. Vazio fica no topo.")))
                TextField(L("Tags"), text: $tags, prompt: Text(L("Separadas por vírgula")))
            } footer: {
                Group {
                    Text(
                        file.mode == .linkedOriginal
                            ? L(
                                "Muda só a entrada na biblioteca. O original em {1} não é renomeado nem movido.",
                                file.originPath)
                            : L("Pastas são lógicas: organizam a biblioteca sem mover a cópia guardada pelo app."))

                }
                .foregroundStyle(.szSecondary)
            }
            Section(L("Arquivo")) {
                LabeledContent(L("Modo"), value: file.mode.title)
                LabeledContent(L("Busca"), value: file.indexStatus.title)
                LabeledContent(L("Origem"), value: file.originPath)
                if let checksum = file.checksum {
                    LabeledContent("SHA-256", value: String(checksum.prefix(16)) + "…")
                }
            }
        } actions: {
            Button(L("Cancelar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Salvar")) {
                let (newName, newFolder) = (name.trimmingCharacters(in: .whitespaces), FileFolder.normalized(folder))
                let newTags = tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                model.updateFile(file.id) { entry in
                    if !newName.isEmpty { entry.name = newName }
                    entry.folder = newFolder
                    entry.tags = newTags
                }
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
        }
        .frame(minHeight: 420)
    }
}

// MARK: - Export

/// Writes the project to a folder the person picks and shows what went and what stayed out.
struct ExportSheet: View {
    let model: ProjectsModel
    let project: Project
    @Environment(\.dismiss) private var dismiss
    @State private var includesFiles = false
    @State private var isPicking = false
    @State private var manifest: ExportManifest?
    @State private var destination: URL?

    var body: some View {
        SheetFrame(title: L("Exportar {1}", project.name)) {
            if let manifest {
                Section(L("Exportado")) {
                    ForEach(manifest.included, id: \.self) { Text($0).font(.szMeta) }
                }
                Section {
                    if manifest.leftOut.isEmpty { Text(L("Nada ficou de fora.")).font(.szMeta) }
                    ForEach(Array(manifest.leftOut.enumerated()), id: \.offset) { _, item in
                        LabeledContent(item.item) { Text(item.reason) }.font(.szMeta)
                    }
                } header: {
                    Text(L("Ficou de fora"))
                } footer: {
                    Group {
                        if let destination { Text(L("Pasta: {1}", destination.path)) }

                    }
                    .foregroundStyle(.szSecondary)
                }
            } else {
                Section {
                    Toggle(L("Incluir cópias gerenciadas dos arquivos"), isOn: $includesFiles)
                } footer: {
                    Group {
                        Text(
                            L(
                                "São gravados projeto.md, projeto.json, tarefas.csv e MANIFESTO.md em uma pasta nova dentro da que você escolher. Arquivos vinculados são só referenciados, nunca copiados, e o manifesto lista o que ficou de fora."
                            )
                        )

                    }
                    .foregroundStyle(.szSecondary)
                }
            }
        } actions: {
            if manifest == nil {
                Button(L("Cancelar"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(L("Escolher pasta e exportar…")) { isPicking = true }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("export-choose-folder")
            } else {
                if let destination {
                    Button(L("Mostrar no Finder")) { NSWorkspace.shared.activateFileViewerSelecting([destination]) }
                }
                Spacer()
                Button(L("Concluir")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(minHeight: 360)
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.folder]) { result in
            guard case .success(let folder) = result else { return }
            let scoped = folder.startAccessingSecurityScopedResource()
            defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
            // A folder of its own, so nothing already there is overwritten.
            let target = folder.appending(
                path: ExportSheet.folderName(for: project, at: .now), directoryHint: .isDirectory)
            manifest = model.export(project.id, to: target, includingManagedFiles: includesFiles)
            destination = manifest == nil ? nil : target
            if manifest == nil { dismiss() }
        }
    }

    /// "Site da clínica 2026-12-03 1432": readable, sortable and safe as a folder name.
    static func folderName(for project: Project, at date: Date) -> String {
        let stamp = date.formatted(
            .verbatim(
                "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)",
                locale: Locale(identifier: "en_US_POSIX"), timeZone: .current,
                calendar: Calendar(identifier: .gregorian)))
        let name = project.name.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
        return "\(name) \(stamp)"
    }
}
