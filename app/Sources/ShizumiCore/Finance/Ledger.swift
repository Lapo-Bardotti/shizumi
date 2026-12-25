import Foundation
import ShizumiLocalization

/// Everything the finance screens read, as stored. Every number on screen is derived from these records.
public struct FinanceLedger: Equatable, Sendable {
    public var preferences = FinancePreferences()
    public var sources: [FinancialSource] = []
    public var categories: [RevenueCategory] = []
    public var agreements: [FinancialAgreement] = []
    public var agreementRevisions: [AgreementRevision] = []
    public var rules: [RecurrenceRule] = []
    public var receivables: [Receivable] = []
    public var payments: [Payment] = []
    public var allocations: [PaymentAllocation] = []
    public var refunds: [Refund] = []
    public var attachments: [PaymentAttachment] = []
    public var netWorthItems: [NetWorthItem] = []
    /// Current version of each dated position, oldest first.
    public var snapshots: [NetWorthSnapshot] = []
    public var projects: [Project] = []
    public var clients: [ClientOrganization] = []
    /// The client of each project that has one.
    public var projectClients: [Project.ID: ClientOrganization.ID] = [:]
    /// Expenses, own transfers and contributions. Never counted as income.
    public var movements: [Movement] = []
    /// Every rate recorded, oldest first. `RateBook` picks the current one per record.
    public var rates: [ExchangeRate] = []

    public init() {}

    /// Who pays through a source: its client record, else the typed company, else the source itself.
    public func clientName(of source: FinancialSource) -> String {
        source.clientId.flatMap { id in clients.first { $0.id == id }?.name } ?? source.clientName
    }

    /// Totals are stated in this currency; amounts in another one are kept apart.
    public var baseCurrency: Currency { preferences.baseCurrency }

    public func source(_ id: FinancialSource.ID) -> FinancialSource? { sources.first { $0.id == id } }

    /// Occurrences due up to each rule's horizon that are not written as charges yet. The same list feeds
    /// the generation and the review shown when the module is turned back on.
    public func missingOccurrences(today: Day) -> [(rule: RecurrenceRule, occurrence: Occurrence)] {
        var written: Set<String> = []
        for receivable in receivables {
            if let rule = receivable.recurrenceId, let key = receivable.occurrenceKey {
                written.insert("\(rule)|\(key)")
            }
        }
        return rules.flatMap { rule in
            RecurrenceEngine.occurrences(of: rule, through: RecurrenceEngine.horizon(of: rule, today: today))
                .filter { !written.contains("\(rule.id)|\($0.key)") }
                .map { (rule, $0) }
        }
    }

    /// The project a charge belongs to, through its contract or its recurrence.
    public func projectID(of receivable: Receivable) -> Project.ID? {
        if let id = receivable.agreementId { return agreements.first { $0.id == id }?.projectId }
        if let id = receivable.recurrenceId { return rules.first { $0.id == id }?.projectId }
        return nil
    }
}

/// Sums over the ledger, computed once per snapshot so lists and totals agree and stay cheap.
public struct LedgerBalances: Equatable, Sendable {
    public private(set) var allocatedByReceivable: [Receivable.ID: Int] = [:]
    public private(set) var refundedByReceivable: [Receivable.ID: Int] = [:]
    public private(set) var allocatedByPayment: [Payment.ID: Int] = [:]
    public private(set) var refundedByPayment: [Payment.ID: Int] = [:]
    public private(set) var creditRefundsByPayment: [Payment.ID: Int] = [:]
    public private(set) var lastReceivedDay: [Receivable.ID: Day] = [:]

    public init(_ ledger: FinanceLedger) {
        let days = Dictionary(uniqueKeysWithValues: ledger.payments.map { ($0.id, $0.receivedDay) })
        for allocation in ledger.allocations {
            allocatedByReceivable[allocation.receivableId, default: 0] += allocation.amountMinor
            allocatedByPayment[allocation.paymentId, default: 0] += allocation.amountMinor
            if let day = days[allocation.paymentId] {
                lastReceivedDay[allocation.receivableId] = max(lastReceivedDay[allocation.receivableId] ?? day, day)
            }
        }
        for refund in ledger.refunds {
            refundedByPayment[refund.paymentId, default: 0] += refund.amountMinor
            if let receivable = refund.receivableId {
                refundedByReceivable[receivable, default: 0] += refund.amountMinor
            } else {
                creditRefundsByPayment[refund.paymentId, default: 0] += refund.amountMinor
            }
        }
    }

    /// What arrived for the charge and was not given back.
    public func received(_ id: Receivable.ID) -> Int {
        allocatedByReceivable[id, default: 0] - refundedByReceivable[id, default: 0]
    }

    public func balance(of receivable: Receivable) -> Int {
        receivable.canceledAt == nil ? max(receivable.amountMinor - received(receivable.id), 0) : 0
    }

    /// Part of the payment that settles no charge. It is cash received once, named as unallocated.
    public func credit(of payment: Payment) -> Int {
        payment.amountMinor - allocatedByPayment[payment.id, default: 0]
            - creditRefundsByPayment[payment.id, default: 0]
    }

    /// The payment less everything given back from it.
    public func net(of payment: Payment) -> Int { payment.amountMinor - refundedByPayment[payment.id, default: 0] }

    public func status(of receivable: Receivable, today: Day) -> ReceivableStatus {
        if receivable.canceledAt != nil { return ReceivableStatus(phase: .canceled) }
        let balance = balance(of: receivable)
        if balance == 0 { return ReceivableStatus(phase: .received) }
        let phase: ReceivableStatus.Phase =
            receivable.dueDay < today ? .overdue : receivable.dueDay == today ? .dueToday : .scheduled
        return ReceivableStatus(phase: phase, isPartial: received(receivable.id) > 0)
    }
}

/// A span of days chosen by name, resolved against today.
public enum FinancePeriod: Equatable, Hashable, Codable, Sendable {
    case thisMonth
    case lastMonth
    /// The current month and the ones before it, `months` in total.
    case lastMonths(Int)
    case thisYear
    case custom(PlannedSpan)
    case all

    /// First and last day, both inclusive; nil for all time.
    public func span(today: Day) -> PlannedSpan? {
        let month = today.monthIndex
        switch self {
        case .thisMonth: return PlannedSpan(start: today.startOfMonth, end: today.endOfMonth)
        case .lastMonth:
            return PlannedSpan(
                start: .civil(monthIndex: month - 1, day: 1), end: .civil(monthIndex: month - 1, day: 31))
        case .lastMonths(let count):
            return PlannedSpan(start: .civil(monthIndex: month - max(count, 1) + 1, day: 1), end: today.endOfMonth)
        case .thisYear:
            return PlannedSpan(
                start: .civil(monthIndex: today.year * 12, day: 1),
                end: .civil(monthIndex: today.year * 12 + 11, day: 31))
        case .custom(let span): return span
        case .all: return nil
        }
    }

    /// The equivalent period just before this one, for comparison; nil when there is none.
    public func previous(today: Day) -> PlannedSpan? {
        guard let span = span(today: today) else { return nil }
        switch self {
        case .thisMonth, .lastMonth, .lastMonths, .thisYear:
            let months = span.end.monthIndex - span.start.monthIndex + 1
            return PlannedSpan(
                start: .civil(monthIndex: span.start.monthIndex - months, day: 1),
                end: .civil(monthIndex: span.start.monthIndex - 1, day: 31))
        case .custom:
            let calendar = Calendar.gregorianUTC
            let length =
                calendar.dateComponents([.day], from: span.start.date(in: calendar), to: span.end.date(in: calendar))
                .day ?? 0
            let end = span.start.addingCivil(days: -1)
            return PlannedSpan(start: end.addingCivil(days: -length), end: end)
        case .all: return nil
        }
    }
}

/// What narrows the income list and the metrics it applies to. Net worth has its own filters.
public struct FinanceFilter: Equatable, Codable, Sendable {
    public var period: FinancePeriod = .thisMonth
    public var sourceIDs: Set<FinancialSource.ID> = []
    public var categoryIDs: Set<RevenueCategory.ID> = []
    public var projectIDs: Set<Project.ID> = []
    public var clientIDs: Set<ClientOrganization.ID> = []
    public var natures: Set<RevenueNature> = []
    public var phases: Set<ReceivableStatus.Phase> = []
    public var text = ""

    public init() {}

    /// True when nothing but the period narrows the records.
    public var isEmpty: Bool {
        sourceIDs.isEmpty && categoryIDs.isEmpty && projectIDs.isEmpty && clientIDs.isEmpty && natures.isEmpty
            && phases.isEmpty
            && text.trimmingCharacters(in: .whitespaces).isEmpty
    }

    func accepts(_ source: FinancialSource?) -> Bool {
        guard let source else {
            return sourceIDs.isEmpty && categoryIDs.isEmpty && natures.isEmpty && clientIDs.isEmpty
        }
        return (sourceIDs.isEmpty || sourceIDs.contains(source.id))
            && (clientIDs.isEmpty || source.clientId.map(clientIDs.contains) == true)
            && (categoryIDs.isEmpty || source.categoryId.map(categoryIDs.contains) == true)
            && (natures.isEmpty || natures.contains(source.nature))
    }
}

public enum FinanceGrouping: String, Codable, Sendable, CaseIterable { case month, client, project, source }

/// A charge as listed: original amount, what arrived, what is open, due date and the day money last came in.
public struct ReceivableRow: Identifiable, Equatable, Sendable {
    public var receivable: Receivable
    public var source: FinancialSource?
    public var project: Project?
    public var receivedMinor: Int
    public var balanceMinor: Int
    public var status: ReceivableStatus
    public var lastReceivedDay: Day?

    public var id: Receivable.ID { receivable.id }
}

public struct ReceivableGroup: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var rows: [ReceivableRow]
    public var amount: Aggregate
    public var received: Aggregate
    public var balance: Aggregate
}

extension FinanceLedger {
    /// The charges that pass the filter, by due date. Canceled ones show only when asked for by status.
    public func rows(_ filter: FinanceFilter, balances: LedgerBalances, today: Day) -> [ReceivableRow] {
        let span = filter.period.span(today: today)
        let sourcesByID = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0) })
        let projectsByID = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        // Looked up once here: a linear search per charge would make the list quadratic.
        let agreementProjects = Dictionary(uniqueKeysWithValues: agreements.map { ($0.id, $0.projectId) })
        let ruleProjects = Dictionary(uniqueKeysWithValues: rules.map { ($0.id, $0.projectId) })
        let needle = filter.text.trimmingCharacters(in: .whitespaces).lowercased()
        return receivables.compactMap { receivable -> ReceivableRow? in
            if let span, !span.contains(receivable.dueDay) { return nil }
            let source = sourcesByID[receivable.sourceId]
            guard filter.accepts(source) else { return nil }
            let projectID =
                receivable.agreementId.flatMap { agreementProjects[$0] ?? nil }
                ?? receivable.recurrenceId.flatMap { ruleProjects[$0] ?? nil }
            let project = projectID.flatMap { projectsByID[$0] }
            if !filter.projectIDs.isEmpty, project.map({ filter.projectIDs.contains($0.id) }) != true { return nil }
            let status = balances.status(of: receivable, today: today)
            if filter.phases.isEmpty ? status.phase == .canceled : !filter.phases.contains(status.phase) { return nil }
            if !needle.isEmpty {
                let haystack = [
                    receivable.label, receivable.note, source?.name ?? "", source.map(clientName) ?? "",
                    project?.name ?? "",
                ]
                guard haystack.contains(where: { $0.lowercased().contains(needle) }) else { return nil }
            }
            return ReceivableRow(
                receivable: receivable, source: source, project: project,
                receivedMinor: balances.received(receivable.id), balanceMinor: balances.balance(of: receivable),
                status: status, lastReceivedDay: balances.lastReceivedDay[receivable.id])
        }
        .sorted {
            ($0.receivable.dueDay, $0.receivable.createdAt, $0.id.description) < (
                $1.receivable.dueDay, $1.receivable.createdAt, $1.id.description
            )
        }
    }

    /// The same rows under headings. Totals of a group are the totals of its rows, nothing else.
    public func groups(_ rows: [ReceivableRow], by grouping: FinanceGrouping) -> [ReceivableGroup] {
        func key(_ row: ReceivableRow) -> (String, String) {
            switch grouping {
            case .month: (String(row.receivable.dueDay.iso.prefix(7)), String(row.receivable.dueDay.iso.prefix(7)))
            case .client:
                (
                    row.source.map { $0.clientId?.description ?? clientName(of: $0) } ?? "",
                    row.source.map(clientName) ?? L("Sem fonte")
                )
            case .project: (row.project?.id.description ?? "", row.project?.name ?? L("Sem projeto"))
            case .source: (row.source?.id.description ?? "", row.source?.name ?? L("Sem fonte"))
            }
        }
        var order: [String] = []
        var grouped: [String: ReceivableGroup] = [:]
        for row in rows {
            let (id, title) = key(row)
            if grouped[id] == nil {
                order.append(id)
                let zero = Aggregate(base: baseCurrency)
                grouped[id] = ReceivableGroup(
                    id: id, title: title, rows: [], amount: zero, received: zero, balance: zero)
            }
            grouped[id]?.rows.append(row)
            grouped[id]?.amount.add(row.receivable.amountMinor, row.receivable.currency)
            grouped[id]?.received.add(row.receivedMinor, row.receivable.currency)
            grouped[id]?.balance.add(row.balanceMinor, row.receivable.currency)
        }
        let groups = order.compactMap { grouped[$0] }
        return grouping == .month
            ? groups : groups.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}
