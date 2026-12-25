import Foundation

/// How often a recurrence charges. Quarterly is every 3 months, yearly every 12.
public enum RecurrenceCadence: Equatable, Hashable, Codable, Sendable {
    case weeks(Int)
    case months(Int)
    case days(Int)

    public static let weekly = RecurrenceCadence.weeks(1)
    public static let monthly = RecurrenceCadence.months(1)
    public static let quarterly = RecurrenceCadence.months(3)
    public static let yearly = RecurrenceCadence.months(12)

    public var isValid: Bool {
        switch self {
        case .weeks(let n), .months(let n), .days(let n): n >= 1
        }
    }
}

/// A monthly fee or a salary: one calendar engine for both. The rule is versioned in time, so a
/// price change applies from a chosen date on and the past is never rewritten.
public struct RecurrenceRule: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<RecurrenceRule>

    public enum Status: String, Codable, Sendable { case scheduled, active, paused, ended }

    /// The amount charged from `effectiveFrom` on.
    public struct Revision: Equatable, Codable, Sendable {
        public var effectiveFrom: Day
        public var amountMinor: Int

        public init(effectiveFrom: Day, amountMinor: Int) {
            self.effectiveFrom = effectiveFrom
            self.amountMinor = amountMinor
        }
    }

    /// Days with no new charges, both ends inclusive. No end means paused until resumed.
    public struct Pause: Equatable, Codable, Sendable {
        public var from: Day
        public var until: Day?

        public init(from: Day, until: Day? = nil) {
            self.from = from
            self.until = until
        }

        public func contains(_ day: Day) -> Bool { from <= day && (until.map { day <= $0 } ?? true) }
    }

    public var id: ID
    public var workspaceId: Workspace.ID
    public var sourceId: FinancialSource.ID
    public var projectId: Project.ID?
    public var title: String
    /// Decides the metric: only recurring services are MRR; salaries are personal recurring income.
    public var nature: RevenueNature
    public var currency: Currency
    public var cadence: RecurrenceCadence
    /// Date of the first charge. Its day of the month is the anchor of every monthly date.
    public var startDay: Day
    /// Last day a charge can fall on.
    public var endDay: Day?
    /// Sorted by date; the first one starts on `startDay`.
    public var revisions: [Revision]
    public var pauses: [Pause]
    /// How far ahead charges are written to the database.
    public var horizonMonths: Int
    /// For natures other than salary and recurring service: count it in personal recurring income.
    public var countsAsRecurringIncome: Bool
    public var version: Int
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, sourceId: FinancialSource.ID, projectId: Project.ID? = nil,
        title: String, nature: RevenueNature, currency: Currency = .brl, cadence: RecurrenceCadence = .monthly,
        startDay: Day, endDay: Day? = nil, amountMinor: Int, pauses: [Pause] = [], horizonMonths: Int = 3,
        countsAsRecurringIncome: Bool = false, version: Int = 1, createdAt: Date, updatedAt: Date? = nil
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.sourceId = sourceId
        self.projectId = projectId
        self.title = title
        self.nature = nature
        self.currency = currency
        self.cadence = cadence
        self.startDay = startDay
        self.endDay = endDay
        self.revisions = [Revision(effectiveFrom: startDay, amountMinor: amountMinor)]
        self.pauses = pauses
        self.horizonMonths = horizonMonths
        self.countsAsRecurringIncome = countsAsRecurringIncome
        self.version = version
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    /// The amount in force on `day`: the last revision that started on or before it.
    public func amount(on day: Day) -> Int {
        (revisions.last { $0.effectiveFrom <= day } ?? revisions.first)?.amountMinor ?? 0
    }

    public func isPaused(on day: Day) -> Bool { pauses.contains { $0.contains(day) } }

    public func status(on day: Day) -> Status {
        if let endDay, endDay < day { return .ended }
        if isPaused(on: day) { return .paused }
        return day < startDay ? .scheduled : .active
    }

    /// Adds a price from `day` on. A revision on the same day is replaced; later ones stay.
    public mutating func setAmount(_ amountMinor: Int, from day: Day) {
        revisions.removeAll { $0.effectiveFrom == day }
        revisions.append(Revision(effectiveFrom: max(day, startDay), amountMinor: amountMinor))
        revisions.sort { $0.effectiveFrom < $1.effectiveFrom }
    }
}

/// One charge a rule produces. The key names the occurrence, so writing it twice is impossible.
public struct Occurrence: Equatable, Sendable {
    public var key: String
    public var dueDay: Day
    public var amountMinor: Int
}

public enum RecurrenceEngine {
    /// Every charge of `rule` due up to `limit`, in order. Paused days produce none; nothing is prorated.
    /// Pure: the same rule and limit always give the same list.
    public static func occurrences(of rule: RecurrenceRule, through limit: Day) -> [Occurrence] {
        guard rule.cadence.isValid else { return [] }
        let last = min(limit, rule.endDay ?? limit)
        var result: [Occurrence] = []
        var index = 0
        while true {
            let (due, key) = nominal(rule, index)
            guard due <= last else { break }
            if !rule.isPaused(on: due) {
                result.append(Occurrence(key: key, dueDay: due, amountMinor: rule.amount(on: due)))
            }
            index += 1
        }
        return result
    }

    /// The last day charges are written for, counted from today.
    public static func horizon(of rule: RecurrenceRule, today: Day) -> Day {
        .civil(monthIndex: today.monthIndex + max(rule.horizonMonths, 0), day: today.dayOfMonth)
    }

    /// The rule's value per month on `day`, or nil when it is not charging then or the cadence has no
    /// supported convention. Monthly is the value, every n months the value over n, weekly the value times
    /// 52 over 12: a normalization, not the real calendar of charges. Rounded half up to the minor unit.
    public static func monthlyValue(of rule: RecurrenceRule, on day: Day) -> Int? {
        guard rule.status(on: day) == .active else { return nil }
        let amount = rule.amount(on: day)
        switch rule.cadence {
        case .months(let n): return (2 * amount + n) / (2 * n)
        case .weeks(let n): return (2 * amount * 52 + 12 * n) / (2 * 12 * n)
        // Intervals in days stay out until a convention is configured.
        case .days: return nil
        }
    }

    /// Date and key of occurrence `index`, before pauses and the end are applied.
    private static func nominal(_ rule: RecurrenceRule, _ index: Int) -> (Day, String) {
        switch rule.cadence {
        case .months(let n):
            let month = rule.startDay.monthIndex + index * n
            let due = Day.civil(monthIndex: month, day: rule.startDay.dayOfMonth)
            return (due, String(due.iso.prefix(7)))
        case .weeks(let n):
            let due = rule.startDay.addingCivil(days: 7 * n * index)
            return (due, due.iso)
        case .days(let n):
            let due = rule.startDay.addingCivil(days: n * index)
            return (due, due.iso)
        }
    }
}
