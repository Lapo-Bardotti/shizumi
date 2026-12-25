import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// Recurrences: monthly fees and salaries, each with its next charge, what came in and what is pending.
struct FinanceRecurrences: View {
    @Bindable var model: FinanceModel
    let open: (FinanceSheet) -> Void

    var body: some View {
        if model.recurrences.isEmpty {
            ContentUnavailableView {
                Label(L("Nenhuma recorrência"), systemImage: "arrow.triangle.2.circlepath")
            } description: {
                Text(
                    L(
                        "Mensalidades de clientes e salários geram as cobranças sozinhos, três meses à frente. Nenhuma é marcada como recebida sem você registrar."
                    )
                )
            } actions: {
                Button(L("Nova mensalidade…")) { open(.recurrence(nil, .recurringService)) }
                    .accessibilityIdentifier("empty-recurrence")
                Button(L("Novo salário…")) { open(.recurrence(nil, .salary)) }
            }
            .disabled(!model.isModuleActive)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.l) {
                    totals
                    VStack(spacing: Spacing.s) {
                        ForEach(model.recurrences) { row in
                            RecurrenceCard(model: model, row: row, open: open)
                        }
                    }
                    .motion(Motion.content, value: model.recurrences.map(\.id))
                }
                .padding(Spacing.l)
                .frame(maxWidth: 900, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// MRR next to personal recurring income, so one is never read as the other.
    private var totals: some View {
        let mrr = FinanceMetrics.mrr(model.ledger, on: model.today)
        let income = FinanceMetrics.recurringIncome(model.ledger, on: model.today)
        return HStack(alignment: .top, spacing: Spacing.m) {
            total(.mrr, mrr.total, excluded: mrr.excludedRuleIDs.count)
            total(.recurringIncome, income.total, excluded: income.excludedRuleIDs.count)
        }
    }

    private func total(_ indicator: FinanceDashboard.Indicator, _ amount: Aggregate, excluded: Int) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(indicator.title).font(.szMeta).foregroundStyle(.szSecondary)
            Text(model.display(amount)).font(.szMetric).hiddenValueLabel(model)
            Text(indicator.definition + (excluded > 0 ? L(" Há recorrências em dias fora desta conta.") : ""))
                .font(.szMeta)
                .foregroundStyle(.szSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: Radius.card))
        .accessibilityElement(children: .combine)
    }
}

private struct RecurrenceCard: View {
    let model: FinanceModel
    let row: RecurrenceRow
    let open: (FinanceSheet) -> Void

    var body: some View {
        let rule = row.rule
        let review = model.chargesToReview(for: rule.id)
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(rule.title.isEmpty ? (row.source?.name ?? L("Recorrência")) : rule.title)
                        .font(.szBody.weight(.semibold))
                    Text(caption).font(.szMeta).foregroundStyle(.szSecondary)
                }
                Spacer(minLength: Spacing.s)
                StatusBadge(row.status.title, systemImage: row.status.systemImage, tint: tint).font(.szMeta)
                Menu {
                    actions
                } label: {
                    Label(L("Ações para {1}", rule.title), systemImage: "ellipsis.circle")
                }
                .labelStyle(.iconOnly)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(L("Ações para {1}", rule.title))
                .disabled(!model.isModuleActive)
            }
            Grid(alignment: .leading, horizontalSpacing: Spacing.xl, verticalSpacing: Spacing.xs) {
                GridRow {
                    figure(L("Valor"), model.display(minor: rule.amount(on: model.today), rule.currency))
                    figure(L("Próxima cobrança"), row.next.map { model.text($0.dueDay) } ?? L("Nenhuma prevista"))
                    figure(L("Recebido"), model.display(minor: row.receivedMinor, rule.currency))
                    figure(L("Pendente"), model.display(minor: row.pendingMinor, rule.currency))
                }
            }
            if !review.isEmpty {
                InlineNotice(
                    review.count == 1
                        ? L(
                            "Uma cobrança já gerada cai na pausa ou depois do fim. Ela continua valendo até você cancelar."
                        )
                        : L(
                            "{1} cobranças já geradas caem na pausa ou depois do fim. Elas continuam valendo até você cancelar.",
                            review.count),
                    systemImage: "exclamationmark.circle", actionTitle: L("Ver cobranças")
                ) { show(review) }
            }
        }
        .padding(Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: .rect(cornerRadius: Radius.card))
        .overlay { RoundedRectangle(cornerRadius: Radius.card).strokeBorder(.separator) }
        .contextMenu { actions }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recurrence-\(rule.title)")
    }

    private var tint: Color {
        switch row.status {
        case .active: .green
        case .paused: .orange
        case .scheduled, .ended: .szSecondary
        }
    }

    private var caption: String {
        var parts = [row.rule.nature.title, row.rule.cadence.title]
        if let source = row.source, source.name != row.rule.title { parts.insert(source.name, at: 0) }
        if let monthly = row.monthlyValue, row.rule.cadence != .monthly {
            parts.append(L("equivale a {1} por mês", model.display(minor: monthly, row.rule.currency)))
        }
        if let end = row.rule.endDay { parts.append(L("até {1}", model.text(end))) }
        // A pause still ahead explains an active rule with no next charge.
        if let pause = row.rule.pauses.first(where: { $0.until.map { $0 >= model.today } ?? true }) {
            if pause.from > model.today {
                parts.append(L("pausa a partir de {1}", model.text(pause.from)))
            } else if let until = pause.until {
                parts.append(L("pausada até {1}", model.text(until)))
            }
        }
        return parts.joined(separator: " · ")
    }

    private func figure(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.szMeta).foregroundStyle(.szSecondary)
            Text(value).font(.szBody).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var actions: some View {
        Button(L("Editar…")) { open(.recurrence(row.rule.id, row.rule.nature)) }
        Button(L("Reajustar valor…")) { open(.adjust(row.rule.id)) }
        Divider()
        if row.status == .paused {
            Button(L("Retomar hoje")) { model.resume(row.rule.id, on: model.today) }
        } else if row.status != .ended {
            Button(L("Pausar…")) { open(.pause(row.rule.id)) }
        }
        if row.status != .ended {
            Button(L("Encerrar…")) { open(.end(row.rule.id)) }
        }
    }

    /// Opens Receitas on the charges to review.
    private func show(_ rows: [ReceivableRow]) {
        var filter = FinanceFilter()
        filter.period = .all
        filter.sourceIDs = [row.rule.sourceId]
        filter.phases = [.scheduled, .dueToday]
        model.filter = filter
        model.tab = .income
        model.inspectedChargeID = rows.first?.id
    }
}

// MARK: - Forms

/// "Nova mensalidade" and "Novo salário": who pays, how much, how often, from when.
struct RecurrenceSheet: View {
    let model: FinanceModel
    let ruleID: RecurrenceRule.ID?
    let nature: RevenueNature
    @Environment(\.dismiss) private var dismiss
    @State private var sourceID: FinancialSource.ID?
    @State private var newName = ""
    @State private var newNature: RevenueNature
    @State private var title: String
    @State private var amount: String
    @State private var cadence: RecurrenceCadence
    @State private var start: Day
    @State private var hasEnd: Bool
    @State private var end: Day
    @State private var projectID: Project.ID?
    @State private var newClient: ClientOrganization.ID?
    @State private var error: String?

    init(model: FinanceModel, ruleID: RecurrenceRule.ID?, nature: RevenueNature) {
        self.model = model
        self.ruleID = ruleID
        self.nature = nature
        let rule = ruleID.flatMap { id in model.ledger.rules.first { $0.id == id } }
        _sourceID = State(
            initialValue: rule?.sourceId ?? model.activeSources.first { $0.nature == nature }?.id)
        _newNature = State(initialValue: nature)
        _title = State(initialValue: rule?.title ?? "")
        _amount = State(
            initialValue: rule.map { model.fieldText(minor: $0.amount(on: model.today), $0.currency) } ?? "")
        _cadence = State(initialValue: rule?.cadence ?? .monthly)
        _start = State(initialValue: rule?.startDay ?? model.today)
        _hasEnd = State(initialValue: rule?.endDay != nil)
        _end = State(initialValue: rule?.endDay ?? model.today)
        _projectID = State(initialValue: rule?.projectId)
    }

    private var isSalary: Bool { nature == .salary }

    var body: some View {
        FinanceSheetFrame(
            title: ruleID == nil ? (isSalary ? L("Novo salário") : L("Nova mensalidade")) : L("Editar recorrência"),
            error: error
        ) {
            Section {
                if ruleID == nil {
                    SourceField(
                        model: model, sourceID: $sourceID, newName: $newName, newNature: $newNature,
                        newClient: $newClient,
                        natures: [nature])
                }
                TextField(
                    L("Descrição"), text: $title,
                    prompt: Text(isSalary ? L("Ex.: salário") : L("Ex.: manutenção mensal")))
                if !model.ledger.projects.isEmpty, !isSalary {
                    Picker(L("Projeto"), selection: $projectID) {
                        Text(L("Sem projeto")).tag(Project.ID?.none)
                        ForEach(model.ledger.projects) { project in
                            Text(project.name).tag(Project.ID?.some(project.id))
                        }
                    }
                }
            }
            Section {
                TextField(L("Valor por cobrança"), text: $amount, prompt: Text("0,00"))
                    .disabled(ruleID != nil)
                    .accessibilityIdentifier("recurrence-amount")
                SZSelect(L("Frequência"), selection: $cadence, value: cadence.title) {
                    ForEach(choices, id: \.self) { Text($0.title).tag($0) }
                }
                DayPicker(title: L("Primeira cobrança"), model: model, day: $start)
                Toggle(L("Tem data de término"), isOn: $hasEnd)
                if hasEnd { DayPicker(title: L("Última cobrança até"), model: model, day: $end) }
            } footer: {
                // The form dims this text with the system colour, which measures under 4.5:1 in light mode.
                Group {
                    Text(
                        ruleID == nil
                            ? L(
                                "O dia da primeira cobrança vira o dia de cobrança. Dia 31 cai no último dia dos meses mais curtos."
                            )
                            : L("Para mudar o valor, use Reajustar, que mostra as cobranças afetadas antes de aplicar.")
                    )
                }
                .foregroundStyle(.szSecondary)
            }
        } actions: {
            Button(L("Cancelar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Salvar"), action: save)
                .keyboardShortcut(.defaultAction)
        }
    }

    private var choices: [RecurrenceCadence] {
        RecurrenceCadence.choices.contains(cadence) ? RecurrenceCadence.choices : RecurrenceCadence.choices + [cadence]
    }

    private func save() {
        var rule: RecurrenceRule
        if let existing = ruleID.flatMap({ id in model.ledger.rules.first { $0.id == id } }) {
            rule = existing
        } else {
            guard let minor = model.amount(amount) else {
                error = FinanceError.zeroAmount.message
                return
            }
            guard let source = model.resolveSource(sourceID, newName: newName, nature: nature, client: newClient) else {
                error = model.takeError()
                return
            }
            rule = model.draftRecurrence(sourceID: source, nature: nature)
            rule.revisions = [.init(effectiveFrom: start, amountMinor: minor)]
        }
        let typed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        rule.title = typed.isEmpty ? (model.ledger.source(rule.sourceId)?.name ?? L("Recorrência")) : typed
        rule.cadence = cadence
        if ruleID == nil { rule.startDay = start }
        rule.endDay = hasEnd ? max(end, rule.startDay) : nil
        rule.projectId = projectID
        if model.save(rule) { dismiss() } else { error = model.takeError() }
    }
}

/// A new price from a date on, with the charges it would change listed first.
struct AdjustSheet: View {
    let model: FinanceModel
    let ruleID: RecurrenceRule.ID
    @Environment(\.dismiss) private var dismiss
    @State private var amount = ""
    @State private var from: Day
    @State private var error: String?

    init(model: FinanceModel, ruleID: RecurrenceRule.ID) {
        self.model = model
        self.ruleID = ruleID
        _from = State(initialValue: model.today)
    }

    var body: some View {
        let rule = model.ledger.rules.first { $0.id == ruleID }
        let affected = model.adjustmentPreview(for: ruleID, from: from)
        FinanceSheetFrame(title: L("Reajustar valor"), error: error) {
            Section {
                if let rule {
                    LabeledContent(L("Valor atual")) {
                        AmountText(model: model, minor: rule.amount(on: model.today), currency: rule.currency)
                    }
                }
                TextField(L("Novo valor"), text: $amount, prompt: Text("0,00"))
                DayPicker(title: L("A partir de"), model: model, day: $from)
            }
            Section {
                if affected.isEmpty {
                    Text(L("Nenhuma cobrança já gerada muda. O novo valor vale para as próximas."))
                        .foregroundStyle(.szSecondary)
                }
                ForEach(affected) { row in
                    LabeledContent {
                        AmountText(model: model, minor: row.receivable.amountMinor, currency: row.receivable.currency)
                    } label: {
                        Text(L("{1} · vence {2}", row.receivable.label, model.text(row.receivable.dueDay)))
                    }
                }
            } header: {
                Text(L("Cobranças já geradas que mudam"))
            } footer: {
                // The form dims this text with the system colour, which measures under 4.5:1 in light mode.
                Group {
                    Text(L("Cobranças com pagamento e recebimentos passados nunca são alterados."))
                }
                .foregroundStyle(.szSecondary)
            }
        } actions: {
            Button(L("Cancelar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Aplicar reajuste")) {
                guard let minor = model.amount(amount, rule?.currency) else {
                    error = FinanceError.zeroAmount.message
                    return
                }
                if model.adjust(ruleID, amountMinor: minor, from: from) { dismiss() } else { error = model.takeError() }
            }
            .keyboardShortcut(.defaultAction)
        }
    }
}

struct PauseSheet: View {
    let model: FinanceModel
    let ruleID: RecurrenceRule.ID
    @Environment(\.dismiss) private var dismiss
    @State private var from: Day
    @State private var hasUntil = false
    @State private var until: Day
    @State private var error: String?

    init(model: FinanceModel, ruleID: RecurrenceRule.ID) {
        self.model = model
        self.ruleID = ruleID
        _from = State(initialValue: model.today)
        _until = State(initialValue: model.today.addingCivil(days: 30))
    }

    var body: some View {
        FinanceSheetFrame(title: L("Pausar recorrência"), error: error) {
            Section {
                DayPicker(title: L("Pausar a partir de"), model: model, day: $from)
                Toggle(L("Retomar em uma data"), isOn: $hasUntil)
                if hasUntil { DayPicker(title: L("Pausada até"), model: model, day: $until) }
            } footer: {
                // The form dims this text with the system colour, which measures under 4.5:1 in light mode.
                Group {
                    Text(
                        L(
                            "A pausa interrompe novas cobranças. O que já é devido e o histórico ficam; cobranças já geradas dentro da pausa aparecem para você decidir."
                        )
                    )
                }
                .foregroundStyle(.szSecondary)
            }
        } actions: {
            Button(L("Cancelar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Pausar")) {
                if model.pause(ruleID, from: from, until: hasUntil ? max(until, from) : nil) {
                    dismiss()
                } else {
                    error = model.takeError()
                }
            }
            .keyboardShortcut(.defaultAction)
        }
    }
}

struct EndSheet: View {
    let model: FinanceModel
    let ruleID: RecurrenceRule.ID
    @Environment(\.dismiss) private var dismiss
    @State private var day: Day
    @State private var error: String?

    init(model: FinanceModel, ruleID: RecurrenceRule.ID) {
        self.model = model
        self.ruleID = ruleID
        _day = State(initialValue: model.today)
    }

    var body: some View {
        FinanceSheetFrame(title: L("Encerrar recorrência"), error: error) {
            Section {
                DayPicker(title: L("Última cobrança até"), model: model, day: $day)
            } footer: {
                // The form dims this text with the system colour, which measures under 4.5:1 in light mode.
                Group {
                    Text(L("Depois dessa data nenhuma cobrança nova é gerada. O histórico e o que já é devido ficam."))
                }
                .foregroundStyle(.szSecondary)
            }
        } actions: {
            Button(L("Cancelar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Encerrar")) {
                if model.end(ruleID, on: day) { dismiss() } else { error = model.takeError() }
            }
            .keyboardShortcut(.defaultAction)
        }
    }
}

/// Charges recurrences owe from before today, shown before anything is written.
struct RecompositionSheet: View {
    let model: FinanceModel
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    var body: some View {
        FinanceSheetFrame(title: L("Cobranças que ficaram sem gerar"), error: error) {
            Section {
                ForEach(model.recomposition) { pending in
                    LabeledContent {
                        AmountText(model: model, minor: pending.occurrence.amountMinor)
                    } label: {
                        Text(L("{1} · vence {2}", pending.title, model.text(pending.occurrence.dueDay)))
                    }
                }
            } footer: {
                // The form dims this text with the system colour, which measures under 4.5:1 in light mode.
                Group {
                    Text(
                        L(
                            "Elas entram como cobranças em aberto, nas datas em que venceriam. Nenhuma é marcada como recebida. Gerar duas vezes não duplica."
                        )
                    )
                }
                .foregroundStyle(.szSecondary)
            }
        } actions: {
            Button(L("Agora não"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Gerar cobranças")) {
                if model.applyRecomposition() { dismiss() } else { error = model.takeError() }
            }
            .keyboardShortcut(.defaultAction)
        }
    }
}
