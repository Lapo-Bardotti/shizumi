import Foundation
import ShizumiCore
import ShizumiStore
import Testing

@testable import ShizumiApp

@MainActor
@Suite("Finance model P1")
struct FinanceAdvancedModelTests {
    let database: AppDatabase
    let workspace: Workspace
    let model: FinanceModel
    let undoManager = UndoManager()

    init() throws {
        database = try AppDatabase.inMemory()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        let start = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 9))!
        workspace = try database.loadOrCreateWorkspace(now: start)
        model = FinanceModel(
            database: database, workspaceID: workspace.id, calendar: calendar, locale: Locale(identifier: "pt_BR"),
            defaults: nil, now: { start })
        undoManager.groupsByEvent = false
        model.undoManager = undoManager
    }

    @Test("a movement is saved apart from income and undo removes it")
    func movement() throws {
        var movement = model.draftMovement(.expense)
        movement.label = "Aluguel"
        movement.amountMinor = 150_000
        #expect(model.save(movement))
        #expect(model.movementRows.map(\.label) == ["Aluguel"])
        #expect(model.movementTotals.expenses.minor == 150_000)
        #expect(model.indicators.first { $0.indicator == .received }?.amount?.minor == 0)
        undoManager.undo()
        #expect(model.ledger.movements.isEmpty)
    }

    @Test("a statement is reviewed, imported once and undone as a whole")
    func statement() throws {
        let source = try #require(model.createSource(named: "Cliente A", nature: .oneOffService)).id
        let csv = "Data;Descrição;Valor\n01/12/2026;Mercado;-80,00\n02/12/2026;Pix;500,00\n02/12/2026;Ilegível;abc\n"
        model.beginImport(text: csv, fileName: "extrato.csv")
        var session = try #require(model.importSession)
        #expect(session.incomeSourceID == source)
        #expect(session.lines.map(\.destination) == [.expense, .income, .skip])
        model.setDestination(.ownTransfer, forLine: 0)
        session = try #require(model.importSession)
        #expect(session.count(.ownTransfer) == 1)
        #expect(model.commitImport())
        #expect(model.importSession == nil)
        #expect(model.notice == "2 linhas importadas.")
        #expect(model.ledger.movements.map(\.kind) == [.ownTransfer])
        #expect(model.ledger.payments.count == 1)

        model.beginImport(text: csv, fileName: "extrato.csv")
        #expect(model.importSession?.lines.allSatisfy { $0.destination == .skip } == true)
        model.importSession = nil

        undoManager.undo()
        #expect(model.ledger.movements.isEmpty && model.ledger.payments.isEmpty)
    }

    @Test("a suggested charge is settled only when the person picks it, by one row, and undo reopens it")
    func reconciliation() throws {
        let source = try #require(model.createSource(named: "Cliente A", nature: .oneOffService)).id
        #expect(model.addCharge(sourceID: source, label: "Parcela 1", amountMinor: 50_000, dueDay: model.today))
        let charge = try #require(model.ledger.receivables.first)
        let csv = "Data;Descrição;Valor\n08/12/2026;Pix Cliente A;500,00\n09/12/2026;Pix;500,00\n"
        model.beginImport(text: csv, fileName: "extrato.csv")
        var lines = try #require(model.importSession?.lines)
        #expect(lines.allSatisfy { $0.match == nil && $0.suggestions.first?.receivableID == charge.id })
        #expect(
            model.reason(lines[0].suggestions[0], currency: .brl)
                == "mesmo valor, 1 dia depois do vencimento, Cliente A na descrição")
        model.setMatch(charge.id, forLine: 0)
        model.setMatch(charge.id, forLine: 1)
        lines = try #require(model.importSession?.lines)
        #expect(lines.map(\.match) == [nil, charge.id])
        model.remapImport()
        #expect(model.importSession?.lines.map(\.match) == [nil, charge.id])
        model.importSession?.incomeSourceID = nil
        #expect(model.commitImport())
        #expect(model.row(charge.id)?.balanceMinor == 0)
        #expect(model.notice == "1 linha importada; 1 receitas sem fonte ficaram de fora.")
        undoManager.undo()
        #expect(model.row(charge.id)?.balanceMinor == 50_000 && model.ledger.payments.isEmpty)
    }

    @Test("a foreign movement waits for a rate; recording it completes the totals and undo removes it")
    func rate() throws {
        var movement = model.draftMovement(.expense)
        movement.label = "Software"
        movement.amountMinor = 2_000
        movement.currency = Currency(rawValue: "USD")
        #expect(model.save(movement))
        let pending = try #require(model.pendingConversions.first)
        #expect(!model.movementTotals.expenses.isComplete)
        #expect(model.convertedPreview(pending, rate: "5,50")?.minor == 11_000)
        #expect(!model.recordRate(for: pending, rate: "0", quotedOn: model.today, origin: ""))
        model.errorMessage = nil
        #expect(!model.recordRate(for: pending, rate: "5,50", quotedOn: model.today, origin: "  "))
        #expect(model.takeError() == FinanceError.missingRateOrigin.message)
        #expect(model.recordRate(for: pending, rate: "5,50", quotedOn: model.today, origin: "PTAX"))
        #expect(model.pendingConversions.isEmpty)
        #expect(
            model.conversionNote(.movement, movement.id.description)?.replacingOccurrences(of: "\u{00A0}", with: " ")
                == "R$ 110,00 a 5,50 (PTAX, cotação de 7 de dez)")
        #expect(model.movementTotals.expenses.minor == 11_000 && model.movementTotals.expenses.isComplete)
        undoManager.undo()
        #expect(model.pendingConversions.count == 1)
    }

    @Test("reading a receipt fills the payment form and registers nothing")
    func receipt() async throws {
        let source = try #require(model.createSource(named: "Cliente A", nature: .oneOffService)).id
        #expect(model.addCharge(sourceID: source, label: "Site", amountMinor: 100_000, dueDay: model.today))
        let charge = try #require(model.ledger.receivables.first)
        model.beginPayment(for: charge.id)
        model.receiptReader = { _, _ in ReceiptSuggestion(amountMinor: 40_000, day: Day(iso: "2026-12-05")) }
        await model.readReceipt(at: URL(fileURLWithPath: "/nonexistent.png"))
        #expect(model.payment?.amountText == "400,00")
        #expect(model.payment?.day == Day(iso: "2026-12-05"))
        #expect(model.receiptNote?.contains("diferente do saldo") == true)
        #expect(model.ledger.payments.isEmpty)

        model.receiptReader = { _, _ in
            ReceiptSuggestion(amountMinor: 100_000, payer: "Ana Souza", identifier: "E123")
        }
        await model.readReceipt(at: URL(fileURLWithPath: "/nonexistent.png"))
        #expect(model.payment?.note == "Pagador: Ana Souza · ID: E123")
        #expect(model.receiptNote == "Lido do comprovante. Confira antes de registrar.")
        #expect(model.registerPayment())
        model.beginPayment(for: charge.id)
        await model.readReceipt(at: URL(fileURLWithPath: "/nonexistent.png"))
        #expect(model.receiptNote?.contains("já está em outro pagamento") == true)
        #expect(model.ledger.payments.count == 1)
    }

    @Test("a scenario changes the comparison and nothing stored")
    func scenario() throws {
        let source = try #require(model.createSource(named: "Cliente A", nature: .oneOffService)).id
        #expect(model.addCharge(sourceID: source, label: "Site", amountMinor: 100_000, dueDay: model.today))
        var scenario = FinanceScenario()
        scenario.lostSourceIDs = [source]
        let months = model.scenarioMonths(scenario)
        #expect(months.count == 3 && months[0].expected.minor == 100_000 && months[0].scenario.minor == 0)
        #expect(model.ledger.receivables.count == 1)
    }

    @Test("opted-in reminders go to the system after quiet hours, with counts only, and are cleared when off")
    func systemReminders() async throws {
        let scheduler = FakeScheduler()
        model.reminderScheduler = scheduler
        let source = try #require(model.createSource(named: "Cliente A", nature: .oneOffService)).id
        #expect(
            model.addCharge(
                sourceID: source, label: "Site", amountMinor: 100_000, dueDay: model.today.addingCivil(days: 2)))
        await model.reminderSync?.value
        #expect(await scheduler.calls.allSatisfy(\.isEmpty))

        model.updatePreferences { $0.reminders.isEnabled = true }
        await model.reminderSync?.value
        let delivered = try #require(await scheduler.calls.last?.first)
        #expect(delivered.id == "finance.upcoming")
        #expect(!delivered.body.contains("1.000") && !delivered.body.contains("R$"))
        // Monday 09:00 is past the end of the default quiet hours (08:00): the next delivery is Tuesday 08:00.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        #expect(delivered.date == calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 8)))

        model.updatePreferences { $0.reminders.isEnabled = false }
        await model.reminderSync?.value
        #expect(await scheduler.calls.last == [])
    }
}

actor FakeScheduler: ReminderScheduling {
    private(set) var calls: [[ScheduledReminder]] = []

    func replace(_ reminders: [ScheduledReminder], prefix: String) async {
        calls.append(reminders)
    }
}
