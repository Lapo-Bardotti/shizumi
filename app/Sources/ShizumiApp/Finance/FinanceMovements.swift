import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI
import UniformTypeIdentifiers

extension Movement.Kind {
    var title: String {
        switch self {
        case .expense: L("Despesa")
        case .ownTransfer: L("Transferência entre contas próprias")
        case .contribution: L("Aporte em investimento")
        }
    }

    var systemImage: String {
        switch self {
        case .expense: "arrow.up.right"
        case .ownTransfer: "arrow.left.arrow.right"
        case .contribution: "chart.line.uptrend.xyaxis"
        }
    }
}

extension ImportLine.Destination {
    var title: String {
        switch self {
        case .income: L("Receita")
        case .expense: L("Despesa")
        case .ownTransfer: L("Transferência própria")
        case .contribution: L("Aporte")
        case .skip: L("Não importar")
        }
    }
}

// MARK: - Movements tab

/// Movements: money that left or moved without being income. Optional; nothing else depends on it.
struct FinanceMovements: View {
    @Bindable var model: FinanceModel
    let open: (FinanceSheet) -> Void
    let pickStatement: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Spacing.s) {
                PeriodMenu(model: model)
                Spacer(minLength: Spacing.m)
                Button(L("Importar extrato…"), action: pickStatement)
                    .accessibilityIdentifier("import-statement")
                Button(L("Novo movimento…")) { open(.movement(nil)) }
                    .accessibilityIdentifier("new-movement")
            }
            .buttonStyle(SZActionStyle())
            .controlSize(.small)
            .disabled(!model.isModuleActive)
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.m)
            Divider()
            if model.ledger.movements.isEmpty {
                ContentUnavailableView {
                    Label(L("Nenhum movimento"), systemImage: "arrow.left.arrow.right")
                } description: {
                    Text(
                        L(
                            "Despesas, transferências entre suas contas e aportes ficam aqui, separados das receitas. Registrá-los é opcional."
                        )
                    )
                } actions: {
                    Button(L("Importar extrato…"), action: pickStatement)
                    Button(L("Novo movimento…")) { open(.movement(nil)) }
                }
                .disabled(!model.isModuleActive)
            } else {
                totals
                    .padding(.horizontal, Spacing.l)
                    .padding(.bottom, Spacing.m)
                List {
                    ForEach(model.movementRows) { movement in
                        MovementRow(model: model, movement: movement)
                            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                            .contextMenu {
                                Button(L("Editar…")) { open(.movement(movement.id)) }
                                Button(L("Apagar"), role: .destructive) { model.deleteMovement(movement.id) }
                            }
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private var totals: some View {
        let totals = model.movementTotals
        return VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack(alignment: .top, spacing: Spacing.xl) {
                total(L("Despesas"), totals.expenses)
                total(L("Transferências próprias"), totals.transfers)
                total(L("Aportes"), totals.contributions)
            }
            // Said once, next to the numbers: none of them is income or reduces income.
            Text(
                L(
                    "Nenhum destes valores entra nas receitas. Transferência própria não é despesa; aporte não é rendimento."
                )
            )
            .font(.szMeta)
            .foregroundStyle(.szSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, Spacing.m)
    }

    private func total(_ title: String, _ aggregate: Aggregate) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.szMeta).foregroundStyle(.szSecondary)
            Text(model.display(aggregate))
                .font(.szSection)
                .monospacedDigit()
                .hiddenValueLabel(model)
            if !aggregate.isComplete {
                Text(L("Sem câmbio para outra moeda")).font(.szMeta).foregroundStyle(.szSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct MovementRow: View {
    let model: FinanceModel
    let movement: Movement

    var body: some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: movement.kind.systemImage)
                .frame(width: 20)
                .foregroundStyle(.szSecondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(movement.label)
                Text(details).font(.szMeta).foregroundStyle(.szSecondary)
            }
            Spacer()
            AmountText(model: model, minor: movement.amountMinor, currency: movement.currency)
        }
        .padding(.vertical, Spacing.xs)
        .accessibilityElement(children: .combine)
    }

    private var details: String {
        [
            movement.kind.title, model.date(of: movement.day).formatted(date: .abbreviated, time: .omitted),
            movement.account, movement.category, model.conversionNote(.movement, movement.id.description) ?? "",
        ]
        .filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

// MARK: - Movement form

struct MovementSheet: View {
    let model: FinanceModel
    @Environment(\.dismiss) private var dismiss
    @State private var movement: Movement
    @State private var amount: String
    @State private var currencyCode: String
    @State private var error: String?
    private let isNew: Bool

    init(model: FinanceModel, movementID: Movement.ID?) {
        self.model = model
        let stored = movementID.flatMap { id in model.ledger.movements.first { $0.id == id } }
        let movement = stored ?? model.draftMovement()
        isNew = stored == nil
        _movement = State(initialValue: movement)
        _amount = State(initialValue: stored.map { model.fieldText(minor: $0.amountMinor, $0.currency) } ?? "")
        _currencyCode = State(initialValue: movement.currency.rawValue)
    }

    var body: some View {
        FinanceSheetFrame(title: isNew ? L("Novo movimento") : L("Editar movimento"), error: error) {
            Section {
                SZSelect(L("Tipo"), selection: $movement.kind, value: movement.kind.title) {
                    ForEach(Movement.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                TextField(L("Descrição"), text: $movement.label, prompt: Text(L("Ex.: aluguel do escritório")))
                    .accessibilityIdentifier("movement-label")
                TextField(L("Valor"), text: $amount, prompt: Text("0,00"))
                    .accessibilityIdentifier("movement-amount")
                TextField(L("Moeda"), text: $currencyCode, prompt: Text("BRL"))
                DayPicker(title: L("Data"), model: model, day: $movement.day)
            }
            Section {
                TextField(L("Categoria"), text: $movement.category, prompt: Text(L("Opcional")))
                TextField(L("Conta"), text: $movement.account, prompt: Text(L("Opcional")))
                TextField(L("Observação"), text: $movement.note, prompt: Text(L("Opcional")))
            } footer: {
                // The form dims this text with the system colour, which measures under 4.5:1 in light mode.
                Group {
                    Text(L("Categorizar é opcional. Nada aqui altera receitas, cobranças ou patrimônio."))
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

    private func save() {
        let code = currencyCode.trimmingCharacters(in: .whitespaces)
        guard code.count == 3, code.allSatisfy(\.isLetter) else {
            error = L("Informe a moeda com as três letras do código, como BRL ou USD.")
            return
        }
        movement.currency = Currency(rawValue: code)
        guard let money = Money.parse(amount, currency: movement.currency, locale: model.locale), money.minor > 0
        else {
            error = FinanceError.zeroAmount.message
            return
        }
        movement.amountMinor = money.minor
        if model.save(movement) { dismiss() } else { error = model.takeError() }
    }
}

// MARK: - Statement import

/// Review of a CSV or OFX statement: which column is what, and what each row becomes. Duplicates and
/// rows that could not be read are shown and left out. Nothing is written before "Importar".
struct ImportSheet: View {
    @Bindable var model: FinanceModel
    @State private var error: String?

    var body: some View {
        if let session = model.importSession {
            FinanceSheetFrame(title: L("Importar {1}", session.fileName), error: error, width: 680) {
                mappingSection(session)
                Section {
                    Picker(L("Receitas sem cobrança vão para"), selection: sourceBinding) {
                        Text(L("Não importar")).tag(FinancialSource.ID?.none)
                        ForEach(model.activeSources) { Text($0.name).tag(FinancialSource.ID?.some($0.id)) }
                    }
                } footer: {
                    Group {
                        Text(
                            L(
                                "Cobranças em aberto com valor igual ou até 2% diferente, vencendo até 10 dias antes ou depois, aparecem como sugestão na receita. Nada é quitado sem você escolher a cobrança na linha; o que vier a mais fica como crédito não alocado."
                            )
                        )
                    }
                    .foregroundStyle(.szSecondary)
                }
                Section {
                    ForEach(session.lines) { line in
                        ImportLineRow(model: model, line: line)
                    }
                } header: {
                    Text(summary(session))
                }
            } actions: {
                Button(L("Cancelar"), role: .cancel) { model.importSession = nil }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(L("Importar")) {
                    if !model.commitImport() { error = model.takeError() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!session.mapping.isComplete)
                .accessibilityIdentifier("import-commit")
            }
            .frame(minHeight: 520)
        }
    }

    private var sourceBinding: Binding<FinancialSource.ID?> {
        Binding(get: { model.importSession?.incomeSourceID }, set: { model.importSession?.incomeSourceID = $0 })
    }

    private func column(_ path: WritableKeyPath<ImportMapping, Int?>) -> Binding<Int?> {
        Binding(
            get: { model.importSession?.mapping[keyPath: path] },
            set: {
                model.importSession?.mapping[keyPath: path] = $0
                model.remapImport()
            })
    }

    private func setting<Value>(_ path: WritableKeyPath<ImportMapping, Value>, _ fallback: Value) -> Binding<Value> {
        Binding(
            get: { model.importSession?.mapping[keyPath: path] ?? fallback },
            set: {
                model.importSession?.mapping[keyPath: path] = $0
                model.remapImport()
            })
    }

    @ViewBuilder
    private func mappingSection(_ session: ImportSession) -> some View {
        let header = session.table.first ?? []
        let names = header.indices.map { index in
            session.mapping.hasHeader && !header[index].isEmpty ? header[index] : L("Coluna {1}", index + 1)
        }
        Section(L("Colunas")) {
            Toggle(L("A primeira linha é o cabeçalho"), isOn: setting(\.hasHeader, true))
            columnPicker(L("Data"), names, column(\.dateColumn))
            columnPicker(L("Valor"), names, column(\.amountColumn))
            columnPicker(L("Descrição"), names, column(\.descriptionColumn))
            columnPicker(L("Conta"), names, column(\.accountColumn))
            Picker(L("Formato da data"), selection: setting(\.dateFormat, .dayMonthYear)) {
                Text(L("dia/mês/ano")).tag(ImportMapping.DateFormat.dayMonthYear)
                Text(L("ano-mês-dia")).tag(ImportMapping.DateFormat.yearMonthDay)
                Text(L("mês/dia/ano")).tag(ImportMapping.DateFormat.monthDayYear)
            }
            Picker(L("Separador decimal"), selection: setting(\.decimalComma, true)) {
                Text(L("Vírgula (1.234,56)")).tag(true)
                Text(L("Ponto (1,234.56)")).tag(false)
            }
        }
    }

    private func columnPicker(_ title: String, _ names: [String], _ selection: Binding<Int?>) -> some View {
        Picker(title, selection: selection) {
            Text(L("Nenhuma")).tag(Int?.none)
            ForEach(names.indices, id: \.self) { Text(names[$0]).tag(Int?.some($0)) }
        }
    }

    private func summary(_ session: ImportSession) -> String {
        let duplicates = session.lines.filter(\.isDuplicate).count
        let problems = session.lines.filter { $0.problem != nil }.count
        var parts = [session.lines.count == 1 ? L("1 linha") : L("{1} linhas", session.lines.count)]
        for destination in [ImportLine.Destination.income, .expense, .ownTransfer, .contribution] {
            let count = session.count(destination)
            if count > 0 { parts.append("\(count) \(destination.title.lowercased())") }
        }
        if duplicates > 0 { parts.append(L("{1} já importadas", duplicates)) }
        if problems > 0 { parts.append(problems == 1 ? L("1 ilegível") : L("{1} ilegíveis", problems)) }
        return parts.joined(separator: " · ")
    }
}

private struct ImportLineRow: View {
    let model: FinanceModel
    let line: ImportLine

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(line.description.isEmpty ? L("Sem descrição") : line.description)
                Text(detail).font(.szMeta).foregroundStyle(.szSecondary)
                if line.destination == .income, !line.suggestions.isEmpty {
                    Picker(L("Quitar"), selection: match) {
                        Text(L("Nenhuma cobrança")).tag(Receivable.ID?.none)
                        ForEach(line.suggestions, id: \.receivableID) { suggestion in
                            Text(option(suggestion)).tag(Receivable.ID?.some(suggestion.receivableID))
                        }
                    }
                    .fixedSize()
                    .accessibilityLabel(L("Cobrança quitada por {1}", line.description))
                }
            }
            Spacer()
            AmountText(model: model, minor: line.amountMinor, currency: line.currency)
            Picker(L("Destino de {1}", line.description), selection: destination) {
                ForEach(ImportLine.Destination.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .disabled(line.problem != nil || line.isDuplicate)
        }
    }

    private var destination: Binding<ImportLine.Destination> {
        Binding(get: { line.destination }, set: { model.setDestination($0, forLine: line.id) })
    }

    private var match: Binding<Receivable.ID?> {
        Binding(get: { line.match }, set: { model.setMatch($0, forLine: line.id) })
    }

    private func option(_ suggestion: MatchSuggestion) -> String {
        let label = model.row(suggestion.receivableID)?.receivable.label ?? L("Cobrança")
        return "\(label) · \(model.reason(suggestion, currency: line.currency))"
    }

    private var detail: String {
        var parts: [String] = []
        if let day = line.day { parts.append(model.date(of: day).formatted(date: .abbreviated, time: .omitted)) }
        if !line.account.isEmpty { parts.append(line.account) }
        switch line.problem {
        case .date: parts.append(L("data ilegível"))
        case .amount: parts.append(L("valor ilegível"))
        case .zero: parts.append(L("valor zero"))
        case nil: break
        }
        if line.isDuplicate { parts.append(L("já importada")) }
        if let match = line.match, line.destination == .income, let row = model.row(match) {
            parts.append(L("quita {1}", row.receivable.label))
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Rates

/// Records without a rate, and the form to record one: rate, day of the quote and where it came from.
/// The original amount is kept; the history is never recalculated with today's quote.
struct RatesSheet: View {
    let model: FinanceModel
    @Environment(\.dismiss) private var dismiss
    @State private var selection: PendingConversion.ID?
    @State private var rate = ""
    @State private var day: Day
    @State private var origin = ""
    @State private var error: String?

    init(model: FinanceModel) {
        self.model = model
        _day = State(initialValue: model.today)
        _selection = State(initialValue: model.pendingConversions.first?.id)
    }

    var body: some View {
        let pending = model.pendingConversions
        let current = pending.first { $0.id == selection }
        FinanceSheetFrame(title: L("Câmbio"), error: error, width: 560) {
            if pending.isEmpty {
                Section {
                    Text(L("Todos os valores em outra moeda já têm taxa registrada."))
                }
            } else {
                Section {
                    Picker(L("Registro"), selection: $selection) {
                        ForEach(pending) { item in
                            Text("\(item.title) · \(model.display(item.money))").tag(
                                PendingConversion.ID?.some(item.id))
                        }
                    }
                    if let current {
                        LabeledContent(L("Data do registro")) {
                            // A value inside a form row would otherwise take the system's dimmer colour.
                            Text(model.date(of: current.day).formatted(date: .abbreviated, time: .omitted))
                                .foregroundStyle(.primary)
                        }
                        TextField(
                            L("{1} por 1 {2}", model.ledger.baseCurrency.rawValue, current.money.currency.rawValue),
                            text: $rate,
                            prompt: Text(L("Ex.: 5,4321"))
                        )
                        .accessibilityIdentifier("rate-value")
                        DayPicker(title: L("Data da cotação"), model: model, day: $day)
                        TextField(L("Origem"), text: $origin, prompt: Text(L("Ex.: Banco Central, PTAX venda")))
                        LabeledContent(L("Convertido")) {
                            Text(model.convertedPreview(current, rate: rate).map(model.display) ?? "—")
                                .monospacedDigit()
                                .foregroundStyle(.primary)
                        }
                    }
                } footer: {
                    Group {
                        Text(
                            L(
                                "O valor original e a taxa ficam guardados. Uma taxa nova substitui a anterior nos totais e a anterior fica no histórico."
                            )
                        )
                    }
                    .foregroundStyle(.szSecondary)
                }
            }
        } actions: {
            Button(L("Fechar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Registrar taxa")) {
                guard let current else { return }
                if model.recordRate(for: current, rate: rate, quotedOn: day, origin: origin) {
                    rate = ""
                    error = nil
                    selection = model.pendingConversions.first?.id
                } else {
                    error = model.takeError()
                }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(current == nil)
        }
    }
}

// MARK: - Scenarios

/// "E se…": the next three months as recorded and under assumptions the person states. Nothing is saved.
struct ScenarioSheet: View {
    let model: FinanceModel
    @Environment(\.dismiss) private var dismiss
    @State private var scenario = FinanceScenario()
    @State private var extra = ""

    var body: some View {
        FinanceSheetFrame(title: L("Simular cenário"), width: 600) {
            Section(L("Suposições")) {
                Stepper(
                    L("Atraso dos recebimentos: {1} dias", scenario.delayDays), value: $scenario.delayDays, in: 0...120,
                    step: 5)
                Stepper(
                    L("Recebido do previsto: {1}%", scenario.collectedPercent), value: $scenario.collectedPercent,
                    in: 0...100, step: 5)
                TextField(L("Receita extra por mês"), text: $extra, prompt: Text(L("0,00; negativo para um corte")))
                    .onChange(of: extra) {
                        scenario.extraMonthlyMinor =
                            Money.parse(extra, currency: model.ledger.baseCurrency, locale: model.locale)?.minor ?? 0
                    }
                if !model.activeSources.isEmpty {
                    DisclosureGroup(L("Fontes que deixam de pagar")) {
                        ForEach(model.activeSources) { source in
                            Toggle(source.name, isOn: lost(source.id))
                        }
                    }
                }
            }
            Section {
                Grid(alignment: .leading, horizontalSpacing: Spacing.l, verticalSpacing: Spacing.s) {
                    GridRow {
                        Text(L("Mês"))
                        Text(L("Previsto"))
                        Text(L("Cenário"))
                    }
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
                    ForEach(model.scenarioMonths(scenario), id: \.month) { month in
                        GridRow {
                            Text(model.date(of: month.month).formatted(.dateTime.month(.wide).year()))
                            Text(model.display(month.expected)).monospacedDigit().hiddenValueLabel(model)
                            Text(model.display(month.scenario)).monospacedDigit().hiddenValueLabel(model)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            } header: {
                Text(L("Próximos três meses"))
            } footer: {
                Group {
                    Text(
                        L(
                            "Previsto soma cobranças em aberto e recorrências a gerar. Cobranças vencidas ficam fora das duas colunas. É uma simulação: nada é salvo."
                        )
                    )
                }
                .foregroundStyle(.szSecondary)
            }
        } actions: {
            Button(L("Restaurar")) {
                scenario = FinanceScenario()
                extra = ""
            }
            .disabled(scenario.isNeutral)
            Spacer()
            Button(L("Fechar")) { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
    }

    private func lost(_ id: FinancialSource.ID) -> Binding<Bool> {
        Binding(
            get: { scenario.lostSourceIDs.contains(id) },
            set: { if $0 { scenario.lostSourceIDs.insert(id) } else { scenario.lostSourceIDs.remove(id) } })
    }
}
