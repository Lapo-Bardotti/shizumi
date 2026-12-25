import Foundation

/// A figure with the records that make it up, so every number can be opened into its detail.
public struct ReceivedTotal: Equatable, Sendable {
    /// Payments in the period less refunds in the period.
    public var total: Aggregate
    /// The part of `total` that settles no charge. It is counted once, here and inside the total.
    public var unallocated: Aggregate
    public var refunds: Aggregate
    public var paymentIDs: [Payment.ID]
    public var refundIDs: [Refund.ID]
}

public struct ReceivableTotal: Equatable, Sendable {
    public var overdue: Aggregate
    public var upcoming: Aggregate
    public var receivableIDs: [Receivable.ID]

    public var total: Aggregate {
        var sum = overdue
        sum.add(upcoming)
        return sum
    }
}

public struct RecurringTotal: Equatable, Sendable {
    public var total: Aggregate
    public var ruleIDs: [RecurrenceRule.ID]
    /// Active rules left out because their cadence has no monthly convention.
    public var excludedRuleIDs: [RecurrenceRule.ID]
}

/// Expected money: never a promise of future cash.
public struct Forecast: Equatable, Sendable {
    /// Open balances of charges due in the period, today included.
    public var scheduled: Aggregate
    /// Occurrences of recurrences not yet written as charges, each counted once.
    public var projected: Aggregate
    /// Open balances already late, kept in their own group.
    public var overdue: Aggregate
}

/// One bucket (week, month or year) of the income trend. Before the first record there is no value, which
/// is not the same as zero.
public struct TrendPoint: Equatable, Sendable {
    /// First day of the bucket.
    public var start: Day
    public var received: Aggregate?
}

/// How received income is grouped on a chart.
public enum FinanceGranularity: String, Codable, Sendable, CaseIterable {
    case week, month, year

    /// The bucket a day falls in; consecutive buckets have consecutive keys. `weekStart` follows
    /// `Calendar.firstWeekday`: 1 is Sunday, 2 is Monday.
    public func key(of day: Day, weekStart: Int = 1) -> Int {
        switch self {
        case .week: Self.floorDivide(day.civilNumber - Self.weekReference(weekStart), 7)
        case .month: day.monthIndex
        case .year: day.year
        }
    }

    public func start(of key: Int, weekStart: Int = 1) -> Day {
        switch self {
        case .week: Day(civilNumber: Self.weekReference(weekStart) + key * 7)
        case .month: .civil(monthIndex: key, day: 1)
        case .year: .civil(monthIndex: key * 12, day: 1)
        }
    }

    /// A day that starts a week: 1970-01-04 was a Sunday.
    private static func weekReference(_ weekStart: Int) -> Int { 3 + (min(max(weekStart, 1), 7) - 1) }

    private static func floorDivide(_ value: Int, _ divisor: Int) -> Int {
        value >= 0 ? value / divisor : -((-value + divisor - 1) / divisor)
    }
}

/// One source's income in one bucket. A nil source is "Outros": every source past the largest few.
public struct SourceSlice: Equatable, Sendable {
    public var start: Day
    public var sourceID: FinancialSource.ID?
    public var received: Aggregate
}

/// Contracted MRR against what recurring services actually paid, per month. Two series, never stacked.
public struct RecurringPoint: Equatable, Sendable {
    public var month: Day
    /// MRR at the end of the month, or today for the current one. Nil before the first record.
    public var mrr: Aggregate?
    /// Payments of recurring services that arrived in the month. Nil before the first record.
    public var received: Aggregate?
}

/// What a month expects, with what already arrived kept apart from what is only expected.
public struct ExpectedPoint: Equatable, Sendable {
    public var month: Day
    /// Received in the month. Only the current month can have any.
    public var received: Aggregate
    /// Open balances of charges due in the month, from today on.
    public var scheduled: Aggregate
    /// Occurrences of recurrences not yet written as charges, each counted once.
    public var projected: Aggregate
}

/// The part of the period's income that came from one nature.
public struct NaturePart: Equatable, Sendable {
    public var nature: RevenueNature
    public var received: Aggregate
}

/// The definitions of the indicators, computed only from the ledger. Nothing here estimates or interpolates.
public enum FinanceMetrics {
    /// Cash basis: revenue payments by the day they arrived, less refunds by the day they were made.
    /// Own transfers and loans are not income. With a project in the filter, only what was allocated to
    /// that project's charges counts.
    public static func received(
        _ ledger: FinanceLedger, balances: LedgerBalances, in span: PlannedSpan?, scope: FinanceFilter = FinanceFilter()
    ) -> ReceivedTotal {
        total(of: cash(ledger, balances: balances, scope: scope).filter { span?.contains($0.day) ?? true }, in: ledger)
    }

    /// One movement of cash: a payment coming in, or a refund going out as a negative amount.
    private struct CashEntry {
        var day: Day
        var sourceId: FinancialSource.ID
        var currency: Currency
        var amountMinor: Int
        /// The part of the amount that settles no charge.
        var unallocatedMinor: Int
        var paymentId: Payment.ID?
        var refundId: Refund.ID?
        /// The rate recorded for the payment; a refund goes back at the same rate.
        var rate: ExchangeRate?
    }

    /// Every movement that passes the scope, in one pass over the ledger. The period is applied by the
    /// caller, so a trend and a breakdown by source do not walk the ledger once per month or per source.
    private static func cash(_ ledger: FinanceLedger, balances: LedgerBalances, scope: FinanceFilter) -> [CashEntry] {
        let sources = Dictionary(uniqueKeysWithValues: ledger.sources.map { ($0.id, $0) })
        let byProject = !scope.projectIDs.isEmpty
        var inProject: Set<Receivable.ID> = []
        var allocations: [Payment.ID: Int] = [:]
        if byProject {
            let agreements = Dictionary(uniqueKeysWithValues: ledger.agreements.map { ($0.id, $0.projectId) })
            let rules = Dictionary(uniqueKeysWithValues: ledger.rules.map { ($0.id, $0.projectId) })
            for receivable in ledger.receivables {
                let project =
                    receivable.agreementId.flatMap { agreements[$0] ?? nil }
                    ?? receivable.recurrenceId.flatMap { rules[$0] ?? nil }
                if project.map(scope.projectIDs.contains) == true { inProject.insert(receivable.id) }
            }
            for allocation in ledger.allocations where inProject.contains(allocation.receivableId) {
                allocations[allocation.paymentId, default: 0] += allocation.amountMinor
            }
        }
        let book = RateBook(ledger.rates)
        var entries: [CashEntry] = []
        var revenue: [Payment.ID: Payment] = [:]
        for payment in ledger.payments where payment.kind == .revenue && scope.accepts(sources[payment.sourceId]) {
            if !ledger.refunds.isEmpty { revenue[payment.id] = payment }
            let amount = byProject ? allocations[payment.id, default: 0] : payment.amountMinor
            guard amount != 0 else { continue }
            entries.append(
                CashEntry(
                    day: payment.receivedDay, sourceId: payment.sourceId, currency: payment.currency,
                    amountMinor: amount,
                    // Credit refunded later is taken out by the refund itself, on the refund's date.
                    unallocatedMinor: byProject
                        ? 0 : payment.amountMinor - balances.allocatedByPayment[payment.id, default: 0],
                    paymentId: payment.id, rate: book.rate(.payment, payment.id.description)))
        }
        for refund in ledger.refunds {
            guard let payment = revenue[refund.paymentId] else { continue }
            if byProject, refund.receivableId.map(inProject.contains) != true { continue }
            entries.append(
                CashEntry(
                    day: refund.day, sourceId: payment.sourceId, currency: payment.currency,
                    amountMinor: -refund.amountMinor,
                    unallocatedMinor: refund.receivableId == nil ? -refund.amountMinor : 0, refundId: refund.id,
                    rate: book.rate(.payment, payment.id.description)))
        }
        return entries
    }

    private static func total(of entries: [CashEntry], in ledger: FinanceLedger) -> ReceivedTotal {
        var result = ReceivedTotal(
            total: Aggregate(base: ledger.baseCurrency), unallocated: Aggregate(base: ledger.baseCurrency),
            refunds: Aggregate(base: ledger.baseCurrency), paymentIDs: [], refundIDs: [])
        for entry in entries {
            result.total.add(entry.amountMinor, entry.currency, rate: entry.rate)
            result.unallocated.add(entry.unallocatedMinor, entry.currency, rate: entry.rate)
            if let id = entry.paymentId { result.paymentIDs.append(id) }
            if let id = entry.refundId {
                result.refunds.add(-entry.amountMinor, entry.currency, rate: entry.rate)
                result.refundIDs.append(id)
            }
        }
        return result
    }

    /// Open balances of charges that are not canceled, split by whether the due date has passed.
    public static func receivable(
        _ ledger: FinanceLedger, balances: LedgerBalances, today: Day, scope: FinanceFilter = FinanceFilter()
    ) -> ReceivableTotal {
        var scope = scope
        scope.period = .all
        scope.phases = [.scheduled, .dueToday, .overdue]
        var overdue = Aggregate(base: ledger.baseCurrency)
        var upcoming = Aggregate(base: ledger.baseCurrency)
        let rows = ledger.rows(scope, balances: balances, today: today)
        for row in rows {
            if row.status.phase == .overdue {
                overdue.add(row.balanceMinor, row.receivable.currency)
            } else {
                upcoming.add(row.balanceMinor, row.receivable.currency)
            }
        }
        return ReceivableTotal(overdue: overdue, upcoming: upcoming, receivableIDs: rows.map(\.id))
    }

    /// The total in force of each active contract, once. Not cash and not net worth.
    public static func contracted(_ ledger: FinanceLedger, projectID: Project.ID? = nil) -> Aggregate {
        var total = Aggregate(base: ledger.baseCurrency)
        for agreement in ledger.agreements where agreement.status == .active {
            if let projectID, agreement.projectId != projectID { continue }
            total.add(agreement.totalMinor, agreement.currency)
        }
        return total
    }

    /// Contracted MRR on `day`: recurring services only, normalized per month, with the price, pauses and
    /// end that were in force that day. It is neither money received nor a guarantee, and late payments
    /// do not lower it.
    public static func mrr(_ ledger: FinanceLedger, on day: Day) -> RecurringTotal {
        recurring(ledger, on: day) { $0.nature == .recurringService }
    }

    /// MRR plus salaries and whatever else was explicitly marked as recurring income. Shown apart from MRR.
    public static func recurringIncome(_ ledger: FinanceLedger, on day: Day) -> RecurringTotal {
        recurring(ledger, on: day) {
            $0.nature == .recurringService || $0.nature == .salary || $0.countsAsRecurringIncome
        }
    }

    /// Payments that settled charges of recurring services, by the real date. It can differ from MRR.
    public static func recurringReceived(_ ledger: FinanceLedger, in span: PlannedSpan?) -> Aggregate {
        var total = Aggregate(base: ledger.baseCurrency)
        for entry in recurringCash(ledger) where span?.contains(entry.day) ?? true {
            total.add(entry.amountMinor, entry.currency, rate: entry.rate)
        }
        return total
    }

    /// Allocations to charges of recurring services and the refunds of those charges, as dated amounts.
    private static func recurringCash(_ ledger: FinanceLedger) -> [CashEntry] {
        let services = Set(ledger.rules.filter { $0.nature == .recurringService }.map(\.id))
        let recurring = Set(ledger.receivables.filter { $0.recurrenceId.map(services.contains) == true }.map(\.id))
        guard !recurring.isEmpty else { return [] }
        let payments = Dictionary(uniqueKeysWithValues: ledger.payments.map { ($0.id, $0) })
        let book = RateBook(ledger.rates)
        var entries: [CashEntry] = []
        for allocation in ledger.allocations where recurring.contains(allocation.receivableId) {
            guard let payment = payments[allocation.paymentId], payment.kind == .revenue else { continue }
            entries.append(
                CashEntry(
                    day: payment.receivedDay, sourceId: payment.sourceId, currency: payment.currency,
                    amountMinor: allocation.amountMinor, unallocatedMinor: 0,
                    rate: book.rate(.payment, payment.id.description)))
        }
        for refund in ledger.refunds {
            guard let receivable = refund.receivableId, recurring.contains(receivable),
                let payment = payments[refund.paymentId]
            else { continue }
            entries.append(
                CashEntry(
                    day: refund.day, sourceId: payment.sourceId, currency: payment.currency,
                    amountMinor: -refund.amountMinor, unallocatedMinor: 0,
                    rate: book.rate(.payment, payment.id.description)))
        }
        return entries
    }

    /// What is expected in `span`: open charges due in it, plus occurrences of recurrences that are not
    /// written yet. An occurrence already written is found by its key and not counted again.
    public static func forecast(
        _ ledger: FinanceLedger, balances: LedgerBalances, in span: PlannedSpan, today: Day
    ) -> Forecast {
        var scheduled = Aggregate(base: ledger.baseCurrency)
        var overdue = Aggregate(base: ledger.baseCurrency)
        var written: Set<String> = []
        for receivable in ledger.receivables {
            if let rule = receivable.recurrenceId, let key = receivable.occurrenceKey {
                written.insert("\(rule)|\(key)")
            }
            guard receivable.canceledAt == nil else { continue }
            let balance = balances.balance(of: receivable)
            guard balance > 0 else { continue }
            if receivable.dueDay < today {
                overdue.add(balance, receivable.currency)
            } else if span.contains(receivable.dueDay) {
                scheduled.add(balance, receivable.currency)
            }
        }
        var projected = Aggregate(base: ledger.baseCurrency)
        for rule in ledger.rules {
            for occurrence in RecurrenceEngine.occurrences(of: rule, through: span.end)
            where occurrence.dueDay >= max(span.start, today) && !written.contains("\(rule.id)|\(occurrence.key)") {
                projected.add(occurrence.amountMinor, rule.currency)
            }
        }
        return Forecast(scheduled: scheduled, projected: projected, overdue: overdue)
    }

    /// The earliest day any income record refers to. Before it there is no history, which is not zero.
    static func firstRecord(_ ledger: FinanceLedger) -> Day? {
        (ledger.payments.map(\.receivedDay) + ledger.receivables.map(\.dueDay)).min()
    }

    /// The buckets a chart shows, oldest first: the last `months` months, the weeks of those months, or the
    /// years since the first record, at most ten.
    static func keys(
        _ granularity: FinanceGranularity, months: Int, today: Day, first: Day?, weekStart: Int
    ) -> ClosedRange<Int> {
        let last = granularity.key(of: today, weekStart: weekStart)
        let window = Day.civil(monthIndex: today.monthIndex - max(months, 1) + 1, day: 1)
        switch granularity {
        case .week, .month: return granularity.key(of: window, weekStart: weekStart)...last
        case .year: return min(max(first?.year ?? last, last - 9), last)...last
        }
    }

    /// Received income per bucket, the current one included. A bucket with records before it and no payment
    /// is zero; a bucket before any record has no value.
    public static func trend(
        _ ledger: FinanceLedger, balances: LedgerBalances, months: Int, today: Day,
        scope: FinanceFilter = FinanceFilter(), granularity: FinanceGranularity = .month, weekStart: Int = 1
    ) -> [TrendPoint] {
        let first = firstRecord(ledger)
        let firstKey = first.map { granularity.key(of: $0, weekStart: weekStart) }
        var byKey: [Int: Aggregate] = [:]
        for entry in cash(ledger, balances: balances, scope: scope) {
            byKey[granularity.key(of: entry.day, weekStart: weekStart), default: Aggregate(base: ledger.baseCurrency)]
                .add(entry.amountMinor, entry.currency, rate: entry.rate)
        }
        return keys(granularity, months: months, today: today, first: first, weekStart: weekStart).map { key in
            let start = granularity.start(of: key, weekStart: weekStart)
            guard let firstKey, firstKey <= key else { return TrendPoint(start: start, received: nil) }
            return TrendPoint(start: start, received: byKey[key] ?? Aggregate(base: ledger.baseCurrency))
        }
    }

    /// The trend split by source, for stacked bars. The `top` sources with most income in the window keep
    /// their own colour; the rest are added up as one "Outros" (nil). `order` is the stacking order.
    public static func trendBySource(
        _ ledger: FinanceLedger, balances: LedgerBalances, months: Int, today: Day,
        scope: FinanceFilter = FinanceFilter(), granularity: FinanceGranularity = .month, weekStart: Int = 1,
        top: Int = 5
    ) -> (order: [FinancialSource.ID?], slices: [SourceSlice]) {
        let keys = keys(granularity, months: months, today: today, first: firstRecord(ledger), weekStart: weekStart)
        var cells: [Int: [FinancialSource.ID: Aggregate]] = [:]
        var totals: [FinancialSource.ID: Int] = [:]
        for entry in cash(ledger, balances: balances, scope: scope) {
            let key = granularity.key(of: entry.day, weekStart: weekStart)
            guard keys.contains(key) else { continue }
            cells[key, default: [:]][entry.sourceId, default: Aggregate(base: ledger.baseCurrency)].add(
                entry.amountMinor, entry.currency, rate: entry.rate)
        }
        for row in cells.values { for (source, value) in row { totals[source, default: 0] += value.minor } }
        let names = Dictionary(uniqueKeysWithValues: ledger.sources.map { ($0.id, $0.name) })
        let ranked = totals.keys.sorted {
            (totals[$1] ?? 0, names[$0] ?? "") < (totals[$0] ?? 0, names[$1] ?? "")
        }
        // A single leftover source keeps its name: "Outros" with one member says less than the name.
        let kept = Set(ranked.count > top + 1 ? Array(ranked.prefix(top)) : ranked)
        let order: [FinancialSource.ID?] = ranked.filter(kept.contains) + (kept.count < ranked.count ? [nil] : [])
        var slices: [SourceSlice] = []
        for key in keys {
            guard let row = cells[key] else { continue }
            var merged: [FinancialSource.ID?: Aggregate] = [:]
            for (source, value) in row {
                merged[kept.contains(source) ? source : nil, default: Aggregate(base: ledger.baseCurrency)].add(value)
            }
            let start = granularity.start(of: key, weekStart: weekStart)
            for id in order {
                if let value = merged[id] { slices.append(SourceSlice(start: start, sourceID: id, received: value)) }
            }
        }
        return (order, slices)
    }

    /// Contracted MRR at the end of each of the last `months` months against recurring income received in it.
    public static func recurringHistory(_ ledger: FinanceLedger, months: Int, today: Day) -> [RecurringPoint] {
        let first = (firstRecord(ledger).map { [$0] } ?? []) + ledger.rules.map(\.startDay)
        let firstMonth = first.min()?.monthIndex
        var received: [Int: Aggregate] = [:]
        for entry in recurringCash(ledger) {
            received[entry.day.monthIndex, default: Aggregate(base: ledger.baseCurrency)].add(
                entry.amountMinor, entry.currency, rate: entry.rate)
        }
        return (0..<max(months, 1)).reversed().map { back in
            let index = today.monthIndex - back
            let month = Day.civil(monthIndex: index, day: 1)
            guard let firstMonth, firstMonth <= index else { return RecurringPoint(month: month) }
            return RecurringPoint(
                month: month, mrr: mrr(ledger, on: min(month.endOfMonth, today)).total,
                received: received[index] ?? Aggregate(base: ledger.baseCurrency))
        }
    }

    /// The current month and the `months - 1` after it: what arrived, what is due and what recurrences will
    /// still write. Late balances are returned apart, never mixed into a month.
    public static func expected(
        _ ledger: FinanceLedger, balances: LedgerBalances, months: Int, today: Day
    ) -> (points: [ExpectedPoint], overdue: Aggregate) {
        let base = ledger.baseCurrency
        let range = today.monthIndex...(today.monthIndex + max(months, 1) - 1)
        var points = range.map {
            ExpectedPoint(
                month: .civil(monthIndex: $0, day: 1), received: Aggregate(base: base),
                scheduled: Aggregate(base: base),
                projected: Aggregate(base: base))
        }
        var overdue = Aggregate(base: base)
        var written: Set<String> = []
        for receivable in ledger.receivables {
            if let rule = receivable.recurrenceId, let key = receivable.occurrenceKey {
                written.insert("\(rule)|\(key)")
            }
            guard receivable.canceledAt == nil else { continue }
            let balance = balances.balance(of: receivable)
            guard balance > 0 else { continue }
            if receivable.dueDay < today {
                overdue.add(balance, receivable.currency)
            } else if range.contains(receivable.dueDay.monthIndex) {
                points[receivable.dueDay.monthIndex - range.lowerBound].scheduled.add(balance, receivable.currency)
            }
        }
        let end = Day.civil(monthIndex: range.upperBound, day: 31)
        for rule in ledger.rules {
            for occurrence in RecurrenceEngine.occurrences(of: rule, through: end)
            where occurrence.dueDay >= today && !written.contains("\(rule.id)|\(occurrence.key)") {
                points[occurrence.dueDay.monthIndex - range.lowerBound].projected.add(
                    occurrence.amountMinor, rule.currency)
            }
        }
        for entry in cash(ledger, balances: balances, scope: FinanceFilter()) where range.contains(entry.day.monthIndex)
        {
            points[entry.day.monthIndex - range.lowerBound].received.add(
                entry.amountMinor, entry.currency, rate: entry.rate)
        }
        return (points, overdue)
    }

    /// Received income in the period by nature, largest first. Natures with nothing are left out.
    public static func composition(
        _ ledger: FinanceLedger, balances: LedgerBalances, in span: PlannedSpan?, scope: FinanceFilter = FinanceFilter()
    ) -> [NaturePart] {
        let natures = Dictionary(uniqueKeysWithValues: ledger.sources.map { ($0.id, $0.nature) })
        var totals: [RevenueNature: Aggregate] = [:]
        for entry in cash(ledger, balances: balances, scope: scope) where span?.contains(entry.day) ?? true {
            totals[natures[entry.sourceId] ?? .other, default: Aggregate(base: ledger.baseCurrency)].add(
                entry.amountMinor, entry.currency, rate: entry.rate)
        }
        return RevenueNature.allCases.compactMap { nature in
            totals[nature].flatMap { $0.minor != 0 || !$0.isComplete ? NaturePart(nature: nature, received: $0) : nil }
        }
        .sorted { $0.received.minor > $1.received.minor }
    }

    /// Each part's share in hundredths of a percent, or nil when a share would mislead: a negative part
    /// (a refund larger than the income) or a total that is not positive.
    public static func shares(of parts: [NaturePart]) -> [Int]? {
        let total = parts.reduce(0) { $0 + $1.received.minor }
        guard total > 0, parts.allSatisfy({ $0.received.minor >= 0 }) else { return nil }
        return parts.map { ($0.received.minor * 10_000 + total / 2) / total }
    }

    /// Received income in the period per source, largest first. Sources with nothing in the period are left out.
    public static func bySource(
        _ ledger: FinanceLedger, balances: LedgerBalances, in span: PlannedSpan?
    ) -> [(source: FinancialSource, received: Aggregate)] {
        var totals: [FinancialSource.ID: Aggregate] = [:]
        for entry in cash(ledger, balances: balances, scope: FinanceFilter()) where span?.contains(entry.day) ?? true {
            totals[entry.sourceId, default: Aggregate(base: ledger.baseCurrency)].add(
                entry.amountMinor, entry.currency, rate: entry.rate)
        }
        return ledger.sources.compactMap { source -> (source: FinancialSource, received: Aggregate)? in
            guard let total = totals[source.id], total.minor != 0 || !total.unconverted.isEmpty else { return nil }
            return (source, total)
        }
        .sorted { ($1.received.minor, $0.source.name) < ($0.received.minor, $1.source.name) }
    }

    private static func recurring(
        _ ledger: FinanceLedger, on day: Day, where include: (RecurrenceRule) -> Bool
    ) -> RecurringTotal {
        var result = RecurringTotal(total: Aggregate(base: ledger.baseCurrency), ruleIDs: [], excludedRuleIDs: [])
        for rule in ledger.rules where include(rule) && rule.status(on: day) == .active {
            if let value = RecurrenceEngine.monthlyValue(of: rule, on: day) {
                result.total.add(value, rule.currency)
                result.ruleIDs.append(rule.id)
            } else {
                result.excludedRuleIDs.append(rule.id)
            }
        }
        return result
    }
}

/// What the overview shows and in which order. The person adjusts it; nobody has to build it from nothing.
public struct FinanceDashboard: Equatable, Codable, Sendable {
    public enum Indicator: String, Codable, Sendable, CaseIterable {
        case received, receivable, mrr, netWorth, contracted, recurringIncome, recurringReceived, forecast
    }

    /// The first four are on by default; the charts are added by the person.
    public enum Section: String, Codable, Sendable, CaseIterable {
        case indicators, trend, sources, upcoming, sourceTrend, recurring, expected, composition, netWorth

        public static let standard: Set<Section> = [.indicators, .trend, .sources, .upcoming]
    }

    public enum Size: String, Codable, Sendable, CaseIterable { case compact, regular, large }

    /// Accent of a section. Named system colours, so they follow dark mode and higher contrast.
    public enum Tint: String, Codable, Sendable, CaseIterable { case standard, blue, teal, green, indigo, orange, gray }

    /// Typeface of a section's title and figures.
    public enum Typeface: String, Codable, Sendable, CaseIterable { case standard, rounded, serif, monospaced }

    public struct SectionState: Equatable, Codable, Sendable {
        public var section: Section
        public var isVisible: Bool
        public var size: Size
        public var tint: Tint
        public var typeface: Typeface

        public init(
            section: Section, isVisible: Bool = true, size: Size = .regular, tint: Tint = .standard,
            typeface: Typeface = .standard
        ) {
            self.section = section
            self.isVisible = isVisible
            self.size = size
            self.tint = tint
            self.typeface = typeface
        }

        // Layouts saved before colours and fonts existed open with the defaults instead of being dropped.
        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            section = try container.decode(Section.self, forKey: .section)
            isVisible = try container.decode(Bool.self, forKey: .isVisible)
            size = try container.decode(Size.self, forKey: .size)
            tint = try container.decodeIfPresent(Tint.self, forKey: .tint) ?? .standard
            typeface = try container.decodeIfPresent(Typeface.self, forKey: .typeface) ?? .standard
        }
    }

    /// The indicators on the overview, in order. Four by default.
    public var indicators: [Indicator]
    public var sections: [SectionState]
    public var defaultPeriod: FinancePeriod
    public var trendMonths: Int
    public var trendGrouping: FinanceGranularity

    public init(
        indicators: [Indicator] = [.received, .receivable, .mrr, .netWorth],
        sections: [SectionState] = Section.allCases.map {
            SectionState(section: $0, isVisible: Section.standard.contains($0))
        },
        defaultPeriod: FinancePeriod = .thisMonth, trendMonths: Int = 6, trendGrouping: FinanceGranularity = .month
    ) {
        self.indicators = indicators
        self.sections = sections
        self.defaultPeriod = defaultPeriod
        self.trendMonths = trendMonths
        self.trendGrouping = trendGrouping
    }

    // A layout saved before the charts existed keeps the person's order and gets the new sections hidden at the end.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        indicators = try container.decode([Indicator].self, forKey: .indicators)
        sections = try container.decode([SectionState].self, forKey: .sections)
        defaultPeriod = try container.decode(FinancePeriod.self, forKey: .defaultPeriod)
        trendMonths = try container.decode(Int.self, forKey: .trendMonths)
        trendGrouping = try container.decodeIfPresent(FinanceGranularity.self, forKey: .trendGrouping) ?? .month
        let present = Set(sections.map(\.section))
        sections += Section.allCases.filter { !present.contains($0) }.map {
            SectionState(section: $0, isVisible: false)
        }
    }

    public static let standard = FinanceDashboard()
}

/// Choices of the finance module that belong to the workspace, not to one screen.
public struct FinancePreferences: Equatable, Codable, Sendable {
    /// Suggested as BRL; every record still keeps its own currency.
    public var baseCurrency: Currency = .brl
    public var dashboard = FinanceDashboard.standard
    public var reminders = FinanceReminderPreference()
    /// A financial summary on the Home is a separate choice and starts hidden.
    public var showsHomeSummary = false

    public init() {}
}
