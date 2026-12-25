import Foundation

/// Money that left or moved without being income: an expense, a transfer between the person's own
/// accounts, or a contribution to an investment. Kept in its own table, so no income
/// indicator can count it.
public struct Movement: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<Movement>

    public enum Kind: String, Codable, Sendable, CaseIterable {
        case expense
        /// Between accounts of the same person: neither income nor expense.
        case ownTransfer
        /// Money put into an investment: not a return and not an expense.
        case contribution
    }

    public var id: ID
    public var workspaceId: Workspace.ID
    public var kind: Kind
    public var day: Day
    /// Always positive; the kind says which way it went.
    public var amountMinor: Int
    public var currency: Currency
    public var label: String
    /// Free text, optional. Categorising spending is never required.
    public var category: String
    public var account: String
    public var note: String
    public var version: Int
    public var createdAt: Date

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, kind: Kind, day: Day, amountMinor: Int, currency: Currency = .brl,
        label: String, category: String = "", account: String = "", note: String = "", version: Int = 1,
        createdAt: Date
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.kind = kind
        self.day = day
        self.amountMinor = amountMinor
        self.currency = currency
        self.label = label
        self.category = category
        self.account = account
        self.note = note
        self.version = version
        self.createdAt = createdAt
    }
}

/// What the records say about the change of net worth between two positions. Income received
/// and expenses paid after the earlier date, up to the later one, explain part of it. Own transfers and
/// contributions move money between own accounts and explain nothing. The rest is what no record covers
/// (valuation, spending not entered) and is shown as such, never estimated.
public struct NetWorthExplanation: Equatable, Sendable {
    public var from: Day
    public var change: Aggregate
    public var received: Aggregate
    public var expenses: Aggregate
    /// The change less income plus expenses. Nil when any figure leaves something out.
    public var unexplainedMinor: Int?

    public init(
        from earlier: NetWorthPosition, to later: NetWorthPosition, ledger: FinanceLedger, balances: LedgerBalances
    ) {
        let span = PlannedSpan(start: earlier.day.addingCivil(days: 1), end: later.day)
        let rates = RateBook(ledger.rates)
        from = earlier.day
        change = later.net.minus(earlier.net)
        received = FinanceMetrics.received(ledger, balances: balances, in: span).total
        expenses = MovementTotals(ledger.movements, in: span, base: ledger.baseCurrency, rates: rates).expenses
        let complete =
            earlier.isComplete && later.isComplete && received.isComplete && expenses.isComplete
            && earlier.day < later.day
        unexplainedMinor = complete ? change.minor - received.minor + expenses.minor : nil
    }
}

/// What left in a period, by kind. Transfers and contributions are shown apart from expenses.
public struct MovementTotals: Equatable, Sendable {
    public var expenses: Aggregate
    public var transfers: Aggregate
    public var contributions: Aggregate

    public init(_ movements: [Movement], in span: PlannedSpan?, base: Currency, rates: RateBook = RateBook()) {
        expenses = Aggregate(base: base)
        transfers = Aggregate(base: base)
        contributions = Aggregate(base: base)
        for movement in movements where span.map({ $0.contains(movement.day) }) ?? true {
            let rate = rates.rate(.movement, movement.id.description)
            switch movement.kind {
            case .expense: expenses.add(movement.amountMinor, movement.currency, rate: rate)
            case .ownTransfer: transfers.add(movement.amountMinor, movement.currency, rate: rate)
            case .contribution: contributions.add(movement.amountMinor, movement.currency, rate: rate)
            }
        }
    }
}
