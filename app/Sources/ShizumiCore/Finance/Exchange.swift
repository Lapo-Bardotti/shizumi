import Foundation

/// A rate the person recorded for one record in another currency: how many units of the base currency
/// one unit was worth, on which day and where the number came from. It stays with the record, so the
/// history is never recalculated with today's quote. Rates are only added; the latest one for a record
/// is used and the earlier ones remain as the trail.
public struct ExchangeRate: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<ExchangeRate>

    public enum Target: String, Codable, Sendable, CaseIterable {
        case payment, movement
        /// One item of a net worth position, keyed by item and date.
        case position
    }

    public var id: ID
    public var workspaceId: Workspace.ID
    public var target: Target
    public var targetKey: String
    public var currency: Currency
    public var base: Currency
    /// Base units per unit of `currency`, as a base-ten number with a dot: "5.4321".
    public var rate: String
    /// The day of the quote.
    public var day: Day
    /// Where the rate came from, in the person's words: "Banco Central, PTAX venda".
    public var origin: String
    /// The record's amount converted when the rate was saved, kept for the trail.
    public var convertedMinor: Int
    public var createdAt: Date

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, target: Target, targetKey: String, currency: Currency,
        base: Currency, rate: String, day: Day, origin: String, convertedMinor: Int, createdAt: Date
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.target = target
        self.targetKey = targetKey
        self.currency = currency
        self.base = base
        self.rate = rate
        self.day = day
        self.origin = origin
        self.convertedMinor = convertedMinor
        self.createdAt = createdAt
    }

    public static func positionKey(_ item: NetWorthItem.ID, on day: Day) -> String { "\(item)@\(day.iso)" }

    /// An amount in minor units of `currency` turned into minor units of `base`, rounded half away from
    /// zero. Decimal is base ten, so no binary float touches the money. Nil when the rate is unreadable.
    public func convert(_ minor: Int) -> Int? {
        Self.convert(minor, from: currency, to: base, rate: rate)
    }

    public static func convert(_ minor: Int, from currency: Currency, to base: Currency, rate: String) -> Int? {
        guard let factor = Decimal(string: rate, locale: Locale(identifier: "en_US_POSIX")), factor > 0 else {
            return nil
        }
        let scale = Decimal(sign: .plus, exponent: base.minorDigits - currency.minorDigits, significand: 1)
        var value = Decimal(minor) * factor * scale
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 0, .plain)
        return NSDecimalNumber(decimal: rounded).intValue
    }

    /// Reads a rate typed with the locale's decimal separator ("5,43") and writes it with a dot.
    /// Zero, negative and unreadable rates are refused.
    public static func normalize(_ text: String, locale: Locale) -> String? {
        let separator = Character(locale.decimalSeparator ?? ",")
        let kept = text.trimmingCharacters(in: .whitespaces).map { $0 == separator ? "." : $0 }
        let plain = String(kept)
        guard plain.allSatisfy({ $0.isNumber || $0 == "." }), plain.filter({ $0 == "." }).count <= 1,
            let value = Decimal(string: plain, locale: Locale(identifier: "en_US_POSIX")), value > 0
        else { return nil }
        return plain.hasPrefix(".") ? "0" + plain : plain
    }
}

/// The current rate of each record: the last one saved.
public struct RateBook: Equatable, Sendable {
    private var latest: [String: ExchangeRate] = [:]

    public init(_ rates: [ExchangeRate] = []) {
        for rate in rates.sorted(by: { $0.createdAt < $1.createdAt }) {
            latest["\(rate.target.rawValue)|\(rate.targetKey)"] = rate
        }
    }

    public func rate(_ target: ExchangeRate.Target, _ key: String) -> ExchangeRate? {
        latest["\(target.rawValue)|\(key)"]
    }
}

extension Aggregate {
    /// Adds an amount, converted with its recorded rate when it is in another currency. Without a rate
    /// for this base the amount stays apart and the total is incomplete.
    public mutating func add(_ amount: Int, _ currency: Currency, rate: ExchangeRate?) {
        if currency != base, let rate, rate.currency == currency, rate.base == base,
            let converted = rate.convert(amount)
        {
            minor += converted
        } else {
            add(amount, currency)
        }
    }
}
