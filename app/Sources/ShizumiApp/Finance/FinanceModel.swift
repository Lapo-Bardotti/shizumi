import Foundation
import OSLog
import Observation
import ShizumiCore
import ShizumiLocalization
import ShizumiStore

/// One number of the overview, with the records behind it so it can be opened into its detail.
public struct IndicatorValue: Identifiable, Equatable, Sendable {
    public var indicator: FinanceDashboard.Indicator
    /// Nil when there is nothing to show yet. Missing data is never shown as zero.
    public var amount: Aggregate?
    /// Against the equivalent moment before; nil where a comparison makes no sense.
    public var change: FinanceChange?
    /// Something is left out of the figure: another currency with no rate, a partial position.
    public var isIncomplete = false
    public var paymentIDs: [Payment.ID] = []
    public var receivableIDs: [Receivable.ID] = []
    public var ruleIDs: [RecurrenceRule.ID] = []

    public var id: String { indicator.rawValue }
}

public struct SourceShare: Identifiable, Equatable, Sendable {
    public var source: FinancialSource
    public var received: Aggregate

    public var id: FinancialSource.ID { source.id }
}

/// A recurrence as listed: next charge, what arrived, what is pending.
public struct RecurrenceRow: Identifiable, Equatable, Sendable {
    public var rule: RecurrenceRule
    public var source: FinancialSource?
    public var status: RecurrenceRule.Status
    public var next: Occurrence?
    /// Value per month by the MRR convention; nil when the rule is not charging or has no convention.
    public var monthlyValue: Int?
    public var receivedMinor: Int
    public var pendingMinor: Int

    public var id: RecurrenceRule.ID { rule.id }
}

/// A charge a recurrence owes and that is not written yet, shown for review before it is written.
public struct PendingOccurrence: Identifiable, Equatable, Sendable {
    public var ruleID: RecurrenceRule.ID
    public var title: String
    public var occurrence: Occurrence

    public var id: String { "\(ruleID)|\(occurrence.key)" }
}

/// The Finance tab of a paid project. Every figure is read from the contract; the project keeps no copy.
public struct ProjectFinance: Equatable, Sendable {
    public var contracted: Aggregate
    public var received: Aggregate
    public var balance: Aggregate
    public var upcoming: [ReceivableRow]
    public var attachments: [PaymentAttachment]
    /// The module is off: the links stay, new charges and alerts are suspended.
    public var isPaused: Bool
}

/// The optional summary on the Home. It exists only when the person asked for it and the module is on.
public struct HomeFinanceSummary: Equatable, Sendable {
    public var received: Aggregate
    public var receivable: Aggregate
    public var upcomingCount: Int
}

public enum FinanceExport: String, Sendable, CaseIterable { case charges, receipts, netWorth }

/// One payment as the detail of a charge lists it.
public struct ChargePayment: Identifiable, Equatable, Sendable {
    public var payment: Payment
    /// What this payment put into the charge; the payment itself may be larger.
    public var allocatedMinor: Int
    public var refunds: [Refund]
    public var attachments: [PaymentAttachment]

    public var id: Payment.ID { payment.id }
}

/// Credit a payment still holds.
public struct PaymentCredit: Identifiable, Equatable, Sendable {
    public var payment: Payment
    public var minor: Int

    public var id: Payment.ID { payment.id }
}

/// "Quanto, como, quando": the contract form as typed, with the schedule it would produce.
public struct AgreementEditor: Equatable, Sendable {
    public var sourceId: FinancialSource.ID?
    /// Typed when the payer is not registered yet. The source is saved with the contract.
    public var newSourceName = ""
    public var newSourceNature = RevenueNature.fixedPriceProject
    /// Client of the new source; starts as the client of the chosen project.
    public var newSourceClientId: ClientOrganization.ID?
    public var projectId: Project.ID?
    public var title = ""
    public var amountText = ""
    public var currency: Currency
    public var mode = PaymentPlan.Mode.single
    public var entryIsPercent = true
    /// "30" or "12,5" as a percentage, or an amount of money.
    public var entryText = ""
    public var count = 2
    public var cadence = PaymentPlan.Cadence.monthly
    public var firstDue: Day
    public var entryDue: Day?
    public var customLines: [PlanLine] = []
    public var terms = ""

    public init(
        sourceId: FinancialSource.ID? = nil, projectId: Project.ID? = nil, currency: Currency = .brl, firstDue: Day
    ) {
        self.sourceId = sourceId
        self.projectId = projectId
        self.currency = currency
        self.firstDue = firstDue
    }

    public func totalMinor(locale: Locale) -> Int? {
        Money.parse(amountText, currency: currency, locale: locale)?.minor
    }

    public func plan(locale: Locale) -> PaymentPlan {
        let text = entryText.trimmingCharacters(in: .whitespaces).isEmpty ? "0" : entryText
        // A percentage has two decimals, like centavos, so the same reader gives its hundredths.
        let entry: PaymentPlan.Entry =
            entryIsPercent
            ? .percent(hundredths: Money.parse(text, currency: .brl, locale: locale)?.minor ?? -1)
            : .fixed(minor: Money.parse(text, currency: currency, locale: locale)?.minor ?? -1)
        return PaymentPlan(
            mode: mode, entry: entry, count: count, cadence: cadence, firstDue: firstDue, entryDue: entryDue,
            customLines: customLines)
    }

    /// The charges the form would create, or why it cannot be saved yet. Nothing is written.
    public func preview(locale: Locale) -> Result<[PlanLine], FinanceError> {
        guard let total = totalMinor(locale: locale) else { return .failure(.zeroAmount) }
        do throws(FinanceError) {
            return .success(try plan(locale: locale).lines(totalMinor: total))
        } catch {
            return .failure(error)
        }
    }

    /// In the custom mode, what is still to distribute; negative when the lines pass the total.
    public func undistributed(locale: Locale) -> Int? {
        totalMinor(locale: locale).map { plan(locale: locale).undistributed(totalMinor: $0) }
    }
}

/// The "Registrar pagamento" form: the balance today, by default.
public struct PaymentForm: Equatable, Sendable {
    public var receivableId: Receivable.ID
    public var sourceId: FinancialSource.ID
    public var currency: Currency
    public var balanceMinor: Int
    public var amountText: String
    public var day: Day
    public var method: Payment.Method?
    public var note = ""
    /// Chosen by the person when the money is more than the balance.
    public var keepsCredit = false
}

/// State and actions of Finance destination. Every figure is computed by the domain from the
/// stored records; this class only chooses what to show and runs the actions with their undo.
@MainActor
@Observable
public final class FinanceModel {
    public enum Tab: String, Codable, Sendable, CaseIterable { case overview, income, movements, recurrences, netWorth }

    struct ViewState: Codable, Equatable {
        var tab = Tab.overview
        var filter = FinanceFilter()
        var grouping = FinanceGrouping.month
        var isPrivate = false
    }

    public private(set) var ledger = FinanceLedger()
    public private(set) var balances = LedgerBalances(FinanceLedger())
    public private(set) var isModuleActive = true
    public private(set) var indicators: [IndicatorValue] = []
    public private(set) var trend: [TrendPoint] = []
    /// The trend by source for stacked bars, in stacking order; nil is "Outros". Empty while the chart is hidden.
    public private(set) var sourceOrder: [FinancialSource.ID?] = []
    public private(set) var sourceSlices: [SourceSlice] = []
    public private(set) var recurringHistory: [RecurringPoint] = []
    public private(set) var expected: [ExpectedPoint] = []
    public private(set) var expectedOverdue: Aggregate?
    public private(set) var composition: [NaturePart] = []
    public private(set) var sources: [SourceShare] = []
    /// Open charges due today or later, soonest first.
    public private(set) var upcoming: [ReceivableRow] = []
    public private(set) var rows: [ReceivableRow] = []
    public private(set) var groups: [ReceivableGroup] = []
    public private(set) var recurrences: [RecurrenceRow] = []
    public private(set) var netWorth: [MonthlyNetWorth] = []
    public private(set) var position: NetWorthPosition?
    public private(set) var reminders: [FinanceReminder] = []
    /// Charges recurrences owe from before today. They wait here for the person instead of being written
    /// silently, as after the module was off for a while.
    public private(set) var recomposition: [PendingOccurrence] = []

    public var editor: AgreementEditor?
    public var payment: PaymentForm? {
        didSet { if payment?.receivableId != oldValue?.receivableId { receiptNote = nil } }
    }
    /// A statement under review.
    public var importSession: ImportSession?
    /// What reading a receipt filled in the payment form, said next to it.
    public var receiptNote: String?
    /// Delivers reminders while the app is closed. Nil in tests and snapshots unless a fake is set.
    @ObservationIgnored public var reminderScheduler: (any ReminderScheduling)? {
        didSet { syncReminders() }
    }
    /// The last list handed to the scheduler, so an unchanged list is not handed again on every refresh.
    @ObservationIgnored private(set) var scheduledReminders: [ScheduledReminder]?
    @ObservationIgnored private(set) var reminderSync: Task<Void, Never>?
    /// Reads a receipt into a suggestion. On this Mac with Vision; a fake in tests.
    @ObservationIgnored public var receiptReader: @Sendable (URL, Currency) async -> ReceiptSuggestion = {
        await ReceiptReader.suggestion(for: $0, currency: $1)
    }
    /// The charge open in the right panel.
    public var inspectedChargeID: Receivable.ID?
    public var notice: String?
    public var errorMessage: String?
    @ObservationIgnored public weak var undoManager: UndoManager?

    private var state: ViewState {
        didSet {
            guard state != oldValue else { return }
            persist()
            recompute()
        }
    }
    @ObservationIgnored private var token: ObservationToken?

    let database: AppDatabase
    let workspaceID: Workspace.ID
    let now: () -> Date
    public let calendar: Calendar
    public let locale: Locale
    private let defaults: UserDefaults?
    private static let stateKey = "finance.viewState"
    private static let log = Logger(subsystem: "app.shizumi.mac", category: "finance")

    public init(
        database: AppDatabase, workspaceID: Workspace.ID, calendar: Calendar = .current, locale: Locale = .current,
        defaults: UserDefaults? = .standard, now: @escaping () -> Date = Date.init
    ) {
        self.database = database
        self.workspaceID = workspaceID
        self.calendar = calendar
        self.locale = locale
        self.defaults = defaults
        self.now = now
        state =
            defaults?.data(forKey: Self.stateKey).flatMap { try? JSONDecoder().decode(ViewState.self, from: $0) }
            ?? ViewState()
        token = database.observeFinance(
            for: workspaceID, onError: { [weak self] in self?.report($0) },
            onChange: { [weak self] in self?.receive($0) })
    }

    // MARK: What is on screen

    public var today: Day { Day(now(), in: calendar) }

    public var tab: Tab {
        get { state.tab }
        set { state.tab = newValue }
    }

    public var filter: FinanceFilter {
        get { state.filter }
        set { state.filter = newValue }
    }

    public var grouping: FinanceGrouping {
        get { state.grouping }
        set { state.grouping = newValue }
    }

    /// Privacy mode: amounts are replaced on screen and in what assistive technology reads.
    public var isPrivate: Bool {
        get { state.isPrivate }
        set { state.isPrivate = newValue }
    }

    public var dashboard: FinanceDashboard {
        get { ledger.preferences.dashboard }
        set { updatePreferences { $0.dashboard = newValue } }
    }

    public func clearFilters() {
        var cleared = FinanceFilter()
        cleared.period = filter.period
        filter = cleared
    }

    public func restoreDashboard() { dashboard = .standard }

    public func updatePreferences(_ mutate: (inout FinancePreferences) -> Void) {
        var preferences = ledger.preferences
        mutate(&preferences)
        guard preferences != ledger.preferences else { return }
        do {
            try database.saveFinancePreferences(preferences, for: workspaceID)
            refresh()
        } catch {
            report(error)
        }
    }

    /// An amount as text, or a mask in privacy mode.
    public func display(_ money: Money) -> String { isPrivate ? "•••" : money.formatted(locale: locale) }

    /// A total as text. No value is said as such, never as zero.
    public func display(_ aggregate: Aggregate?) -> String { aggregate.map { display($0.money) } ?? L("Sem dados") }

    /// What VoiceOver reads for an amount. In privacy mode it says the value is hidden instead of reading dots.
    public func spoken(_ money: Money) -> String { isPrivate ? L("Valor oculto") : money.formatted(locale: locale) }

    public func row(_ id: Receivable.ID) -> ReceivableRow? {
        var all = FinanceFilter()
        all.period = .all
        all.phases = Set(ReceivableStatus.Phase.allCases)
        return ledger.rows(all, balances: balances, today: today).first { $0.id == id }
    }

    /// What Finance tab of a project shows.
    public func projectFinance(for projectID: Project.ID) -> ProjectFinance {
        var scope = FinanceFilter()
        scope.period = .all
        scope.projectIDs = [projectID]
        let rows = ledger.rows(scope, balances: balances, today: today)
        var balance = Aggregate(base: ledger.baseCurrency)
        for row in rows { balance.add(row.balanceMinor, row.receivable.currency) }
        let charges = Set(rows.map(\.id))
        let payments = Set(ledger.allocations.filter { charges.contains($0.receivableId) }.map(\.paymentId))
        return ProjectFinance(
            contracted: FinanceMetrics.contracted(ledger, projectID: projectID),
            received: FinanceMetrics.received(ledger, balances: balances, in: nil, scope: scope).total,
            balance: balance,
            upcoming: rows.filter { $0.balanceMinor > 0 },
            attachments: ledger.attachments.filter {
                $0.receivableId.map(charges.contains) == true || $0.paymentId.map(payments.contains) == true
            }, isPaused: !isModuleActive)
    }

    /// The payments that settled a charge, newest first, with what each one put into it and gave back.
    public func payments(of id: Receivable.ID) -> [ChargePayment] {
        ledger.allocations.filter { $0.receivableId == id }.compactMap { allocation in
            ledger.payments.first { $0.id == allocation.paymentId }.map { payment in
                ChargePayment(
                    payment: payment, allocatedMinor: allocation.amountMinor,
                    refunds: ledger.refunds.filter { $0.paymentId == payment.id && $0.receivableId == id },
                    attachments: ledger.attachments.filter { $0.paymentId == payment.id })
            }
        }
        .sorted { ($0.payment.receivedDay, $0.payment.createdAt) > ($1.payment.receivedDay, $1.payment.createdAt) }
    }

    /// How a payment was before each correction, oldest first.
    public func revisions(of id: Payment.ID) -> [PaymentRevision] {
        (try? database.paymentRevisions(for: id)) ?? []
    }

    /// Money received from a source and not yet tied to a charge, per payment.
    public func credits(of sourceID: FinancialSource.ID) -> [PaymentCredit] {
        ledger.payments.filter { $0.sourceId == sourceID && $0.kind == .revenue }
            .map { PaymentCredit(payment: $0, minor: balances.credit(of: $0)) }
            .filter { $0.minor > 0 }
    }

    /// The summary for the Home, only when the module is on and the person chose to see it there.
    public var homeSummary: HomeFinanceSummary? {
        guard isModuleActive, ledger.preferences.showsHomeSummary else { return nil }
        let span = FinancePeriod.thisMonth.span(today: today)
        return HomeFinanceSummary(
            received: FinanceMetrics.received(ledger, balances: balances, in: span).total,
            receivable: FinanceMetrics.receivable(ledger, balances: balances, today: today).total,
            upcomingCount: upcoming.count)
    }

    /// The table behind what is on screen, for a file.
    public func csv(_ kind: FinanceExport) -> String {
        switch kind {
        case .charges: return FinanceCSV.charges(rows)
        case .receipts:
            let received = FinanceMetrics.received(
                ledger, balances: balances, in: filter.period.span(today: today), scope: filter)
            return FinanceCSV.receipts(ledger, ids: received.paymentIDs, refundIDs: received.refundIDs)
        case .netWorth: return FinanceCSV.netWorth(ledger)
        }
    }

    // MARK: Sources and categories

    @discardableResult
    /// A source with no typed name takes its client's name.
    public func createSource(
        named name: String, nature: RevenueNature, organization: String? = nil, clientID: ClientOrganization.ID? = nil
    ) -> FinancialSource? {
        let typed = name.trimmingCharacters(in: .whitespaces)
        let client = clientID.flatMap { id in ledger.clients.first { $0.id == id }?.name }
        return save(
            FinancialSource(
                workspaceId: workspaceID, name: typed.isEmpty ? client ?? typed : typed, nature: nature,
                organizationName: organization, clientId: clientID, createdAt: now()))
    }

    @discardableResult
    public func save(_ source: FinancialSource) -> FinancialSource? {
        let old = ledger.source(source.id)
        var saved: FinancialSource?
        attempt {
            saved = try database.saveSource(source, context: context())
            // A new source may already be in use by the time undo runs, so only edits are undone.
            if let old { registerUndo(L("Editar fonte")) { $0.save(old) } }
        }
        return saved
    }

    /// Changes which client a revenue source belongs to. Undo puts the old one back.
    public func setClient(_ clientID: ClientOrganization.ID?, ofSource id: FinancialSource.ID) {
        guard var source = ledger.source(id), source.clientId != clientID else { return }
        source.clientId = clientID
        save(source)
    }

    @discardableResult
    public func save(_ category: RevenueCategory) -> Bool {
        attempt { try database.saveCategory(category, context: context()) }
    }

    // MARK: Contracts

    public func beginAgreement(projectID: Project.ID? = nil, sourceID: FinancialSource.ID? = nil) {
        let client = projectID.flatMap { ledger.projectClients[$0] }
        // A project with a client starts on that client's source, or on a new source for it.
        let clientSource = client.flatMap { id in activeSources.first { $0.clientId == id }?.id }
        editor = AgreementEditor(
            sourceId: sourceID ?? clientSource, projectId: projectID, currency: ledger.baseCurrency, firstDue: today)
        editor?.newSourceClientId = client
    }

    /// The schedule the form would create, shown before saving.
    public var preview: Result<[PlanLine], FinanceError>? { editor?.preview(locale: locale) }

    /// Saves the contract in the form and its charges. With an invalid plan nothing is written.
    @discardableResult
    public func saveAgreement() -> Bool {
        guard let editor, let total = editor.totalMinor(locale: locale) else {
            report(FinanceError.zeroAmount)
            return false
        }
        if case .failure(let error) = editor.preview(locale: locale) {
            report(error)
            return false
        }
        var sourceID = editor.sourceId
        if sourceID == nil {
            sourceID =
                createSource(
                    named: editor.newSourceName, nature: editor.newSourceNature, clientID: editor.newSourceClientId)?.id
        }
        guard let sourceID else { return false }
        let draft = AgreementDraft(
            sourceId: sourceID, projectId: editor.projectId, title: editor.title, currency: editor.currency,
            totalMinor: total, plan: editor.plan(locale: locale), terms: editor.terms)
        guard create(draft) else { return false }
        self.editor = nil
        return true
    }

    @discardableResult
    private func create(_ draft: AgreementDraft) -> Bool {
        attempt {
            let agreement = try database.createAgreement(draft, in: workspaceID, today: today, context: context())
            registerUndo(L("Criar contrato")) { model in
                model.attempt {
                    try model.database.deleteAgreement(agreement.id, context: model.context())
                    model.registerUndo(L("Criar contrato")) { $0.create(draft) }
                }
            }
        }
    }

    /// Contracts of a project, oldest first. A project is paid when it has at least one.
    public func agreements(of projectID: Project.ID) -> [FinancialAgreement] {
        ledger.agreements.filter { $0.projectId == projectID }.sorted { $0.createdAt < $1.createdAt }
    }

    public func isPaid(_ projectID: Project.ID) -> Bool { ledger.agreements.contains { $0.projectId == projectID } }

    /// Contracts tied to no project, which a project can take as its own.
    public var unlinkedAgreements: [FinancialAgreement] {
        ledger.agreements.filter { $0.projectId == nil }.sorted { $0.title < $1.title }
    }

    /// Ties an existing contract to a project, or unties it with nil. Undoable.
    @discardableResult
    public func link(_ agreementID: FinancialAgreement.ID, to projectID: Project.ID?) -> Bool {
        let previous = ledger.agreements.first { $0.id == agreementID }?.projectId
        return attempt {
            try database.linkAgreement(agreementID, to: projectID, context: context())
            registerUndo(projectID == nil ? L("Desligar contrato") : L("Ligar contrato")) {
                $0.link(agreementID, to: previous)
            }
        }
    }

    /// What a new total leaves to redistribute, without saving anything.
    public func renegotiationProposal(for id: FinancialAgreement.ID, newTotalMinor: Int)
        -> Result<Renegotiation, FinanceError>
    {
        let charges = ledger.receivables.filter { $0.agreementId == id }
        let received = Dictionary(uniqueKeysWithValues: charges.map { ($0.id, balances.received($0.id)) })
        do throws(FinanceError) {
            return .success(
                try Renegotiation.propose(charges: charges, received: received, newTotalMinor: newTotalMinor))
        } catch {
            return .failure(error)
        }
    }

    // A renegotiation is not undone with ⌘Z: its inverse is another renegotiation, kept as a revision.
    @discardableResult
    public func renegotiate(_ id: FinancialAgreement.ID, newTotalMinor: Int, lines: [PlanLine], reason: String) -> Bool
    {
        let version = ledger.agreements.first { $0.id == id }?.version
        return attempt {
            try database.renegotiate(
                id, newTotalMinor: newTotalMinor, lines: lines, reason: reason, expecting: version, context: context())
        }
    }

    // MARK: Charges and payments

    /// "Registrar receita": income with no charge waiting, counted once.
    @discardableResult
    public func recordIncome(
        sourceID: FinancialSource.ID, label: String, amountMinor: Int, on day: Day? = nil,
        method: Payment.Method? = nil, note: String = ""
    ) -> Bool {
        let day = day ?? today
        return attempt {
            let payment = try database.recordIncome(
                sourceId: sourceID, label: label, amountMinor: amountMinor, currency: ledger.baseCurrency, on: day,
                method: method, note: note, in: workspaceID, context: context())
            registerUndo(L("Registrar receita")) { model in
                model.attempt {
                    let bundle = try model.database.deletePayment(payment.id, context: model.context())
                    for allocation in bundle.allocations {
                        try model.database.deleteCharge(allocation.receivableId, context: model.context())
                    }
                    model.registerUndo(L("Registrar receita")) {
                        $0.recordIncome(
                            sourceID: sourceID, label: label, amountMinor: amountMinor, on: day, method: method,
                            note: note)
                    }
                }
            }
        }
    }

    @discardableResult
    public func addCharge(sourceID: FinancialSource.ID, label: String, amountMinor: Int, dueDay: Day) -> Bool {
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let charge = Receivable(
            workspaceId: workspaceID, sourceId: sourceID, label: label.isEmpty ? L("Cobrança") : label,
            amountMinor: amountMinor, currency: ledger.baseCurrency, dueDay: dueDay, createdAt: now())
        return add(charge)
    }

    @discardableResult
    private func add(_ charge: Receivable) -> Bool {
        attempt {
            try database.addCharge(charge, context: context())
            registerUndo(L("Adicionar cobrança")) { model in
                model.attempt {
                    try model.database.deleteCharge(charge.id, context: model.context())
                    model.registerUndo(L("Adicionar cobrança")) { $0.add(charge) }
                }
            }
        }
    }

    /// Changes the due date, the note, the label or the amount of a charge.
    @discardableResult
    public func updateCharge(_ id: Receivable.ID, _ mutate: @escaping @Sendable (inout Receivable) -> Void) -> Bool {
        guard let old = ledger.receivables.first(where: { $0.id == id }) else { return false }
        return attempt {
            try database.updateCharge(id, context: context(), mutate)
            registerUndo(L("Editar cobrança")) { model in
                model.updateCharge(id) {
                    $0.dueDay = old.dueDay
                    $0.note = old.note
                    $0.label = old.label
                    $0.amountMinor = old.amountMinor
                }
            }
        }
    }

    /// Cancels a charge with a reason, or opens it again with nil. Canceling forgives nothing by itself:
    /// it is the person saying this charge no longer stands.
    @discardableResult
    public func setChargeCanceled(_ id: Receivable.ID, reason: String?) -> Bool {
        let old = ledger.receivables.first { $0.id == id }?.cancelReason
        return attempt {
            try database.setChargeCanceled(id, reason: reason, context: context())
            registerUndo(reason == nil ? L("Reabrir cobrança") : L("Cancelar cobrança")) {
                $0.setChargeCanceled(id, reason: old)
            }
        }
    }

    /// Opens the payment form on a charge: the open balance, today.
    public func beginPayment(for id: Receivable.ID) {
        guard let row = row(id) else { return }
        let money = Money(minor: row.balanceMinor, currency: row.receivable.currency)
        let digits = money.currency.minorDigits
        payment = PaymentForm(
            receivableId: id, sourceId: row.receivable.sourceId, currency: money.currency,
            balanceMinor: row.balanceMinor,
            amountText: money.decimal.formatted(
                .number.precision(.fractionLength(digits)).grouping(.never).locale(locale)),
            day: today)
    }

    /// How much the amount in the form passes the balance, when it does. The form then offers to keep the
    /// difference as credit or to correct the value.
    public var paymentExcessMinor: Int? {
        guard let payment, let amount = Money.parse(payment.amountText, currency: payment.currency, locale: locale)
        else { return nil }
        return amount.minor > payment.balanceMinor ? amount.minor - payment.balanceMinor : nil
    }

    /// Registers what is in the payment form.
    @discardableResult
    public func registerPayment() -> Bool {
        guard let form = payment,
            let amount = Money.parse(form.amountText, currency: form.currency, locale: locale)?.minor
        else {
            report(FinanceError.zeroAmount)
            return false
        }
        let settles = min(amount, form.balanceMinor)
        let draft = PaymentDraft(
            sourceId: form.sourceId, receivedDay: form.day, amountMinor: amount, currency: form.currency,
            method: form.method, note: form.note,
            shares: settles > 0 ? [.init(receivableId: form.receivableId, amountMinor: settles)] : [],
            keepsCredit: form.keepsCredit)
        guard register(draft) else { return false }
        payment = nil
        return true
    }

    /// Registers a payment split among charges, as laid out in the advanced editor.
    @discardableResult
    public func register(_ draft: PaymentDraft) -> Bool {
        attempt {
            let payment = try database.registerPayment(draft, in: workspaceID, context: context())
            registerUndo(L("Registrar pagamento")) { $0.remove(payment.id) }
        }
    }

    private func remove(_ id: Payment.ID) {
        attempt {
            let bundle = try database.deletePayment(id, context: context())
            registerUndo(L("Registrar pagamento")) { model in
                model.attempt {
                    try model.database.restorePayment(bundle, context: model.context())
                    model.registerUndo(L("Registrar pagamento")) { $0.remove(id) }
                }
            }
        }
    }

    /// Uses credit of a payment to settle a charge. Its inverse is a refund or a correction, so it has no ⌘Z.
    @discardableResult
    public func allocate(_ paymentID: Payment.ID, to receivableID: Receivable.ID, amountMinor: Int) -> Bool {
        attempt { try database.allocate(paymentID, to: receivableID, amountMinor: amountMinor, context: context()) }
    }

    /// Changes a payment, keeping how it was and why it changed.
    @discardableResult
    public func correctPayment(
        _ id: Payment.ID, reason: String, _ mutate: @escaping @Sendable (inout Payment) -> Void
    ) -> Bool {
        guard let old = ledger.payments.first(where: { $0.id == id }) else { return false }
        return attempt {
            try database.correctPayment(id, reason: reason, expecting: old.version, context: context(), mutate)
            registerUndo(L("Corrigir pagamento")) { model in
                // Undoing is one more correction on the trail, not a rewrite of it.
                model.correctPayment(id, reason: L("Correção desfeita")) {
                    $0.receivedDay = old.receivedDay
                    $0.amountMinor = old.amountMinor
                    $0.currency = old.currency
                    $0.method = old.method
                    $0.note = old.note
                    $0.kind = old.kind
                    $0.sourceId = old.sourceId
                }
            }
        }
    }

    /// Registers money given back, on its own date.
    @discardableResult
    public func refund(_ paymentID: Payment.ID, amountMinor: Int, on day: Day? = nil, reason: String) -> Bool {
        let day = day ?? today
        return attempt {
            let refunds = try database.refund(
                paymentID, amountMinor: amountMinor, on: day, reason: reason, context: context())
            registerUndo(L("Registrar estorno")) { model in
                model.attempt {
                    try model.database.removeRefunds(refunds.map(\.id), context: model.context())
                    model.registerUndo(L("Registrar estorno")) {
                        $0.refund(paymentID, amountMinor: amountMinor, on: day, reason: reason)
                    }
                }
            }
        }
    }

    /// Keeps a document next to a payment or a charge. It changes no balance and registers no payment.
    /// The result says when the same file was attached before.
    public func attach(fileAt url: URL, to target: AttachmentTarget) -> AttachmentResult? {
        var result: AttachmentResult?
        attempt {
            result = try database.attach(fileAt: url, to: target, in: workspaceID, context: context())
            if result?.duplicateOf != nil {
                notice =
                    L(
                        "Este arquivo já estava anexado. Confira se não é o mesmo comprovante; nenhum pagamento foi registrado."
                    )
            }
        }
        return result
    }

    /// Files chosen in the panel or dropped from the Finder, kept next to a charge. Unreadable files are reported
    /// and skipped; the others are kept.
    @discardableResult
    public func attach(files urls: [URL], to id: Receivable.ID) -> [AttachmentResult] {
        urls.compactMap { url in
            // A file chosen in the panel or dropped comes with a security scope in the sandbox.
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return attach(fileAt: url, to: .receivable(id))
        }
    }

    /// The receipts of a charge: those kept with it and those kept with any of its payments.
    public func receipts(of id: Receivable.ID) -> [PaymentAttachment] {
        let payments = Set(payments(of: id).map(\.id))
        return ledger.attachments.filter {
            $0.receivableId == id || $0.paymentId.map(payments.contains) == true
        }
    }

    @discardableResult
    public func removeAttachment(_ id: PaymentAttachment.ID) -> Bool {
        attempt { try database.removeAttachment(id, context: context()) }
    }

    public func attachmentURL(of attachment: PaymentAttachment) -> URL { database.attachmentURL(of: attachment) }

    // MARK: Recurrences

    /// A rule ready for the form: monthly, first charge today, no amount yet.
    public func draftRecurrence(sourceID: FinancialSource.ID, nature: RevenueNature) -> RecurrenceRule {
        RecurrenceRule(
            workspaceId: workspaceID, sourceId: sourceID, title: "", nature: nature, currency: ledger.baseCurrency,
            startDay: today, amountMinor: 0, createdAt: now())
    }

    /// Creates or edits a rule. Charges that become due are written right away; charges from before today
    /// wait in `recomposition` for review.
    @discardableResult
    public func save(_ rule: RecurrenceRule) -> Bool {
        let old = ledger.rules.first { $0.id == rule.id }
        let done = attempt {
            try database.saveRecurrence(rule, context: context())
            registerUndo(old == nil ? L("Criar recorrência") : L("Editar recorrência")) { model in
                if let old {
                    model.save(old)
                } else {
                    model.attempt {
                        try model.database.deleteRecurrence(rule.id, context: model.context())
                        model.registerUndo(L("Criar recorrência")) { $0.save(rule) }
                    }
                }
            }
        }
        if done { reconcile() }
        return done
    }

    /// Stops new charges from `day` on, until `until` or until resumed. What is already owed stays.
    @discardableResult
    public func pause(_ id: RecurrenceRule.ID, from day: Day, until: Day? = nil) -> Bool {
        guard var rule = ledger.rules.first(where: { $0.id == id }) else { return false }
        rule.pauses.append(RecurrenceRule.Pause(from: day, until: until))
        return save(rule)
    }

    /// Ends an open pause: charges are due again from `day` on.
    @discardableResult
    public func resume(_ id: RecurrenceRule.ID, on day: Day) -> Bool {
        guard var rule = ledger.rules.first(where: { $0.id == id }) else { return false }
        rule.pauses = rule.pauses.compactMap { pause in
            guard pause.until == nil else { return pause }
            let last = day.addingCivil(days: -1)
            return last < pause.from ? nil : RecurrenceRule.Pause(from: pause.from, until: last)
        }
        return save(rule)
    }

    /// No charge after `day`. History and what is already owed stay.
    @discardableResult
    public func end(_ id: RecurrenceRule.ID, on day: Day) -> Bool {
        guard var rule = ledger.rules.first(where: { $0.id == id }) else { return false }
        rule.endDay = max(day, rule.startDay)
        return save(rule)
    }

    /// The charges already written that a new price from `day` on would change. Received ones never are.
    public func adjustmentPreview(for id: RecurrenceRule.ID, from day: Day) -> [ReceivableRow] {
        written(of: id).filter { $0.receivable.dueDay >= day && $0.receivedMinor == 0 }
    }

    /// Written charges still open that fall in a pause or after the end of the rule. Pausing does not
    /// cancel them; they are listed for the person to decide.
    public func chargesToReview(for id: RecurrenceRule.ID) -> [ReceivableRow] {
        guard let rule = ledger.rules.first(where: { $0.id == id }) else { return [] }
        return written(of: id).filter { row in
            row.balanceMinor > 0 && row.receivable.dueDay >= today
                && (rule.isPaused(on: row.receivable.dueDay) || rule.endDay.map { row.receivable.dueDay > $0 } == true)
        }
    }

    /// Applies a new price from `day` on.
    @discardableResult
    public func adjust(_ id: RecurrenceRule.ID, amountMinor: Int, from day: Day) -> Bool {
        guard let old = ledger.rules.first(where: { $0.id == id }) else { return false }
        let before = Dictionary(
            uniqueKeysWithValues: adjustmentPreview(for: id, from: day).map { ($0.id, $0.receivable.amountMinor) })
        return attempt {
            let changed = try database.adjustRecurrence(id, amountMinor: amountMinor, from: day, context: context())
            registerUndo(L("Reajustar recorrência")) { model in
                model.attempt {
                    var rule = old
                    // The version moved with the adjustment; the earlier content goes back as a new version.
                    rule.version = model.ledger.rules.first { $0.id == id }?.version ?? old.version
                    try model.database.saveRecurrence(rule, context: model.context())
                    for charge in changed {
                        guard let amount = before[charge.id] else { continue }
                        try model.database.updateCharge(charge.id, context: model.context()) { $0.amountMinor = amount }
                    }
                    model.registerUndo(L("Reajustar recorrência")) {
                        $0.adjust(id, amountMinor: amountMinor, from: day)
                    }
                }
            }
        }
    }

    /// Writes the charges waiting in `recomposition`. Running it twice writes nothing the second time.
    @discardableResult
    public func applyRecomposition() -> Bool {
        attempt {
            try database.generateRecurrenceCharges(
                in: workspaceID, today: today, context: ChangeContext(now: now(), actor: .automation, source: "finance")
            )
        }
    }

    /// Call when the screen appears and after rules change. Charges due from today on are written without
    /// asking; when charges from before today are missing, nothing is written until the person reviews them.
    public func reconcile() {
        refresh()
        guard isModuleActive else { return }
        // Only the charges from before today wait for review; the rest is written now either way.
        guard ledger.missingOccurrences(today: today).contains(where: { $0.occurrence.dueDay >= today }) else { return }
        attempt {
            try database.generateRecurrenceCharges(
                in: workspaceID, today: today, from: today,
                context: ChangeContext(now: now(), actor: .automation, source: "finance"))
        }
    }

    // MARK: Net worth

    @discardableResult
    public func save(_ item: NetWorthItem) -> Bool {
        attempt { try database.saveNetWorthItem(item, context: context()) }
    }

    public func draftItem(named name: String, category: NetWorthItem.Category) -> NetWorthItem {
        NetWorthItem(
            workspaceId: workspaceID, name: name, category: category, currency: ledger.baseCurrency, createdAt: now())
    }

    /// "Atualizar patrimônio": the active items with their last known balances, for `day`. An item never
    /// given a balance has no line; it is asked for, not assumed to be zero.
    public func draftSnapshot(on day: Day? = nil) -> NetWorthSnapshot {
        let day = day ?? today
        let last = ledger.snapshots.last { $0.day <= day }
        let active = Set(ledger.netWorthItems.filter { $0.archivedAt == nil }.map(\.id))
        return NetWorthSnapshot(
            workspaceId: workspaceID, day: day, coverage: last?.coverage ?? .complete,
            confirmsNoLiabilities: last?.confirmsNoLiabilities ?? false,
            lines: (last?.lines ?? []).filter { active.contains($0.itemId) }, createdAt: now())
    }

    /// Saves the balances of a date as a new version of that date.
    @discardableResult
    public func save(_ snapshot: NetWorthSnapshot) -> Bool {
        attempt {
            let saved = try database.saveNetWorthSnapshot(snapshot, context: context())
            registerUndo(L("Atualizar patrimônio")) { model in
                model.attempt {
                    try model.database.deleteNetWorthSnapshot(saved.id, context: model.context())
                    model.registerUndo(L("Atualizar patrimônio")) { $0.save(snapshot) }
                }
            }
        }
    }

    // MARK: Plumbing

    func context() -> ChangeContext { ChangeContext(now: now(), source: "finance") }

    private func written(of id: RecurrenceRule.ID) -> [ReceivableRow] {
        var all = FinanceFilter()
        all.period = .all
        return ledger.rows(all, balances: balances, today: today).filter { $0.receivable.recurrenceId == id }
    }

    func registerUndo(_ actionName: String, _ inverse: @escaping @MainActor (FinanceModel) -> Void) {
        guard let undoManager else { return }
        undoManager.beginUndoGrouping()
        // The inverse goes through the same actions, which register the redo.
        undoManager.registerUndo(withTarget: self) { model in MainActor.assumeIsolated { inverse(model) } }
        undoManager.setActionName(actionName)
        undoManager.endUndoGrouping()
    }

    /// Runs a write. With the module off nothing is written: the data stays readable and exportable.
    @discardableResult
    func attempt(_ operation: () throws -> Void) -> Bool {
        guard isModuleActive else {
            report(FinanceError.moduleDisabled)
            return false
        }
        do {
            try operation()
            refresh()
            return true
        } catch {
            report(error)
            return false
        }
    }

    func report(_ error: any Error) {
        // The log names the failure and never an amount.
        Self.log.error("finance failed: \(String(describing: type(of: error)), privacy: .public)")
        errorMessage = (error as? FinanceError)?.message ?? describe(error)
    }

    private func persist() {
        defaults?.set(try? JSONEncoder().encode(state), forKey: Self.stateKey)
    }

    /// Reads now instead of waiting for the observation, so the screen shows the app's own write at once.
    public func refresh() {
        do { receive(try database.finance(for: workspaceID)) } catch { report(error) }
    }

    private func receive(_ new: FinanceLedger) {
        ledger = new
        isModuleActive = ((try? database.moduleStates(for: workspaceID))?[.finance] ?? .active) == .active
        recompute()
    }

    private func recompute() {
        let today = today
        balances = LedgerBalances(ledger)
        let dashboard = ledger.preferences.dashboard
        rows = ledger.rows(filter, balances: balances, today: today)
        groups = ledger.groups(rows, by: grouping)
        var open = FinanceFilter()
        open.period = .all
        open.phases = [.scheduled, .dueToday, .overdue]
        let pending = ledger.rows(open, balances: balances, today: today)
        upcoming = pending.filter { $0.receivable.dueDay >= today }
        let weekStart = calendar.firstWeekday
        trend = FinanceMetrics.trend(
            ledger, balances: balances, months: dashboard.trendMonths, today: today, scope: filter,
            granularity: dashboard.trendGrouping, weekStart: weekStart)
        // Charts the person did not turn on cost nothing (200 ms with 20 thousand records).
        let shown = Set(dashboard.sections.filter(\.isVisible).map(\.section))
        (sourceOrder, sourceSlices) =
            shown.contains(.sourceTrend)
            ? FinanceMetrics.trendBySource(
                ledger, balances: balances, months: dashboard.trendMonths, today: today, scope: filter,
                granularity: dashboard.trendGrouping, weekStart: weekStart) : ([], [])
        recurringHistory =
            shown.contains(.recurring)
            ? FinanceMetrics.recurringHistory(ledger, months: dashboard.trendMonths, today: today) : []
        let expectation =
            shown.contains(.expected)
            ? FinanceMetrics.expected(ledger, balances: balances, months: dashboard.trendMonths, today: today) : nil
        expected = expectation?.points ?? []
        expectedOverdue = expectation?.overdue
        composition =
            shown.contains(.composition)
            ? FinanceMetrics.composition(
                ledger, balances: balances, in: filter.period.span(today: today), scope: filter) : []
        sources = FinanceMetrics.bySource(ledger, balances: balances, in: filter.period.span(today: today))
            .map { SourceShare(source: $0.source, received: $0.received) }
        let rates = RateBook(ledger.rates)
        netWorth = NetWorthEngine.monthly(
            snapshots: ledger.snapshots, items: ledger.netWorthItems, base: ledger.baseCurrency,
            from: .civil(monthIndex: today.monthIndex - max(dashboard.trendMonths, 1) + 1, day: 1), through: today,
            rates: rates)
        position = ledger.snapshots.last { $0.day <= today }.map {
            NetWorthEngine.position(of: $0, items: ledger.netWorthItems, base: ledger.baseCurrency, rates: rates)
        }
        indicators = dashboard.indicators.map { value(of: $0, today: today) }
        recurrences = ledger.rules.map { recurrenceRow($0, today: today) }
        // With the module off nothing asks for attention: no reminders, no review, no prompts.
        reminders = FinanceReminders.plan(
            rows: pending, today: today, preference: ledger.preferences.reminders, isModuleActive: isModuleActive)
        syncReminders(pending: pending)
        let missing = isModuleActive ? ledger.missingOccurrences(today: today) : []
        recomposition =
            missing.contains { $0.occurrence.dueDay < today }
            ? missing.map { PendingOccurrence(ruleID: $0.rule.id, title: $0.rule.title, occurrence: $0.occurrence) }
            : []
    }

    /// Plans the next delivery with the companion's quiet hours and hands it to the system when it changed.
    /// Reconciled on every refresh, so coming back to the app corrects what was scheduled.
    private func syncReminders(pending: [ReceivableRow]? = nil) {
        guard let reminderScheduler else { return }
        let rows =
            pending
            ?? {
                var open = FinanceFilter()
                open.period = .all
                open.phases = [.scheduled, .dueToday, .overdue]
                return ledger.rows(open, balances: balances, today: today)
            }()
        let quiet = (try? database.followPreferences(for: workspaceID)) ?? FollowPreferences()
        let next = FinanceReminders.schedule(
            rows: rows, now: now(), calendar: calendar, quiet: quiet, preference: ledger.preferences.reminders,
            isModuleActive: isModuleActive)
        guard next != scheduledReminders else { return }
        scheduledReminders = next
        let previous = reminderSync
        reminderSync = Task {
            await previous?.value
            await reminderScheduler.replace(next, prefix: "finance.")
        }
    }

    private func recurrenceRow(_ rule: RecurrenceRule, today: Day) -> RecurrenceRow {
        let charges = ledger.receivables.filter { $0.recurrenceId == rule.id }
        let next = RecurrenceEngine.occurrences(of: rule, through: .civil(monthIndex: today.monthIndex + 13, day: 28))
            .first { $0.dueDay >= today }
        return RecurrenceRow(
            rule: rule, source: ledger.source(rule.sourceId), status: rule.status(on: today), next: next,
            monthlyValue: RecurrenceEngine.monthlyValue(of: rule, on: today),
            receivedMinor: charges.reduce(0) { $0 + balances.received($1.id) },
            pendingMinor: charges.reduce(0) { $0 + balances.balance(of: $1) })
    }

    private func value(of indicator: FinanceDashboard.Indicator, today: Day) -> IndicatorValue {
        let span = filter.period.span(today: today)
        var value = IndicatorValue(indicator: indicator)
        switch indicator {
        case .received:
            let current = FinanceMetrics.received(ledger, balances: balances, in: span, scope: filter)
            value.amount = current.total
            value.paymentIDs = current.paymentIDs
            if let previous = filter.period.previous(today: today) {
                let before = FinanceMetrics.received(ledger, balances: balances, in: previous, scope: filter).total
                value.change = FinanceChange(current: current.total.minor, previous: before.minor)
            }
        case .receivable:
            let current = FinanceMetrics.receivable(ledger, balances: balances, today: today, scope: filter)
            value.amount = current.total
            value.receivableIDs = current.receivableIDs
        case .mrr, .recurringIncome:
            let monthAgo = Day.civil(monthIndex: today.monthIndex - 1, day: today.dayOfMonth)
            let measure = indicator == .mrr ? FinanceMetrics.mrr : FinanceMetrics.recurringIncome
            let current = measure(ledger, today)
            value.amount = current.total
            value.ruleIDs = current.ruleIDs
            value.change = FinanceChange(current: current.total.minor, previous: measure(ledger, monthAgo).total.minor)
            value.isIncomplete = !current.excludedRuleIDs.isEmpty
        case .netWorth:
            value.amount = position?.net
            value.isIncomplete = position.map { !$0.isComplete } ?? false
            let earlier = netWorth.dropLast().last { $0.position != nil }?.position
            if let position, let earlier, earlier.day != position.day {
                value.change = FinanceChange(current: position.net.minor, previous: earlier.net.minor)
            }
        case .contracted:
            value.amount = FinanceMetrics.contracted(ledger)
        case .recurringReceived:
            value.amount = FinanceMetrics.recurringReceived(ledger, in: span)
        case .forecast:
            let ahead = PlannedSpan(start: today, end: .civil(monthIndex: today.monthIndex + 1, day: 31))
            let forecast = FinanceMetrics.forecast(ledger, balances: balances, in: ahead, today: today)
            var total = forecast.scheduled
            total.add(forecast.projected)
            value.amount = total
        }
        if let amount = value.amount, !amount.isComplete { value.isIncomplete = true }
        return value
    }
}
