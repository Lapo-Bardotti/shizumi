import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// One project: objective and next milestone first, then what it owns.
struct ProjectDetailView: View {
    @Bindable var model: ProjectsModel
    let detail: ProjectDetail
    var finance: FinanceModel? = nil
    var github: GitHubModel? = nil
    var openFinance: (Project.ID) -> Void = { _ in }
    /// "Registrar atividade" for this project; nil while Clients is off.
    var logActivity: ((Project.ID) -> Void)? = nil
    /// "Compartilhar" for this project; nil while Clients is off. Disabled when the project has no client.
    var share: ((Project.ID) -> Void)? = nil
    var hasClient = false
    /// Pending assistant proposals about this project; nil where there is no assistant.
    var assistant: AssistantModel? = nil
    let open: (ProjectsSheet) -> Void

    private var project: Project { detail.project }

    /// Finance is contextual: it shows for a paid project only. Integrations needs the GitHub model.
    private var sections: [ProjectSection] {
        ProjectSection.allCases.filter { section in
            switch section {
            case .finance: finance?.isPaid(project.id) == true
            case .integrations: github != nil
            default: true
            }
        }
    }

    private var section: ProjectSection { sections.contains(model.section) ? model.section : .overview }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            Group {
                switch section {
                case .overview: ProjectOverview(model: model, detail: detail, assistant: assistant, open: open)
                case .risks: ProjectRisks(model: model, detail: detail, open: open)
                case .files: ProjectFiles(model: model, detail: detail, open: open)
                case .notes: ProjectNotes(model: model, detail: detail)
                case .finance:
                    if let finance {
                        ProjectFinanceSection(model: finance, projectID: project.id) { openFinance(project.id) }
                    }
                case .integrations:
                    if let github { ProjectIntegrationsView(model: github, projectID: project.id) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .motion(Motion.content, value: section)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(spacing: Spacing.s) {
                Button {
                    model.selectedProjectID = nil
                } label: {
                    Label(L("Portfólio"), systemImage: "chevron.left")
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("back-to-portfolio")
                .help(L("Voltar ao portfólio"))
                Spacer(minLength: Spacing.m)
                Button(L("Abrir em Atividades")) { model.showActivities(for: project.id) }
                    .accessibilityIdentifier("open-in-activities")
                    .help(L("Lista e quadro deste projeto, em Atividades"))
                Button(L("Abrir no Cronograma")) { model.showSchedule(for: project.id) }
                    .accessibilityIdentifier("open-in-schedule")
                    .help(L("Timeline e calendário deste projeto, no Cronograma"))
                Menu {
                    Button(L("Editar projeto…")) { open(.editProject(project)) }
                    Button(L("Exportar…")) { open(.export(project)) }
                    if let logActivity {
                        Button(L("Registrar atividade…")) { logActivity(project.id) }
                    }
                    if let share {
                        // A disabled menu item shows no tooltip, so the reason is in its title.
                        Button(hasClient ? L("Compartilhar…") : L("Compartilhar (vincule um cliente primeiro)")) {
                            share(project.id)
                        }
                        .disabled(!hasClient)
                    }
                    Divider()
                    ForEach(Project.Status.allCases.filter { $0 != project.status }, id: \.self) { status in
                        Button(L("Mudar para {1}", status.title)) { model.setStatus(status, for: project.id) }
                    }
                } label: {
                    Label(L("Ações do projeto"), systemImage: "ellipsis.circle")
                }
                .menuStyle(.button)
                .fixedSize()
                .accessibilityLabel(L("Ações do projeto"))
                .help(L("Editar, exportar e mudar o estado"))
            }
            .controlSize(.small)
            HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
                Text(project.name)
                    .font(.szPageTitle)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                StatusBadge(project.status.title, systemImage: project.status.systemImage, tint: project.status.color)
                    .font(.szMeta)
            }
            Text(
                project.objective ?? L("Sem objetivo definido. Use Ações do projeto, Editar projeto, para escrever um.")
            )
            .font(.szBody)
            .foregroundStyle(project.objective == nil ? Color.szSecondary : Color.primary)
            .lineLimit(3)
            HStack(spacing: Spacing.l) {
                if let milestone = detail.entry.nextMilestone {
                    Label {
                        Text(L("Próximo marco: {1}, {2}", milestone.title, ProjectText.day(milestone.day, in: model)))
                    } icon: {
                        Image(systemName: milestone.isFixed ? "diamond.fill" : "diamond")
                    }
                } else {
                    Label(L("Sem próximo marco. Marcos são criados no Cronograma."), systemImage: "diamond")
                        .foregroundStyle(.szSecondary)
                }
                if let target = project.targetDate {
                    Label(L("Data-alvo: {1}", ProjectText.day(target, in: model)), systemImage: "calendar")
                }
            }
            .font(.szMeta)
            ViewThatFits(in: .horizontal) {
                SZSegments(L("Área do projeto"), values: sections, selection: $model.section) { $0.title }
                SZSelect(L("Área do projeto"), selection: $model.section, value: model.section.title) {
                    ForEach(sections, id: \.self) { Text($0.title).tag($0) }
                }
            }
            .padding(.top, Spacing.xs)
        }
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.m)
    }
}

/// A titled block of the project pages. Plain: the content is the hierarchy, not a box.
struct ProjectBlock<Content: View, Accessory: View>: View {
    let title: String
    var caption: String?
    @ViewBuilder let accessory: Accessory
    @ViewBuilder let content: Content

    init(
        _ title: String, caption: String? = nil, @ViewBuilder accessory: () -> Accessory,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.caption = caption
        self.accessory = accessory()
        self.content = content()
    }

    init(_ title: String, caption: String? = nil, @ViewBuilder content: () -> Content)
    where Accessory == EmptyView {
        self.init(title, caption: caption, accessory: { EmptyView() }, content: content)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                Text(title)
                    .font(.szSection)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                accessory
            }
            content
            if let caption {
                Text(caption)
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Overview

private struct ProjectOverview: View {
    let model: ProjectsModel
    let detail: ProjectDetail
    let assistant: AssistantModel?
    let open: (ProjectsSheet) -> Void
    @State private var newDeliverable = ""
    @State private var editing: AgentProposal?

    private var project: Project { detail.project }

    var body: some View {
        ScrollView {
            // Two columns when they fit; one under the other in a narrow window.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: Spacing.xl) {
                    VStack(alignment: .leading, spacing: Spacing.xl) { main }
                        .frame(minWidth: 360, maxWidth: .infinity, alignment: .topLeading)
                    VStack(alignment: .leading, spacing: Spacing.xl) { side }
                        .frame(minWidth: 300, maxWidth: 420, alignment: .topLeading)
                }
                VStack(alignment: .leading, spacing: Spacing.xl) {
                    main
                    side
                }
            }
            .padding(Spacing.l)
        }
        .sheet(item: $editing) { proposal in
            if let assistant { ProposalEditor(model: assistant, proposal: proposal) }
        }
    }

    @ViewBuilder
    private var main: some View {
        deliverables
        tasks
        history
    }

    @ViewBuilder
    private var side: some View {
        signals
        topRisks
        flow
        recentFiles
        if let assistant { proposals(assistant) }
    }

    /// What the assistant proposed for this project and nobody decided yet, with the panel's own actions.
    private func proposals(_ assistant: AssistantModel) -> some View {
        let pending = assistant.pending(forProject: project.id)
        return ProjectBlock(L("Propostas do assistente"), caption: L("Nada muda no projeto antes de você aplicar.")) {
            if pending.isEmpty {
                Text(L("Nenhuma proposta esperando por você neste projeto."))
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
            }
            ForEach(pending) { proposal in
                ProposalCard(model: assistant, proposal: proposal) { editing = $0 }
            }
        }
        .accessibilityIdentifier("project-proposals")
    }

    private var deliverables: some View {
        ProjectBlock(
            L("Entregáveis"),
            caption:
                L(
                    "Progresso é a contagem de entregáveis aceitos sobre o total. Não mede esforço nem cartões concluídos."
                )
        ) {
            ProgressLine(progress: detail.entry.progress)
            ForEach(detail.deliverables) { deliverable in
                DeliverableRow(
                    model: model, deliverable: deliverable,
                    tasks: model.snapshot.tasks.filter { $0.task.deliverableId == deliverable.id }.count, open: open)
            }
            HStack(spacing: Spacing.s) {
                TextField(L("Novo entregável"), text: $newDeliverable)
                    .textFieldStyle(SZInputStyle())
                    .onSubmit(add)
                    .accessibilityIdentifier("new-deliverable")
                Button(L("Adicionar"), action: add)
                    .disabled(newDeliverable.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("add-deliverable")
            }
            .controlSize(.small)
        }
    }

    private func add() {
        var deliverable = model.draftDeliverable(for: project.id)
        deliverable.title = newDeliverable.trimmingCharacters(in: .whitespaces)
        deliverable.position = (detail.deliverables.map(\.position).max() ?? -1) + 1
        guard !deliverable.title.isEmpty else { return }
        if model.save(deliverable) { newDeliverable = "" }
    }

    private var tasks: some View {
        ProjectBlock(L("Tarefas"), caption: L("Contagem de tarefas deste projeto. Elas são trabalhadas em Atividades."))
        {
            HStack(spacing: Spacing.s) {
                ForEach([SummaryBucket.pending, .inProgress, .inReview, .done], id: \.self) { bucket in
                    MetricTile(
                        bucket.title, value: detail.summary[bucket], systemImage: bucket.systemImage, tint: bucket.color
                    )
                }
            }
            if let next = detail.entry.nextAction {
                Button {
                    model.openTask(next.id)
                } label: {
                    Text(L("Próxima ação: #{1} {2}", next.number, next.title))
                        .lineLimit(2)
                }
                .buttonStyle(.link)
                .accessibilityIdentifier("next-action")
                .help(L("Abrir a tarefa em Atividades"))
            } else {
                Text(L("Nenhuma tarefa aberta está pronta para começar."))
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
            }
        }
    }

    private var history: some View {
        ProjectBlock(L("Histórico")) {
            if detail.timeline.isEmpty {
                Text(L("Nada registrado ainda.")).font(.szMeta).foregroundStyle(.szSecondary)
            }
            ForEach(detail.timeline.prefix(12)) { event in
                HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                    Text(event.occurredAt, format: .dateTime.day().month(.abbreviated).hour().minute())
                        .font(.szMeta.monospacedDigit())
                        .foregroundStyle(.szSecondary)
                        .frame(width: 112, alignment: .leading)
                    Text(ProjectText.sentence(event)).font(.szMeta).lineLimit(2)
                }
            }
            if detail.timeline.count > 12 {
                Text(L("Mostrando as 12 mudanças mais recentes de {1}.", detail.timeline.count))
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
            }
        }
    }

    private var signals: some View {
        ProjectBlock(
            L("Sinais nos dados"),
            caption:
                L(
                    "Condições encontradas nas tarefas, na capacidade e nas mudanças de escopo. Nenhuma data muda sozinha e nada entra no registro sem você."
                )
        ) {
            if detail.entry.signals.isEmpty {
                Text(L("Nenhum sinal neste projeto agora.")).font(.szMeta).foregroundStyle(.szSecondary)
            }
            ForEach(detail.entry.signals) { signal in
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Label(ProjectText.signalTitle(signal), systemImage: "waveform.path.ecg")
                        .font(.szBody.weight(.medium))
                    Text(ProjectText.sentence(signal, in: model))
                        .font(.szMeta)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(L("Registrar como risco…")) {
                        if let risk = model.draftRisk(from: signal) { open(.risk(risk, isNew: true)) }
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("register-signal")
                }
                .padding(Spacing.s)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: Radius.control))
            }
        }
    }

    private var topRisks: some View {
        ProjectBlock(L("Riscos principais")) {
            Button(L("Ver registro")) { model.section = .risks }
                .buttonStyle(.link)
                .font(.szMeta)
                .accessibilityIdentifier("see-risks")
        } content: {
            let open = detail.risks.filter { $0.status == .open }
            if open.isEmpty {
                Text(L("Nenhum registro aberto.")).font(.szMeta).foregroundStyle(.szSecondary)
            }
            ForEach(open.prefix(3)) { risk in
                RiskSummaryLine(risk: risk)
            }
        }
    }

    private var flow: some View {
        let metrics = detail.metrics
        let flowName = metrics.workflows.map { L("{1}, versão {2}", $0.name, $0.version) }.joined(separator: "; ")
        return ProjectBlock(
            L("Fluxo"),
            caption:
                L(
                    "Janela: últimos {1} dias. Itens únicos: tarefa reaberta conta uma vez e cancelada não conta.",
                    ProjectsModel.metricsWindowDays)
                + (flowName.isEmpty ? "" : L(" Fluxo: {1}.", flowName))
        ) {
            LabeledContent(L("Em andamento (WIP)")) {
                Text(
                    metrics.blockedInProgress == 0
                        ? "\(metrics.wip)" : L("{1}, {2} com bloqueio", metrics.wip, metrics.blockedInProgress))
            }
            LabeledContent(L("Concluídas na janela")) {
                Text(
                    metrics.throughput == 0
                        ? "0"
                        : L(
                            "{1} ({2} por semana)", metrics.throughput,
                            metrics.throughputPerWeek.formatted(.number.precision(.fractionLength(0...1))))
                )
            }
            LabeledContent(L("Tempo de ciclo")) {
                if let median = metrics.medianCycleDays, let p85 = metrics.p85CycleDays {
                    Text(
                        L(
                            "mediana {1}, 85% em até {2} (amostra: {3}{4})", days(median), days(p85),
                            metrics.cycleSample,
                            metrics.reopenedInSample > 0 ? L(", {1} reabertas", metrics.reopenedInSample) : "")
                    )
                } else {
                    Text(L("sem amostra na janela"))
                }
            }
            if let oldest = metrics.ages.first {
                LabeledContent(L("Item mais antigo")) {
                    Button(L("#{1} {2}, {3} dias", oldest.task.number, oldest.task.title, oldest.days)) {
                        model.openTask(oldest.task.id)
                    }
                    .buttonStyle(.link)
                    .lineLimit(1)
                }
            }
        }
        .font(.szMeta)
    }

    private func days(_ value: Double) -> String {
        let text = value.formatted(.number.precision(.fractionLength(0...1)))
        return value == 1 ? L("1 dia") : L("{1} dias", text)
    }

    private var recentFiles: some View {
        ProjectBlock(L("Arquivos recentes")) {
            Button(L("Ver arquivos")) { model.section = .files }
                .buttonStyle(.link)
                .font(.szMeta)
                .accessibilityIdentifier("see-files")
        } content: {
            if detail.recentFiles.isEmpty {
                Text(L("Nenhum arquivo na biblioteca deste projeto.")).font(.szMeta).foregroundStyle(.szSecondary)
            }
            ForEach(detail.recentFiles) { file in
                Label {
                    Text(file.name).lineLimit(1)
                } icon: {
                    Image(systemName: file.format.systemImage).foregroundStyle(.szSecondary)
                }
                .font(.szMeta)
            }
        }
    }
}

private struct DeliverableRow: View {
    let model: ProjectsModel
    let deliverable: Deliverable
    let tasks: Int
    let open: (ProjectsSheet) -> Void

    var body: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: deliverable.state.systemImage)
                .foregroundStyle(deliverable.state.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(deliverable.title).font(.szBody).lineLimit(2)
                Text(caption).font(.szMeta).foregroundStyle(.szSecondary)
            }
            Spacer(minLength: Spacing.s)
            if deliverable.state != .accepted {
                Button(L("Aceitar")) { model.setState(.accepted, for: deliverable.id) }
                    .controlSize(.small)
                    .accessibilityIdentifier("accept-\(deliverable.title)")
                    .help(L("Marcar como aceito. Só entregáveis aceitos contam no progresso."))
            }
            Menu {
                actions
            } label: {
                Label(L("Ações para {1}", deliverable.title), systemImage: "ellipsis.circle")
            }
            .labelStyle(.iconOnly)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(L("Ações para {1}", deliverable.title))
        }
        .padding(.vertical, 2)
        .contextMenu { actions }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("deliverable-\(deliverable.title)")
        .accessibilityValue(deliverable.state.title)
    }

    private var caption: String {
        var parts = [deliverable.state.title]
        if let accepted = deliverable.acceptedAt {
            parts.append(L("em {1}", ScheduleText.day(accepted)))
        }
        parts.append(
            tasks == 0
                ? L("nenhuma tarefa ligada") : tasks == 1 ? L("1 tarefa ligada") : L("{1} tarefas ligadas", tasks))
        return parts.joined(separator: ", ")
    }

    @ViewBuilder
    private var actions: some View {
        ForEach(Deliverable.State.allCases.filter { $0 != deliverable.state }, id: \.self) { state in
            Button(L("Marcar como {1}", state.title.lowercased())) { model.setState(state, for: deliverable.id) }
        }
        Divider()
        Button(L("Editar…")) { open(.deliverable(deliverable, isNew: false)) }
        Button(L("Excluir")) { model.deleteDeliverable(deliverable.id) }
    }
}

/// One register entry in a line: kind in a word and an icon, title, and the assessment in words.
struct RiskSummaryLine: View {
    let risk: RiskItem

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
            Image(systemName: risk.kind.systemImage)
                .foregroundStyle(risk.status == .open && risk.kind != .opportunity ? .orange : .szSecondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(risk.title).font(.szBody).lineLimit(2).multilineTextAlignment(.leading)
                Text("\(risk.kind.title) · \(ProjectText.assessment(risk))")
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Risks

/// The register and the probability by impact matrix.
private struct ProjectRisks: View {
    let model: ProjectsModel
    let detail: ProjectDetail
    let open: (ProjectsSheet) -> Void
    @State private var showsClosed = false
    /// A cell of the matrix chosen to cut the register: probability and impact.
    @State private var cell: RiskCell?

    private var shown: [RiskItem] {
        detail.risks.filter { risk in
            (showsClosed || risk.status == .open)
                && (cell.map { risk.kind == .risk && risk.probability == $0.probability && risk.impact == $0.impact }
                    ?? true)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.xl) {
                ProjectBlock(
                    L("Matriz de probabilidade e impacto"),
                    caption:
                        L(
                            "Pontuação é probabilidade vezes impacto: 1 a 4 baixo, 5 a 9 moderado, 10 a 15 alto, 16 a 25 crítico. É ordinal e serve para triagem, não é probabilidade matemática. Impacto 5 pede revisão em qualquer pontuação."
                        )
                ) {
                    Button(L("Escalas…")) { open(.scale(detail.project.id)) }
                        .controlSize(.small)
                        .accessibilityIdentifier("edit-scale")
                        .help(L("Definições de cada nível de probabilidade e de impacto neste projeto"))
                } content: {
                    RiskMatrix(detail: detail, selection: $cell)
                    let unassessed = detail.risks.filter {
                        $0.kind == .risk && $0.status == .open && $0.score == nil
                    }.count
                    if unassessed > 0 {
                        Text(
                            unassessed == 1
                                ? L("1 risco aberto não avaliado, fora da matriz.")
                                : L("{1} riscos abertos não avaliados, fora da matriz.", unassessed)
                        )
                        .font(.szMeta)
                    }
                }
                register
            }
            .padding(Spacing.l)
        }
    }

    private var register: some View {
        ProjectBlock(L("Registro")) {
            HStack(spacing: Spacing.s) {
                Toggle(L("Mostrar encerrados"), isOn: $showsClosed)
                    .toggleStyle(.checkbox)
                Menu(L("Novo registro")) {
                    ForEach([RiskItem.Kind.risk, .issue, .opportunity], id: \.self) { kind in
                        Button(kind.title) { open(.risk(model.draftRisk(kind, for: detail.project.id), isNew: true)) }
                    }
                }
                .menuStyle(.button)
                .fixedSize()
                .accessibilityLabel(L("Novo registro"))
            }
            .controlSize(.small)
        } content: {
            if let cell {
                InlineNotice(
                    L("Mostrando só probabilidade {1} e impacto {2}.", cell.probability, cell.impact),
                    systemImage: "line.3.horizontal.decrease.circle", actionTitle: L("Mostrar todos")
                ) { self.cell = nil }
            }
            if detail.risks.isEmpty {
                Text(
                    L(
                        "Nenhum risco, problema ou oportunidade registrado. Um risco é uma condição incerta; um problema já aconteceu."
                    )
                )
                .font(.szMeta)
                .foregroundStyle(.szSecondary)
            } else if shown.isEmpty {
                Text(L("Nenhum registro neste recorte.")).font(.szMeta).foregroundStyle(.szSecondary)
            }
            ForEach(shown) { risk in
                Button {
                    open(.risk(risk, isNew: false))
                } label: {
                    RiskRegisterRow(model: model, risk: risk)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("risk-\(risk.title)")
                .help(L("Abrir o registro"))
                Divider()
            }
        }
    }
}

struct RiskCell: Equatable {
    var probability: Int
    var impact: Int
}

private struct RiskRegisterRow: View {
    let model: ProjectsModel
    let risk: RiskItem

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.m) {
            RiskSummaryLine(risk: risk)
            VStack(alignment: .trailing, spacing: 1) {
                Text(risk.response?.title ?? L("Sem resposta definida"))
                if !risk.owner.isEmpty { Text(L("Responsável: {1}", risk.owner)) }
                if let review = risk.reviewAt {
                    let late = risk.status == .open && review < model.today
                    Label(
                        L("Revisar em {1}{2}", ProjectText.day(review, in: model), late ? L(", vencida") : ""),
                        systemImage: late ? "exclamationmark.circle" : "calendar")
                }
                if risk.needsReviewForImpact { Label(L("Impacto máximo: revisar"), systemImage: "eye") }
                if risk.status == .closed { Text(L("Encerrado")) }
            }
            .font(.szMeta)
            .foregroundStyle(.szSecondary)
            .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, Spacing.xs)
        .opacity(risk.status == .closed ? 0.75 : 1)
        .contentShape(.rect)
    }
}

/// Five by five, probability up and impact across. Every cell says its score; the band is one neutral
/// tone in four steps and the legend names the bands, so nothing depends on colour.
private struct RiskMatrix: View {
    let detail: ProjectDetail
    @Binding var selection: RiskCell?

    var body: some View {
        Grid(horizontalSpacing: 3, verticalSpacing: 3) {
            ForEach(RiskScale.range.reversed(), id: \.self) { probability in
                GridRow {
                    axis("\(probability)", detail.scale.probability[probability - 1])
                        .frame(width: 104, alignment: .trailing)
                    ForEach(RiskScale.range, id: \.self) { impact in
                        cell(probability, impact)
                    }
                }
            }
            GridRow {
                Text(L("Probabilidade nas linhas, impacto nas colunas"))
                    .font(.system(size: 10))
                    .foregroundStyle(.szSecondary)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 104, alignment: .trailing)
                    .accessibilityHidden(true)
                ForEach(RiskScale.range, id: \.self) { impact in
                    axis("\(impact)", detail.scale.impact[impact - 1])
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .frame(maxWidth: 620)
    }

    private func axis(_ number: String, _ word: String) -> some View {
        VStack(spacing: 0) {
            Text(number).font(.szMeta.weight(.semibold).monospacedDigit())
            Text(word).font(.system(size: 10)).foregroundStyle(.szSecondary).lineLimit(1)
        }
        .accessibilityHidden(true)
    }

    private func cell(_ probability: Int, _ impact: Int) -> some View {
        let ids = detail.matrix[probability - 1][impact - 1]
        let score = probability * impact
        let level = RiskLevel(score: score)
        let isSelected = selection == RiskCell(probability: probability, impact: impact)
        let count = ids.count == 1 ? L("1 risco") : L("{1} riscos", ids.count)
        let face = ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: Radius.control)
                .fill(Color.primary.opacity(level.fillOpacity))
            Text(verbatim: "\(score)")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.szSecondary)
                .padding(4)
            if !ids.isEmpty {
                Text(verbatim: "\(ids.count)")
                    .font(.szMetric)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 46)
        .overlay {
            if isSelected { RoundedRectangle(cornerRadius: Radius.control).strokeBorder(.tint, lineWidth: 2) }
        }
        .contentShape(.rect)
        .help(L("{1}, pontuação {2}: {3}", level.title, score, count))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            L(
                "Probabilidade {1}, {2}; impacto {3}, {4}", probability, detail.scale.probability[probability - 1],
                impact, detail.scale.impact[impact - 1])
        )
        .accessibilityValue(L("pontuação {1}, {2}, {3}", score, level.title.lowercased(), count))
        // Only a cell with risks is a control: it cuts the register to them. An empty one is just read.
        return Group {
            if ids.isEmpty {
                face
            } else {
                Button {
                    selection = isSelected ? nil : RiskCell(probability: probability, impact: impact)
                } label: {
                    face
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("matrix-\(probability)-\(impact)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
}
