import Foundation
import ShizumiLocalization

/// A calendar day with no time and no time zone, stored as `yyyy-MM-dd`.
/// Deadlines and planned dates are days: "due on the 5th" must not shift when the time zone changes.
public struct Day: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    public let iso: String

    public init?(iso: String) {
        let parts = iso.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, iso.count == 10 else { return nil }
        let components = DateComponents(year: parts[0], month: parts[1], day: parts[2])
        guard components.isValidDate(in: Calendar(identifier: .gregorian)) else { return nil }
        self.iso = iso
    }

    public init(_ date: Date, in calendar: Calendar) {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        iso = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Midnight of this day in the calendar's time zone.
    public func date(in calendar: Calendar) -> Date {
        let parts = iso.split(separator: "-").compactMap { Int($0) }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) ?? .distantPast
    }

    public func adding(days: Int, in calendar: Calendar) -> Day {
        Day(calendar.date(byAdding: .day, value: days, to: date(in: calendar)) ?? date(in: calendar), in: calendar)
    }

    /// Last day of the week that contains this day, following the calendar's first weekday.
    public func endOfWeek(in calendar: Calendar) -> Day {
        guard let week = calendar.dateInterval(of: .weekOfYear, for: date(in: calendar)) else { return self }
        return Day(week.end.addingTimeInterval(-1), in: calendar)
    }

    public static func < (lhs: Day, rhs: Day) -> Bool { lhs.iso < rhs.iso }

    public var description: String { iso }

    public init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let day = Day(iso: text) else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: L("invalid day {1}", text)))
        }
        self = day
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(iso)
    }
}
