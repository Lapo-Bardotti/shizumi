import Foundation

public enum FinanceError: Error, Equatable, Sendable {
    case emptyName
    case negativeAmount
    case zeroAmount
    /// The down payment percentage is outside 0 to 100.
    case invalidPercent
    case invalidCount
    /// The balance cannot be split: an instalment would be zero.
    case installmentTooSmall
    case emptyPlan
    /// The lines do not add up to the total; the difference is what is still to distribute.
    case planDoesNotMatchTotal(undistributedMinor: Int)
    case currencyMismatch
    case sourceNotFound
    case agreementNotFound
    case receivableNotFound
    case paymentNotFound
    case recurrenceNotFound
    case itemNotFound
    case receivableCanceled
    case allocationExceedsBalance
    case allocationExceedsPayment
    /// The payment is larger than what it settles. The rest must be kept as credit on purpose or corrected.
    case exceedsBalance(creditMinor: Int)
    /// The new total is below what was already received: that needs an explicit adjustment or refund.
    case totalBelowReceived(receivedMinor: Int)
    /// The new total is below the charges that already have payments; those charges are not rewritten.
    case totalBelowPaidCharges(minor: Int)
    case refundExceedsPayment
    case amountBelowAllocated
    case versionConflict
    case invalidInterval
    case moduleDisabled
    /// The charge was written by a recurrence. It is canceled, not deleted, or it would be written again.
    case chargeIsGenerated
    case attachmentUnreadable
    /// A rate that is zero, negative, unreadable or between a currency and itself.
    case invalidRate
    /// A rate saved without saying where it came from (rate with origin and date).
    case missingRateOrigin
}

/// What kind of income it is. Kept apart from the free category so the metrics stay the same when a
/// category is renamed or changed.
public enum RevenueNature: String, Codable, Sendable, CaseIterable {
    case salary, recurringService, oneOffService, fixedPriceProject, other
}

/// Who pays: an employer, a client, any origin of income.
public struct FinancialSource: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<FinancialSource>

    public var id: ID
    public var workspaceId: Workspace.ID
    public var name: String
    public var nature: RevenueNature
    public var categoryId: RevenueCategory.ID?
    /// Client or company behind the source, when it is not the source's own name.
    public var organizationName: String?
    /// The client record behind the source, when there is one. Wins over the typed name.
    public var clientId: ClientOrganization.ID?
    public var colorName: String?
    public var archivedAt: Date?
    public var version: Int
    public var createdAt: Date

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, name: String, nature: RevenueNature,
        categoryId: RevenueCategory.ID? = nil, organizationName: String? = nil,
        clientId: ClientOrganization.ID? = nil, colorName: String? = nil,
        archivedAt: Date? = nil, version: Int = 1, createdAt: Date
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.name = name
        self.nature = nature
        self.categoryId = categoryId
        self.organizationName = organizationName
        self.clientId = clientId
        self.colorName = colorName
        self.archivedAt = archivedAt
        self.version = version
        self.createdAt = createdAt
    }

    /// The name receipts are grouped under when grouping by client.
    public var clientName: String { organizationName.flatMap { $0.isEmpty ? nil : $0 } ?? name }
}

/// Free classification chosen by the person. One per source, so no amount is counted twice.
public struct RevenueCategory: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<RevenueCategory>

    public var id: ID
    public var workspaceId: Workspace.ID
    public var label: String
    public var colorName: String?
    public var archivedAt: Date?
    public var createdAt: Date

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, label: String, colorName: String? = nil, archivedAt: Date? = nil,
        createdAt: Date
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.label = label
        self.colorName = colorName
        self.archivedAt = archivedAt
        self.createdAt = createdAt
    }
}

/// A contract with a finite total. A paid project points to it; the project keeps no copy of the value.
public struct FinancialAgreement: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<FinancialAgreement>

    public enum Status: String, Codable, Sendable { case active, canceled }

    public var id: ID
    public var workspaceId: Workspace.ID
    public var sourceId: FinancialSource.ID
    public var projectId: Project.ID?
    public var title: String
    public var currency: Currency
    /// The total in force. Earlier totals are in the revisions.
    public var totalMinor: Int
    /// How the charges were laid out, kept so the editor can open on the same choices.
    public var plan: PaymentPlan?
    public var terms: String
    public var status: Status
    public var effectiveFrom: Day
    /// Number of the revision in force, starting at 1.
    public var revision: Int
    public var version: Int
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, sourceId: FinancialSource.ID, projectId: Project.ID? = nil,
        title: String, currency: Currency = .brl, totalMinor: Int, plan: PaymentPlan? = nil, terms: String = "",
        status: Status = .active, effectiveFrom: Day, revision: Int = 1, version: Int = 1, createdAt: Date,
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.sourceId = sourceId
        self.projectId = projectId
        self.title = title
        self.currency = currency
        self.totalMinor = totalMinor
        self.plan = plan
        self.terms = terms
        self.status = status
        self.effectiveFrom = effectiveFrom
        self.revision = revision
        self.version = version
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }
}

/// One state of a contract's total, kept when it changes (an addendum, a renegotiation).
public struct AgreementRevision: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<AgreementRevision>

    public var id: ID
    public var agreementId: FinancialAgreement.ID
    public var number: Int
    public var totalMinor: Int
    public var reason: String
    public var createdAt: Date

    public init(
        id: ID = ID(), agreementId: FinancialAgreement.ID, number: Int, totalMinor: Int, reason: String,
        createdAt: Date
    ) {
        self.id = id
        self.agreementId = agreementId
        self.number = number
        self.totalMinor = totalMinor
        self.reason = reason
        self.createdAt = createdAt
    }
}

/// Something owed on a date. Its state is derived from payments, never typed in.
public struct Receivable: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<Receivable>

    public var id: ID
    public var workspaceId: Workspace.ID
    public var sourceId: FinancialSource.ID
    public var agreementId: FinancialAgreement.ID?
    public var recurrenceId: RecurrenceRule.ID?
    /// With `recurrenceId`, the key that makes generating the same occurrence twice impossible.
    public var occurrenceKey: String?
    public var label: String
    public var amountMinor: Int
    public var currency: Currency
    /// Civil date in the workspace's time zone. The day the money arrives is independent.
    public var dueDay: Day
    public var canceledAt: Date?
    public var cancelReason: String?
    public var note: String
    public var version: Int
    public var createdAt: Date

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, sourceId: FinancialSource.ID,
        agreementId: FinancialAgreement.ID? = nil, recurrenceId: RecurrenceRule.ID? = nil,
        occurrenceKey: String? = nil, label: String, amountMinor: Int, currency: Currency = .brl, dueDay: Day,
        canceledAt: Date? = nil, cancelReason: String? = nil, note: String = "", version: Int = 1, createdAt: Date
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.sourceId = sourceId
        self.agreementId = agreementId
        self.recurrenceId = recurrenceId
        self.occurrenceKey = occurrenceKey
        self.label = label
        self.amountMinor = amountMinor
        self.currency = currency
        self.dueDay = dueDay
        self.canceledAt = canceledAt
        self.cancelReason = cancelReason
        self.note = note
        self.version = version
        self.createdAt = createdAt
    }
}

/// Where a charge stands. Late and partly received can both be true.
public struct ReceivableStatus: Equatable, Sendable {
    public enum Phase: String, Codable, Sendable, CaseIterable {
        case scheduled, dueToday, overdue, received, canceled
    }

    public var phase: Phase
    /// Part of it arrived and part is still open.
    public var isPartial: Bool

    public init(phase: Phase, isPartial: Bool = false) {
        self.phase = phase
        self.isPartial = isPartial
    }
}

/// Money that actually arrived, on the day it arrived.
public struct Payment: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<Payment>

    public enum Method: String, Codable, Sendable, CaseIterable { case pix, transfer, card, cash, other }

    /// Only `revenue` counts as received income. A transfer between the person's own accounts and a loan
    /// are money coming in that is not income.
    public enum Kind: String, Codable, Sendable, CaseIterable { case revenue, ownTransfer, loan }

    public var id: ID
    public var workspaceId: Workspace.ID
    public var sourceId: FinancialSource.ID
    public var kind: Kind
    public var receivedDay: Day
    public var amountMinor: Int
    public var currency: Currency
    public var method: Method?
    public var note: String
    public var version: Int
    public var createdAt: Date

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, sourceId: FinancialSource.ID, kind: Kind = .revenue,
        receivedDay: Day, amountMinor: Int, currency: Currency = .brl, method: Method? = nil, note: String = "",
        version: Int = 1, createdAt: Date
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.sourceId = sourceId
        self.kind = kind
        self.receivedDay = receivedDay
        self.amountMinor = amountMinor
        self.currency = currency
        self.method = method
        self.note = note
        self.version = version
        self.createdAt = createdAt
    }
}

/// The part of a payment that settles one charge.
public struct PaymentAllocation: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<PaymentAllocation>

    public var id: ID
    public var paymentId: Payment.ID
    public var receivableId: Receivable.ID
    public var amountMinor: Int

    public init(id: ID = ID(), paymentId: Payment.ID, receivableId: Receivable.ID, amountMinor: Int) {
        self.id = id
        self.paymentId = paymentId
        self.receivableId = receivableId
        self.amountMinor = amountMinor
    }
}

/// Money given back, with its own date and amount. It never erases the payment it refers to.
public struct Refund: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<Refund>

    public var id: ID
    public var paymentId: Payment.ID
    /// The charge whose balance opens again; nil when the refund comes out of unallocated credit.
    public var receivableId: Receivable.ID?
    public var day: Day
    public var amountMinor: Int
    public var reason: String
    public var createdAt: Date

    public init(
        id: ID = ID(), paymentId: Payment.ID, receivableId: Receivable.ID? = nil, day: Day, amountMinor: Int,
        reason: String, createdAt: Date
    ) {
        self.id = id
        self.paymentId = paymentId
        self.receivableId = receivableId
        self.day = day
        self.amountMinor = amountMinor
        self.reason = reason
        self.createdAt = createdAt
    }
}

/// How a payment was before a correction, with who changed it and why.
public struct PaymentRevision: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<PaymentRevision>

    public var id: ID
    public var paymentId: Payment.ID
    /// Version of the payment this snapshot holds.
    public var version: Int
    public var previous: Payment
    public var reason: String
    public var actor: ActionLogEntry.Actor
    public var createdAt: Date

    public init(
        id: ID = ID(), paymentId: Payment.ID, version: Int, previous: Payment, reason: String,
        actor: ActionLogEntry.Actor, createdAt: Date
    ) {
        self.id = id
        self.paymentId = paymentId
        self.version = version
        self.previous = previous
        self.reason = reason
        self.actor = actor
        self.createdAt = createdAt
    }
}

/// A receipt or document kept next to a payment or a charge. Attaching one confirms nothing.
public struct PaymentAttachment: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<PaymentAttachment>

    public var id: ID
    public var workspaceId: Workspace.ID
    public var paymentId: Payment.ID?
    public var receivableId: Receivable.ID?
    public var fileName: String
    /// Name of the managed copy inside the files folder.
    public var storedFileName: String
    /// SHA-256 of the content, in hexadecimal.
    public var checksum: String
    public var byteCount: Int
    public var createdAt: Date

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, paymentId: Payment.ID? = nil, receivableId: Receivable.ID? = nil,
        fileName: String, storedFileName: String, checksum: String, byteCount: Int, createdAt: Date
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.paymentId = paymentId
        self.receivableId = receivableId
        self.fileName = fileName
        self.storedFileName = storedFileName
        self.checksum = checksum
        self.byteCount = byteCount
        self.createdAt = createdAt
    }
}
