import AppKit
import Foundation
import ShizumiCore
import Testing

@testable import ShizumiStore

@Suite("Advanced finance store")
struct FinanceAdvancedStoreTests {
    let database: AppDatabase
    let workspace: Workspace
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    var context: ChangeContext { ChangeContext(now: now, source: "test") }

    init() throws {
        database = try AppDatabase.inMemory()
        workspace = try database.loadOrCreateWorkspace(now: now)
    }

    func day(_ iso: String) -> Day { Day(iso: iso)! }

    func source(_ name: String = "Cliente A") throws -> FinancialSource {
        try database.saveSource(
            FinancialSource(workspaceId: workspace.id, name: name, nature: .fixedPriceProject, createdAt: now),
            context: context)
    }

    func preview(_ csv: String) throws -> [ImportLine] {
        let table = CSVTable.parse(csv)
        return StatementImport.preview(
            table, mapping: .guess(table), existingKeys: try database.importedKeys(for: workspace.id))
    }

    let statement = """
        Data;Descrição;Valor
        01/11/2026;Mercado;-120,00
        02/11/2026;Pix Cliente A;1.000,00
        03/11/2026;Pix Outro;300,00
        """

    @Test("a statement imported twice adds nothing the second time, and undo removes what it wrote")
    func importTwice() throws {
        let client = try source()
        let charge = try database.addCharge(
            Receivable(
                workspaceId: workspace.id, sourceId: client.id, label: "Projeto", amountMinor: 100_000,
                dueDay: day("2026-11-01"), createdAt: now), context: context)
        var ledger = try database.finance(for: workspace.id)
        let rows = ledger.rows(FinanceFilter(), balances: LedgerBalances(ledger), today: day("2026-11-01"))
        var lines = StatementImport.suggestMatches(try preview(statement), open: rows)
        #expect(lines[1].suggestions.first?.receivableID == charge.id && lines[1].match == nil)
        lines[1].match = charge.id

        let first = try database.importStatement(lines, incomeSource: client.id, in: workspace.id, context: context)
        #expect(first.written == [.expense: 1, .income: 2] && first.duplicates == 0)
        ledger = try database.finance(for: workspace.id)
        #expect(ledger.movements.map(\.amountMinor) == [12_000])
        #expect(LedgerBalances(ledger).balance(of: charge) == 0)
        #expect(ledger.payments.count == 2 && ledger.receivables.count == 2)

        let again = try preview(statement)
        #expect(again.allSatisfy { $0.destination == .skip })
        // A stale review that still says "import" is caught inside the transaction.
        let stale = try database.importStatement(lines, incomeSource: client.id, in: workspace.id, context: context)
        #expect(stale.total == 0 && stale.duplicates == 3)

        try database.undoImport(first.batchID, in: workspace.id, context: context)
        ledger = try database.finance(for: workspace.id)
        #expect(ledger.movements.isEmpty && ledger.payments.isEmpty && ledger.receivables.map(\.id) == [charge.id])
        #expect(try database.importedKeys(for: workspace.id).isEmpty)
    }

    @Test("a confirmed match settles the charge, names the statement line, and keeps any excess as credit")
    func confirmedMatch() throws {
        let client = try source()
        let charge = try database.addCharge(
            Receivable(
                workspaceId: workspace.id, sourceId: client.id, label: "Parcela 2", amountMinor: 100_000,
                dueDay: day("2026-11-01"), createdAt: now), context: context)
        var ledger = try database.finance(for: workspace.id)
        let rows = ledger.rows(FinanceFilter(), balances: LedgerBalances(ledger), today: day("2026-11-01"))
        var lines = StatementImport.suggestMatches(
            try preview("Data;Descrição;Valor\n02/11/2026;Pix Cliente A;1.015,00\n"), open: rows)
        #expect(lines[0].suggestions.map(\.differenceMinor) == [1_500])
        lines[0].match = charge.id
        let outcome = try database.importStatement(lines, incomeSource: nil, in: workspace.id, context: context)
        #expect(outcome.written == [.income: 1])
        ledger = try database.finance(for: workspace.id)
        let payment = try #require(ledger.payments.first)
        #expect(payment.amountMinor == 101_500 && payment.note == "Importado de extrato: Pix Cliente A")
        #expect(LedgerBalances(ledger).balance(of: charge) == 0)
        #expect(ledger.allocations.map(\.amountMinor) == [100_000])
        #expect(ledger.receivables.count == 1)

        // A review made before the charge was settled cannot settle it again.
        var stale = try preview("Data;Descrição;Valor\n03/11/2026;Pix Cliente A;1.000,00\n")
        stale[0].match = charge.id
        #expect(throws: FinanceError.allocationExceedsBalance) {
            try database.importStatement(stale, incomeSource: nil, in: workspace.id, context: context)
        }

        try database.undoImport(outcome.batchID, in: workspace.id, context: context)
        ledger = try database.finance(for: workspace.id)
        #expect(ledger.payments.isEmpty && ledger.allocations.isEmpty && ledger.receivables.map(\.id) == [charge.id])
    }

    @Test("income with no matched charge and no chosen source is left out, not invented")
    func incomeNeedsSource() throws {
        let lines = try preview(statement)
        let outcome = try database.importStatement(lines, incomeSource: nil, in: workspace.id, context: context)
        #expect(outcome.written == [.expense: 1] && outcome.skipped == 2)
        #expect(try database.finance(for: workspace.id).payments.isEmpty)
    }

    @Test("a movement is saved, edited with its version and deleted")
    func movementLifecycle() throws {
        let movement = try database.saveMovement(
            Movement(
                workspaceId: workspace.id, kind: .contribution, day: day("2026-11-05"), amountMinor: 50_000,
                label: " Tesouro ", createdAt: now), context: context)
        #expect(movement.label == "Tesouro")
        var edited = movement
        edited.amountMinor = 60_000
        let saved = try database.saveMovement(edited, context: context)
        #expect(saved.version == 2)
        #expect(throws: FinanceError.versionConflict) { try database.saveMovement(edited, context: context) }
        #expect(throws: FinanceError.zeroAmount) {
            var zero = saved
            zero.amountMinor = 0
            try database.saveMovement(zero, context: context)
        }
        try database.deleteMovement(movement.id, context: context)
        #expect(try database.finance(for: workspace.id).movements.isEmpty)
    }

    @Test("a recorded rate converts a foreign payment, keeps the original amount and refuses nonsense")
    func rates() throws {
        let client = try source()
        let usd = Currency(rawValue: "USD")
        let payment = try database.registerPayment(
            PaymentDraft(
                sourceId: client.id, receivedDay: day("2026-11-04"), amountMinor: 20_000, currency: usd, shares: [],
                keepsCredit: true), in: workspace.id, context: context)
        func rate(_ value: String, _ currency: Currency = usd) -> ExchangeRate {
            ExchangeRate(
                workspaceId: workspace.id, target: .payment, targetKey: payment.id.description, currency: currency,
                base: .brl, rate: value, day: day("2026-11-04"), origin: "PTAX", convertedMinor: 110_000,
                createdAt: now)
        }
        #expect(throws: FinanceError.invalidRate) { try database.recordRate(rate("0"), context: context) }
        #expect(throws: FinanceError.invalidRate) { try database.recordRate(rate("5", .brl), context: context) }
        #expect(throws: FinanceError.missingRateOrigin) {
            var unsourced = rate("5.5")
            unsourced.origin = " "
            try database.recordRate(unsourced, context: context)
        }
        try database.recordRate(rate("5.5"), context: context)
        let ledger = try database.finance(for: workspace.id)
        let received = FinanceMetrics.received(ledger, balances: LedgerBalances(ledger), in: nil)
        #expect(received.total.minor == 110_000 && received.total.isComplete)
        #expect(ledger.payments.first?.amountMinor == 20_000 && ledger.payments.first?.currency == usd)
    }

    @Test("a receipt image is read on this Mac into an amount and a date")
    func receiptOCR() async throws {
        let size = NSSize(width: 900, height: 360)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            let font = [NSAttributedString.Key.font: NSFont.systemFont(ofSize: 44)]
            ("Comprovante Pix" as NSString).draw(at: NSPoint(x: 40, y: 260), withAttributes: font)
            ("Data 04/12/2026" as NSString).draw(at: NSPoint(x: 40, y: 160), withAttributes: font)
            ("Valor R$ 1.250,00" as NSString).draw(at: NSPoint(x: 40, y: 60), withAttributes: font)
            return true
        }
        let png = try #require(
            image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:])
        )
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("receipt-\(UUID()).png")
        try png.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let suggestion = await ReceiptReader.suggestion(for: url, currency: .brl)
        #expect(suggestion == ReceiptSuggestion(amountMinor: 125_000, day: day("2026-12-04")))
    }
}
