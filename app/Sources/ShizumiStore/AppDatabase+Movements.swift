import Foundation
import GRDB
import ShizumiCore
import ShizumiLocalization

/// What one statement import wrote, so it can be shown and undone as a whole.
public struct ImportOutcome: Equatable, Sendable {
    public var batchID: String
    public var written: [ImportLine.Destination: Int]
    /// Rows already imported before, found again inside the transaction.
    public var duplicates: Int
    /// Income rows left out: no source chosen, or not a positive amount.
    public var skipped: Int

    public var total: Int { written.values.reduce(0, +) }
}

/// Advanced finance: movements, recorded rates and statement imports. The log names what changed
/// and never carries an amount.
extension AppDatabase {
    // MARK: Movements

    @discardableResult
    public func saveMovement(_ movement: Movement, context: ChangeContext) throws -> Movement {
        var movement = movement
        movement.label = movement.label.trimmingCharacters(in: .whitespacesAndNewlines)
        movement.category = movement.category.trimmingCharacters(in: .whitespacesAndNewlines)
        movement.account = movement.account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !movement.label.isEmpty else { throw FinanceError.emptyName }
        guard movement.amountMinor >= 0 else { throw FinanceError.negativeAmount }
        guard movement.amountMinor > 0 else { throw FinanceError.zeroAmount }
        return try write("finance.movement.save") { [movement] db in
            var movement = movement
            let stored = try Movement.fetchOne(db, id: movement.id)
            if let stored {
                guard stored.version == movement.version else { throw FinanceError.versionConflict }
                movement.version += 1
            }
            try movement.save(db)
            try Self.log(
                db, context, movement.workspaceId, "movement", movement.id.description,
                stored == nil ? "finance.movement.create" : "finance.movement.update")
            return movement
        }
    }

    /// Removes a movement and returns it, so undo can save it back.
    @discardableResult
    public func deleteMovement(_ id: Movement.ID, context: ChangeContext) throws -> Movement {
        try write("finance.movement.delete") { db in
            guard let movement = try Movement.fetchOne(db, id: id) else { throw FinanceError.itemNotFound }
            try movement.delete(db)
            try db.execute(sql: "DELETE FROM importedLine WHERE targetId = ?", arguments: [id.description])
            try Self.log(db, context, movement.workspaceId, "movement", id.description, "finance.movement.delete")
            return movement
        }
    }

    // MARK: Rates

    /// Records the rate of one record. Earlier rates of the same record are kept as the trail.
    @discardableResult
    public func recordRate(_ rate: ExchangeRate, context: ChangeContext) throws -> ExchangeRate {
        guard rate.currency != rate.base, rate.convert(1) != nil else { throw FinanceError.invalidRate }
        var rate = rate
        rate.origin = rate.origin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rate.origin.isEmpty else { throw FinanceError.missingRateOrigin }
        return try write("finance.rate.record") { [rate] db in
            var rate = rate
            rate.createdAt = context.now
            try rate.insert(db)
            try Self.log(db, context, rate.workspaceId, "exchangeRate", rate.id.description, "finance.rate.record")
            return rate
        }
    }

    /// Removes a rate saved by mistake; undo of `recordRate`. The rate before it, if any, is used again.
    public func deleteRate(_ id: ExchangeRate.ID, context: ChangeContext) throws {
        try write("finance.rate.delete") { db in
            guard let rate = try ExchangeRate.fetchOne(db, id: id) else { throw FinanceError.itemNotFound }
            try rate.delete(db)
            try Self.log(db, context, rate.workspaceId, "exchangeRate", id.description, "finance.rate.delete")
        }
    }

    // MARK: Statement import

    /// Keys of every statement row already imported in the workspace.
    public func importedKeys(for workspaceID: Workspace.ID) throws -> Set<String> {
        try read { db in
            Set(
                try String.fetchAll(
                    db, sql: "SELECT key FROM importedLine WHERE workspaceId = ?", arguments: [workspaceID]))
        }
    }

    /// Writes the reviewed rows in one transaction. Income settles the charge the person chose for it or
    /// becomes a charge with its full payment from `incomeSource`; the other kinds become movements. A row whose key is
    /// already stored is skipped, so the same file imported twice adds nothing.
    public func importStatement(
        _ lines: [ImportLine], incomeSource: FinancialSource.ID?, in workspaceID: Workspace.ID,
        context: ChangeContext
    ) throws -> ImportOutcome {
        let batch = UUID().uuidString
        return try write("finance.statement.import") { db in
            var outcome = ImportOutcome(batchID: batch, written: [:], duplicates: 0, skipped: 0)
            let note = L("Importado de extrato")
            for line in lines where line.destination != .skip && line.problem == nil {
                guard let day = line.day else { continue }
                let exists =
                    try Bool.fetchOne(
                        db, sql: "SELECT 1 FROM importedLine WHERE workspaceId = ? AND key = ?",
                        arguments: [workspaceID, line.key]) ?? false
                if exists {
                    outcome.duplicates += 1
                    continue
                }
                var targetKind = "movement"
                var targetID: String
                var chargeID: String?
                switch line.destination {
                case .income:
                    guard line.amountMinor > 0 else {
                        outcome.skipped += 1
                        continue
                    }
                    if let match = line.match {
                        guard let charge = try Receivable.fetchOne(db, id: match), charge.workspaceId == workspaceID
                        else { throw FinanceError.receivableNotFound }
                        // Settled since the review: refused rather than turned into credit nobody chose.
                        let open = charge.amountMinor - (try Self.received(db, charge.id))
                        guard open > 0 else { throw FinanceError.allocationExceedsBalance }
                        let described = line.description.isEmpty ? note : "\(note): \(line.description)"
                        let payment = Payment(
                            workspaceId: workspaceID, sourceId: charge.sourceId, receivedDay: day,
                            amountMinor: line.amountMinor, currency: line.currency, note: described,
                            createdAt: context.now)
                        try payment.insert(db)
                        // Within the tolerance more may arrive than was open: the rest stays as unallocated
                        // credit of the same payment, never as a second income.
                        try Self.allocate(db, payment, charge.id, min(line.amountMinor, open))
                        targetID = payment.id.description
                    } else if let incomeSource {
                        guard try FinancialSource.fetchOne(db, id: incomeSource) != nil else {
                            throw FinanceError.sourceNotFound
                        }
                        let label = line.description.isEmpty ? L("Receita") : line.description
                        let charge = Receivable(
                            workspaceId: workspaceID, sourceId: incomeSource, label: label,
                            amountMinor: line.amountMinor, currency: line.currency, dueDay: day, createdAt: context.now)
                        try charge.insert(db)
                        let payment = Payment(
                            workspaceId: workspaceID, sourceId: incomeSource, receivedDay: day,
                            amountMinor: line.amountMinor, currency: line.currency, note: note, createdAt: context.now)
                        try payment.insert(db)
                        try Self.allocate(db, payment, charge.id, line.amountMinor)
                        targetID = payment.id.description
                        chargeID = charge.id.description
                    } else {
                        outcome.skipped += 1
                        continue
                    }
                    targetKind = "payment"
                case .expense, .ownTransfer, .contribution:
                    let kind: Movement.Kind =
                        line.destination == .expense
                        ? .expense : line.destination == .ownTransfer ? .ownTransfer : .contribution
                    let movement = Movement(
                        workspaceId: workspaceID, kind: kind, day: day, amountMinor: abs(line.amountMinor),
                        currency: line.currency,
                        label: line.description.isEmpty ? L("Sem descrição") : line.description,
                        account: line.account, note: note, createdAt: context.now)
                    try movement.insert(db)
                    targetID = movement.id.description
                case .skip:
                    continue
                }
                try db.execute(
                    sql: """
                        INSERT INTO importedLine (workspaceId, key, batchId, targetKind, targetId, chargeId, importedAt)
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                        """,
                    arguments: [workspaceID, line.key, batch, targetKind, targetID, chargeID, context.now])
                outcome.written[line.destination, default: 0] += 1
            }
            let counts = try Self.json(["rows": [String(outcome.total)]])
            try Self.log(db, context, workspaceID, "statementImport", batch, "finance.statement.import", diff: counts)
            return outcome
        }
    }

    /// Removes everything one import wrote. Payments other records came to depend on are refused.
    public func undoImport(_ batchID: String, in workspaceID: Workspace.ID, context: ChangeContext) throws {
        try write("finance.statement.undo") { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT targetKind, targetId, chargeId FROM importedLine WHERE workspaceId = ? AND batchId = ?",
                arguments: [workspaceID, batchID])
            for row in rows {
                let target: String = row["targetId"]
                if row["targetKind"] as String == "payment" {
                    try db.execute(sql: "DELETE FROM payment WHERE id = ?", arguments: [target])
                    if let charge: String = row["chargeId"] {
                        try db.execute(sql: "DELETE FROM receivable WHERE id = ?", arguments: [charge])
                    }
                } else {
                    try db.execute(sql: "DELETE FROM movement WHERE id = ?", arguments: [target])
                }
            }
            try db.execute(
                sql: "DELETE FROM importedLine WHERE workspaceId = ? AND batchId = ?",
                arguments: [workspaceID, batchID])
            try Self.log(db, context, workspaceID, "statementImport", batchID, "finance.statement.undo")
        }
    }
}
