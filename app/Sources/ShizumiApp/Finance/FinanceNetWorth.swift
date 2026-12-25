import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// Net worth: assets less debts in the last position informed, never inferred from income.
struct FinanceNetWorth: View {
    @Bindable var model: FinanceModel
    let open: (FinanceSheet) -> Void

    private var items: [NetWorthItem] { model.ledger.netWorthItems.filter { $0.archivedAt == nil } }

    var body: some View {
        if items.isEmpty {
            ContentUnavailableView {
                Label(L("Nenhum item de patrimônio"), systemImage: "building.columns")
            } description: {
                Text(
                    L(
                        "Cadastre contas, reservas, investimentos e dívidas, e informe os saldos quando quiser. Não é preciso lançar despesas."
                    )
                )
            } actions: {
                Button(L("Novo item…")) { open(.item) }
                    .accessibilityIdentifier("empty-net-worth-item")
            }
            .disabled(!model.isModuleActive)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.xl) {
                    position
                    VStack(alignment: .leading, spacing: Spacing.s) {
                        Text(L("Evolução mensal")).font(.szSection).accessibilityAddTraits(.isHeader)
                        NetWorthChart(model: model)
                    }
                    list(L("Ativos"), .asset)
                    list(L("Dívidas"), .liability)
                }
                .padding(Spacing.l)
                .frame(maxWidth: 900, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// The last position with everything that makes it incomplete said next to the number.
    private var position: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Patrimônio líquido")).font(.szMeta).foregroundStyle(.szSecondary)
                    Text(model.display(model.position?.net))
                        .font(.szPageTitle.monospacedDigit())
                        .hiddenValueLabel(model)
                        .accessibilityIdentifier("net-worth-value")
                }
                Spacer()
                Button(L("Novo item…")) { open(.item) }
                Button(L("Atualizar patrimônio…")) { open(.snapshot) }
                    .buttonStyle(SZActionStyle(prominent: true))
                    .accessibilityIdentifier("update-net-worth")
            }
            .disabled(!model.isModuleActive)
            if let position = model.position {
                HStack(spacing: Spacing.xl) {
                    figure(L("Ativos"), position.assets)
                    figure(L("Dívidas"), position.liabilities)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L("Posição de")).font(.szMeta).foregroundStyle(.szSecondary)
                        Text(model.text(position.day)).font(.szBody)
                    }
                    .accessibilityElement(children: .combine)
                }
                ForEach(caveats(position), id: \.self) { caveat in
                    Label(caveat, systemImage: "exclamationmark.circle").font(.szMeta)
                }
                if let explanation = model.netWorthExplanation {
                    Text(explained(explanation)).font(.szMeta).foregroundStyle(.szSecondary)
                }
            } else {
                Text(
                    L("Nenhuma posição informada ainda. Use Atualizar patrimônio para registrar os saldos de uma data.")
                )
                .font(.szBody)
                .foregroundStyle(.szSecondary)
            }
        }
    }

    private func figure(_ title: String, _ amount: Aggregate) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.szMeta).foregroundStyle(.szSecondary)
            Text(model.display(amount)).font(.szBody).monospacedDigit().hiddenValueLabel(model)
        }
        .accessibilityElement(children: .combine)
    }

    /// The change since the previous position next to what the records explain of it.
    private func explained(_ explanation: NetWorthExplanation) -> String {
        let base = model.ledger.baseCurrency
        var text =
            L("Desde {1}, o patrimônio variou {2}. ", model.text(explanation.from), model.display(explanation.change))
            + L("No período entraram {1} de receitas e saíram ", model.display(explanation.received))
            + L("{1} de despesas registradas.", model.display(explanation.expenses))
        if let rest = explanation.unexplainedMinor {
            text +=
                L(
                    " {1} não têm registro que explique, como valorização ou gastos não lançados.",
                    model.display(minor: rest, base))
        } else {
            text += L(" Falta informação para dizer quanto não tem explicação.")
        }
        return text
    }

    /// Why the number may not be the whole picture, one sentence each.
    private func caveats(_ position: NetWorthPosition) -> [String] {
        var result: [String] = []
        if position.isPartial { result.append(L("Posição parcial: você indicou que falta informação.")) }
        if position.lacksLiabilities {
            result.append(
                L("Nenhuma dívida informada. Confirme que não há dívidas ao atualizar, ou a cobertura fica incompleta.")
            )
        }
        if !position.missingItemIDs.isEmpty {
            let names = items.filter { position.missingItemIDs.contains($0.id) }.map(\.name).joined(separator: ", ")
            result.append(L("Sem saldo nesta data, e por isso fora da soma: {1}.", names))
        }
        if position.hasEstimates { result.append(L("Inclui saldos marcados como estimativa.")) }
        if !position.assets.isComplete || !position.liabilities.isComplete {
            result.append(L("Há saldos em outra moeda fora da soma."))
        }
        return result
    }

    @ViewBuilder
    private func list(_ title: String, _ kind: NetWorthItem.Kind) -> some View {
        let rows = items.filter { $0.kind == kind }
        let last = model.ledger.snapshots.last { $0.day <= model.today }
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text(title).font(.szSection).accessibilityAddTraits(.isHeader)
            if rows.isEmpty {
                Text(kind == .asset ? L("Nenhum ativo cadastrado.") : L("Nenhuma dívida cadastrada."))
                    .font(.szBody)
                    .foregroundStyle(.szSecondary)
            }
            ForEach(rows) { item in
                let line = last?.lines.first { $0.itemId == item.id }
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.name).font(.szBody)
                        Text(caption(item, line: line, on: last?.day))
                            .font(.szMeta)
                            .foregroundStyle(.szSecondary)
                    }
                    Spacer(minLength: Spacing.s)
                    if let line {
                        AmountText(model: model, minor: line.balanceMinor, currency: item.currency).font(.szBody)
                    } else {
                        Text(L("Sem saldo informado")).font(.szMeta).foregroundStyle(.szSecondary)
                    }
                    Button {
                        var archived = item
                        archived.archivedAt = .now
                        model.save(archived)
                    } label: {
                        Label(L("Arquivar {1}", item.name), systemImage: "archivebox")
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help(L("Arquivar: sai das próximas atualizações, o histórico fica"))
                    .disabled(!model.isModuleActive)
                }
                .padding(.vertical, 2)
                Divider()
            }
        }
    }

    private func caption(_ item: NetWorthItem, line: NetWorthSnapshot.Line?, on day: Day?) -> String {
        var parts = [item.category.title]
        if let parent = item.includedInId.flatMap({ id in items.first { $0.id == id } }) {
            parts.append(L("já incluído em {1}, não soma de novo", parent.name))
        }
        if line?.isEstimate == true { parts.append(L("estimativa")) }
        if line != nil, let day,
            let converted = model.conversionNote(.position, ExchangeRate.positionKey(item.id, on: day))
        {
            parts.append(converted)
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Forms

/// "Atualizar patrimônio": the balances of one date, saved as a version of that date.
struct SnapshotSheet: View {
    let model: FinanceModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: NetWorthSnapshot
    @State private var balances: [NetWorthItem.ID: String]
    @State private var estimates: Set<NetWorthItem.ID>
    @State private var error: String?

    init(model: FinanceModel) {
        self.model = model
        let draft = model.draftSnapshot()
        _draft = State(initialValue: draft)
        _balances = State(
            initialValue: Dictionary(
                uniqueKeysWithValues: draft.lines.map { ($0.itemId, model.fieldText(minor: $0.balanceMinor)) }))
        _estimates = State(initialValue: Set(draft.lines.filter(\.isEstimate).map(\.itemId)))
    }

    private var items: [NetWorthItem] { model.ledger.netWorthItems.filter { $0.archivedAt == nil } }

    var body: some View {
        FinanceSheetFrame(title: L("Atualizar patrimônio"), error: error, width: 540) {
            Section {
                DayPicker(title: L("Saldos em"), model: model, day: $draft.day)
            } footer: {
                // The form dims this text with the system colour, which measures under 4.5:1 in light mode.
                Group {
                    Text(
                        L(
                            "Os campos começam com os últimos saldos conhecidos. Deixe em branco o que você não sabe: fica fora da soma e a tela diz isso."
                        )
                    )
                }
                .foregroundStyle(.szSecondary)
            }
            fields(L("Ativos"), .asset)
            fields(L("Dívidas"), .liability)
            Section {
                SZSelect(
                    L("Cobertura"), selection: $draft.coverage,
                    value: draft.coverage == .complete ? L("Está tudo aqui") : L("Falta informação")
                ) {
                    Text(L("Está tudo aqui")).tag(NetWorthSnapshot.Coverage.complete)
                    Text(L("Falta informação")).tag(NetWorthSnapshot.Coverage.partial)
                }
                if !items.contains(where: { $0.kind == .liability }) {
                    Toggle(L("Confirmo que não tenho dívidas"), isOn: $draft.confirmsNoLiabilities)
                }
                TextField(L("Observação"), text: $draft.note, prompt: Text(L("Opcional")))
            }
        } actions: {
            Button(L("Cancelar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Salvar posição"), action: save)
                .keyboardShortcut(.defaultAction)
        }
        .frame(minHeight: 520)
    }

    @ViewBuilder
    private func fields(_ title: String, _ kind: NetWorthItem.Kind) -> some View {
        let rows = items.filter { $0.kind == kind }
        if !rows.isEmpty {
            Section(title) {
                ForEach(rows) { item in
                    HStack {
                        TextField(
                            item.name, text: Binding(get: { balances[item.id] ?? "" }, set: { balances[item.id] = $0 }),
                            prompt: Text(kind == .liability ? L("Quanto deve") : L("Saldo")))
                        Toggle(
                            L("Estimativa"),
                            isOn: Binding(
                                get: { estimates.contains(item.id) },
                                set: { if $0 { estimates.insert(item.id) } else { estimates.remove(item.id) } })
                        )
                        .toggleStyle(.checkbox)
                        .accessibilityLabel(L("Saldo de {1} é estimativa", item.name))
                    }
                }
            }
        }
    }

    private func save() {
        var snapshot = draft
        snapshot.lines = []
        for item in items {
            let text = (balances[item.id] ?? "").trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            // Zero is a balance like any other; only something that is not an amount is refused.
            guard let money = Money.parse(text, currency: item.currency, locale: model.locale), money.minor >= 0 else {
                error = L("Confira o saldo de {1}.", item.name)
                return
            }
            snapshot.lines.append(
                .init(itemId: item.id, balanceMinor: money.minor, isEstimate: estimates.contains(item.id)))
        }
        if model.save(snapshot) { dismiss() } else { error = model.takeError() }
    }
}

struct NetWorthItemSheet: View {
    let model: FinanceModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var category = NetWorthItem.Category.bankAccount
    @State private var includedIn: NetWorthItem.ID?
    @State private var error: String?

    var body: some View {
        let others = model.ledger.netWorthItems.filter { $0.archivedAt == nil && $0.kind == category.kind }
        FinanceSheetFrame(title: L("Novo item de patrimônio"), error: error) {
            Section {
                TextField(L("Nome"), text: $name, prompt: Text(L("Ex.: conta corrente, reserva, financiamento")))
                    .accessibilityIdentifier("net-worth-item-name")
                SZSelect(L("Tipo"), selection: $category, value: category.title) {
                    Section(L("Ativos")) {
                        ForEach(NetWorthItem.Category.allCases.filter { $0.kind == .asset }, id: \.self) {
                            Text($0.title).tag($0)
                        }
                    }
                    Section(L("Dívidas")) {
                        ForEach(NetWorthItem.Category.allCases.filter { $0.kind == .liability }, id: \.self) {
                            Text($0.title).tag($0)
                        }
                    }
                }
                if !others.isEmpty {
                    Picker(L("Já está dentro do saldo de"), selection: $includedIn) {
                        Text(L("Nenhum: soma por conta própria")).tag(NetWorthItem.ID?.none)
                        ForEach(others) { Text($0.name).tag(NetWorthItem.ID?.some($0.id)) }
                    }
                }
            } footer: {
                // The form dims this text with the system colour, which measures under 4.5:1 in light mode.
                Group {
                    Text(
                        L(
                            "O saldo é informado em Atualizar patrimônio. Um item que já está dentro de outro aparece, mas não soma de novo."
                        )
                    )
                }
                .foregroundStyle(.szSecondary)
            }
        } actions: {
            Button(L("Cancelar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Adicionar")) {
                var item = model.draftItem(named: name, category: category)
                item.includedInId = includedIn
                if model.save(item) { dismiss() } else { error = model.takeError() }
            }
            .keyboardShortcut(.defaultAction)
        }
        .onChange(of: category) { includedIn = nil }
    }
}

// MARK: - Customisation

/// Order, visibility and size of the overview, the indicators shown and the internal reminders.
struct CustomizeSheet: View {
    @Bindable var model: FinanceModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let dashboard = model.dashboard
        let reminders = model.ledger.preferences.reminders
        FinanceSheetFrame(title: L("Personalizar o Financeiro"), width: 520) {
            Section {
                ForEach(Array(dashboard.sections.enumerated()), id: \.element.section) { index, state in
                    HStack {
                        Toggle(
                            state.section.title,
                            isOn: Binding(
                                get: { state.isVisible },
                                set: { value in edit { $0.sections[index].isVisible = value } })
                        )
                        .accessibilityIdentifier("section-\(state.section.rawValue)")
                        Spacer()
                        if state.section != .indicators {
                            Picker(
                                L("Tamanho de {1}", state.section.title),
                                selection: Binding(
                                    get: { state.size }, set: { value in edit { $0.sections[index].size = value } })
                            ) {
                                ForEach(FinanceDashboard.Size.allCases, id: \.self) { Text($0.title).tag($0) }
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                        Menu {
                            Picker(
                                L("Cor"),
                                selection: Binding(
                                    get: { state.tint }, set: { value in edit { $0.sections[index].tint = value } })
                            ) {
                                ForEach(FinanceDashboard.Tint.allCases, id: \.self) { Text($0.title).tag($0) }
                            }
                            Picker(
                                L("Fonte"),
                                selection: Binding(
                                    get: { state.typeface },
                                    set: { value in edit { $0.sections[index].typeface = value } })
                            ) {
                                ForEach(FinanceDashboard.Typeface.allCases, id: \.self) { Text($0.title).tag($0) }
                            }
                        } label: {
                            Label(L("Cor e fonte de {1}", state.section.title), systemImage: "paintpalette")
                        }
                        .labelStyle(.iconOnly)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .accessibilityIdentifier("section-style-\(state.section.rawValue)")
                        .help(
                            L(
                                "Cor e fonte de {1}: {2}, {3}", state.section.title, state.tint.title,
                                state.typeface.title))
                        mover(L("seção {1}", state.section.title), index, count: dashboard.sections.count) { from, to in
                            edit { $0.sections.swapAt(from, to) }
                        }
                    }
                }
            } header: {
                Text(L("Seções e gráficos da visão geral"))
            }
            Section {
                ForEach(FinanceDashboard.Indicator.allCases, id: \.self) { indicator in
                    let position = dashboard.indicators.firstIndex(of: indicator)
                    HStack {
                        Toggle(
                            indicator.title,
                            isOn: Binding(
                                get: { position != nil },
                                set: { isOn in
                                    edit {
                                        if isOn {
                                            $0.indicators.append(indicator)
                                        } else {
                                            $0.indicators.removeAll { $0 == indicator }
                                        }
                                    }
                                })
                        )
                        .help(indicator.definition)
                        Spacer()
                        if let position {
                            mover(L("indicador {1}", indicator.title), position, count: dashboard.indicators.count) {
                                from, to in
                                edit { $0.indicators.swapAt(from, to) }
                            }
                        }
                    }
                }
            } header: {
                Text(L("Indicadores"))
            } footer: {
                // The form dims this text with the system colour, which measures under 4.5:1 in light mode.
                Group {
                    Text(L("A ordem na tela segue a ordem em que foram ligados; as setas trocam de lugar."))
                }
                .foregroundStyle(.szSecondary)
            }
            Section(L("Intervalo dos gráficos")) {
                Picker(
                    L("Meses no gráfico"),
                    selection: Binding(
                        get: { dashboard.trendMonths }, set: { value in edit { $0.trendMonths = value } })
                ) {
                    ForEach([3, 6, 12], id: \.self) { Text(L("{1} meses", $0)).tag($0) }
                }
                Picker(
                    L("Agrupar receitas"),
                    selection: Binding(
                        get: { dashboard.trendGrouping }, set: { value in edit { $0.trendGrouping = value } })
                ) {
                    ForEach(FinanceGranularity.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .help(L("Semanal e mensal cobrem os meses escolhidos; anual mostra os anos desde o primeiro registro"))
            }
            Section {
                Toggle(
                    L("Lembrar de recebimentos previstos e atrasados"),
                    isOn: Binding(
                        get: { reminders.isEnabled },
                        set: { value in model.updatePreferences { $0.reminders.isEnabled = value } })
                )
                .accessibilityIdentifier("reminders-toggle")
                if reminders.isEnabled {
                    CountRow(
                        title: L("Antecedência"),
                        value: Binding(
                            get: { reminders.daysAhead },
                            set: { value in model.updatePreferences { $0.reminders.daysAhead = value } }),
                        range: 1...30, unit: { $0 == 1 ? L("1 dia") : L("{1} dias", $0) })
                }
                Toggle(
                    L("Mostrar resumo na Home"),
                    isOn: Binding(
                        get: { model.ledger.preferences.showsHomeSummary },
                        set: { value in model.updatePreferences { $0.showsHomeSummary = value } })
                )
                .accessibilityIdentifier("home-summary-toggle")
            } header: {
                Text(L("Lembretes e Home"))
            } footer: {
                // The form dims this text with the system colour, which measures under 4.5:1 in light mode.
                Group {
                    Text(
                        L(
                            "Lembretes aparecem dentro do Financeiro, agrupados, só com a contagem. Nunca mostram valores. O resumo na Home segue o modo privado."
                        )
                    )
                }
                .foregroundStyle(.szSecondary)
            }
        } actions: {
            Button(L("Restaurar padrão")) { model.restoreDashboard() }
                .accessibilityIdentifier("restore-dashboard")
            Spacer()
            Button(L("Concluir")) { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .frame(minHeight: 640)
    }

    private func edit(_ mutate: (inout FinanceDashboard) -> Void) {
        var dashboard = model.dashboard
        mutate(&dashboard)
        model.dashboard = dashboard
    }

    /// Up and down buttons: the keyboard and VoiceOver path of reordering.
    private func mover(_ name: String, _ index: Int, count: Int, move: @escaping (Int, Int) -> Void) -> some View {
        HStack(spacing: 2) {
            Button {
                move(index, index - 1)
            } label: {
                Label(L("Mover {1} para cima", name), systemImage: "chevron.up")
            }
            .disabled(index == 0)
            Button {
                move(index, index + 1)
            } label: {
                Label(L("Mover {1} para baixo", name), systemImage: "chevron.down")
            }
            .disabled(index >= count - 1)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
    }
}
