import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// Forms Finance opens. One at a time.
enum FinanceSheet: Identifiable {
    case income
    case charge
    /// Nil creates a rule of the given nature; an ID edits that rule.
    case recurrence(RecurrenceRule.ID?, RevenueNature)
    case adjust(RecurrenceRule.ID)
    case pause(RecurrenceRule.ID)
    case end(RecurrenceRule.ID)
    case snapshot
    case item
    case customize
    case recomposition
    /// Nil creates a movement; an ID edits it.
    case movement(Movement.ID?)
    case rates
    case scenario

    var id: String {
        switch self {
        case .income: "income"
        case .charge: "charge"
        case .recurrence(let id, let nature): "recurrence-\(id?.description ?? nature.rawValue)"
        case .adjust(let id): "adjust-\(id)"
        case .pause(let id): "pause-\(id)"
        case .end(let id): "end-\(id)"
        case .snapshot: "snapshot"
        case .item: "item"
        case .customize: "customize"
        case .recomposition: "recomposition"
        case .movement(let id): "movement-\(id?.description ?? "new")"
        case .rates: "rates"
        case .scenario: "scenario"
        }
    }
}

/// Finance: income, recurrences and net worth, computed by the domain from the stored records.
struct FinanceView: View {
    @Bindable var model: FinanceModel
    @State private var sheet: FinanceSheet?
    @State private var export: FinanceExport?
    @State private var picksStatement = false
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(spacing: 0) {
            notices
            Group {
                switch model.tab {
                case .overview: FinanceOverview(model: model) { sheet = $0 }
                case .income: FinanceIncome(model: model) { sheet = $0 }
                case .movements:
                    FinanceMovements(model: model, open: { sheet = $0 }, pickStatement: { picksStatement = true })
                case .recurrences: FinanceRecurrences(model: model) { sheet = $0 }
                case .netWorth: FinanceNetWorth(model: model) { sheet = $0 }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(SZActionStyle())
        .toolbar { toolbar }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .income: IncomeSheet(model: model)
            case .charge: ChargeSheet(model: model)
            case .recurrence(let id, let nature): RecurrenceSheet(model: model, ruleID: id, nature: nature)
            case .adjust(let id): AdjustSheet(model: model, ruleID: id)
            case .pause(let id): PauseSheet(model: model, ruleID: id)
            case .end(let id): EndSheet(model: model, ruleID: id)
            case .snapshot: SnapshotSheet(model: model)
            case .item: NetWorthItemSheet(model: model)
            case .customize: CustomizeSheet(model: model)
            case .recomposition: RecompositionSheet(model: model)
            case .movement(let id): MovementSheet(model: model, movementID: id)
            case .rates: RatesSheet(model: model)
            case .scenario: ScenarioSheet(model: model)
            }
        }
        .sheet(
            isPresented: Binding(
                get: { model.importSession != nil }, set: { if !$0 { model.importSession = nil } })
        ) {
            ImportSheet(model: model)
        }
        .fileImporter(
            isPresented: $picksStatement, allowedContentTypes: [.commaSeparatedText, .plainText, .data]
        ) { result in
            switch result {
            case .success(let url): model.beginImport(fileAt: url)
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
        .sheet(isPresented: Binding(get: { model.editor != nil }, set: { if !$0 { model.editor = nil } })) {
            AgreementSheet(model: model)
        }
        .sheet(isPresented: Binding(get: { model.payment != nil }, set: { if !$0 { model.payment = nil } })) {
            PaymentSheet(model: model)
        }
        .alert(L("Não foi possível concluir"), isPresented: .constant(model.errorMessage != nil)) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .fileExporter(
            isPresented: Binding(get: { export != nil }, set: { if !$0 { export = nil } }),
            document: CSVFile(text: export.map(model.csv) ?? ""), contentType: .commaSeparatedText,
            defaultFilename: export?.fileName ?? L("financeiro")
        ) { result in
            if case .failure(let error) = result { model.errorMessage = error.localizedDescription }
        }
        // Writes the charges recurrences owe from today on; older ones wait for review.
        .onAppear { model.reconcile() }
    }

    /// What needs saying before the content: the module is off, charges wait for review, a reminder.
    @ViewBuilder
    private var notices: some View {
        let reminders = model.reminders
        let unconverted = model.pendingConversions.count
        if !model.isModuleActive || !model.recomposition.isEmpty || !reminders.isEmpty || model.notice != nil
            || unconverted > 0
        {
            VStack(spacing: Spacing.s) {
                if !model.isModuleActive {
                    InlineNotice(
                        L(
                            "O Financeiro está desativado. Dá para consultar e exportar; alterações e novas cobranças ficam suspensas."
                        ),
                        systemImage: "pause.circle", actionTitle: L("Abrir Configurações")
                    ) { openSettings() }
                }
                if !model.recomposition.isEmpty {
                    InlineNotice(
                        model.recomposition.count == 1
                            ? L("Uma cobrança de recorrência ficou sem gerar. Nada foi criado sem você ver.")
                            : L(
                                "{1} cobranças de recorrência ficaram sem gerar. Nada foi criado sem você ver.",
                                model.recomposition.count),
                        systemImage: "clock.arrow.circlepath", actionTitle: L("Revisar…")
                    ) { sheet = .recomposition }
                }
                ForEach(reminders, id: \.kind) { reminder in
                    // The reminder carries counts only, never an amount.
                    InlineNotice(reminder.body, systemImage: "bell", actionTitle: L("Revisar")) { review(reminder) }
                }
                if unconverted > 0 {
                    InlineNotice(
                        unconverted == 1
                            ? L("Um valor em outra moeda está fora dos totais por falta de taxa de câmbio.")
                            : L(
                                "{1} valores em outra moeda estão fora dos totais por falta de taxa de câmbio.",
                                unconverted),
                        systemImage: "dollarsign.arrow.circlepath", actionTitle: L("Registrar câmbio…")
                    ) { sheet = .rates }
                }
                if let notice = model.notice {
                    InlineNotice(notice, actionTitle: L("Entendi")) { model.notice = nil }
                }
            }
            .padding(.horizontal, Spacing.l)
            .padding(.top, Spacing.m)
        }
    }

    private func review(_ reminder: FinanceReminder) {
        var filter = FinanceFilter()
        filter.period = .all
        filter.phases = reminder.kind == .overdue ? [.overdue] : [.scheduled, .dueToday]
        model.filter = filter
        model.tab = .income
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem {
            SZSegments(L("Seção do Financeiro"), values: FinanceModel.Tab.allCases, selection: $model.tab) { $0.title }
                .help(L("Visão geral, receitas, movimentos, recorrências e patrimônio"))
        }.sharedBackgroundVisibility(.hidden)
        ToolbarItem {
            Toggle(isOn: $model.isPrivate) {
                Label(L("Ocultar valores"), systemImage: model.isPrivate ? "eye.slash" : "eye")
            }
            .accessibilityLabel(L("Ocultar valores"))
            .help(model.isPrivate ? L("Mostrar os valores") : L("Ocultar os valores na tela e na leitura de tela"))
        }
        ToolbarItem {
            Menu {
                Button(L("Registrar receita…")) { sheet = .income }
                Button(L("Adicionar cobrança…")) { sheet = .charge }
                Button(L("Novo contrato ou projeto remunerado…")) { model.beginAgreement() }
                Divider()
                Button(L("Nova mensalidade…")) { sheet = .recurrence(nil, .recurringService) }
                Button(L("Novo salário…")) { sheet = .recurrence(nil, .salary) }
                Divider()
                Button(L("Novo movimento…")) { sheet = .movement(nil) }
                Button(L("Importar extrato…")) { picksStatement = true }
                Divider()
                Button(L("Atualizar patrimônio…")) { sheet = model.ledger.netWorthItems.isEmpty ? .item : .snapshot }
            } label: {
                Label(L("Novo lançamento"), systemImage: "plus")
            }
            // Without it the toolbar announces the symbol's own name instead of the menu's.
            .accessibilityLabel(L("Novo lançamento"))
            .help(L("Registrar receita, cobrança, contrato, mensalidade ou patrimônio"))
            .disabled(!model.isModuleActive)
        }
        ToolbarItem {
            Menu {
                Button(L("Personalizar visão geral e lembretes…")) { sheet = .customize }
                    .disabled(!model.isModuleActive)
                Button(L("Simular cenário…")) { sheet = .scenario }
                Button(L("Câmbio…")) { sheet = .rates }
                    .disabled(!model.isModuleActive)
                Divider()
                ForEach(FinanceExport.allCases, id: \.self) { kind in
                    Button(L("Exportar CSV: {1}…", kind.title)) { export = kind }
                }
            } label: {
                Label(L("Opções do Financeiro"), systemImage: "ellipsis.circle")
            }
            .accessibilityLabel(L("Opções do Financeiro"))
            .help(L("Personalizar e exportar"))
        }
    }
}

/// The period the figures refer to, as a menu. Shared by the overview and the income list.
struct PeriodMenu: View {
    @Bindable var model: FinanceModel

    var body: some View {
        SZSelect(L("Período"), selection: $model.filter.period, value: model.filter.period.title) {
            ForEach(choices, id: \.self) { Text($0.title).tag($0) }
        }
        .labelsHidden()
        .fixedSize()
        .accessibilityLabel(L("Período"))
        .help(L("Período a que os valores se referem"))
    }

    private var choices: [FinancePeriod] {
        let current = model.filter.period
        return FinancePeriod.choices.contains(current) ? FinancePeriod.choices : FinancePeriod.choices + [current]
    }
}

// MARK: - Overview

/// Four indicators, one trend and what is coming, in the order the person chose.
struct FinanceOverview: View {
    @Bindable var model: FinanceModel
    let open: (FinanceSheet) -> Void

    var body: some View {
        if model.isEmpty && model.position == nil {
            ContentUnavailableView {
                Label(L("Nada registrado ainda"), systemImage: "banknote")
            } description: {
                Text(
                    L(
                        "Registre uma receita, um contrato com parcelas ou uma mensalidade. Os indicadores aparecem a partir dos registros, nunca de estimativas."
                    )
                )
            } actions: {
                Button(L("Registrar receita…")) { open(.income) }.buttonStyle(SZActionStyle(prominent: true))
                    .accessibilityIdentifier("empty-income")
                Button(L("Novo contrato…")) { model.beginAgreement() }
                Button(L("Nova mensalidade…")) { open(.recurrence(nil, .recurringService)) }
            }
            .disabled(!model.isModuleActive)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.xl) {
                    HStack {
                        PeriodMenu(model: model)
                        if !model.filter.isEmpty {
                            Text(L("Com filtros de Receitas aplicados"))
                                .font(.szMeta)
                                .foregroundStyle(.szSecondary)
                            Button(L("Limpar filtros")) { model.clearFilters() }
                                .buttonStyle(.link)
                                .controlSize(.small)
                        }
                        Spacer()
                    }
                    ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                        if block.count == 2 {
                            // Two short lists side by side when the window has room, stacked when not.
                            ViewThatFits(in: .horizontal) {
                                HStack(alignment: .top, spacing: Spacing.xl) {
                                    section(block[0]).frame(minWidth: 280)
                                    section(block[1]).frame(minWidth: 280)
                                }
                                VStack(alignment: .leading, spacing: Spacing.xl) {
                                    section(block[0])
                                    section(block[1])
                                }
                            }
                        } else {
                            section(block[0])
                        }
                    }
                }
                .padding(Spacing.l)
                .frame(maxWidth: 1100, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// Visible sections in order; the two list sections share a row when they are neighbours.
    private var blocks: [[FinanceDashboard.SectionState]] {
        var result: [[FinanceDashboard.SectionState]] = []
        let lists: Set<FinanceDashboard.Section> = [.sources, .upcoming]
        for state in model.dashboard.sections where state.isVisible {
            if lists.contains(state.section), let last = result.last, last.count == 1, lists.contains(last[0].section) {
                result[result.count - 1].append(state)
            } else {
                result.append([state])
            }
        }
        return result
    }

    /// A section in the colour and typeface the person chose for it.
    private func section(_ state: FinanceDashboard.SectionState) -> some View {
        content(state)
            .tint(state.tint.color)
            .fontDesign(state.typeface.design)
    }

    private func titled(_ state: FinanceDashboard.SectionState, @ViewBuilder _ chart: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text(state.section.title).font(.szSection).accessibilityAddTraits(.isHeader)
            chart()
        }
    }

    @ViewBuilder
    private func content(_ state: FinanceDashboard.SectionState) -> some View {
        let height = state.size.chartHeight
        switch state.section {
        case .indicators:
            // One row sharing the width when the indicators fit; a wrapping grid when they do not.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: Spacing.m) {
                    ForEach(model.indicators) { value in
                        IndicatorTile(model: model, value: value).frame(minWidth: 190, maxWidth: .infinity)
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: Spacing.m)], spacing: Spacing.m) {
                    ForEach(model.indicators) { value in
                        IndicatorTile(model: model, value: value)
                    }
                }
            }
        case .trend: titled(state) { TrendChart(model: model, height: height) }
        case .sources:
            SourcesSection(model: model, limit: state.size.rows)
        case .upcoming:
            UpcomingSection(model: model, limit: state.size.rows)
        case .sourceTrend: titled(state) { SourceTrendChart(model: model, height: height) }
        case .recurring: titled(state) { RecurringChart(model: model, height: height) }
        case .expected: titled(state) { ExpectedChart(model: model, height: height) }
        case .composition: titled(state) { CompositionChart(model: model, height: height) }
        case .netWorth: titled(state) { NetWorthChart(model: model, height: height) }
        }
    }
}

/// One indicator: the number, what it is in one sentence, and the records behind it one click away.
private struct IndicatorTile: View {
    let model: FinanceModel
    let value: IndicatorValue
    @State private var showsDefinition = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack(spacing: Spacing.xs) {
                Text(value.indicator.title).font(.szMeta).foregroundStyle(.szSecondary)
                Spacer(minLength: 0)
                Button {
                    showsDefinition = true
                } label: {
                    Label(L("O que é {1}", value.indicator.title), systemImage: "info.circle")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help(value.indicator.definition)
                .accessibilityIdentifier("definition-\(value.indicator.rawValue)")
                .popover(isPresented: $showsDefinition, arrowEdge: .bottom) {
                    Text(value.indicator.definition)
                        .font(.szBody)
                        .frame(width: 260, alignment: .leading)
                        .padding(Spacing.m)
                }
            }
            Button {
                drillDown()
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.display(value.amount))
                        .font(.szMetric)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .contentTransition(.numericText())
                    Text(caption)
                        .font(.szMeta)
                        .foregroundStyle(.szSecondary)
                        .lineLimit(2, reservesSpace: true)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(L("Ver os registros que formam este número"))
            .accessibilityLabel(value.indicator.title)
            .accessibilityValue("\(model.spoken(value.amount)). \(caption)")
            .accessibilityIdentifier("indicator-\(value.indicator.rawValue)")
        }
        .padding(Spacing.m)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: Radius.card))
    }

    /// Movement against the period before, and whatever makes the figure incomplete, in words.
    private var caption: String {
        var parts: [String] = []
        if value.amount == nil {
            parts.append(value.indicator == .netWorth ? L("Nenhuma posição informada") : L("Sem registros"))
        }
        if let change = model.text(value.change) { parts.append(change) }
        if value.isIncomplete { parts.append(L("Incompleto: há valores fora da conta")) }
        return parts.isEmpty ? " " : parts.joined(separator: ". ")
    }

    /// Opens the list of what the number is made of.
    private func drillDown() {
        switch value.indicator {
        case .received, .contracted:
            model.tab = .income
        case .receivable, .forecast:
            var filter = model.filter
            filter.period = .all
            filter.phases = [.scheduled, .dueToday, .overdue]
            model.filter = filter
            model.tab = .income
        case .mrr, .recurringIncome, .recurringReceived:
            model.tab = .recurrences
        case .netWorth:
            model.tab = .netWorth
        }
    }
}

/// What each source brought in the period, as bars that share one scale.
private struct SourcesSection: View {
    let model: FinanceModel
    let limit: Int

    var body: some View {
        let shares = model.sources.filter { $0.received.minor != 0 }
        let top = shares.map(\.received.minor).max() ?? 0
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text(L("Fontes de receita")).font(.szSection).accessibilityAddTraits(.isHeader)
            if shares.isEmpty {
                Text(L("Nenhum recebimento neste período."))
                    .font(.szBody)
                    .foregroundStyle(.szSecondary)
            }
            ForEach(shares.prefix(limit)) { share in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(share.source.name).lineLimit(1)
                        Text(share.source.nature.title).font(.szMeta).foregroundStyle(.szSecondary).lineLimit(1)
                        Spacer(minLength: Spacing.s)
                        AmountText(model: model, minor: share.received.minor)
                    }
                    .font(.szBody)
                    // Privacy mode hides the numbers; shapes stay, here and in the charts.
                    if top > 0, share.received.minor > 0 {
                        GeometryReader { proxy in
                            Capsule().fill(.tint.opacity(0.55))
                                .frame(width: max(proxy.size.width * CGFloat(share.received.minor) / CGFloat(top), 3))
                        }
                        .frame(height: 4)
                        .accessibilityHidden(true)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if shares.count > limit {
                Text(L("E mais {1}. Veja todas em Receitas, agrupando por fonte.", shares.count - limit))
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Open charges from today on, soonest first.
private struct UpcomingSection: View {
    let model: FinanceModel
    let limit: Int

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text(L("Próximos recebimentos")).font(.szSection).accessibilityAddTraits(.isHeader)
            if model.upcoming.isEmpty {
                Text(L("Nenhuma cobrança em aberto daqui para a frente."))
                    .font(.szBody)
                    .foregroundStyle(.szSecondary)
            }
            ForEach(model.upcoming.prefix(limit)) { row in
                Button {
                    model.inspectedChargeID = row.id
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(row.source?.name ?? row.receivable.label).lineLimit(1)
                            Text("\(row.receivable.label) · \(model.text(row.receivable.dueDay))")
                                .font(.szMeta)
                                .foregroundStyle(.szSecondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: Spacing.s)
                        AmountText(model: model, minor: row.balanceMinor, currency: row.receivable.currency)
                    }
                    .font(.szBody)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(L("Abrir a cobrança"))
                .accessibilityIdentifier("upcoming-\(row.receivable.label)")
            }
            if !model.upcoming.isEmpty {
                Button(L("Ver todos")) {
                    var filter = FinanceFilter()
                    filter.period = .all
                    filter.phases = [.scheduled, .dueToday, .overdue]
                    model.filter = filter
                    model.tab = .income
                }
                .buttonStyle(.link)
                .accessibilityIdentifier("upcoming-all")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension FinanceDashboard.Tint {
    /// Nil keeps the app's accent.
    var color: Color? {
        switch self {
        case .standard: nil
        case .blue: .blue
        case .teal: .teal
        case .green: .green
        case .indigo: .indigo
        case .orange: .orange
        case .gray: .gray
        }
    }
}

extension FinanceDashboard.Typeface {
    var design: Font.Design {
        switch self {
        case .standard: .default
        case .rounded: .rounded
        case .serif: .serif
        case .monospaced: .monospaced
        }
    }
}
