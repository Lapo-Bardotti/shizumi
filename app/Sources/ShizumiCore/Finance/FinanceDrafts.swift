import Foundation

/// A contract about to be saved: who pays, how much, and how it becomes charges.
public struct AgreementDraft: Equatable, Sendable {
    public var sourceId: FinancialSource.ID
    public var projectId: Project.ID?
    public var title: String
    public var currency: Currency
    public var totalMinor: Int
    public var plan: PaymentPlan
    public var terms: String

    public init(
        sourceId: FinancialSource.ID, projectId: Project.ID? = nil, title: String, currency: Currency = .brl,
        totalMinor: Int, plan: PaymentPlan, terms: String = ""
    ) {
        self.sourceId = sourceId
        self.projectId = projectId
        self.title = title
        self.currency = currency
        self.totalMinor = totalMinor
        self.plan = plan
        self.terms = terms
    }
}

/// A payment about to be registered, with the charges it settles.
public struct PaymentDraft: Equatable, Sendable {
    public struct Share: Equatable, Sendable {
        public var receivableId: Receivable.ID
        public var amountMinor: Int

        public init(receivableId: Receivable.ID, amountMinor: Int) {
            self.receivableId = receivableId
            self.amountMinor = amountMinor
        }
    }

    public var sourceId: FinancialSource.ID
    public var kind: Payment.Kind
    public var receivedDay: Day
    public var amountMinor: Int
    public var currency: Currency
    public var method: Payment.Method?
    public var note: String
    public var shares: [Share]
    /// Money beyond what the charges ask for is refused unless the person chose to keep it as credit.
    public var keepsCredit: Bool

    public init(
        sourceId: FinancialSource.ID, kind: Payment.Kind = .revenue, receivedDay: Day, amountMinor: Int,
        currency: Currency = .brl, method: Payment.Method? = nil, note: String = "", shares: [Share] = [],
        keepsCredit: Bool = false
    ) {
        self.sourceId = sourceId
        self.kind = kind
        self.receivedDay = receivedDay
        self.amountMinor = amountMinor
        self.currency = currency
        self.method = method
        self.note = note
        self.shares = shares
        self.keepsCredit = keepsCredit
    }
}

/// A payment with everything that hangs from it, as removed. Enough to put it back exactly.
public struct PaymentBundle: Equatable, Sendable {
    public var payment: Payment
    public var allocations: [PaymentAllocation]
    public var refunds: [Refund]
    public var revisions: [PaymentRevision]
    public var attachments: [PaymentAttachment]

    public init(
        payment: Payment, allocations: [PaymentAllocation], refunds: [Refund], revisions: [PaymentRevision],
        attachments: [PaymentAttachment]
    ) {
        self.payment = payment
        self.allocations = allocations
        self.refunds = refunds
        self.revisions = revisions
        self.attachments = attachments
    }
}

/// Where a document is attached. A charge can hold a document without being marked as received.
public enum AttachmentTarget: Equatable, Sendable {
    case payment(Payment.ID)
    case receivable(Receivable.ID)
}

/// The stored attachment and, when the same content was attached before, that earlier one.
/// A repeated receipt is pointed out for review; it never counts as another payment.
public struct AttachmentResult: Equatable, Sendable {
    public var attachment: PaymentAttachment
    public var duplicateOf: PaymentAttachment?

    public init(attachment: PaymentAttachment, duplicateOf: PaymentAttachment?) {
        self.attachment = attachment
        self.duplicateOf = duplicateOf
    }
}
