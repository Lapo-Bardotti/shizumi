import Foundation

/// A what-if over the expected income, with every assumption stated (a forecast with
/// explicit scenarios). It is a simulation: nothing is written and no record changes.
public struct FinanceScenario: Equatable, Sendable {
    /// Every open charge and future occurrence arrives this many days late.
    public var delayDays = 0
    /// Share of what is expected that arrives at all, 0 to 100.
    public var collectedPercent = 100
    /// Sources assumed lost: nothing more from them.
    public var lostSourceIDs: Set<FinancialSource.ID> = []
    /// Income added each month, in the base currency; negative for a cut.
    public var extraMonthlyMinor = 0

    public init() {}

    public var isNeutral: Bool { self == FinanceScenario() }
}

/// One month of the comparison: what the records expect and what the scenario expects.
public struct ScenarioMonth: Equatable, Sendable {
    /// First day of the month.
    public var month: Day
    public var expected: Aggregate
    public var scenario: Aggregate
}

public enum ScenarioForecast {
    /// The next `months` months, the current one from today. Overdue charges are left out of both
    /// columns, as in the forecast indicator: when they arrive is not known.
    public static func months(
        _ ledger: FinanceLedger, balances: LedgerBalances, today: Day, months: Int, scenario: FinanceScenario
    ) -> [ScenarioMonth] {
        let count = max(months, 1)
        let end = Day.civil(monthIndex: today.monthIndex + count - 1, day: 31)
        let base = ledger.baseCurrency
        var expected: [Int: Aggregate] = [:]
        var simulated: [Int: Aggregate] = [:]
        func add(_ amount: Int, _ currency: Currency, due: Day, source: FinancialSource.ID) {
            expected[due.monthIndex, default: Aggregate(base: base)].add(amount, currency)
            guard !scenario.lostSourceIDs.contains(source) else { return }
            let moved = due.addingCivil(days: max(scenario.delayDays, 0))
            guard moved <= end else { return }
            simulated[moved.monthIndex, default: Aggregate(base: base)].add(amount, currency)
        }
        var written: Set<String> = []
        for receivable in ledger.receivables {
            if let rule = receivable.recurrenceId, let key = receivable.occurrenceKey {
                written.insert("\(rule)|\(key)")
            }
            let balance = balances.balance(of: receivable)
            guard receivable.canceledAt == nil, balance > 0, receivable.dueDay >= today, receivable.dueDay <= end
            else { continue }
            add(balance, receivable.currency, due: receivable.dueDay, source: receivable.sourceId)
        }
        for rule in ledger.rules {
            for occurrence in RecurrenceEngine.occurrences(of: rule, through: end)
            where occurrence.dueDay >= today && !written.contains("\(rule.id)|\(occurrence.key)") {
                add(occurrence.amountMinor, rule.currency, due: occurrence.dueDay, source: rule.sourceId)
            }
        }
        let percent = min(max(scenario.collectedPercent, 0), 100)
        return (0..<count).map { offset in
            let index = today.monthIndex + offset
            var result = simulated[index] ?? Aggregate(base: base)
            result.minor = scaled(result.minor, percent) + scenario.extraMonthlyMinor
            result.unconverted = result.unconverted.mapValues { scaled($0, percent) }
            return ScenarioMonth(
                month: .civil(monthIndex: index, day: 1), expected: expected[index] ?? Aggregate(base: base),
                scenario: result)
        }
    }

    /// `percent` of an amount in minor units, half up, without a float.
    static func scaled(_ minor: Int, _ percent: Int) -> Int {
        let product = minor * percent
        return product >= 0 ? (product + 50) / 100 : -((-product + 50) / 100)
    }
}
