import Foundation
import Testing

@testable import ShizumiCore

@Suite("Advanced finance rules")
struct FinanceAdvancedTests {
    let workspace = Workspace.ID()
    let created = Date(timeIntervalSince1970: 1_780_000_000)
    let brazil = Locale(identifier: "pt_BR")
    let usd = Currency(rawValue: "USD")

    func day(_ iso: String) -> Day { Day(iso: iso)! }

    // MARK: Statement import

    @Test("a CSV with quotes, a semicolon and a line break inside a field is read as written")
    func csvParsing() {
        let text =
            "\u{FEFF}Data;Histórico;Valor\r\n01/11/2026;\"Café; padaria\";-12,50\n02/11/2026;\"Linha\nquebrada\";1.500,00\n\n"
        let table = CSVTable.parse(text)
        #expect(table.count == 3)
        #expect(table[1] == ["01/11/2026", "Café; padaria", "-12,50"])
        #expect(table[2][1] == "Linha\nquebrada")
        #expect(CSVTable.parse("date,amount\n2026-11-01,3.50")[1] == ["2026-11-01", "3.50"])
    }

    @Test("the mapping is guessed from the header and the amounts, and amounts are read without a float")
    func mappingGuess() {
        let table = CSVTable.parse("Data;Descrição;Valor;Conta\n01/11/2026;Café;-12,50;Nubank\n")
        let mapping = ImportMapping.guess(table)
        #expect(mapping.dateColumn == 0 && mapping.descriptionColumn == 1 && mapping.amountColumn == 2)
        #expect(mapping.accountColumn == 3 && mapping.decimalComma && mapping.hasHeader)
        #expect(mapping.amount("R$ -1.234,56") == -123_456)
        #expect(mapping.amount("(80,00)") == -8_000)
        #expect(mapping.amount("45,90-") == -4_590)
        #expect(mapping.amount("1,234") == nil)
        #expect(mapping.day("31/02/2026") == nil)
        let iso = ImportMapping.guess(CSVTable.parse("date,amount,memo\n2026-11-01,1234.50,x"))
        #expect(iso.dateFormat == .yearMonthDay)
    }

    @Test("importing the same file twice adds nothing; two equal rows in one file are both kept")
    func importDedup() {
        let table = CSVTable.parse(
            "Data;Descrição;Valor\n01/11/2026;Café;-5,00\n01/11/2026;Café;-5,00\n03/11/2026;Cliente A;2.000,00\nxx;Erro;1,00\n"
        )
        let mapping = ImportMapping.guess(table)
        let first = StatementImport.preview(table, mapping: mapping, existingKeys: [])
        #expect(first.map(\.destination) == [.expense, .expense, .income, .skip])
        #expect(first[0].key != first[1].key)
        #expect(first[3].problem == .date)
        let again = StatementImport.preview(table, mapping: mapping, existingKeys: Set(first.map(\.key)))
        #expect(again.allSatisfy { $0.isDuplicate && $0.destination == .skip })
    }

    @Test("an OFX statement gives the same review as a CSV")
    func ofx() throws {
        let text = """
            OFXHEADER:100
            <OFX><BANKMSGSRSV1><STMTTRNRS><STMTRS><CURDEF>BRL<BANKACCTFROM><ACCTID>1234-5</BANKACCTFROM>
            <BANKTRANLIST>
            <STMTTRN><TRNTYPE>DEBIT<DTPOSTED>20261105120000[-3:BRT]<TRNAMT>-42.10<FITID>1<MEMO>Mercado</STMTTRN>
            <STMTTRN><TRNTYPE>CREDIT<DTPOSTED>20261106<TRNAMT>1500.00<FITID>2<NAME>PIX RECEBIDO</STMTTRN>
            </BANKTRANLIST></STMTRS></STMTTRNRS></BANKMSGSRSV1></OFX>
            """
        let parsed = try #require(OFXStatement.parse(text))
        let lines = StatementImport.preview(parsed.table, mapping: parsed.mapping, existingKeys: [])
        #expect(lines.map(\.amountMinor) == [-4_210, 150_000])
        #expect(lines.map(\.day) == [day("2026-11-05"), day("2026-11-06")])
        #expect(lines[0].description == "Mercado" && lines[0].account == "1234-5")
        #expect(OFXStatement.parse("Data;Valor") == nil)
    }

    func openRow(_ amount: Int, due: String, source: FinancialSource, currency: Currency = .brl) -> ReceivableRow {
        ReceivableRow(
            receivable: Receivable(
                workspaceId: workspace, sourceId: source.id, label: "x", amountMinor: amount, currency: currency,
                dueDay: day(due), createdAt: created), source: source, project: nil, receivedMinor: 0,
            balanceMinor: amount, status: ReceivableStatus(phase: .scheduled), lastReceivedDay: nil)
    }

    func incomeLine(_ csvRow: String) -> ImportLine {
        let table = CSVTable.parse("Data;Descrição;Valor\n\(csvRow)\n")
        return StatementImport.preview(table, mapping: .guess(table), existingKeys: [])[0]
    }

    @Test("suggestions rank equal amount and a named payer first, then the smaller difference and closer date")
    func reconciliationRanking() {
        let acme = FinancialSource(
            workspaceId: workspace, name: "Site", nature: .fixedPriceProject, organizationName: "Acme Ltda",
            createdAt: created)
        let beta = FinancialSource(workspaceId: workspace, name: "Beta", nature: .fixedPriceProject, createdAt: created)
        let acmeExact = openRow(100_000, due: "2026-11-01", source: acme)
        let betaExactNear = openRow(100_000, due: "2026-11-05", source: beta)
        let betaClose = openRow(101_000, due: "2026-11-06", source: beta)
        let acmeClose = openRow(99_500, due: "2026-11-06", source: acme)
        let line = incomeLine("06/11/2026;PIX RECEBIDO ACME TECNOLOGIA;1.000,00")
        let found = Reconciliation.suggestions(
            for: line, open: [betaClose, acmeClose, betaExactNear, acmeExact])
        #expect(found.map(\.receivableID) == [acmeExact.id, betaExactNear.id, acmeClose.id, betaClose.id])
        #expect(found[0].payer == "Acme Ltda" && found[0].differenceMinor == 0 && found[0].daysFromDue == 5)
        #expect(found[1].payer == nil && found[1].daysFromDue == 1)
        #expect(found[2].differenceMinor == 500 && found[3].differenceMinor == -1_000)
    }

    @Test("no suggestion outside the tolerance, the date window, the currency, or for money that left")
    func reconciliationLimits() {
        let source = FinancialSource(workspaceId: workspace, name: "A", nature: .fixedPriceProject, createdAt: created)
        let line = incomeLine("06/11/2026;Pix;1.000,00")
        // The tolerance is 2% of the open balance: 20,40 off 1.020,40 is in, 20,41 off 1.020,41 is out.
        let edge = openRow(102_040, due: "2026-11-06", source: source)
        let beyond = openRow(102_041, due: "2026-11-06", source: source)
        let late = openRow(100_000, due: "2026-10-26", source: source)
        let lastDay = openRow(100_000, due: "2026-10-27", source: source)
        let dollars = openRow(100_000, due: "2026-11-06", source: source, currency: usd)
        let found = Reconciliation.suggestions(for: line, open: [edge, beyond, late, lastDay, dollars])
        #expect(Set(found.map(\.receivableID)) == [edge.id, lastDay.id])
        #expect(Reconciliation.suggestions(for: line, open: [edge], tolerancePercent: 0).isEmpty)
        #expect(Reconciliation.suggestions(for: incomeLine("06/11/2026;Pix;-1.000,00"), open: [lastDay]).isEmpty)
    }

    @Test("suggesting fills the list of each income row and never chooses a charge")
    func reconciliationNeverChooses() {
        let source = FinancialSource(workspaceId: workspace, name: "A", nature: .fixedPriceProject, createdAt: created)
        let charge = openRow(100_000, due: "2026-11-05", source: source)
        let table = CSVTable.parse("Data;Descrição;Valor\n06/11/2026;Pix;1.000,00\n06/11/2026;Mercado;-1.000,00\n")
        let lines = StatementImport.suggestMatches(
            StatementImport.preview(table, mapping: .guess(table), existingKeys: []), open: [charge])
        #expect(lines.map(\.match) == [nil, nil])
        #expect(lines[0].suggestions.map(\.receivableID) == [charge.id] && lines[1].suggestions.isEmpty)
    }

    // MARK: Currencies

    @Test("a recorded rate converts half up in base ten, and an unreadable rate is refused")
    func conversion() {
        #expect(ExchangeRate.convert(10_000, from: usd, to: .brl, rate: "5.4321") == 54_321)
        #expect(ExchangeRate.convert(1, from: usd, to: .brl, rate: "0.5") == 1)
        #expect(ExchangeRate.convert(-1, from: usd, to: .brl, rate: "0.5") == -1)
        #expect(ExchangeRate.convert(1_000, from: Currency(rawValue: "JPY"), to: .brl, rate: "0.0372") == 3_720)
        #expect(ExchangeRate.convert(100, from: usd, to: .brl, rate: "0") == nil)
        #expect(ExchangeRate.normalize("5,43", locale: brazil) == "5.43")
        #expect(ExchangeRate.normalize(",5", locale: brazil) == "0.5")
        #expect(ExchangeRate.normalize("-1", locale: brazil) == nil)
        #expect(ExchangeRate.normalize("abc", locale: brazil) == nil)
    }

    @Test("a payment in another currency counts once its rate is recorded, and the latest rate wins")
    func receivedWithRate() {
        var ledger = FinanceLedger()
        let source = FinancialSource(workspaceId: workspace, name: "A", nature: .fixedPriceProject, createdAt: created)
        ledger.sources = [source]
        let local = Payment(
            workspaceId: workspace, sourceId: source.id, receivedDay: day("2026-11-03"), amountMinor: 10_000,
            createdAt: created)
        let foreign = Payment(
            workspaceId: workspace, sourceId: source.id, receivedDay: day("2026-11-04"), amountMinor: 20_000,
            currency: usd, createdAt: created)
        ledger.payments = [local, foreign]
        let balances = LedgerBalances(ledger)
        let before = FinanceMetrics.received(ledger, balances: balances, in: nil)
        #expect(before.total.minor == 10_000 && before.total.unconverted == [usd: 20_000])
        func rate(_ value: String, at seconds: TimeInterval) -> ExchangeRate {
            ExchangeRate(
                workspaceId: workspace, target: .payment, targetKey: foreign.id.description, currency: usd, base: .brl,
                rate: value, day: day("2026-11-04"), origin: "Banco", convertedMinor: 0,
                createdAt: created.addingTimeInterval(seconds))
        }
        ledger.rates = [rate("5.5", at: 10), rate("5", at: 0)]
        let after = FinanceMetrics.received(ledger, balances: LedgerBalances(ledger), in: nil)
        #expect(after.total.minor == 120_000 && after.total.isComplete)
    }

    @Test("expenses, own transfers and contributions are summed apart and never as income")
    func movementTotals() {
        func movement(_ kind: Movement.Kind, _ amount: Int, _ iso: String) -> Movement {
            Movement(
                workspaceId: workspace, kind: kind, day: day(iso), amountMinor: amount, label: "x", createdAt: created)
        }
        let list = [
            movement(.expense, 1_000, "2026-11-01"), movement(.expense, 500, "2026-10-31"),
            movement(.ownTransfer, 7_000, "2026-11-02"), movement(.contribution, 3_000, "2026-11-03"),
        ]
        let totals = MovementTotals(list, in: PlannedSpan(start: day("2026-11-01"), end: day("2026-11-30")), base: .brl)
        #expect(totals.expenses.minor == 1_000 && totals.transfers.minor == 7_000)
        #expect(totals.contributions.minor == 3_000)
    }

    // MARK: Scenarios

    @Test("a scenario delays, cuts and adds income without touching the records")
    func scenario() {
        var ledger = FinanceLedger()
        let kept = FinancialSource(workspaceId: workspace, name: "A", nature: .fixedPriceProject, createdAt: created)
        let lost = FinancialSource(workspaceId: workspace, name: "B", nature: .fixedPriceProject, createdAt: created)
        ledger.sources = [kept, lost]
        func charge(_ source: FinancialSource, _ amount: Int, _ due: String) -> Receivable {
            Receivable(
                workspaceId: workspace, sourceId: source.id, label: "x", amountMinor: amount, dueDay: day(due),
                createdAt: created)
        }
        ledger.receivables = [
            charge(kept, 100_000, "2026-11-25"), charge(lost, 40_000, "2026-11-20"), charge(kept, 9_999, "2026-10-01"),
        ]
        let balances = LedgerBalances(ledger)
        var scenario = FinanceScenario()
        scenario.delayDays = 10
        scenario.collectedPercent = 50
        scenario.lostSourceIDs = [lost.id]
        scenario.extraMonthlyMinor = 1_000
        let months = ScenarioForecast.months(
            ledger, balances: balances, today: day("2026-11-10"), months: 2, scenario: scenario)
        #expect(months.map(\.expected.minor) == [140_000, 0])
        #expect(months.map(\.scenario.minor) == [1_000, 51_000])
        let neutral = ScenarioForecast.months(
            ledger, balances: balances, today: day("2026-11-10"), months: 2, scenario: FinanceScenario())
        #expect(neutral.map(\.scenario) == neutral.map(\.expected))
        #expect(ScenarioForecast.scaled(-5, 50) == -3)
    }

    @Test("income and expenses between two positions explain part of the change; transfers explain nothing")
    func netWorthExplanation() {
        var ledger = FinanceLedger()
        let source = FinancialSource(workspaceId: workspace, name: "A", nature: .salary, createdAt: created)
        ledger.sources = [source]
        func pay(_ amount: Int, _ iso: String) -> Payment {
            Payment(
                workspaceId: workspace, sourceId: source.id, receivedDay: day(iso), amountMinor: amount,
                createdAt: created)
        }
        // The payment on the earlier date is already inside that position, so it is left out.
        ledger.payments = [pay(1_000_000, "2026-10-31"), pay(600_000, "2026-11-05")]
        func move(_ kind: Movement.Kind, _ amount: Int, _ iso: String) -> Movement {
            Movement(
                workspaceId: workspace, kind: kind, day: day(iso), amountMinor: amount, label: "x",
                createdAt: created)
        }
        ledger.movements = [
            move(.expense, 250_000, "2026-11-10"), move(.ownTransfer, 900_000, "2026-11-11"),
            move(.contribution, 100_000, "2026-11-12"),
        ]
        func position(_ iso: String, _ net: Int) -> NetWorthPosition {
            var assets = Aggregate(base: .brl)
            assets.add(net, .brl)
            return NetWorthPosition(
                day: day(iso), assets: assets, liabilities: Aggregate(base: .brl), isPartial: false,
                lacksLiabilities: false, missingItemIDs: [], hasEstimates: false)
        }
        let explained = NetWorthExplanation(
            from: position("2026-10-31", 5_000_000), to: position("2026-11-30", 5_400_000), ledger: ledger,
            balances: LedgerBalances(ledger))
        #expect(explained.change.minor == 400_000)
        #expect(explained.received.minor == 600_000 && explained.expenses.minor == 250_000)
        #expect(explained.unexplainedMinor == 50_000)

        var partial = position("2026-11-30", 5_400_000)
        partial.isPartial = true
        let unknown = NetWorthExplanation(
            from: position("2026-10-31", 5_000_000), to: partial, ledger: ledger, balances: LedgerBalances(ledger))
        #expect(unknown.unexplainedMinor == nil)
    }

    // MARK: Receipts

    @Test("a receipt's text suggests the amount next to its label and the first date")
    func receiptText() {
        let pix = ["Comprovante de transferência", "04 DEZ. 2026 - 10:32", "Valor", "R$ 1.250,00", "Tarifa R$ 0,00"]
        #expect(ReceiptText.suggest(pix) == ReceiptSuggestion(amountMinor: 125_000, day: day("2026-12-04")))
        let boleto = ["Pagamento efetuado em 03/11/2026", "Juros 2,00", "Desconto 1,00", "Documento 1.234,00"]
        #expect(ReceiptText.suggest(boleto) == ReceiptSuggestion(amountMinor: 123_400, day: day("2026-11-03")))
        #expect(ReceiptText.suggest(["Nada aqui"]).isEmpty)
    }

    @Test("a receipt's text suggests the payer and the transaction identifier after their labels")
    func receiptPayer() {
        let pix = [
            "Comprovante Pix", "Valor: R$ 500,00", "Pagador", "ANA SOUZA", "ID da transação: E1234567890ABC",
        ]
        let found = ReceiptText.suggest(pix)
        #expect(found.payer == "ANA SOUZA" && found.identifier == "E1234567890ABC")
        let inline = ReceiptText.suggest(["Nome do pagador: Acme Ltda", "Autenticação", "9F2A-77"])
        #expect(inline.payer == "Acme Ltda" && inline.identifier == "9F2A-77" && !inline.isEmpty)
        // "Data" and "Desconto" start like "de" but are not the label.
        #expect(ReceiptText.suggest(["Data 03/11/2026", "Desconto 1,00"]).payer == nil)
    }
}
