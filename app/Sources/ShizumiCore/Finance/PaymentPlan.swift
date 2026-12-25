import Foundation
import ShizumiLocalization

/// One charge of a plan, before it is saved.
public struct PlanLine: Equatable, Codable, Sendable {
    public enum Kind: Equatable, Codable, Sendable {
        case single
        case entry
        case installment(number: Int, of: Int)
        case custom
    }

    public var kind: Kind
    public var amountMinor: Int
    public var dueDay: Day
    public var note: String

    public init(kind: Kind, amountMinor: Int, dueDay: Day, note: String = "") {
        self.kind = kind
        self.amountMinor = amountMinor
        self.dueDay = dueDay
        self.note = note
    }

    /// What the charge is called in lists. A custom line uses its note when it has one.
    public var label: String {
        switch kind {
        case .single: L("À vista")
        case .entry: L("Entrada")
        case .installment(let number, let count): L("Parcela {1} de {2}", number, count)
        case .custom: note.isEmpty ? L("Cobrança") : note
        }
    }
}

/// "Quanto, como, quando": how a total becomes charges.
public struct PaymentPlan: Equatable, Codable, Sendable {
    public enum Mode: String, Codable, Sendable, CaseIterable { case single, equal, downPayment, custom }

    public enum Entry: Equatable, Codable, Sendable {
        /// Hundredths of a percent, so 30% is 3000 and 12.5% is 1250. Never a float.
        case percent(hundredths: Int)
        case fixed(minor: Int)
    }

    public enum Cadence: String, Codable, Sendable, CaseIterable { case monthly, weekly }

    public var mode: Mode
    public var entry: Entry
    /// Instalments of the balance after the down payment, never counting the down payment itself.
    public var count: Int
    public var cadence: Cadence
    /// Due date of the single charge or of the first instalment.
    public var firstDue: Day
    /// Due date of the down payment, independent of the instalments.
    public var entryDue: Day?
    public var customLines: [PlanLine]

    public init(
        mode: Mode, entry: Entry = .percent(hundredths: 0), count: Int = 1, cadence: Cadence = .monthly, firstDue: Day,
        entryDue: Day? = nil, customLines: [PlanLine] = []
    ) {
        self.mode = mode
        self.entry = entry
        self.count = count
        self.cadence = cadence
        self.firstDue = firstDue
        self.entryDue = entryDue
        self.customLines = customLines
    }

    /// The down payment in minor units. A percentage is rounded half up to the minor unit; whatever the
    /// rounding leaves goes to the last instalment, so the lines always close on the total.
    public func entryMinor(of totalMinor: Int) throws(FinanceError) -> Int {
        switch entry {
        case .percent(let hundredths):
            guard (0...10_000).contains(hundredths) else { throw .invalidPercent }
            return (totalMinor * hundredths + 5_000) / 10_000
        case .fixed(let minor):
            guard minor >= 0 else { throw .negativeAmount }
            guard minor <= totalMinor else { throw .planDoesNotMatchTotal(undistributedMinor: totalMinor - minor) }
            return minor
        }
    }

    /// The charges for `totalMinor`. They add up to the total exactly, or the plan is refused.
    public func lines(totalMinor: Int) throws(FinanceError) -> [PlanLine] {
        guard totalMinor >= 0 else { throw .negativeAmount }
        guard totalMinor > 0 else { throw .zeroAmount }
        switch mode {
        case .single:
            return [PlanLine(kind: .single, amountMinor: totalMinor, dueDay: firstDue)]
        case .equal:
            return try installments(of: totalMinor)
        case .downPayment:
            let entry = try entryMinor(of: totalMinor)
            let down = entry > 0 ? [PlanLine(kind: .entry, amountMinor: entry, dueDay: entryDue ?? firstDue)] : []
            // A down payment of 100% leaves nothing to split.
            if entry == totalMinor { return down }
            return down + (try installments(of: totalMinor - entry))
        case .custom:
            guard !customLines.isEmpty else { throw .emptyPlan }
            guard customLines.allSatisfy({ $0.amountMinor >= 0 }) else { throw .negativeAmount }
            guard customLines.allSatisfy({ $0.amountMinor > 0 }) else { throw .zeroAmount }
            let rest = undistributed(totalMinor: totalMinor)
            guard rest == 0 else { throw .planDoesNotMatchTotal(undistributedMinor: rest) }
            return customLines
        }
    }

    /// What the custom lines still leave out of the total; negative when they pass it.
    public func undistributed(totalMinor: Int) -> Int {
        totalMinor - customLines.reduce(0) { $0 + $1.amountMinor }
    }

    /// Due date of instalment `index` (zero is the first). Monthly dates keep the original day as the anchor.
    public func due(_ index: Int) -> Day {
        switch cadence {
        case .monthly: .civil(monthIndex: firstDue.monthIndex + index, day: firstDue.dayOfMonth)
        case .weekly: firstDue.addingCivil(days: 7 * index)
        }
    }

    private func installments(of balance: Int) throws(FinanceError) -> [PlanLine] {
        guard count >= 1 else { throw .invalidCount }
        let each = balance / count
        guard each > 0 else { throw .installmentTooSmall }
        return (0..<count).map { index in
            // The difference left by the division goes to the last instalment.
            let amount = index == count - 1 ? balance - each * (count - 1) : each
            return PlanLine(kind: .installment(number: index + 1, of: count), amountMinor: amount, dueDay: due(index))
        }
    }
}

/// What a change of a contract's total can and cannot touch.
public struct Renegotiation: Equatable, Sendable {
    /// Charges that already have a payment. They stay exactly as they are.
    public var kept: [Receivable]
    /// Open charges with no payment. They are the only ones that can be redistributed.
    public var replaceable: [Receivable]
    public var receivedMinor: Int
    /// What the new lines must add up to: the new total less the charges that are kept.
    public var openMinor: Int

    /// Splits the charges of a contract for a new total. Canceled charges are ignored.
    public static func propose(
        charges: [Receivable], received: [Receivable.ID: Int], newTotalMinor: Int
    ) throws(FinanceError) -> Renegotiation {
        guard newTotalMinor >= 0 else { throw .negativeAmount }
        let live = charges.filter { $0.canceledAt == nil }
        let kept = live.filter { received[$0.id, default: 0] > 0 }
        let receivedMinor = kept.reduce(0) { $0 + received[$1.id, default: 0] }
        guard newTotalMinor >= receivedMinor else { throw .totalBelowReceived(receivedMinor: receivedMinor) }
        let locked = kept.reduce(0) { $0 + $1.amountMinor }
        guard newTotalMinor >= locked else { throw .totalBelowPaidCharges(minor: locked) }
        return Renegotiation(
            kept: kept, replaceable: live.filter { received[$0.id, default: 0] == 0 }, receivedMinor: receivedMinor,
            openMinor: newTotalMinor - locked)
    }
}
