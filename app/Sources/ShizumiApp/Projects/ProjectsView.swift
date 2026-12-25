import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// Where a shortcut of Projects leads. The records are the same ones; only the destination changes.
enum ProjectJump {
    case activities(TaskFilter)
    case schedule(TaskFilter)
    case task(TaskItem.ID)
    case finance(Project.ID)
    /// The project's client, on the Clients destination.
    case clients
}

/// Forms the Projects destination opens. One at a time.
enum ProjectsSheet: Identifiable {
    case newProject
    case editProject(Project)
    case deliverable(Deliverable, isNew: Bool)
    case risk(RiskItem, isNew: Bool)
    case scale(Project.ID)
    case file(ProjectFile)
    case export(Project)

    var id: String {
        switch self {
        case .newProject: "new-project"
        case .editProject(let project): "edit-\(project.id)"
        case .deliverable(let deliverable, _): "deliverable-\(deliverable.id)"
        case .risk(let risk, _): "risk-\(risk.id)"
        case .scale(let id): "scale-\(id)"
        case .file(let file): "file-\(file.id)"
        case .export(let project): "export-\(project.id)"
        }
    }
}

/// Projects: the administrative area of the portfolio. Daily execution stays in Activities.
struct ProjectsView: View {
    @Bindable var model: ProjectsModel
    /// Whether the optional Clients module is on; work logs and sharing are offered only then.
    let showsClients: Bool
    /// The clients the projects belong to. Nil where there is no clients model (snapshot scenes).
    var clients: ClientsModel? = nil
    /// Contracts of paid projects. Nil where there is no finance model.
    var finance: FinanceModel? = nil
    /// Repositories read for each project. Nil where there is no GitHub model.
    var github: GitHubModel? = nil
    /// Proposals shown in a project's overview. Nil where there is no assistant.
    var assistant: AssistantModel? = nil
    let jump: (ProjectJump) -> Void
    @Environment(\.undoManager) private var undoManager
    @State private var sheet: ProjectsSheet?
    @State private var logging: LogActivityTarget?
    /// A project marked as paid in its form, waiting for that form to close before the contract form opens.
    @State private var paidProject: Project.ID?

    var body: some View {
        VStack(spacing: 0) {
            if let notice = model.notice {
                InlineNotice(notice, systemImage: "info.circle", actionTitle: L("Entendi")) { model.notice = nil }
                    .padding(.horizontal, Spacing.l)
                    .padding(.top, Spacing.m)
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .confirmationDialog(
            L("Este projeto está no portal do cliente"),
            isPresented: Binding(get: { model.archiveChoice != nil }, set: { if !$0 { model.archiveChoice = nil } }),
            presenting: model.archiveChoice
        ) { id in
            Button(L("Arquivar e manter no portal")) { model.archive(id, keepOnPortal: true) }
            Button(L("Arquivar e retirar do portal"), role: .destructive) { model.archive(id, keepOnPortal: false) }
            Button(L("Cancelar"), role: .cancel) { model.archiveChoice = nil }
        } message: { _ in
            Text(
                L(
                    "Mantido, o cliente vê o projeto como arquivado. Retirado, ele some do portal na próxima entrega, com tudo o que está nele."
                )
            )
        }
        .buttonStyle(SZActionStyle())
        .toolbar { toolbar }
        .task(id: model.requestsNewProject) {
            guard model.requestsNewProject else { return }
            model.requestsNewProject = false
            sheet = .newProject
        }
        .sheet(item: $sheet, onDismiss: openPaidContract) { sheet in
            switch sheet {
            case .newProject: NewProjectSheet(model: model, finance: finance, paidProject: $paidProject)
            case .editProject(let project):
                EditProjectSheet(
                    model: model, project: project, finance: finance, clients: showsClients ? clients : nil,
                    paidProject: $paidProject)
            case .deliverable(let deliverable, let isNew):
                DeliverableSheet(model: model, deliverable: deliverable, isNew: isNew)
            case .risk(let risk, let isNew): RiskSheet(model: model, risk: risk, isNew: isNew)
            case .scale(let id): RiskScaleSheet(model: model, projectID: id)
            case .file(let file): FileEntrySheet(model: model, file: file)
            case .export(let project): ExportSheet(model: model, project: project)
            }
        }
        .sheet(isPresented: Binding(get: { finance?.editor != nil }, set: { if !$0 { finance?.editor = nil } })) {
            if let finance { AgreementSheet(model: finance) }
        }
        .alert(L("Não foi possível concluir"), isPresented: .constant(model.errorMessage != nil)) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .onAppear {
            model.undoManager = undoManager
            model.openActivities = { jump(.activities($0)) }
            model.openSchedule = { jump(.schedule($0)) }
            model.openTask = { jump(.task($0)) }
            // Tasks change in the other destinations while this one is away.
            model.refresh()
        }
    }

    @ViewBuilder
    private var content: some View {
        if !model.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
            SearchResults(model: model)
        } else if let detail = model.detail {
            ProjectDetailView(
                model: model, detail: detail, finance: finance, github: github,
                openFinance: { jump(.finance($0)) },
                logActivity: showsClients && clients != nil ? { logging = LogActivityTarget(project: $0) } : nil,
                share: showsClients && clients != nil ? { share($0) } : nil,
                hasClient: clients?.link(of: detail.project.id) != nil,
                assistant: assistant,
                open: { sheet = $0 }
            )
            .sheet(item: $logging) { target in
                if let clients { LogActivitySheet(model: clients, project: target.project) }
            }
        } else {
            PortfolioView(model: model) { sheet = $0 }
        }
    }

    /// "Compartilhar" opens the project's client on the Clients destination, where its projects are.
    private func share(_ project: Project.ID) {
        if clients?.showSharing(of: project) == true { jump(.clients) }
    }

    /// The contract form opens once the project form is gone: two sheets cannot be up at the same time.
    private func openPaidContract() {
        guard let id = paidProject else { return }
        paidProject = nil
        finance?.beginAgreement(projectID: id)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem {
            Button {
                sheet = .newProject
            } label: {
                Label(L("Novo projeto"), systemImage: "plus")
            }
            .help(L("Novo projeto"))
            .accessibilityIdentifier("new-project")
        }
    }
}

// MARK: - Portfolio

/// Every project in the chosen states, with what it needs next.
private struct PortfolioView: View {
    @Bindable var model: ProjectsModel
    let open: (ProjectsSheet) -> Void

    private let columns = [GridItem(.adaptive(minimum: 300, maximum: 460), spacing: Spacing.m, alignment: .top)]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Spacing.s) {
                Menu {
                    ForEach(Project.Status.allCases, id: \.self) { status in
                        Toggle(status.title, isOn: membership(status))
                    }
                } label: {
                    FilterChip(L("Estado"), activeCount: model.statuses.count)
                }
                .menuStyle(.button)
                .buttonStyle(SZActionStyle())
                .controlSize(.small)
                .fixedSize()
                .help(L("Estados de projeto listados no portfólio"))
                Text(summary)
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.m)
            Divider()
            if model.snapshot.projects.isEmpty {
                ContentUnavailableView {
                    Label(L("Nenhum projeto ainda"), systemImage: "folder")
                } description: {
                    Text(
                        L(
                            "Um projeto reúne objetivo, entregáveis, riscos, notas e arquivos. As tarefas dele continuam em Atividades."
                        )
                    )
                } actions: {
                    Button(L("Novo projeto…")) { open(.newProject) }.buttonStyle(SZActionStyle(prominent: true))
                        .accessibilityIdentifier("empty-new-project")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.portfolio.isEmpty {
                ContentUnavailableView {
                    Label(L("Nenhum projeto nesses estados"), systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text(L("Os projetos existem, mas estão em outros estados."))
                } actions: {
                    Button(L("Mostrar todos os estados")) { model.statuses = Set(Project.Status.allCases) }
                        .accessibilityIdentifier("show-all-states")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: Spacing.m) {
                        ForEach(model.portfolio) { entry in
                            ProjectCard(model: model, entry: entry)
                        }
                    }
                    .padding(Spacing.l)
                    .motion(Motion.content, value: model.portfolio.map(\.id))
                }
            }
        }
        // The empty states are centred in the whole area; without this the stack shrinks to them.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var summary: String {
        let shown = model.portfolio.count
        let total = model.snapshot.projects.count
        if total == 0 { return "" }
        return shown == total
            ? "\(total) \(total == 1 ? L("projeto") : L("projetos"))" : L("{1} de {2} projetos", shown, total)
    }

    private func membership(_ status: Project.Status) -> Binding<Bool> {
        Binding(
            get: { model.statuses.contains(status) },
            set: { isOn in
                if isOn { model.statuses.insert(status) } else { model.statuses.remove(status) }
            })
    }
}

private struct ProjectCard: View {
    let model: ProjectsModel
    let entry: PortfolioEntry

    private var project: Project { entry.project }

    var body: some View {
        Button {
            model.section = .overview
            model.selectedProjectID = project.id
        } label: {
            VStack(alignment: .leading, spacing: Spacing.s) {
                HStack(spacing: Spacing.s) {
                    StatusBadge(
                        project.status.title, systemImage: project.status.systemImage, tint: project.status.color)
                    Spacer(minLength: 0)
                    if let target = project.targetDate {
                        Label(L("Data-alvo {1}", ProjectText.day(target, in: model)), systemImage: "calendar")
                            .lineLimit(1)
                    }
                }
                .font(.szMeta)
                .foregroundStyle(.szSecondary)
                Text(project.name)
                    .font(.szSection)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(project.objective ?? L("Sem objetivo definido."))
                    .font(.szBody)
                    .foregroundStyle(.szSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                ProgressLine(progress: entry.progress)
                Divider()
                fact(
                    L("Próxima ação"),
                    entry.nextAction.map { "#\($0.number) \($0.title)" } ?? L("Nada pronto para começar"))
                if let milestone = entry.nextMilestone {
                    fact(L("Próximo marco"), "\(milestone.title), \(ProjectText.day(milestone.day, in: model))")
                }
                fact(L("Tarefas"), ProjectText.tasks(open: entry.openTasks, finished: entry.finishedTasks))
                risks
            }
            .padding(Spacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: .rect(cornerRadius: Radius.card))
            .overlay { RoundedRectangle(cornerRadius: Radius.card).strokeBorder(.separator) }
            .contentShape(.rect(cornerRadius: Radius.card))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("project-card-\(project.name)")
        .help(L("Abrir {1}", project.name))
        .contextMenu { actions }
        .accessibilityActions { actions }
    }

    @ViewBuilder
    private var risks: some View {
        if let top = entry.topRisk {
            fact(
                entry.openRisks == 1
                    ? L("1 risco ou problema aberto") : L("{1} riscos e problemas abertos", entry.openRisks),
                "\(top.title) (\(ProjectText.assessment(top)))", systemImage: "exclamationmark.triangle")
        }
        if !entry.signals.isEmpty {
            fact(
                entry.signals.count == 1 ? L("1 sinal nos dados") : L("{1} sinais nos dados", entry.signals.count),
                entry.signals.map(ProjectText.signalTitle).joined(separator: ", "),
                systemImage: "waveform.path.ecg")
        }
    }

    private func fact(_ title: String, _ value: String, systemImage: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
            if let systemImage {
                Image(systemName: systemImage).foregroundStyle(.orange).accessibilityHidden(true)
            }
            Text(title + ":").foregroundStyle(.szSecondary)
            Text(value).lineLimit(2).multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .font(.szMeta)
    }

    @ViewBuilder
    private var actions: some View {
        Button(L("Abrir em Atividades")) { model.showActivities(for: project.id) }
        Button(L("Abrir no Cronograma")) { model.showSchedule(for: project.id) }
        Button(model.isFavorite(project.id) ? L("Remover dos favoritos") : L("Adicionar aos favoritos")) {
            model.toggleFavorite(project.id)
        }
        Divider()
        ForEach(Project.Status.allCases.filter { $0 != project.status }, id: \.self) { status in
            Button(L("Mudar para {1}", status.title)) { model.setStatus(status, for: project.id) }
        }
    }
}

/// Progress on accepted deliverables, with the method in words next to the bar.
struct ProgressLine: View {
    let progress: ProjectProgress

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            if let fraction = progress.fraction {
                ProgressView(value: fraction)
                    .accessibilityHidden(true)
            }
            Text(ProjectText.progress(progress))
                .font(.szMeta)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Search

/// What the search found in notes and files, each result with where it was read.
private struct SearchResults: View {
    @Bindable var model: ProjectsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Spacing.m) {
                Text(count)
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
                Spacer(minLength: 0)
                if let project = model.detail?.project {
                    Toggle(L("Só em {1}", project.name), isOn: $model.searchesOpenProjectOnly)
                        .toggleStyle(.checkbox)
                        .font(.szMeta)
                }
            }
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.m)
            Divider()
            if model.searchResults.isEmpty {
                ContentUnavailableView {
                    Label(L("Nada encontrado"), systemImage: "magnifyingglass")
                } description: {
                    Text(
                        L(
                            "A busca lê notas e arquivos Markdown, TXT e PDF já lidos. Imagens e documentos do Office ficam fora."
                        )
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.searchResults) { hit in
                    Button {
                        model.reveal(hit)
                        model.searchText = ""
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: Spacing.s) {
                                Image(systemName: icon(of: hit)).foregroundStyle(.szSecondary)
                                Text(hit.title).font(.szBody.weight(.medium)).lineLimit(1)
                                Text(project(of: hit)).font(.szMeta).foregroundStyle(.szSecondary).lineLimit(1)
                            }
                            // The piece as one run of text: its line breaks are layout of the source, not of this list.
                            Text(hit.snippet.split(whereSeparator: \.isNewline).joined(separator: " "))
                                .font(.szBody)
                                .lineLimit(3)
                                .multilineTextAlignment(.leading)
                            Text(hit.citation).font(.szMeta).foregroundStyle(.szSecondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("search-hit-\(hit.title)")
                }
                .listStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var count: String {
        let found = model.searchResults.count
        return found == 1 ? L("1 trecho encontrado") : L("{1} trechos encontrados", found)
    }

    private func icon(of hit: SearchHit) -> String {
        if case .note = hit.source { "note.text" } else { "doc" }
    }

    private func project(of hit: SearchHit) -> String {
        model.snapshot.projects.first { $0.id == hit.projectId }?.name ?? ""
    }
}
