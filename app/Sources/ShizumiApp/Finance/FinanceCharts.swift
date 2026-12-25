import Charts
import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// A chart with the same numbers said in a sentence and listed in a table, so nothing depends on
/// reading the drawing.
private struct ChartFrame<Chart: View>: View {
    let summary: String
    let tableTitle: String
    let headers: [String]
    let rows: [[String]]
    @ViewBuilder let chart: Chart
    @State private var showsTable = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            chart
            Text(summary)
                .font(.szMeta)
                .foregroundStyle(.szSecondary)
                .fixedSize(horizontal: false, vertical: true)
            DisclosureGroup(tableTitle, isExpanded: $showsTable) {
                Grid(alignment: .leading, horizontalSpacing: Spacing.xl, verticalSpacing: Spacing.xs) {
                    GridRow {
                        ForEach(headers, id: \.self) { Text($0).foregroundStyle(.szSecondary) }
                    }
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                Text(cell).monospacedDigit()
                            }
                        }
                    }
                }
                .font(.szMeta)
                .padding(.top, Spacing.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.szMeta)
            .accessibilityIdentifier("chart-table-\(tableTitle)")
        }
    }
}

/// Income received per week, month or year. A bucket with no known coverage has no bar and says so; it is
/// never drawn as zero.
struct TrendChart: View {
    let model: FinanceModel
    var height: CGFloat = 200

    var body: some View {
        let points = model.trend
        let known = points.filter { $0.received != nil }
        if known.isEmpty {
            Text(L("Sem recebimentos registrados no intervalo do gráfico."))
                .font(.szBody)
                .foregroundStyle(.szSecondary)
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        } else {
            ChartFrame(
                summary: summary(points), tableTitle: L("Tabela de receitas por período"),
                headers: [L("Período"), L("Recebido")],
                rows: points.map {
                    [model.bucketTitle($0.start), $0.received.map { model.display($0) } ?? L("Sem dados")]
                }
            ) {
                Chart {
                    ForEach(known, id: \.start) { point in
                        BarMark(
                            x: .value(L("Período"), model.bucketLabel(point.start)),
                            y: .value(L("Recebido"), point.received?.minor ?? 0), width: .ratio(0.55)
                        )
                        .foregroundStyle(.tint)
                        .cornerRadius(3)
                        .accessibilityLabel(model.bucketTitle(point.start))
                        .accessibilityValue(model.spoken(point.received))
                    }
                }
                // Every bucket keeps its place on the axis, with or without a bar.
                .chartXScale(domain: points.map { model.bucketLabel($0.start) })
                .chartYAxis { amountAxis(model) }
                .chartXAxis { bucketAxis(points.map { model.bucketLabel($0.start) }) }
                .frame(height: height)
                .accessibilityLabel(L("Gráfico de receitas recebidas por {1}", model.dashboard.trendGrouping.unit.one))
            }
        }
    }

    private func summary(_ points: [TrendPoint]) -> String {
        let known = points.filter { $0.received != nil }
        let total = known.reduce(0) { $0 + ($1.received?.minor ?? 0) }
        let unit = model.dashboard.trendGrouping.unit
        var text =
            L(
                "Recebido em {1} {2}: {3}.", points.count, points.count == 1 ? unit.one : unit.many,
                model.display(minor: total))
        if let best = known.max(by: { ($0.received?.minor ?? 0) < ($1.received?.minor ?? 0) }), known.count > 1 {
            text += L(
                " Maior {1}: {2}, com {3}.", unit.one, model.bucketTitle(best.start), model.display(best.received))
        }
        let missing = points.count - known.count
        if missing > 0 {
            text +=
                missing == 1
                ? L(" 1 {1} sem dados, que não conta como zero.", unit.one)
                : L(" {1} {2} sem dados, que não contam como zero.", missing, unit.many)
        }
        if known.contains(where: { $0.received?.isComplete == false }) {
            text += L(" Há valores em outra moeda fora da soma.")
        }
        return text
    }
}

/// Net worth per month. A month carried from an earlier position is drawn hollow and named as such.
struct NetWorthChart: View {
    let model: FinanceModel
    var height: CGFloat = 200

    var body: some View {
        let months = model.netWorth
        let known = months.filter { $0.position != nil }
        if known.isEmpty {
            Text(L("Nenhuma posição informada nos meses do gráfico."))
                .font(.szBody)
                .foregroundStyle(.szSecondary)
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        } else {
            ChartFrame(
                summary: summary(known), tableTitle: L("Tabela do patrimônio por mês"),
                headers: [L("Mês"), L("Ativos"), L("Dívidas"), L("Líquido"), L("Origem")],
                rows: months.map { month in
                    guard let position = month.position else {
                        return [model.monthTitle(month.month), L("Sem dados"), L("Sem dados"), L("Sem dados"), ""]
                    }
                    return [
                        model.monthTitle(month.month), model.display(position.assets),
                        model.display(position.liabilities),
                        model.display(position.net),
                        month.isCarried
                            ? L("Último valor conhecido, de {1}", model.text(position.day))
                            : L("Posição de {1}", model.text(position.day)),
                    ]
                }
            ) {
                Chart {
                    ForEach(known, id: \.month) { month in
                        let label = model.shortMonth(month.month)
                        let net = month.position?.net.minor ?? 0
                        LineMark(x: .value(L("Mês"), label), y: .value(L("Líquido"), net))
                            .interpolationMethod(.linear)
                        // Filled where the month has its own position, hollow where the last one was carried.
                        PointMark(x: .value(L("Mês"), label), y: .value(L("Líquido"), net))
                            .symbol {
                                Circle()
                                    .strokeBorder(.tint, lineWidth: 2)
                                    .background(
                                        Circle().fill(
                                            month.isCarried ? AnyShapeStyle(.background) : AnyShapeStyle(.tint))
                                    )
                                    .frame(width: 9, height: 9)
                            }
                            .accessibilityLabel(model.monthTitle(month.month))
                            .accessibilityValue(
                                model.spoken(month.position?.net)
                                    + (month.isCarried ? L(", último valor conhecido") : ""))
                    }
                }
                .chartXScale(domain: months.map { model.shortMonth($0.month) })
                .chartYAxis { amountAxis(model) }
                .chartXAxis { monthAxis() }
                .frame(height: height)
                .accessibilityLabel(L("Gráfico do patrimônio líquido por mês"))
            }
        }
    }

    private func summary(_ known: [MonthlyNetWorth]) -> String {
        guard let first = known.first?.position, let last = known.last?.position else { return "" }
        var text = L("Patrimônio líquido de {1} na posição de {2}.", model.display(last.net), model.text(last.day))
        if first.day != last.day {
            text += L(" Em {1} era {2}.", model.text(first.day), model.display(first.net))
        }
        if known.contains(where: \.isCarried) {
            text += L(" Pontos vazados repetem a última posição conhecida; não são medições novas.")
        }
        if known.contains(where: { $0.position?.isComplete == false }) {
            text += L(" Há posições parciais.")
        }
        return text
    }
}

/// The value axis with amounts written by the model: masked in privacy mode, never formatted from a float.
@MainActor
@AxisContentBuilder
private func amountAxis(_ model: FinanceModel, position: AxisMarkPosition = .leading) -> some AxisContent {
    AxisMarks(position: position, values: .automatic(desiredCount: 4)) { value in
        AxisGridLine()
        AxisValueLabel {
            if let minor = value.as(Int.self) {
                Text(model.display(minor: minor)).font(.system(size: 10)).foregroundStyle(.szSecondary)
            }
        }
    }
}

/// Month labels in the secondary text token; the chart's own default measures under 4.5:1 in light mode.
@MainActor
@AxisContentBuilder
private func monthAxis() -> some AxisContent {
    AxisMarks { _ in
        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
        AxisValueLabel().font(.system(size: 11)).foregroundStyle(.szSecondary)
    }
}

/// Every bucket keeps its grid line; at most about eight are named, so 26 weeks do not overlap.
@AxisContentBuilder
private func bucketAxis(_ labels: [String]) -> some AxisContent {
    let step = max(1, (labels.count + 7) / 8)
    AxisMarks(values: labels) { _ in AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3])) }
    AxisMarks(values: labels.enumerated().filter { $0.offset % step == 0 }.map(\.element)) { _ in
        AxisValueLabel().font(.system(size: 11)).foregroundStyle(.szSecondary)
    }
}

/// Received income per source over time, stacked, with the total said and the largest sources apart from
/// "Outros". Each source in the legend opens its records.
struct SourceTrendChart: View {
    let model: FinanceModel
    var height: CGFloat = 200

    var body: some View {
        let slices = model.sourceSlices
        if slices.isEmpty {
            Text(L("Sem recebimentos registrados no intervalo do gráfico."))
                .font(.szBody)
                .foregroundStyle(.szSecondary)
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        } else {
            let names = model.sourceOrder.map(name)
            let totals = model.sourceOrder.map { id in
                slices.filter { $0.sourceID == id }.reduce(0) { $0 + $1.received.minor }
            }
            ChartFrame(
                summary: summary(names: names, totals: totals), tableTitle: L("Tabela de receitas por origem"),
                headers: [L("Origem"), L("Recebido no intervalo")],
                rows: zip(names, totals).map { [$0, model.display(minor: $1)] }
            ) {
                VStack(alignment: .leading, spacing: Spacing.s) {
                    Chart {
                        ForEach(Array(slices.enumerated()), id: \.offset) { _, slice in
                            BarMark(
                                x: .value(L("Período"), model.bucketLabel(slice.start)),
                                y: .value(L("Recebido"), slice.received.minor), width: .ratio(0.6)
                            )
                            .foregroundStyle(by: .value(L("Origem"), name(slice.sourceID)))
                            .accessibilityLabel("\(name(slice.sourceID)), \(model.bucketTitle(slice.start))")
                            .accessibilityValue(model.spoken(slice.received))
                        }
                    }
                    .chartForegroundStyleScale(domain: names, range: names.indices.map(Self.color))
                    .chartLegend(.hidden)
                    .chartXScale(domain: model.trend.map { model.bucketLabel($0.start) })
                    .chartYAxis { amountAxis(model) }
                    .chartXAxis { bucketAxis(model.trend.map { model.bucketLabel($0.start) }) }
                    .frame(height: height)
                    .accessibilityLabel(L("Gráfico de receitas por origem, empilhadas"))
                    // The legend is the drill-down: each origin opens the receipts that make up its bars.
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), alignment: .leading)], spacing: Spacing.xs) {
                        ForEach(Array(model.sourceOrder.enumerated()), id: \.offset) { index, id in
                            Button {
                                open(id)
                            } label: {
                                HStack(spacing: Spacing.xs) {
                                    Circle().fill(Self.color(index)).frame(width: 8, height: 8)
                                    Text(names[index]).lineLimit(1)
                                }
                                .font(.szMeta)
                            }
                            .buttonStyle(.plain)
                            .help(L("Ver os recebimentos de {1}", names[index]))
                            .accessibilityIdentifier("source-trend-\(names[index])")
                        }
                    }
                }
            }
        }
    }

    /// Stable colours: the order is by size, and "Outros" is always the last and grey.
    static func color(_ index: Int) -> Color {
        [Color.blue, .teal, .orange, .indigo, .green][safe: index] ?? .gray
    }

    private func name(_ id: FinancialSource.ID?) -> String {
        id.flatMap { model.ledger.source($0)?.name } ?? L("Outros")
    }

    private func summary(names: [String], totals: [Int]) -> String {
        let unit = model.dashboard.trendGrouping.unit
        var text =
            L("Recebido em {1} {2}: ", model.trend.count, model.trend.count == 1 ? unit.one : unit.many)
            + L(
                "{1}, de {2}.", model.display(minor: totals.reduce(0, +)),
                names.count == 1 ? L("uma origem") : L("{1} origens", names.count))
        if let first = names.first, let top = totals.first {
            text += L(" Maior: {1}, com {2}.", first, model.display(minor: top))
        }
        if model.sourceOrder.contains(nil) { text += L(" Outros junta as origens menores; a tabela traz o total.") }
        if totals.contains(where: { $0 < 0 }) { text += L(" Há origem com estorno maior que a receita.") }
        if model.sourceSlices.contains(where: { !$0.received.isComplete }) {
            text += L(" Há valores em outra moeda fora da soma.")
        }
        return text
    }

    /// Receipts of the origin in the chart's interval; "Outros" opens every source it gathers.
    private func open(_ id: FinancialSource.ID?) {
        var filter = model.filter
        filter.sourceIDs = Set(
            id.map { [$0] } ?? model.ledger.sources.map(\.id).filter { !model.sourceOrder.contains($0) })
        if let start = model.trend.first?.start {
            filter.period = .custom(PlannedSpan(start: start, end: model.today))
        }
        model.filter = filter
        model.tab = .income
    }
}

/// Contracted MRR against recurring income that arrived, month by month. Two lines,
/// never stacked: one is a contract, the other is money.
struct RecurringChart: View {
    let model: FinanceModel
    var height: CGFloat = 200

    var body: some View {
        let points = model.recurringHistory
        let known = points.filter { $0.mrr != nil }
        if known.allSatisfy({ ($0.mrr?.minor ?? 0) == 0 && ($0.received?.minor ?? 0) == 0 }) {
            Text(L("Nenhuma mensalidade de serviço nos meses do gráfico."))
                .font(.szBody)
                .foregroundStyle(.szSecondary)
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        } else {
            ChartFrame(
                summary: summary(known), tableTitle: L("Tabela de MRR e recorrente recebida"),
                headers: [L("Mês"), L("MRR contratado"), L("Recorrente recebida")],
                rows: points.map {
                    [model.monthTitle($0.month), model.display($0.mrr), model.display($0.received)]
                }
            ) {
                Chart {
                    ForEach(known, id: \.month) { point in
                        LineMark(
                            x: .value(L("Mês"), model.shortMonth(point.month)),
                            y: .value(L("Valor"), point.mrr?.minor ?? 0)
                        )
                        .foregroundStyle(by: .value(L("Série"), L("MRR contratado")))
                        .accessibilityLabel(L("MRR contratado, {1}", model.monthTitle(point.month)))
                        .accessibilityValue(model.spoken(point.mrr))
                        LineMark(
                            x: .value(L("Mês"), model.shortMonth(point.month)),
                            y: .value(L("Valor"), point.received?.minor ?? 0)
                        )
                        .foregroundStyle(by: .value(L("Série"), L("Recorrente recebida")))
                        .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 3]))
                        .accessibilityLabel(L("Recorrente recebida, {1}", model.monthTitle(point.month)))
                        .accessibilityValue(model.spoken(point.received))
                    }
                }
                .chartForegroundStyleScale([
                    L("MRR contratado"): Color.accentColor, L("Recorrente recebida"): Color.teal,
                ])
                .chartXScale(domain: points.map { model.shortMonth($0.month) })
                .chartYAxis { amountAxis(model) }
                .chartXAxis { monthAxis() }
                .frame(height: height)
                .accessibilityLabel(L("Gráfico de MRR contratado e receita recorrente recebida por mês"))
            }
        }
    }

    private func summary(_ known: [RecurringPoint]) -> String {
        guard let last = known.last else { return "" }
        return
            L("Em {1}: MRR contratado de {2} e ", model.monthTitle(last.month), model.display(last.mrr))
            + L("{1} recebidos de serviços recorrentes. ", model.display(last.received))
            + L("MRR é o valor dos contratos, não pagamento; atraso não o reduz.")
    }
}

/// What each coming month expects: received, due and still to be written by recurrences, each drawn
/// differently. Late balances stay out of the months and are said apart.
struct ExpectedChart: View {
    let model: FinanceModel
    var height: CGFloat = 200
    private static let kinds = [L("Recebido"), L("A vencer"), L("Recorrências previstas")]

    var body: some View {
        let points = model.expected
        if points.allSatisfy({ $0.received.minor == 0 && $0.scheduled.minor == 0 && $0.projected.minor == 0 }) {
            Text(L("Nada recebido nem previsto nos próximos meses."))
                .font(.szBody)
                .foregroundStyle(.szSecondary)
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        } else {
            ChartFrame(
                summary: summary(points), tableTitle: L("Tabela de recebimentos esperados"),
                headers: [L("Mês")] + Self.kinds,
                rows: points.map {
                    [
                        model.monthTitle($0.month), model.display($0.received), model.display($0.scheduled),
                        model.display($0.projected),
                    ]
                }
            ) {
                Chart {
                    ForEach(points, id: \.month) { point in
                        ForEach(Array(zip(Self.kinds, [point.received, point.scheduled, point.projected])), id: \.0) {
                            kind, value in
                            BarMark(
                                x: .value(L("Mês"), model.shortMonth(point.month)), y: .value(L("Valor"), value.minor),
                                width: .ratio(0.55)
                            )
                            .foregroundStyle(by: .value(L("Tipo"), kind))
                            .accessibilityLabel("\(kind), \(model.monthTitle(point.month))")
                            .accessibilityValue(model.spoken(value))
                        }
                    }
                }
                // Received is solid; what is only expected is lighter, so the two never read as the same money.
                .chartForegroundStyleScale(
                    domain: Self.kinds,
                    range: [Color.accentColor, Color.accentColor.opacity(0.45), Color.teal.opacity(0.4)]
                )
                .chartYAxis { amountAxis(model) }
                .chartXAxis { monthAxis() }
                .frame(height: height)
                .accessibilityLabel(L("Gráfico de recebimentos recebidos e esperados por mês"))
            }
        }
    }

    private func summary(_ points: [ExpectedPoint]) -> String {
        let due = points.reduce(0) { $0 + $1.scheduled.minor }
        let projected = points.reduce(0) { $0 + $1.projected.minor }
        var text =
            L("Nos próximos {1} meses: {2} em cobranças a vencer e ", points.count, model.display(minor: due))
            + L(
                "{1} em recorrências ainda não geradas. É previsão, não promessa de caixa.",
                model.display(minor: projected))
        if let overdue = model.expectedOverdue, overdue.minor > 0 {
            text += L(" Em atraso, fora do gráfico: {1}.", model.display(overdue))
        }
        return text
    }
}

/// The period's income by nature. Bars, never a pie: with a refund larger than the
/// income the bars diverge from zero and no percentage is given.
struct CompositionChart: View {
    let model: FinanceModel
    var height: CGFloat = 200

    var body: some View {
        let parts = model.composition
        if parts.isEmpty {
            Text(L("Nenhum recebimento neste período."))
                .font(.szBody)
                .foregroundStyle(.szSecondary)
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        } else {
            let shares = FinanceMetrics.shares(of: parts)
            ChartFrame(
                summary: summary(parts, shares: shares), tableTitle: L("Tabela da composição das receitas"),
                headers: shares == nil ? [L("Natureza"), L("Recebido")] : [L("Natureza"), L("Recebido"), L("Parte")],
                rows: parts.enumerated().map { index, part in
                    [part.nature.title, model.display(part.received)] + (shares.map { [percent($0[index])] } ?? [])
                }
            ) {
                Chart {
                    ForEach(parts, id: \.nature) { part in
                        BarMark(
                            x: .value(L("Recebido"), part.received.minor), y: .value(L("Natureza"), part.nature.title)
                        )
                        .foregroundStyle(.tint)
                        .accessibilityLabel(part.nature.title)
                        .accessibilityValue(model.spoken(part.received))
                    }
                    RuleMark(x: .value(L("Zero"), 0)).foregroundStyle(.secondary)
                }
                .chartXAxis { amountAxis(model, position: .bottom) }
                .frame(height: min(height, CGFloat(parts.count) * 44 + 30))
                .accessibilityLabel(L("Gráfico da composição das receitas por natureza"))
            }
        }
    }

    private func percent(_ hundredths: Int) -> String {
        model.isPrivate
            ? "•••"
            : (Decimal(hundredths) / 100).formatted(.number.precision(.fractionLength(0...1)).locale(model.locale))
                + "%"
    }

    private func summary(_ parts: [NaturePart], shares: [Int]?) -> String {
        guard let first = parts.first else { return "" }
        var text = L("Maior parte: {1}, com {2}", first.nature.title, model.display(first.received))
        text += shares.map { L(", {1} do total.", percent($0[0])) } ?? "."
        if shares == nil {
            text +=
                L(
                    " Há estorno maior que a receita em alguma natureza, então não há percentual: as barras saem do zero."
                )
        }
        if parts.contains(where: { !$0.received.isComplete }) { text += L(" Há valores em outra moeda fora da soma.") }
        return text
    }
}

extension Array {
    fileprivate subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
