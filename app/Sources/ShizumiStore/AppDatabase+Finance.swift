import Foundation
import GRDB
import ShizumiCore
import ShizumiLocalization

/// Persistence for the finance module: sources, contracts, charges and payments.
/// The action log names what changed and never carries an amount.
extension AppDatabase {
    static let financePreferencesKey = "finance.preferences"

    // MARK: Read

    public func finance(for workspaceID: Workspace.ID) throws -> FinanceLedger {
        try read { db in try Self.finance(db, workspaceID) }
    }

    @MainActor
    public func observeFinance(
        for workspaceID: Workspace.ID, onError: @escaping @MainActor (any Error) -> Void,
        onChange: @escaping @MainActor (FinanceLedger) -> Void
    ) -> ObservationToken {
        let observation = ValueObservation.tracking { db in try Self.finance(db, workspaceID) }.removeDuplicates()
        return ObservationToken(
            observation.start(in: writer, scheduling: .immediate, onError: onError, onChange: onChange))
    }

    // Every record of the workspace is read on each change.
    static func finance(_ db: Database, _ workspace: Workspace.ID) throws -> FinanceLedger {
        let scoped = Column("workspaceId") == workspace
        var ledger = FinanceLedger()
        let stored = try String.fetchOne(
            db, sql: "SELECT value FROM setting WHERE workspaceId = ? AND key = ?",
            arguments: [workspace, financePreferencesKey])
        ledger.preferences =
            stored.flatMap { try? JSONDecoder().decode(FinancePreferences.self, from: Data($0.utf8)) }
            ?? FinancePreferences()
        ledger.sources = try FinancialSource.filter(scoped).order(Column("name"), Column("createdAt")).fetchAll(db)
        ledger.categories = try RevenueCategory.filter(scoped).order(Column("label")).fetchAll(db)
        ledger.agreements = try FinancialAgreement.filter(scoped).order(Column("createdAt")).fetchAll(db)
        ledger.agreementRevisions = try AgreementRevision.fetchAll(
            db,
            sql: """
                SELECT r.* FROM agreementRevision r JOIN financialAgreement a ON a.id = r.agreementId
                WHERE a.workspaceId = ? ORDER BY r.createdAt, r.number
                """, arguments: [workspace])
        ledger.rules = try RecurrenceRule.filter(scoped).order(Column("createdAt")).fetchAll(db)
        ledger.receivables = try Receivable.filter(scoped).order(Column("dueDay"), Column("createdAt")).fetchAll(db)
        ledger.payments = try Payment.filter(scoped).order(Column("receivedDay"), Column("createdAt")).fetchAll(db)
        ledger.allocations = try PaymentAllocation.fetchAll(
            db,
            sql: """
                SELECT a.* FROM paymentAllocation a JOIN payment p ON p.id = a.paymentId
                WHERE p.workspaceId = ? ORDER BY a.rowid
                """, arguments: [workspace])
        ledger.refunds = try Refund.fetchAll(
            db,
            sql: """
                SELECT r.* FROM refund r JOIN payment p ON p.id = r.paymentId
                WHERE p.workspaceId = ? ORDER BY r.day, r.rowid
                """, arguments: [workspace])
        ledger.attachments = try PaymentAttachment.filter(scoped).order(Column("createdAt")).fetchAll(db)
        ledger.netWorthItems = try NetWorthItem.filter(scoped).order(Column("createdAt")).fetchAll(db)
        ledger.snapshots = try NetWorthSnapshot.filter(scoped && Column("isCurrent") == true).order(Column("day"))
            .fetchAll(db)
        ledger.projects = try Project.filter(scoped).order(Column("name")).fetchAll(db)
        ledger.clients = try ClientOrganization.filter(scoped).order(Column("name")).fetchAll(db)
        let links = try ClientProjectLink.filter(ledger.projects.map(\.id).contains(Column("projectId"))).fetchAll(db)
        ledger.projectClients = Dictionary(
            links.map { ($0.projectId, $0.clientId) }, uniquingKeysWith: { first, _ in first })
        ledger.movements = try Movement.filter(scoped).order(Column("day"), Column("createdAt")).fetchAll(db)
        ledger.rates = try ExchangeRate.filter(scoped).order(Column("createdAt")).fetchAll(db)
        return ledger
    }

    public func saveFinancePreferences(_ preferences: FinancePreferences, for workspaceID: Workspace.ID) throws {
        try saveSetting(preferences, key: Self.financePreferencesKey, for: workspaceID)
    }

    /// Checked inside the transaction of every job, so a queued run started before the module was
    /// turned off still does nothing.
    static func isFinanceActive(_ db: Database, _ workspace: Workspace.ID) throws -> Bool {
        let record = try ModulePreferenceRecord.filter(
            Column("workspaceId") == workspace && Column("moduleId") == ModuleID.finance
        ).fetchOne(db)
        return (record?.operationalState ?? .active) == .active
    }

    // MARK: Sources and categories

    @discardableResult
    public func saveSource(_ source: FinancialSource, context: ChangeContext) throws -> FinancialSource {
        var source = source
        source.name = source.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.name.isEmpty else { throw FinanceError.emptyName }
        return try write("finance.source.save") { [source] db in
            var source = source
            let old = try FinancialSource.fetchOne(db, id: source.id)
            guard source != old else { return source }
            if let client = source.clientId {
                guard try ClientOrganization.fetchOne(db, id: client)?.workspaceId == source.workspaceId else {
                    throw ClientError.clientNotFound
                }
            }
            source.version = (old?.version ?? 0) + 1
            source.createdAt = old?.createdAt ?? source.createdAt
            try source.save(db)
            try Self.log(
                db, context, source.workspaceId, "financialSource", source.id.description,
                old == nil ? "finance.source.create" : "finance.source.update")
            return source
        }
    }

    @discardableResult
    public func saveCategory(_ category: RevenueCategory, context: ChangeContext) throws -> RevenueCategory {
        var category = category
        category.label = category.label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !category.label.isEmpty else { throw FinanceError.emptyName }
        return try write("finance.category.save") { [category] db in
            let isNew = try RevenueCategory.fetchOne(db, id: category.id) == nil
            try category.save(db)
            try Self.log(
                db, context, category.workspaceId, "revenueCategory", category.id.description,
                isNew ? "finance.category.create" : "finance.category.update")
            return category
        }
    }

    // MARK: Contracts

    /// Saves the contract and every charge of its plan in one transaction. The plan must close on the total.
    @discardableResult
    public func createAgreement(
        _ draft: AgreementDraft, in workspaceID: Workspace.ID, today: Day, context: ChangeContext
    ) throws -> FinancialAgreement {
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw FinanceError.emptyName }
        let lines = try draft.plan.lines(totalMinor: draft.totalMinor)
        return try write("finance.agreement.create") { db in
            guard try FinancialSource.fetchOne(db, id: draft.sourceId) != nil else { throw FinanceError.sourceNotFound }
            let agreement = FinancialAgreement(
                workspaceId: workspaceID, sourceId: draft.sourceId, projectId: draft.projectId, title: title,
                currency: draft.currency, totalMinor: draft.totalMinor, plan: draft.plan, terms: draft.terms,
                effectiveFrom: today, createdAt: context.now)
            try agreement.insert(db)
            try AgreementRevision(
                agreementId: agreement.id, number: 1, totalMinor: agreement.totalMinor, reason: L("Contrato criado"),
                createdAt: context.now
            ).insert(db)
            for line in lines { try Self.charge(line, of: agreement, context).insert(db) }
            try Self.log(
                db, context, workspaceID, "financialAgreement", agreement.id.description, "finance.agreement.create")
            return agreement
        }
    }

    /// Changes the total. Charges that already have a payment stay as they are; open ones with no payment
    /// are canceled with the reason and replaced by `lines`, which must add up to what is left to charge.
    /// No payment is touched.
    @discardableResult
    public func renegotiate(
        _ id: FinancialAgreement.ID, newTotalMinor: Int, lines: [PlanLine], reason: String,
        expecting version: Int? = nil, context: ChangeContext
    ) throws -> FinancialAgreement {
        try write("finance.agreement.renegotiate") { db in
            guard var agreement = try FinancialAgreement.fetchOne(db, id: id) else {
                throw FinanceError.agreementNotFound
            }
            if let version, version != agreement.version { throw FinanceError.versionConflict }
            let charges = try Receivable.filter(Column("agreementId") == id).fetchAll(db)
            var received: [Receivable.ID: Int] = [:]
            for charge in charges { received[charge.id] = try Self.received(db, charge.id) }
            let proposal = try Renegotiation.propose(charges: charges, received: received, newTotalMinor: newTotalMinor)
            guard lines.allSatisfy({ $0.amountMinor > 0 }) else { throw FinanceError.zeroAmount }
            let rest = proposal.openMinor - lines.reduce(0) { $0 + $1.amountMinor }
            guard rest == 0 else { throw FinanceError.planDoesNotMatchTotal(undistributedMinor: rest) }
            agreement.totalMinor = newTotalMinor
            agreement.revision += 1
            agreement.version += 1
            agreement.updatedAt = context.now
            for var charge in proposal.replaceable {
                charge.canceledAt = context.now
                charge.cancelReason = L("Substituída na revisão {1} do contrato", agreement.revision)
                charge.version += 1
                try charge.update(db)
            }
            for line in lines { try Self.charge(line, of: agreement, context).insert(db) }
            try agreement.update(db)
            try AgreementRevision(
                agreementId: id, number: agreement.revision, totalMinor: newTotalMinor, reason: reason,
                createdAt: context.now
            ).insert(db)
            try Self.log(
                db, context, agreement.workspaceId, "financialAgreement", id.description,
                "finance.agreement.renegotiate")
            return agreement
        }
    }

    /// Ties a contract to a project, or unties it with nil. Its charges follow through the contract:
    /// the project keeps no copy of any amount.
    @discardableResult
    public func linkAgreement(
        _ id: FinancialAgreement.ID, to projectID: Project.ID?, context: ChangeContext
    ) throws -> FinancialAgreement {
        try write("finance.agreement.link") { db in
            guard var agreement = try FinancialAgreement.fetchOne(db, id: id) else {
                throw FinanceError.agreementNotFound
            }
            guard agreement.projectId != projectID else { return agreement }
            agreement.projectId = projectID
            agreement.version += 1
            agreement.updatedAt = context.now
            try agreement.update(db)
            try Self.log(
                db, context, agreement.workspaceId, "financialAgreement", id.description, "finance.agreement.link")
            return agreement
        }
    }

    /// Removes a contract that has no payment yet, with its charges. Used to take back a creation.
    public func deleteAgreement(_ id: FinancialAgreement.ID, context: ChangeContext) throws {
        try write("finance.agreement.delete") { db in
            guard let agreement = try FinancialAgreement.fetchOne(db, id: id) else {
                throw FinanceError.agreementNotFound
            }
            let paid = try Int.fetchOne(
                db,
                sql: """
                    SELECT COUNT(*) FROM paymentAllocation a JOIN receivable r ON r.id = a.receivableId
                    WHERE r.agreementId = ?
                    """, arguments: [id])
            guard paid == 0 else { throw FinanceError.amountBelowAllocated }
            try agreement.delete(db)
            try Self.log(
                db, context, agreement.workspaceId, "financialAgreement", id.description, "finance.agreement.delete")
        }
    }

    static func charge(_ line: PlanLine, of agreement: FinancialAgreement, _ context: ChangeContext) -> Receivable {
        Receivable(
            workspaceId: agreement.workspaceId, sourceId: agreement.sourceId, agreementId: agreement.id,
            label: line.label, amountMinor: line.amountMinor, currency: agreement.currency, dueDay: line.dueDay,
            // A custom line already shows its note as the label.
            note: line.kind == .custom ? "" : line.note, createdAt: context.now)
    }

    // MARK: Charges

    /// A charge outside any contract or recurrence.
    @discardableResult
    public func addCharge(_ receivable: Receivable, context: ChangeContext) throws -> Receivable {
        guard receivable.amountMinor >= 0 else { throw FinanceError.negativeAmount }
        guard receivable.amountMinor > 0 else { throw FinanceError.zeroAmount }
        return try write("finance.charge.add") { db in
            guard try FinancialSource.fetchOne(db, id: receivable.sourceId) != nil else {
                throw FinanceError.sourceNotFound
            }
            try receivable.insert(db)
            try Self.log(
                db, context, receivable.workspaceId, "receivable", receivable.id.description, "finance.charge.add")
            return receivable
        }
    }

    /// Changes the due date, the note or the amount. The amount cannot go below what already arrived.
    @discardableResult
    public func updateCharge(
        _ id: Receivable.ID, context: ChangeContext, _ mutate: @Sendable (inout Receivable) -> Void
    ) throws -> Receivable {
        try write("finance.charge.update") { db in
            guard let old = try Receivable.fetchOne(db, id: id) else { throw FinanceError.receivableNotFound }
            var charge = old
            mutate(&charge)
            guard charge != old else { return old }
            guard charge.amountMinor > 0 else { throw FinanceError.zeroAmount }
            guard charge.amountMinor >= (try Self.received(db, id)) else { throw FinanceError.amountBelowAllocated }
            charge.version = old.version + 1
            try charge.update(db)
            try Self.log(db, context, charge.workspaceId, "receivable", id.description, "finance.charge.update")
            return charge
        }
    }

    /// Cancels a charge and keeps it, with the reason. What was already paid for it stays recorded.
    /// A nil reason opens it again.
    @discardableResult
    public func setChargeCanceled(
        _ id: Receivable.ID, reason: String?, context: ChangeContext
    ) throws -> Receivable {
        try write("finance.charge.cancel") { db in
            guard var charge = try Receivable.fetchOne(db, id: id) else { throw FinanceError.receivableNotFound }
            charge.canceledAt = reason == nil ? nil : context.now
            charge.cancelReason = reason
            charge.version += 1
            try charge.update(db)
            try Self.log(
                db, context, charge.workspaceId, "receivable", id.description,
                reason == nil ? "finance.charge.reopen" : "finance.charge.cancel")
            return charge
        }
    }

    /// Removes a charge typed in by hand that has no payment. A charge written by a recurrence is canceled
    /// instead: deleting it would make the next generation write it again.
    @discardableResult
    public func deleteCharge(_ id: Receivable.ID, context: ChangeContext) throws -> Receivable {
        try write("finance.charge.delete") { db in
            guard let charge = try Receivable.fetchOne(db, id: id) else { throw FinanceError.receivableNotFound }
            guard charge.recurrenceId == nil else { throw FinanceError.chargeIsGenerated }
            let used = try PaymentAllocation.filter(Column("receivableId") == id).fetchCount(db)
            guard used == 0 else { throw FinanceError.amountBelowAllocated }
            try db.execute(sql: "DELETE FROM refund WHERE receivableId = ?", arguments: [id])
            try charge.delete(db)
            try Self.log(db, context, charge.workspaceId, "receivable", id.description, "finance.charge.delete")
            return charge
        }
    }

    // MARK: Payments

    /// Registers money that arrived and what it settles. Allocations never pass a charge's balance or the
    /// payment itself; revenue left over is refused unless it is kept as credit on purpose.
    @discardableResult
    public func registerPayment(
        _ draft: PaymentDraft, in workspaceID: Workspace.ID, context: ChangeContext
    ) throws -> Payment {
        guard draft.amountMinor >= 0 else { throw FinanceError.negativeAmount }
        guard draft.amountMinor > 0 else { throw FinanceError.zeroAmount }
        return try write("finance.payment.register") { db in
            guard try FinancialSource.fetchOne(db, id: draft.sourceId) != nil else { throw FinanceError.sourceNotFound }
            let payment = Payment(
                workspaceId: workspaceID, sourceId: draft.sourceId, kind: draft.kind, receivedDay: draft.receivedDay,
                amountMinor: draft.amountMinor, currency: draft.currency, method: draft.method,
                note: draft.note.trimmingCharacters(in: .whitespacesAndNewlines), createdAt: context.now)
            try payment.insert(db)
            var allocated = 0
            for share in draft.shares {
                allocated += share.amountMinor
                guard allocated <= payment.amountMinor else { throw FinanceError.allocationExceedsPayment }
                try Self.allocate(db, payment, share.receivableId, share.amountMinor)
            }
            let credit = payment.amountMinor - allocated
            if credit > 0, payment.kind == .revenue, !draft.keepsCredit {
                throw FinanceError.exceedsBalance(creditMinor: credit)
            }
            try Self.log(db, context, workspaceID, "payment", payment.id.description, "finance.payment.register")
            return payment
        }
    }

    /// Income with no charge waiting for it: the charge and its full payment are written together, so the
    /// money is counted once and is never left as loose credit.
    @discardableResult
    public func recordIncome(
        sourceId: FinancialSource.ID, label: String, amountMinor: Int, currency: Currency = .brl, on day: Day,
        method: Payment.Method? = nil, note: String = "", in workspaceID: Workspace.ID, context: ChangeContext
    ) throws -> Payment {
        guard amountMinor >= 0 else { throw FinanceError.negativeAmount }
        guard amountMinor > 0 else { throw FinanceError.zeroAmount }
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return try write("finance.income.record") { db in
            guard try FinancialSource.fetchOne(db, id: sourceId) != nil else { throw FinanceError.sourceNotFound }
            let charge = Receivable(
                workspaceId: workspaceID, sourceId: sourceId, label: label.isEmpty ? L("Receita") : label,
                amountMinor: amountMinor, currency: currency, dueDay: day, createdAt: context.now)
            try charge.insert(db)
            let payment = Payment(
                workspaceId: workspaceID, sourceId: sourceId, receivedDay: day, amountMinor: amountMinor,
                currency: currency, method: method, note: note.trimmingCharacters(in: .whitespacesAndNewlines),
                createdAt: context.now)
            try payment.insert(db)
            try Self.allocate(db, payment, charge.id, amountMinor)
            try Self.log(db, context, workspaceID, "payment", payment.id.description, "finance.income.record")
            return payment
        }
    }

    /// Uses credit of a payment already registered to settle a charge.
    public func allocate(
        _ paymentID: Payment.ID, to receivableID: Receivable.ID, amountMinor: Int, context: ChangeContext
    ) throws {
        try write("finance.payment.allocate") { db in
            guard let payment = try Payment.fetchOne(db, id: paymentID) else { throw FinanceError.paymentNotFound }
            guard amountMinor <= (try Self.credit(db, payment)) else { throw FinanceError.allocationExceedsPayment }
            try Self.allocate(db, payment, receivableID, amountMinor)
            try Self.log(db, context, payment.workspaceId, "payment", paymentID.description, "finance.payment.allocate")
        }
    }

    /// Changes a payment and keeps how it was, who changed it and why. The amount cannot go below what
    /// the payment already settles.
    @discardableResult
    public func correctPayment(
        _ id: Payment.ID, reason: String, expecting version: Int? = nil, context: ChangeContext,
        _ mutate: @Sendable (inout Payment) -> Void
    ) throws -> Payment {
        try write("finance.payment.correct") { db in
            guard let old = try Payment.fetchOne(db, id: id) else { throw FinanceError.paymentNotFound }
            if let version, version != old.version { throw FinanceError.versionConflict }
            var payment = old
            mutate(&payment)
            guard payment != old else { return old }
            guard payment.amountMinor > 0 else { throw FinanceError.zeroAmount }
            let allocated = try Self.sum(db, "paymentAllocation", where: "paymentId = ?", [id])
            let creditRefunds = try Self.sum(db, "refund", where: "paymentId = ? AND receivableId IS NULL", [id])
            guard payment.amountMinor >= allocated + creditRefunds else { throw FinanceError.amountBelowAllocated }
            if payment.currency != old.currency, allocated > 0 { throw FinanceError.currencyMismatch }
            guard try FinancialSource.fetchOne(db, id: payment.sourceId) != nil else {
                throw FinanceError.sourceNotFound
            }
            payment.version = old.version + 1
            try payment.update(db)
            try PaymentRevision(
                paymentId: id, version: old.version, previous: old, reason: reason, actor: context.actor,
                createdAt: context.now
            ).insert(db)
            try Self.log(db, context, payment.workspaceId, "payment", id.description, "finance.payment.correct")
            return payment
        }
    }

    public func paymentRevisions(for id: Payment.ID) throws -> [PaymentRevision] {
        try read { db in
            try PaymentRevision.filter(Column("paymentId") == id).order(Column("version").desc).fetchAll(db)
        }
    }

    /// Gives money back, on its own date. Credit that settled nothing goes first; after it, the charges
    /// this payment settled open again from the latest due date backwards, so older debts stay settled.
    /// The payment itself is never changed or removed.
    @discardableResult
    public func refund(
        _ paymentID: Payment.ID, amountMinor: Int, on day: Day, reason: String, context: ChangeContext
    ) throws -> [Refund] {
        guard amountMinor >= 0 else { throw FinanceError.negativeAmount }
        guard amountMinor > 0 else { throw FinanceError.zeroAmount }
        return try write("finance.payment.refund") { db in
            guard let payment = try Payment.fetchOne(db, id: paymentID) else { throw FinanceError.paymentNotFound }
            let refunded = try Self.sum(db, "refund", where: "paymentId = ?", [paymentID])
            guard amountMinor <= payment.amountMinor - refunded else { throw FinanceError.refundExceedsPayment }
            var left = amountMinor
            var result: [Refund] = []
            func give(_ amount: Int, _ receivable: Receivable.ID?) throws {
                let take = min(amount, left)
                guard take > 0 else { return }
                let refund = Refund(
                    paymentId: paymentID, receivableId: receivable, day: day, amountMinor: take, reason: reason,
                    createdAt: context.now)
                try refund.insert(db)
                result.append(refund)
                left -= take
            }
            try give(try Self.credit(db, payment), nil)
            let settled = try Row.fetchAll(
                db,
                sql: """
                    SELECT a.receivableId, SUM(a.amountMinor) AS amount FROM paymentAllocation a
                    JOIN receivable r ON r.id = a.receivableId WHERE a.paymentId = ?
                    GROUP BY a.receivableId ORDER BY r.dueDay DESC, r.createdAt DESC
                    """, arguments: [paymentID])
            for row in settled {
                let receivable: Receivable.ID = row["receivableId"]
                let already = try Self.sum(
                    db, "refund", where: "paymentId = ? AND receivableId = ?", [paymentID, receivable])
                let amount: Int = row["amount"]
                try give(amount - already, receivable)
            }
            try Self.log(db, context, payment.workspaceId, "payment", paymentID.description, "finance.payment.refund")
            return result
        }
    }

    /// Takes back refunds registered by mistake. Used only to undo `refund` right after it.
    public func removeRefunds(_ ids: [Refund.ID], context: ChangeContext) throws {
        try write("finance.payment.refund.remove") { db in
            for id in ids {
                guard let refund = try Refund.fetchOne(db, id: id),
                    let payment = try Payment.fetchOne(db, id: refund.paymentId)
                else { continue }
                // Giving the money back to a charge must still fit its balance.
                if let receivable = refund.receivableId,
                    let charge = try Receivable.fetchOne(db, id: receivable),
                    try Self.received(db, receivable) + refund.amountMinor > charge.amountMinor
                {
                    throw FinanceError.allocationExceedsBalance
                }
                try refund.delete(db)
                try Self.log(
                    db, context, payment.workspaceId, "payment", payment.id.description, "finance.payment.refund.remove"
                )
            }
        }
    }

    /// Removes a payment and returns everything that hung from it, so it can be put back exactly.
    // Files of its attachments stay on disk for the restore.
    @discardableResult
    public func deletePayment(_ id: Payment.ID, context: ChangeContext) throws -> PaymentBundle {
        try write("finance.payment.delete") { db in
            guard let payment = try Payment.fetchOne(db, id: id) else { throw FinanceError.paymentNotFound }
            let owned = Column("paymentId") == id
            let bundle = PaymentBundle(
                payment: payment, allocations: try PaymentAllocation.filter(owned).fetchAll(db),
                refunds: try Refund.filter(owned).fetchAll(db),
                revisions: try PaymentRevision.filter(owned).fetchAll(db),
                attachments: try PaymentAttachment.filter(owned).fetchAll(db))
            try payment.delete(db)
            try Self.log(db, context, payment.workspaceId, "payment", id.description, "finance.payment.delete")
            return bundle
        }
    }

    /// Puts back a payment removed with `deletePayment`. It fails when the charges no longer have room for it.
    public func restorePayment(_ bundle: PaymentBundle, context: ChangeContext) throws {
        try write("finance.payment.restore") { db in
            try bundle.payment.insert(db)
            for allocation in bundle.allocations {
                try Self.check(db, allocation.amountMinor, for: allocation.receivableId, bundle.payment.currency)
                try allocation.insert(db)
            }
            for refund in bundle.refunds { try refund.insert(db) }
            for revision in bundle.revisions { try revision.insert(db) }
            for attachment in bundle.attachments { try attachment.insert(db) }
            try Self.log(
                db, context, bundle.payment.workspaceId, "payment", bundle.payment.id.description,
                "finance.payment.restore")
        }
    }

    // MARK: Recurrences

    @discardableResult
    public func saveRecurrence(_ rule: RecurrenceRule, context: ChangeContext) throws -> RecurrenceRule {
        var rule = rule
        rule.title = rule.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rule.title.isEmpty else { throw FinanceError.emptyName }
        guard rule.cadence.isValid, rule.endDay.map({ $0 >= rule.startDay }) ?? true,
            rule.pauses.allSatisfy({ pause in pause.until.map { $0 >= pause.from } ?? true })
        else { throw FinanceError.invalidInterval }
        guard !rule.revisions.isEmpty, rule.revisions.allSatisfy({ $0.amountMinor > 0 }) else {
            throw FinanceError.zeroAmount
        }
        return try write("finance.recurrence.save") { [rule] db in
            var rule = rule
            guard try FinancialSource.fetchOne(db, id: rule.sourceId) != nil else { throw FinanceError.sourceNotFound }
            let old = try RecurrenceRule.fetchOne(db, id: rule.id)
            guard rule != old else { return rule }
            rule.version = (old?.version ?? 0) + 1
            rule.createdAt = old?.createdAt ?? rule.createdAt
            rule.updatedAt = context.now
            try rule.save(db)
            try Self.log(
                db, context, rule.workspaceId, "recurrenceRule", rule.id.description,
                old == nil ? "finance.recurrence.create" : "finance.recurrence.update")
            return rule
        }
    }

    /// Removes a rule with the charges it wrote, as long as none of them has a payment. Used to take back
    /// a creation; a rule with history is ended instead.
    public func deleteRecurrence(_ id: RecurrenceRule.ID, context: ChangeContext) throws {
        try write("finance.recurrence.delete") { db in
            guard let rule = try RecurrenceRule.fetchOne(db, id: id) else { throw FinanceError.recurrenceNotFound }
            let paid = try Int.fetchOne(
                db,
                sql: """
                    SELECT COUNT(*) FROM paymentAllocation a JOIN receivable r ON r.id = a.receivableId
                    WHERE r.recurrenceId = ?
                    """, arguments: [id])
            guard paid == 0 else { throw FinanceError.amountBelowAllocated }
            try Receivable.filter(Column("recurrenceId") == id).deleteAll(db)
            try rule.delete(db)
            try Self.log(db, context, rule.workspaceId, "recurrenceRule", id.description, "finance.recurrence.delete")
        }
    }

    /// Writes the charges every rule owes up to its horizon and that are not written yet. Running it again,
    /// or after a long time with the app closed, never duplicates one and never marks anything as paid.
    /// With the module turned off it writes nothing.
    @discardableResult
    /// `from` limits the writing to charges due on or after that day; nil writes every missing one.
    public func generateRecurrenceCharges(
        in workspaceID: Workspace.ID, today: Day, from: Day? = nil, context: ChangeContext
    ) throws -> [Receivable] {
        try write("finance.recurrence.generate") { db in
            guard try Self.isFinanceActive(db, workspaceID) else { return [] }
            var ledger = FinanceLedger()
            ledger.rules = try RecurrenceRule.filter(Column("workspaceId") == workspaceID).fetchAll(db)
            ledger.receivables = try Receivable.filter(
                Column("workspaceId") == workspaceID && Column("recurrenceId") != nil
            ).fetchAll(db)
            let missing = ledger.missingOccurrences(today: today).filter { item in
                from.map { item.occurrence.dueDay >= $0 } ?? true
            }
            let created = missing.map { rule, occurrence in
                Receivable(
                    workspaceId: workspaceID, sourceId: rule.sourceId, recurrenceId: rule.id,
                    occurrenceKey: occurrence.key, label: rule.title, amountMinor: occurrence.amountMinor,
                    currency: rule.currency, dueDay: occurrence.dueDay, createdAt: context.now)
            }
            for charge in created { try charge.insert(db) }
            if !created.isEmpty {
                try Self.log(db, context, workspaceID, "recurrenceRule", "all", "finance.recurrence.generate")
            }
            return created
        }
    }

    /// A new price from `day` on. Charges already written for that date or later change too, but only the
    /// ones no payment has touched; what was received keeps its history. Returns the charges that changed.
    @discardableResult
    public func adjustRecurrence(
        _ id: RecurrenceRule.ID, amountMinor: Int, from day: Day, context: ChangeContext
    ) throws -> [Receivable] {
        guard amountMinor > 0 else { throw FinanceError.zeroAmount }
        return try write("finance.recurrence.adjust") { db in
            guard var rule = try RecurrenceRule.fetchOne(db, id: id) else { throw FinanceError.recurrenceNotFound }
            rule.setAmount(amountMinor, from: day)
            rule.version += 1
            rule.updatedAt = context.now
            try rule.update(db)
            var changed: [Receivable] = []
            let later = try Receivable.filter(
                Column("recurrenceId") == id && Column("dueDay") >= day && Column("canceledAt") == nil
            ).order(Column("dueDay")).fetchAll(db)
            for var charge in later where charge.amountMinor != amountMinor {
                guard try PaymentAllocation.filter(Column("receivableId") == charge.id).fetchCount(db) == 0 else {
                    continue
                }
                charge.amountMinor = amountMinor
                charge.version += 1
                try charge.update(db)
                changed.append(charge)
            }
            try Self.log(db, context, rule.workspaceId, "recurrenceRule", id.description, "finance.recurrence.adjust")
            return changed
        }
    }

    // MARK: Net worth

    @discardableResult
    public func saveNetWorthItem(_ item: NetWorthItem, context: ChangeContext) throws -> NetWorthItem {
        var item = item
        item.name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !item.name.isEmpty else { throw FinanceError.emptyName }
        guard item.includedInId != item.id else { throw FinanceError.itemNotFound }
        return try write("finance.networth.item.save") { [item] db in
            let isNew = try NetWorthItem.fetchOne(db, id: item.id) == nil
            try item.save(db)
            try Self.log(
                db, context, item.workspaceId, "netWorthItem", item.id.description,
                isNew ? "finance.networth.item.create" : "finance.networth.item.update")
            return item
        }
    }

    /// Saves the balances of a date. A date that already has a position gets a new version; the earlier
    /// one is kept and stops being the current one.
    @discardableResult
    public func saveNetWorthSnapshot(_ snapshot: NetWorthSnapshot, context: ChangeContext) throws -> NetWorthSnapshot {
        guard snapshot.lines.allSatisfy({ $0.balanceMinor >= 0 }) else { throw FinanceError.negativeAmount }
        return try write("finance.networth.snapshot.save") { db in
            var snapshot = snapshot
            for line in snapshot.lines {
                guard try NetWorthItem.fetchOne(db, id: line.itemId) != nil else { throw FinanceError.itemNotFound }
            }
            let same = Column("workspaceId") == snapshot.workspaceId && Column("day") == snapshot.day
            let last = try Int.fetchOne(db, NetWorthSnapshot.filter(same).select(max(Column("versionNumber")))) ?? 0
            try NetWorthSnapshot.filter(same).updateAll(db, Column("isCurrent").set(to: false))
            snapshot.versionNumber = last + 1
            snapshot.isCurrent = true
            snapshot.createdAt = context.now
            try snapshot.insert(db)
            try Self.log(
                db, context, snapshot.workspaceId, "netWorthSnapshot", snapshot.id.description,
                last == 0 ? "finance.networth.snapshot.create" : "finance.networth.snapshot.correct")
            return snapshot
        }
    }

    /// Removes one version of a position; the version before it, if any, is the current one again.
    @discardableResult
    public func deleteNetWorthSnapshot(_ id: NetWorthSnapshot.ID, context: ChangeContext) throws -> NetWorthSnapshot {
        try write("finance.networth.snapshot.delete") { db in
            guard let snapshot = try NetWorthSnapshot.fetchOne(db, id: id) else { throw FinanceError.itemNotFound }
            try snapshot.delete(db)
            let same = Column("workspaceId") == snapshot.workspaceId && Column("day") == snapshot.day
            if snapshot.isCurrent,
                var previous = try NetWorthSnapshot.filter(same).order(Column("versionNumber").desc).fetchOne(db)
            {
                previous.isCurrent = true
                try previous.update(db)
            }
            try Self.log(
                db, context, snapshot.workspaceId, "netWorthSnapshot", id.description,
                "finance.networth.snapshot.delete")
            return snapshot
        }
    }

    /// Every version saved for a date, newest first.
    public func netWorthVersions(on day: Day, in workspaceID: Workspace.ID) throws -> [NetWorthSnapshot] {
        try read { db in
            try NetWorthSnapshot.filter(Column("workspaceId") == workspaceID && Column("day") == day)
                .order(Column("versionNumber").desc).fetchAll(db)
        }
    }

    // MARK: Sums

    static func sum(_ db: Database, _ table: String, where condition: String, _ arguments: StatementArguments) throws
        -> Int
    {
        try Int.fetchOne(
            db, sql: "SELECT COALESCE(SUM(amountMinor), 0) FROM \(table) WHERE \(condition)", arguments: arguments)
            ?? 0
    }

    /// What arrived for the charge and was not given back.
    static func received(_ db: Database, _ id: Receivable.ID) throws -> Int {
        try sum(db, "paymentAllocation", where: "receivableId = ?", [id])
            - sum(db, "refund", where: "receivableId = ?", [id])
    }

    /// The part of the payment that settles no charge.
    static func credit(_ db: Database, _ payment: Payment) throws -> Int {
        try payment.amountMinor - sum(db, "paymentAllocation", where: "paymentId = ?", [payment.id])
            - sum(db, "refund", where: "paymentId = ? AND receivableId IS NULL", [payment.id])
    }

    static func check(_ db: Database, _ amount: Int, for id: Receivable.ID, _ currency: Currency) throws {
        guard amount > 0 else { throw FinanceError.zeroAmount }
        guard let charge = try Receivable.fetchOne(db, id: id) else { throw FinanceError.receivableNotFound }
        guard charge.canceledAt == nil else { throw FinanceError.receivableCanceled }
        guard charge.currency == currency else { throw FinanceError.currencyMismatch }
        guard amount <= charge.amountMinor - (try received(db, id)) else { throw FinanceError.allocationExceedsBalance }
    }

    static func allocate(_ db: Database, _ payment: Payment, _ id: Receivable.ID, _ amount: Int) throws {
        try check(db, amount, for: id, payment.currency)
        try PaymentAllocation(paymentId: payment.id, receivableId: id, amountMinor: amount).insert(db)
    }
}
