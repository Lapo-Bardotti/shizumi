import Foundation
import ShizumiCore
import ShizumiLocalization
import ShizumiStore

/// A statement being reviewed before anything is written.
public struct ImportSession: Equatable, Sendable {
    public var fileName: String
    public var table: [[String]]
    public var mapping: ImportMapping
    public var lines: [ImportLine]
    /// Where income with no matched charge goes. Without one such rows are left out.
    public var incomeSourceID: FinancialSource.ID?

    public func count(_ destination: ImportLine.Destination) -> Int {
        lines.filter { $0.destination == destination && $0.problem == nil && !$0.isDuplicate }.count
    }
}

/// A record in another currency that has no rate yet, so the totals leave it out.
public struct PendingConversion: Identifiable, Equatable, Sendable {
    public var target: ExchangeRate.Target
    public var key: String
    public var title: String
    public var day: Day
    public var money: Money

    public var id: String { "\(target.rawValue)|\(key)" }
}

/// Movements, statement import, rates, scenarios and receipt reading: advanced finance.
extension FinanceModel {
    // MARK: Movements

    /// Movements in the period of the filter, newest first.
    public var movementRows: [Movement] {
        let span = filter.period.span(today: today)
        return ledger.movements.filter { span?.contains($0.day) ?? true }.reversed()
    }

    public var movementTotals: MovementTotals {
        MovementTotals(
            ledger.movements, in: filter.period.span(today: today), base: ledger.baseCurrency,
            rates: RateBook(ledger.rates))
    }

    public func draftMovement(_ kind: Movement.Kind = .expense) -> Movement {
        Movement(
            workspaceId: workspaceID, kind: kind, day: today, amountMinor: 0, currency: ledger.baseCurrency, label: "",
            createdAt: now())
    }

    /// Creates or edits a movement. Undo puts back what was there.
    @discardableResult
    public func save(_ movement: Movement) -> Bool {
        let previous = ledger.movements.first { $0.id == movement.id }
        return attempt {
            let saved = try database.saveMovement(movement, context: context())
            registerUndo(previous == nil ? L("Novo movimento") : L("Editar movimento")) { model in
                if var previous {
                    previous.version = saved.version
                    model.save(previous)
                } else {
                    model.deleteMovement(saved.id)
                }
            }
        }
    }

    @discardableResult
    public func deleteMovement(_ id: Movement.ID) -> Bool {
        attempt {
            var removed = try database.deleteMovement(id, context: context())
            registerUndo(L("Apagar movimento")) { model in
                removed.version = 1
                model.save(removed)
            }
        }
    }

    // MARK: Statement import

    /// Reads a CSV or OFX file into a review. Nothing is written until `commitImport`.
    public func beginImport(text: String, fileName: String) {
        var parsed = OFXStatement.parse(text)
        if parsed == nil {
            let table = CSVTable.parse(text)
            parsed = (table, ImportMapping.guess(table, currency: ledger.baseCurrency))
        }
        guard let (table, mapping) = parsed else { return }
        guard !table.isEmpty else {
            errorMessage = L("O arquivo está vazio ou não é um extrato em CSV ou OFX.")
            return
        }
        importSession = ImportSession(
            fileName: fileName, table: table, mapping: mapping, lines: [], incomeSourceID: activeSources.first?.id)
        remapImport()
    }

    /// Reads the file as UTF-8 or, as many banks still export, Latin-1.
    public func beginImport(fileAt url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url),
            let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        else {
            errorMessage = FinanceError.attachmentUnreadable.message
            return
        }
        beginImport(text: text, fileName: url.lastPathComponent)
    }

    /// Builds the rows again after the mapping changed. Choices already made on a row are kept.
    public func remapImport() {
        guard var session = importSession else { return }
        let chosen = Dictionary(uniqueKeysWithValues: session.lines.map { ($0.key, $0) })
        let keys = (try? database.importedKeys(for: workspaceID)) ?? []
        var open = FinanceFilter()
        open.period = .all
        open.phases = [.scheduled, .dueToday, .overdue]
        let fresh = StatementImport.preview(session.table, mapping: session.mapping, existingKeys: keys)
        session.lines = StatementImport.suggestMatches(
            fresh, open: ledger.rows(open, balances: balances, today: today), payer: ledger.clientName(of:)
        )
        .map { line in
            var line = line
            if let before = chosen[line.key], line.problem == nil, !line.isDuplicate {
                line.destination = before.destination
                line.match = line.suggestions.contains { $0.receivableID == before.match } ? before.match : nil
            }
            return line
        }
        importSession = session
    }

    public func setDestination(_ destination: ImportLine.Destination, forLine id: Int) {
        guard let index = importSession?.lines.firstIndex(where: { $0.id == id }) else { return }
        importSession?.lines[index].destination = destination
    }

    /// The person confirms which suggested charge an income row settles, or none. A charge is settled by
    /// one row only, so choosing it here takes it from any other row.
    public func setMatch(_ charge: Receivable.ID?, forLine id: Int) {
        guard var session = importSession, let index = session.lines.firstIndex(where: { $0.id == id }) else {
            return
        }
        if let charge {
            guard session.lines[index].suggestions.contains(where: { $0.receivableID == charge }) else { return }
            for other in session.lines.indices where session.lines[other].match == charge {
                session.lines[other].match = nil
            }
            session.lines[index].destination = .income
        }
        session.lines[index].match = charge
        importSession = session
    }

    /// Why a charge is suggested, in words: amount, due date and the payer found in the description.
    public func reason(_ suggestion: MatchSuggestion, currency: Currency) -> String {
        var parts: [String] = []
        let difference = suggestion.differenceMinor
        parts.append(
            difference == 0
                ? L("mesmo valor")
                : "\(display(minor: abs(difference), currency)) \(difference > 0 ? L("a mais") : L("a menos"))")
        let days = suggestion.daysFromDue
        parts.append(
            days == 0
                ? L("no vencimento")
                : days > 0
                    ? (days == 1 ? L("1 dia depois do vencimento") : L("{1} dias depois do vencimento", days))
                    : (days == -1 ? L("1 dia antes do vencimento") : L("{1} dias antes do vencimento", -days)))
        if let payer = suggestion.payer { parts.append(L("{1} na descrição", payer)) }
        return parts.joined(separator: ", ")
    }

    /// Writes the reviewed rows. One ⌘Z removes the whole import.
    @discardableResult
    public func commitImport() -> Bool {
        guard let session = importSession else { return false }
        var outcome: ImportOutcome?
        let done = attempt {
            outcome = try database.importStatement(
                session.lines, incomeSource: session.incomeSourceID, in: workspaceID, context: context())
        }
        guard done, let outcome else { return false }
        importSession = nil
        var parts = [outcome.total == 1 ? L("1 linha importada") : L("{1} linhas importadas", outcome.total)]
        if outcome.duplicates > 0 { parts.append(L("{1} já estavam registradas", outcome.duplicates)) }
        if outcome.skipped > 0 { parts.append(L("{1} receitas sem fonte ficaram de fora", outcome.skipped)) }
        notice = parts.joined(separator: "; ") + "."
        registerUndo(L("Importar extrato")) { model in
            model.attempt {
                try model.database.undoImport(outcome.batchID, in: model.workspaceID, context: model.context())
            }
        }
        return true
    }

    // MARK: Rates

    /// Records in another currency with no rate, oldest first. They are what makes a total incomplete.
    public var pendingConversions: [PendingConversion] {
        let base = ledger.baseCurrency
        let book = RateBook(ledger.rates)
        var result: [PendingConversion] = []
        for payment in ledger.payments where payment.currency != base && payment.kind == .revenue {
            guard book.rate(.payment, payment.id.description) == nil else { continue }
            result.append(
                PendingConversion(
                    target: .payment, key: payment.id.description,
                    title: L("Recebimento de {1}", ledger.source(payment.sourceId)?.name ?? L("fonte removida")),
                    day: payment.receivedDay, money: Money(minor: payment.amountMinor, currency: payment.currency)))
        }
        for movement in ledger.movements where movement.currency != base {
            guard book.rate(.movement, movement.id.description) == nil else { continue }
            result.append(
                PendingConversion(
                    target: .movement, key: movement.id.description, title: movement.label, day: movement.day,
                    money: Money(minor: movement.amountMinor, currency: movement.currency)))
        }
        let items = Dictionary(uniqueKeysWithValues: ledger.netWorthItems.map { ($0.id, $0) })
        for snapshot in ledger.snapshots {
            for line in snapshot.lines {
                guard let item = items[line.itemId], item.currency != base else { continue }
                let key = ExchangeRate.positionKey(item.id, on: snapshot.day)
                guard book.rate(.position, key) == nil else { continue }
                result.append(
                    PendingConversion(
                        target: .position, key: key, title: item.name, day: snapshot.day,
                        money: Money(minor: line.balanceMinor, currency: item.currency)))
            }
        }
        return result.sorted { $0.day < $1.day }
    }

    /// Records the rate of one record, typed in the person's format. Undo removes that rate.
    @discardableResult
    public func recordRate(for pending: PendingConversion, rate text: String, quotedOn day: Day, origin: String)
        -> Bool
    {
        guard let rate = ExchangeRate.normalize(text, locale: locale),
            let converted = ExchangeRate.convert(
                pending.money.minor, from: pending.money.currency, to: ledger.baseCurrency, rate: rate)
        else {
            errorMessage = FinanceError.invalidRate.message
            return false
        }
        return attempt {
            let saved = try database.recordRate(
                ExchangeRate(
                    workspaceId: workspaceID, target: pending.target, targetKey: pending.key,
                    currency: pending.money.currency, base: ledger.baseCurrency, rate: rate, day: day, origin: origin,
                    convertedMinor: converted, createdAt: now()), context: context())
            registerUndo(L("Registrar câmbio")) { model in
                model.attempt { try model.database.deleteRate(saved.id, context: model.context()) }
            }
        }
    }

    /// The converted amount of a record in another currency with the rate, its origin and the day of the
    /// quote, so a converted value is never shown without where it came from. Nil without a rate.
    public func conversionNote(_ target: ExchangeRate.Target, _ key: String) -> String? {
        guard let rate = RateBook(ledger.rates).rate(target, key) else { return nil }
        let factor = rate.rate.replacingOccurrences(of: ".", with: locale.decimalSeparator ?? ",")
        let origin = rate.origin.isEmpty ? L("origem não informada") : rate.origin
        return
            L(
                "{1} a {2} ({3}, cotação de {4})", display(minor: rate.convertedMinor, rate.base), factor, origin,
                text(rate.day))
    }

    /// What the typed rate would give, for the preview next to the field.
    public func convertedPreview(_ pending: PendingConversion, rate text: String) -> Money? {
        guard let rate = ExchangeRate.normalize(text, locale: locale),
            let minor = ExchangeRate.convert(
                pending.money.minor, from: pending.money.currency, to: ledger.baseCurrency, rate: rate)
        else { return nil }
        return Money(minor: minor, currency: ledger.baseCurrency)
    }

    // MARK: Net worth

    /// How the records explain the change since the position before the current one. Only for people who
    /// enter movements: without them, expenses would read as zero and the rest as unexplained.
    public var netWorthExplanation: NetWorthExplanation? {
        guard !ledger.movements.isEmpty, let position,
            let earlier = ledger.snapshots.last(where: { $0.day < position.day })
        else { return nil }
        let rates = RateBook(ledger.rates)
        return NetWorthExplanation(
            from: NetWorthEngine.position(
                of: earlier, items: ledger.netWorthItems, base: ledger.baseCurrency, rates: rates),
            to: position, ledger: ledger, balances: balances)
    }

    // MARK: Scenarios

    /// The next months as recorded and as the scenario assumes. Nothing is saved.
    public func scenarioMonths(_ scenario: FinanceScenario, months: Int = 3) -> [ScenarioMonth] {
        ScenarioForecast.months(ledger, balances: balances, today: today, months: months, scenario: scenario)
    }

    // MARK: Receipts

    /// Reads a receipt on this Mac and fills the open payment form with what it found. The person checks
    /// the values before registering; nothing is registered here.
    public func readReceipt(at url: URL) async {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let suggestion = await receiptReader(url, payment?.currency ?? ledger.baseCurrency)
        guard var form = payment else { return }
        if suggestion.isEmpty {
            receiptNote = L("Nenhum valor ou data foi reconhecido no comprovante.")
            return
        }
        if let minor = suggestion.amountMinor { form.amountText = fieldText(minor: minor, form.currency) }
        if let day = suggestion.day { form.day = day }
        let read = [suggestion.payer.map { L("Pagador: {1}", $0) }, suggestion.identifier.map { L("ID: {1}", $0) }]
            .compactMap { $0 }
        if form.note.isEmpty, !read.isEmpty { form.note = read.joined(separator: " · ") }
        payment = form
        var notes = [L("Lido do comprovante. Confira antes de registrar.")]
        if let minor = suggestion.amountMinor, minor != form.balanceMinor {
            notes.append(L("O valor lido é diferente do saldo da cobrança."))
        }
        // The identifier is kept in the payment's note, so a receipt read twice is caught there.
        if let identifier = suggestion.identifier, ledger.payments.contains(where: { $0.note.contains(identifier) }) {
            notes.append(L("Este identificador já está em outro pagamento: pode ser o mesmo comprovante."))
        }
        receiptNote = notes.joined(separator: " ")
    }
}
