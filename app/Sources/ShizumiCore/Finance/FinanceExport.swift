import Foundation
import ShizumiLocalization

/// Tables for other tools (RFC 4180). Amounts are written from the integer minor units, never through a float,
/// so the file adds up to the same totals the screen shows.
public enum FinanceCSV {
    /// The charges on screen: exactly the rows given, in the same order.
    public static func charges(_ rows: [ReceivableRow]) -> String {
        table(
            [
                "vencimento", "descricao", "fonte", "projeto", "moeda", "valor", "recebido", "saldo", "situacao",
                "ultimo_recebimento",
            ],
            rows.map { row in
                let currency = row.receivable.currency
                return [
                    row.receivable.dueDay.iso, row.receivable.label, row.source?.name ?? "", row.project?.name ?? "",
                    currency.rawValue, Money(minor: row.receivable.amountMinor, currency: currency).plain,
                    Money(minor: row.receivedMinor, currency: currency).plain,
                    Money(minor: row.balanceMinor, currency: currency).plain,
                    row.status.phase.rawValue + (row.status.isPartial ? "+parcial" : ""),
                    row.lastReceivedDay?.iso ?? "",
                ]
            })
    }

    /// Payments and refunds by date. A refund is its own line with a negative amount.
    public static func receipts(_ ledger: FinanceLedger, ids: [Payment.ID], refundIDs: [Refund.ID]) -> String {
        let sources = Dictionary(uniqueKeysWithValues: ledger.sources.map { ($0.id, $0.name) })
        let payments = Dictionary(uniqueKeysWithValues: ledger.payments.map { ($0.id, $0) })
        var lines: [(Day, [String])] = ids.compactMap { payments[$0] }.map { payment in
            (
                payment.receivedDay,
                [
                    payment.receivedDay.iso, "recebimento", sources[payment.sourceId] ?? "", payment.currency.rawValue,
                    Money(minor: payment.amountMinor, currency: payment.currency).plain, payment.method?.rawValue ?? "",
                    payment.kind.rawValue, payment.note,
                ]
            )
        }
        let chosen = Set(refundIDs)
        for refund in ledger.refunds where chosen.contains(refund.id) {
            guard let payment = payments[refund.paymentId] else { continue }
            lines.append(
                (
                    refund.day,
                    [
                        refund.day.iso, "estorno", sources[payment.sourceId] ?? "", payment.currency.rawValue,
                        Money(minor: -refund.amountMinor, currency: payment.currency).plain, "", payment.kind.rawValue,
                        refund.reason,
                    ]
                ))
        }
        return table(
            ["data", "tipo", "fonte", "moeda", "valor", "metodo", "natureza", "observacao"],
            lines.sorted { $0.0 < $1.0 }.map(\.1))
    }

    /// One line per balance of every current position.
    public static func netWorth(_ ledger: FinanceLedger) -> String {
        let items = Dictionary(uniqueKeysWithValues: ledger.netWorthItems.map { ($0.id, $0) })
        var rows: [[String]] = []
        for snapshot in ledger.snapshots.filter(\.isCurrent).sorted(by: { $0.day < $1.day }) {
            for line in snapshot.lines {
                guard let item = items[line.itemId] else { continue }
                rows.append([
                    snapshot.day.iso, item.name, item.kind.rawValue, item.category.rawValue, item.currency.rawValue,
                    Money(minor: line.balanceMinor, currency: item.currency).plain,
                    line.isEstimate ? L("estimativa") : L("informado"),
                    snapshot.coverage.rawValue, item.includedInId == nil ? "" : "incluido_em_outro_item",
                ])
            }
        }
        return table(
            ["data", "item", "tipo", "categoria", "moeda", "saldo", "origem", "cobertura", "observacao"], rows)
    }

    static func table(_ header: [String], _ rows: [[String]]) -> String {
        ([header] + rows).map { $0.map(escape).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    /// Quotes a field that holds a comma, a quote or a line break. A leading formula character gets an
    /// apostrophe, so a spreadsheet does not run text typed by someone else.
    static func escape(_ field: String) -> String {
        var text = field
        let isNumber = !text.dropFirst().isEmpty && text.dropFirst().allSatisfy { $0.isNumber || $0 == "." }
        if let first = text.first, "=+-@".contains(first), !isNumber { text = "'" + text }
        guard text.contains(where: { ",\"\r\n".contains($0) }) else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

/// Opt-in reminders inside the app.
public struct FinanceReminderPreference: Equatable, Codable, Sendable {
    public var isEnabled = false
    /// How many days ahead count as "this week".
    public var daysAhead = 7

    public init() {}
}

/// A reminder ready to be scheduled. The text never carries an amount, so nothing shows on a locked screen.
public struct FinanceReminder: Equatable, Sendable {
    public enum Kind: String, Sendable { case upcoming, overdue }

    public var kind: Kind
    public var title: String
    public var body: String
    public var receivableIDs: [Receivable.ID]
}

public enum FinanceReminders {
    /// At most one reminder for what is coming and one for what is late, grouped, with counts only.
    /// Nothing when the person did not opt in or the module is off.
    public static func plan(
        rows: [ReceivableRow], today: Day, preference: FinanceReminderPreference, isModuleActive: Bool
    ) -> [FinanceReminder] {
        guard preference.isEnabled, isModuleActive else { return [] }
        let limit = today.addingCivil(days: max(preference.daysAhead, 0))
        let open = rows.filter { $0.balanceMinor > 0 && $0.status.phase != .canceled }
        let upcoming = open.filter { $0.receivable.dueDay >= today && $0.receivable.dueDay <= limit }
        let overdue = open.filter { $0.receivable.dueDay < today }
        var result: [FinanceReminder] = []
        if !upcoming.isEmpty {
            let text =
                upcoming.count == 1
                ? L("Há um pagamento previsto para os próximos dias. Quer revisar?")
                : L("Há {1} pagamentos previstos para os próximos dias. Quer revisar?", upcoming.count)
            result.append(
                FinanceReminder(
                    kind: .upcoming, title: L("Recebimentos previstos"), body: text, receivableIDs: upcoming.map(\.id)))
        }
        if !overdue.isEmpty {
            let text =
                overdue.count == 1
                ? L("Uma cobrança passou do vencimento e segue em aberto. Quer revisar?")
                : L("{1} cobranças passaram do vencimento e seguem em aberto. Quer revisar?", overdue.count)
            result.append(
                FinanceReminder(
                    kind: .overdue, title: L("Cobranças em aberto"), body: text, receivableIDs: overdue.map(\.id)))
        }
        return result
    }
}

/// A reminder handed to the system to show while the app may be closed. Counts only, never an amount,
/// so nothing financial appears on a locked screen.
public struct ScheduledReminder: Equatable, Sendable {
    public var id: String
    public var title: String
    public var body: String
    public var date: Date

    public init(id: String, title: String, body: String, date: Date) {
        self.id = id
        self.title = title
        self.body = body
        self.date = date
    }
}

extension FinanceReminders {
    /// The reminders for the next delivery: the first minute after the companion's quiet hours, today if
    /// that is still ahead, otherwise tomorrow. They are planned for that day, so "late" means late then.
    /// Nothing while the companion is paused past that moment.
    public static func schedule(
        rows: [ReceivableRow], now: Date, calendar: Calendar, quiet: FollowPreferences,
        preference: FinanceReminderPreference, isModuleActive: Bool
    ) -> [ScheduledReminder] {
        let today = calendar.startOfDay(for: now)
        let start = quiet.quietEnd
        guard
            var date = calendar.date(byAdding: .minute, value: start, to: today)
        else { return [] }
        if date <= now { date = calendar.date(byAdding: .day, value: 1, to: date) ?? date }
        if let paused = quiet.pausedUntil, paused > date { return [] }
        let day = Day(date, in: calendar)
        return plan(rows: rows, today: day, preference: preference, isModuleActive: isModuleActive).map {
            ScheduledReminder(id: "finance.\($0.kind.rawValue)", title: $0.title, body: $0.body, date: date)
        }
    }
}
