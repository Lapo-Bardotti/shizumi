import Foundation

/// Something the person owns or owes. Balances are typed in; no expense tracking is needed.
public struct NetWorthItem: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<NetWorthItem>

    public enum Kind: String, Codable, Sendable { case asset, liability }

    public enum Category: String, Codable, Sendable, CaseIterable {
        case bankAccount, reserve, investment, cash, otherAsset
        case creditCard, loan, financing, otherLiability

        public var kind: Kind {
            switch self {
            case .bankAccount, .reserve, .investment, .cash, .otherAsset: .asset
            case .creditCard, .loan, .financing, .otherLiability: .liability
            }
        }
    }

    public var id: ID
    public var workspaceId: Workspace.ID
    public var name: String
    public var category: Category
    public var currency: Currency
    /// Set when this item's balance is already inside another item's consolidated balance.
    /// It is then shown but not added again.
    public var includedInId: ID?
    public var archivedAt: Date?
    public var createdAt: Date

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, name: String, category: Category, currency: Currency = .brl,
        includedInId: ID? = nil, archivedAt: Date? = nil, createdAt: Date
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.name = name
        self.category = category
        self.currency = currency
        self.includedInId = includedInId
        self.archivedAt = archivedAt
        self.createdAt = createdAt
    }

    public var kind: Kind { category.kind }
}

/// Balances on one date. A correction is a new version of the same date; the old one is kept.
public struct NetWorthSnapshot: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<NetWorthSnapshot>

    public enum Coverage: String, Codable, Sendable { case complete, partial }

    public struct Line: Equatable, Codable, Sendable {
        public var itemId: NetWorthItem.ID
        /// A debt is the amount owed, as a positive number.
        public var balanceMinor: Int
        public var isEstimate: Bool

        public init(itemId: NetWorthItem.ID, balanceMinor: Int, isEstimate: Bool = false) {
            self.itemId = itemId
            self.balanceMinor = balanceMinor
            self.isEstimate = isEstimate
        }
    }

    public var id: ID
    public var workspaceId: Workspace.ID
    public var day: Day
    public var versionNumber: Int
    public var isCurrent: Bool
    /// What the person said about the position: everything is here, or part is missing.
    public var coverage: Coverage
    /// The person confirmed there are no debts, so their absence is information and not a gap.
    public var confirmsNoLiabilities: Bool
    public var note: String
    public var lines: [Line]
    public var createdAt: Date

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, day: Day, versionNumber: Int = 1, isCurrent: Bool = true,
        coverage: Coverage = .complete, confirmsNoLiabilities: Bool = false, note: String = "", lines: [Line],
        createdAt: Date
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.day = day
        self.versionNumber = versionNumber
        self.isCurrent = isCurrent
        self.coverage = coverage
        self.confirmsNoLiabilities = confirmsNoLiabilities
        self.note = note
        self.lines = lines
        self.createdAt = createdAt
    }
}

/// Assets less debts on a date, with everything that makes the number incomplete said next to it.
public struct NetWorthPosition: Equatable, Sendable {
    /// The real date of the balances, even when shown under a later month.
    public var day: Day
    public var assets: Aggregate
    public var liabilities: Aggregate
    public var isPartial: Bool
    /// No debt was entered and their absence was not confirmed.
    public var lacksLiabilities: Bool
    /// Active items the position has no balance for. They are missing, not zero.
    public var missingItemIDs: [NetWorthItem.ID]
    public var hasEstimates: Bool

    public var net: Aggregate { assets.minus(liabilities) }

    /// False whenever the net figure leaves something out.
    public var isComplete: Bool {
        !isPartial && !lacksLiabilities && missingItemIDs.isEmpty && assets.isComplete && liabilities.isComplete
    }
}

/// A month on the evolution chart. Months with no position before the first one are not invented.
public struct MonthlyNetWorth: Equatable, Sendable {
    /// First day of the month.
    public var month: Day
    public var position: NetWorthPosition?
    /// The position comes from an earlier month and is shown as the last known value.
    public var isCarried: Bool
}

public enum NetWorthEngine {
    /// The position of one snapshot. Each asset and debt counts once: an item inside another is skipped.
    public static func position(
        of snapshot: NetWorthSnapshot, items: [NetWorthItem], base: Currency, rates: RateBook = RateBook()
    ) -> NetWorthPosition {
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        var assets = Aggregate(base: base)
        var liabilities = Aggregate(base: base)
        var hasLiabilityLine = false
        for line in snapshot.lines {
            guard let item = byID[line.itemId] else { continue }
            if item.kind == .liability { hasLiabilityLine = true }
            guard item.includedInId == nil else { continue }
            let rate = rates.rate(.position, ExchangeRate.positionKey(item.id, on: snapshot.day))
            if item.kind == .asset {
                assets.add(line.balanceMinor, item.currency, rate: rate)
            } else {
                liabilities.add(line.balanceMinor, item.currency, rate: rate)
            }
        }
        let present = Set(snapshot.lines.map(\.itemId))
        let missing = items.filter { item in
            // An item created or archived around the date is judged by the date, not by today.
            item.includedInId == nil && !present.contains(item.id) && item.archivedAt == nil
                && Day(item.createdAt, in: .gregorianUTC) <= snapshot.day
        }
        return NetWorthPosition(
            day: snapshot.day, assets: assets, liabilities: liabilities, isPartial: snapshot.coverage == .partial,
            lacksLiabilities: !hasLiabilityLine && !snapshot.confirmsNoLiabilities,
            missingItemIDs: missing.map(\.id), hasEstimates: snapshot.lines.contains(where: \.isEstimate))
    }

    /// One entry per month from `first` to `last`: the last position on or before the month's end, with its
    /// real date. Snapshots are never added together.
    public static func monthly(
        snapshots: [NetWorthSnapshot], items: [NetWorthItem], base: Currency, from first: Day, through last: Day,
        rates: RateBook = RateBook()
    ) -> [MonthlyNetWorth] {
        let current = snapshots.filter(\.isCurrent).sorted { $0.day < $1.day }
        return (first.monthIndex...max(first.monthIndex, last.monthIndex)).map { index in
            let end = Day.civil(monthIndex: index, day: 31)
            let month = Day.civil(monthIndex: index, day: 1)
            guard let snapshot = current.last(where: { $0.day <= end }) else {
                return MonthlyNetWorth(month: month, position: nil, isCarried: false)
            }
            return MonthlyNetWorth(
                month: month, position: position(of: snapshot, items: items, base: base, rates: rates),
                isCarried: snapshot.day < month)
        }
    }
}

/// How a figure moved between two moments. The percentage is undefined when the base is zero or incomplete.
public struct FinanceChange: Equatable, Sendable {
    public var absoluteMinor: Int
    /// Hundredths of a percent; nil when it cannot be computed, in which case "novo" or the absolute is shown.
    public var percentHundredths: Int?

    public init(current: Int, previous: Int?) {
        absoluteMinor = current - (previous ?? 0)
        if let previous, previous > 0 {
            let scaled = (current - previous) * 10_000
            // Rounded half away from zero.
            percentHundredths = (2 * abs(scaled) + previous) / (2 * previous) * (scaled < 0 ? -1 : 1)
        } else {
            percentHundredths = nil
        }
    }
}
