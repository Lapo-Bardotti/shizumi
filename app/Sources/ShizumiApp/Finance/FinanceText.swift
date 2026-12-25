import Foundation
import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI
import UniformTypeIdentifiers

extension FinanceModel.Tab {
    var title: String {
        switch self {
        case .overview: L("Visão geral")
        case .income: L("Receitas")
        case .movements: L("Movimentos")
        case .recurrences: L("Recorrências")
        case .netWorth: L("Patrimônio")
        }
    }
}

extension FinancePeriod {
    /// The periods the menus offer. A custom interval is kept when a saved state brings one.
    static let choices: [FinancePeriod] = [
        .thisMonth, .lastMonth, .lastMonths(3), .lastMonths(6), .lastMonths(12), .thisYear, .all,
    ]

    var title: String {
        switch self {
        case .thisMonth: L("Este mês")
        case .lastMonth: L("Mês passado")
        case .lastMonths(let count): L("Últimos {1} meses", count)
        case .thisYear: L("Este ano")
        case .custom: L("Intervalo escolhido")
        case .all: L("Todo o período")
        }
    }
}

extension FinanceGrouping {
    var title: String {
        switch self {
        case .month: L("Mês")
        case .client: L("Cliente")
        case .project: L("Projeto")
        case .source: L("Fonte")
        }
    }
}

extension ReceivableStatus.Phase {
    var title: String {
        switch self {
        case .scheduled: L("A vencer")
        case .dueToday: L("Vence hoje")
        case .overdue: L("Atrasada")
        case .received: L("Recebida")
        case .canceled: L("Cancelada")
        }
    }

    var systemImage: String {
        switch self {
        case .scheduled: "calendar"
        case .dueToday: "calendar.badge.exclamationmark"
        case .overdue: "exclamationmark.circle"
        case .received: "checkmark.circle"
        case .canceled: "xmark.circle"
        }
    }

    /// Colour goes on the icon only; the word next to it carries the meaning.
    var tint: Color {
        switch self {
        case .scheduled, .canceled: .szSecondary
        case .dueToday, .overdue: .orange
        case .received: .green
        }
    }
}

extension Payment.Method {
    var title: String {
        switch self {
        case .pix: L("Pix")
        case .transfer: L("Transferência")
        case .card: L("Cartão")
        case .cash: L("Dinheiro")
        case .other: L("Outro")
        }
    }
}

extension PaymentPlan.Mode {
    var title: String {
        switch self {
        case .single: L("À vista")
        case .equal: L("Parcelas iguais")
        case .downPayment: L("Entrada e parcelas")
        case .custom: L("Personalizado")
        }
    }
}

extension PaymentPlan.Cadence {
    var title: String { self == .monthly ? L("Mensal") : L("Semanal") }
}

extension RecurrenceCadence {
    static let choices: [RecurrenceCadence] = [.monthly, .weekly, .quarterly, .yearly]

    var title: String {
        switch self {
        case .months(1): L("Mensal")
        case .months(3): L("Trimestral")
        case .months(12): L("Anual")
        case .months(let count): L("A cada {1} meses", count)
        case .weeks(1): L("Semanal")
        case .weeks(let count): L("A cada {1} semanas", count)
        case .days(let count): L("A cada {1} dias", count)
        }
    }
}

extension RecurrenceRule.Status {
    var systemImage: String {
        switch self {
        case .scheduled: "calendar"
        case .active: "arrow.triangle.2.circlepath"
        case .paused: "pause.circle"
        case .ended: "stop.circle"
        }
    }
}

extension NetWorthItem.Category {
    var title: String {
        switch self {
        case .bankAccount: L("Conta bancária")
        case .reserve: L("Reserva")
        case .investment: L("Investimento")
        case .cash: L("Dinheiro")
        case .otherAsset: L("Outro ativo")
        case .creditCard: L("Cartão a pagar")
        case .loan: L("Empréstimo")
        case .financing: L("Financiamento")
        case .otherLiability: L("Outra dívida")
        }
    }
}

extension FinanceDashboard.Section {
    var title: String {
        switch self {
        case .indicators: L("Indicadores")
        case .trend: L("Evolução das receitas")
        case .sources: L("Fontes de receita")
        case .upcoming: L("Próximos recebimentos")
        case .sourceTrend: L("Receitas por origem")
        case .recurring: L("MRR e recorrente recebida")
        case .expected: L("Recebimentos esperados")
        case .composition: L("Composição das receitas")
        case .netWorth: L("Patrimônio líquido")
        }
    }
}

extension FinanceGranularity {
    var title: String {
        switch self {
        case .week: L("Semanal")
        case .month: L("Mensal")
        case .year: L("Anual")
        }
    }

    /// The bucket's name, singular and plural, for sentences about the chart.
    var unit: (one: String, many: String) {
        switch self {
        case .week: (L("semana"), L("semanas"))
        case .month: (L("mês"), L("meses"))
        case .year: (L("ano"), L("anos"))
        }
    }
}

extension FinanceDashboard.Tint {
    var title: String {
        switch self {
        case .standard: L("Padrão")
        case .blue: L("Azul")
        case .teal: L("Verde-azulado")
        case .green: L("Verde")
        case .indigo: L("Índigo")
        case .orange: L("Laranja")
        case .gray: L("Cinza")
        }
    }
}

extension FinanceDashboard.Typeface {
    var title: String {
        switch self {
        case .standard: L("Padrão")
        case .rounded: L("Arredondada")
        case .serif: L("Serifada")
        case .monospaced: L("Monoespaçada")
        }
    }
}

extension FinanceDashboard.Size {
    var title: String {
        switch self {
        case .compact: L("Compacto")
        case .regular: L("Padrão")
        case .large: L("Amplo")
        }
    }

    /// How many rows a list section shows at this size.
    var rows: Int {
        switch self {
        case .compact: 3
        case .regular: 5
        case .large: 10
        }
    }

    var chartHeight: CGFloat {
        switch self {
        case .compact: 140
        case .regular: 200
        case .large: 280
        }
    }
}

extension FinanceExport {
    var title: String {
        switch self {
        case .charges: L("Cobranças em vista")
        case .receipts: L("Recebimentos do período")
        case .netWorth: L("Patrimônio")
        }
    }

    var fileName: String {
        switch self {
        case .charges: "cobrancas"
        case .receipts: L("recebimentos")
        case .netWorth: "patrimonio"
        }
    }
}

extension FinanceModel {
    /// An amount in the workspace currency as text, or the privacy mask.
    func display(minor: Int, _ currency: Currency? = nil) -> String {
        display(Money(minor: minor, currency: currency ?? ledger.baseCurrency))
    }

    func spoken(_ aggregate: Aggregate?) -> String { aggregate.map { spoken($0.money) } ?? L("Sem dados") }

    func date(of day: Day) -> Date { day.date(in: calendar) }

    func day(of date: Date) -> Day { Day(date, in: calendar) }

    /// Day and short month without the abbreviation's full stop; the year only when it is not this one.
    func text(_ day: Day) -> String {
        let style: Date.FormatStyle =
            day.year == today.year ? .dateTime.day().month(.abbreviated) : .dateTime.day().month(.abbreviated).year()
        return date(of: day).formatted(style.locale(locale)).replacingOccurrences(of: ".", with: "")
    }

    func monthTitle(_ day: Day) -> String {
        date(of: day).formatted(Date.FormatStyle.dateTime.month(.wide).year().locale(locale))
    }

    func shortMonth(_ day: Day) -> String {
        date(of: day).formatted(Date.FormatStyle.dateTime.month(.abbreviated).year(.twoDigits).locale(locale))
            .replacingOccurrences(of: ".", with: "")
    }

    /// A bucket of the trend charts in words: "semana de 7 de dez de 2026", "dezembro de 2026" or "2026".
    func bucketTitle(_ start: Day) -> String {
        switch dashboard.trendGrouping {
        case .week:
            L("semana de ")
                + date(of: start).formatted(Date.FormatStyle.dateTime.day().month(.abbreviated).year().locale(locale))
                .replacingOccurrences(of: ".", with: "")
        case .month: monthTitle(start)
        case .year: String(start.year)
        }
    }

    /// The same bucket as an axis label.
    func bucketLabel(_ start: Day) -> String {
        switch dashboard.trendGrouping {
        case .week:
            date(of: start).formatted(Date.FormatStyle.dateTime.day().month(.abbreviated).locale(locale))
                .replacingOccurrences(of: ".", with: "")
        case .month: shortMonth(start)
        case .year: String(start.year)
        }
    }

    /// The title of a group of charges: a month key becomes the month in words.
    func title(of group: ReceivableGroup) -> String {
        guard grouping == .month, let day = Day(iso: group.id + "-01") else { return group.title }
        return monthTitle(day)
    }

    /// How a figure moved, in words. Nothing is said in privacy mode or when nothing moved.
    func text(_ change: FinanceChange?) -> String? {
        guard let change, !isPrivate, change.absoluteMinor != 0 else { return nil }
        if let hundredths = change.percentHundredths {
            let percent = (Decimal(hundredths) / 100).formatted(
                .number.precision(.fractionLength(0...1)).sign(strategy: .always()).locale(locale))
            return L("{1}% sobre o período anterior", percent)
        }
        let sign = change.absoluteMinor > 0 ? "+" : "-"
        return L("{1}{2} sobre o período anterior", sign, display(minor: abs(change.absoluteMinor)))
    }

    /// Reads an amount typed by the person in the workspace currency. Nil when it is not a positive amount.
    func amount(_ text: String, _ currency: Currency? = nil) -> Int? {
        guard let money = Money.parse(text, currency: currency ?? ledger.baseCurrency, locale: locale), money.minor > 0
        else { return nil }
        return money.minor
    }

    /// An amount as the text a field starts with: digits and the decimal separator, no symbol.
    /// A day `offset` days from today as a statement writes it: "05/11/2026".
    func fieldDate(_ offset: Int) -> String {
        let day = today.addingCivil(days: offset)
        return String(format: "%02d/%02d/%04d", day.dayOfMonth, day.month, day.year)
    }

    func fieldText(minor: Int, _ currency: Currency? = nil) -> String {
        let money = Money(minor: minor, currency: currency ?? ledger.baseCurrency)
        return money.decimal.formatted(
            .number.precision(.fractionLength(money.currency.minorDigits)).grouping(.never).locale(locale))
    }

    var activeSources: [FinancialSource] {
        ledger.sources.filter { $0.archivedAt == nil }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Nothing was ever registered: the screens show how to start instead of zeros.
    var isEmpty: Bool {
        ledger.receivables.isEmpty && ledger.payments.isEmpty && ledger.rules.isEmpty && ledger.agreements.isEmpty
    }
}

/// A CSV export as a file document.
struct CSVFile: FileDocument {
    static let readableContentTypes: [UTType] = [.commaSeparatedText]
    var text: String

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

/// Common frame of the finance forms: title, grouped fields, an error in place and the actions.
struct FinanceSheetFrame<Content: View, Actions: View>: View {
    let title: String
    var error: String?
    var width: CGFloat = 480
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    var body: some View {
        SheetFrame(title: title, error: error, width: width) {
            content
        } actions: {
            actions
        }
    }
}

extension FinanceModel {
    /// Takes the pending error out of the model, so a form can show it in place.
    func takeError() -> String? {
        defer { errorMessage = nil }
        return errorMessage
    }
}

/// An amount with its accessibility reading. In privacy mode the reading says the value is hidden.
struct AmountText: View {
    let model: FinanceModel
    let minor: Int
    var currency: Currency?

    var body: some View {
        let money = Money(minor: minor, currency: currency ?? model.ledger.baseCurrency)
        Text(model.display(money))
            .monospacedDigit()
            // A value inside a form row would otherwise take the system's dimmer colour.
            .foregroundStyle(.primary)
            .hiddenValueLabel(model)
    }
}

extension View {
    /// In privacy mode the amount is drawn as dots; assistive technology hears that it is hidden instead.
    /// Outside privacy mode the text speaks for itself.
    @ViewBuilder
    func hiddenValueLabel(_ model: FinanceModel) -> some View {
        if model.isPrivate { accessibilityLabel(L("Valor oculto")) } else { self }
    }
}

/// A labelled value in the primary colour. A form draws values in the system secondary colour, which
/// measures under 4.5:1 in light mode.
struct ValueRow: View {
    let title: String
    let value: String

    init(_ title: String, _ value: String) {
        self.title = title
        self.value = value
    }

    var body: some View {
        LabeledContent(title) { Text(value).foregroundStyle(.primary) }
    }
}

/// A count with its stepper at the trailing edge of the row.
struct CountRow: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    var unit: (Int) -> String = { "\($0)" }

    var body: some View {
        LabeledContent(title) {
            Text(unit(value)).monospacedDigit().foregroundStyle(.primary)
            Stepper(title, value: $value, in: range).labelsHidden()
        }
    }
}

/// Icon and word of a charge's state; "late" and "partly received" are said together.
struct ChargeStatusBadge: View {
    let status: ReceivableStatus

    var body: some View {
        StatusBadge(status.title, systemImage: status.phase.systemImage, tint: status.phase.tint)
    }
}

/// Chooses a registered source or types a new one, which is saved with the form.
struct SourceField: View {
    let model: FinanceModel
    @Binding var sourceID: FinancialSource.ID?
    @Binding var newName: String
    @Binding var newNature: RevenueNature
    @Binding var newClient: ClientOrganization.ID?
    /// Natures offered for a new source; the form that asks decides.
    var natures: [RevenueNature] = RevenueNature.allCases

    var body: some View {
        SZSelect(
            L("Fonte"), selection: $sourceID,
            value: model.activeSources.first { $0.id == sourceID }?.name ?? L("Nova fonte")
        ) {
            Text(L("Nova fonte")).tag(FinancialSource.ID?.none)
            ForEach(model.activeSources) { source in
                Text(source.name).tag(FinancialSource.ID?.some(source.id))
            }
        }
        if sourceID == nil {
            if !model.ledger.clients.isEmpty {
                SZSelect(
                    L("Cliente"), selection: $newClient,
                    value: model.ledger.clients.first { $0.id == newClient }?.name ?? L("Nenhum")
                ) {
                    Text(L("Nenhum")).tag(ClientOrganization.ID?.none)
                    ForEach(model.ledger.clients) { client in
                        Text(client.name).tag(ClientOrganization.ID?.some(client.id))
                    }
                }
                .accessibilityIdentifier("source-client")
            }
            TextField(
                L("Nome da fonte"), text: $newName,
                prompt: Text(newClient == nil ? L("Cliente, empregador ou origem") : L("Igual ao cliente")))
            if natures.count > 1 {
                SZSelect(L("Natureza"), selection: $newNature, value: newNature.title) {
                    ForEach(natures, id: \.self) { Text($0.title).tag($0) }
                }
            }
        }
    }
}

extension FinanceModel {
    /// The source a form points at, creating the typed one when none was chosen.
    func resolveSource(
        _ id: FinancialSource.ID?, newName: String, nature: RevenueNature, client: ClientOrganization.ID?
    ) -> FinancialSource.ID? {
        id ?? createSource(named: newName, nature: nature, clientID: client)?.id
    }
}
