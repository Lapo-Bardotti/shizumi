import Foundation

/// ISO 4217 code of a currency. Every contract, payment and position records its own.
public struct Currency: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue.uppercased() }

    public static let brl = Currency(rawValue: "BRL")

    public var description: String { rawValue }

    /// How many digits the smallest unit has: 2 for centavos, 0 for yen, 3 for the dinars.
    public var minorDigits: Int {
        switch rawValue {
        case "JPY", "KRW", "CLP", "PYG", "VND", "ISK", "UGX", "XAF", "XOF": 0
        case "BHD", "KWD", "OMR", "TND", "JOD": 3
        default: 2
        }
    }
}

/// An amount in whole minor units (centavos for BRL). No binary floating point anywhere.
public struct Money: Hashable, Codable, Sendable {
    public var minor: Int
    public var currency: Currency

    public init(minor: Int, currency: Currency = .brl) {
        self.minor = minor
        self.currency = currency
    }

    /// The amount as a base-ten number, for formatting only.
    public var decimal: Decimal {
        Decimal(sign: minor < 0 ? .minus : .plus, exponent: -currency.minorDigits, significand: Decimal(abs(minor)))
    }

    /// "R$ 1.234,56" in pt-BR. The locale decides separators and symbol placement.
    public func formatted(locale: Locale) -> String {
        decimal.formatted(.currency(code: currency.rawValue).locale(locale))
    }

    /// "1234.56": digits and a dot, the same in every locale. Used in exported files.
    public var plain: String {
        let digits = currency.minorDigits
        let text = String(abs(minor))
        let padded = String(repeating: "0", count: max(0, digits + 1 - text.count)) + text
        let whole = padded.dropLast(digits)
        let sign = minor < 0 ? "-" : ""
        return digits == 0 ? "\(sign)\(whole)" : "\(sign)\(whole).\(padded.suffix(digits))"
    }

    /// Reads what a person typed ("1.500", "2333,33", "R$ 10.000,00") without going through a float.
    /// More decimal digits than the currency has is refused rather than rounded.
    public static func parse(_ text: String, currency: Currency = .brl, locale: Locale) -> Money? {
        let separator = Character(locale.decimalSeparator ?? ",")
        let kept = text.filter { $0.isNumber || $0 == separator || $0 == "-" }
        guard kept.contains(where: \.isNumber), !kept.dropFirst().contains("-") else { return nil }
        let negative = kept.hasPrefix("-")
        let parts = kept.drop { $0 == "-" }.split(separator: separator, omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        let digits = currency.minorDigits
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        guard fraction.count <= digits else { return nil }
        let whole = parts.first.map(String.init) ?? ""
        guard
            let value = Int(
                (whole.isEmpty ? "0" : whole) + fraction + String(repeating: "0", count: digits - fraction.count))
        else { return nil }
        return Money(minor: negative ? -value : value, currency: currency)
    }
}

/// A sum in the workspace's base currency. Amounts in another currency are kept apart: without a recorded
/// rate they are never added in, and the total says it is incomplete instead of counting them as zero.
public struct Aggregate: Equatable, Sendable {
    public var base: Currency
    public var minor = 0
    public var unconverted: [Currency: Int] = [:]

    public init(base: Currency, minor: Int = 0) {
        self.base = base
        self.minor = minor
    }

    public var isComplete: Bool { unconverted.isEmpty }
    public var money: Money { Money(minor: minor, currency: base) }

    public mutating func add(_ amount: Int, _ currency: Currency) {
        if currency == base { minor += amount } else { unconverted[currency, default: 0] += amount }
    }

    public mutating func add(_ other: Aggregate) {
        minor += other.minor
        for (currency, amount) in other.unconverted { unconverted[currency, default: 0] += amount }
    }

    public func minus(_ other: Aggregate) -> Aggregate {
        var result = self
        result.minor -= other.minor
        for (currency, amount) in other.unconverted { result.unconverted[currency, default: 0] -= amount }
        return result
    }
}

/// A day range with both ends inclusive, and the month arithmetic billing dates need.
extension Day {
    public var year: Int { Int(iso.prefix(4)) ?? 0 }
    public var month: Int { Int(iso.dropFirst(5).prefix(2)) ?? 0 }
    public var dayOfMonth: Int { Int(iso.suffix(2)) ?? 0 }

    /// Months since year zero, so months can be added and compared as integers.
    public var monthIndex: Int { year * 12 + month - 1 }

    /// The day in the given month, clamped to the month's length: the 31st becomes the 28th in February
    /// and is the 31st again in March, because the original day is kept as the anchor.
    public static func civil(monthIndex: Int, day: Int) -> Day {
        let (year, month) = (monthIndex / 12, monthIndex % 12 + 1)
        let calendar = Calendar.gregorianUTC
        let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)) ?? .distantPast
        let length = calendar.range(of: .day, in: .month, for: first)?.count ?? 28
        return Day(iso: String(format: "%04d-%02d-%02d", year, month, min(max(day, 1), length)))
            ?? Day(first, in: calendar)
    }

    public var startOfMonth: Day { .civil(monthIndex: monthIndex, day: 1) }
    public var endOfMonth: Day { .civil(monthIndex: monthIndex, day: 31) }

    /// Civil days are added without a time zone: a due date does not move with the clock.
    public func addingCivil(days: Int) -> Day { adding(days: days, in: .gregorianUTC) }

    /// Days since 1970-01-01, from the civil date alone: no calendar and no time zone, so it is cheap
    /// enough to run on every record of a large ledger.
    public var civilNumber: Int {
        let month = self.month
        let year = month <= 2 ? self.year - 1 : self.year
        let era = (year >= 0 ? year : year - 399) / 400
        let yearOfEra = year - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + dayOfMonth - 1
        return era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
    }

    /// The day `civilNumber` days after 1970-01-01.
    public init(civilNumber: Int) {
        let shifted = civilNumber + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let shiftedMonth = (5 * dayOfYear + 2) / 153
        let month = shiftedMonth < 10 ? shiftedMonth + 3 : shiftedMonth - 9
        let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        self = .civil(monthIndex: year * 12 + month - 1, day: dayOfYear - (153 * shiftedMonth + 2) / 5 + 1)
    }

    /// Whole days from this day to `other`, negative when `other` is earlier.
    public func distance(to other: Day) -> Int {
        let calendar = Calendar.gregorianUTC
        return calendar.dateComponents([.day], from: date(in: calendar), to: other.date(in: calendar)).day ?? 0
    }
}
