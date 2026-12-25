import Foundation
import Testing

@testable import ShizumiCore

@Suite("Finance rules")
struct FinanceRulesTests {
    let workspace = Workspace.ID()
    let created = Date(timeIntervalSince1970: 1_780_000_000)
    let brazil = Locale(identifier: "pt_BR")

    func day(_ iso: String) -> Day { Day(iso: iso)! }

    func source(_ name: String, _ nature: RevenueNature) -> FinancialSource {
        FinancialSource(workspaceId: workspace, name: name, nature: nature, createdAt: created)
    }

    func rule(
        _ source: FinancialSource, _ amount: Int, _ cadence: RecurrenceCadence = .monthly,
        from start: String = "2026-01-05"
    ) -> RecurrenceRule {
        RecurrenceRule(
            workspaceId: workspace, sourceId: source.id, title: source.name, nature: source.nature, cadence: cadence,
            startDay: day(start), amountMinor: amount, createdAt: created)
    }

    func amounts(_ plan: PaymentPlan, _ total: Int) throws -> [Int] {
        try plan.lines(totalMinor: total).map(\.amountMinor)
    }

    // MARK: Money

    @Test("money is written in the local format and read back without a float")
    func moneyFormatting() {
        let amount = Money(minor: 1_234_56)
        #expect(amount.formatted(locale: brazil).replacingOccurrences(of: "\u{a0}", with: " ") == "R$ 1.234,56")
        #expect(amount.plain == "1234.56")
        #expect(Money(minor: -5).plain == "-0.05")
        #expect(Money(minor: 1500, currency: Currency(rawValue: "JPY")).plain == "1500")
        #expect(Money.parse("R$ 10.000,00", locale: brazil) == Money(minor: 1_000_000))
        #expect(Money.parse("2333,3", locale: brazil)?.minor == 233_330)
        #expect(Money.parse("1500", locale: brazil)?.minor == 150_000)
        #expect(Money.parse("1,234.56", locale: Locale(identifier: "en_US"))?.minor == 123_456)
        // A third decimal is refused, never rounded away.
        #expect(Money.parse("10,005", locale: brazil) == nil)
        #expect(Money.parse("abc", locale: brazil) == nil)
    }

    @Test("privacy mode hides amounts written in text and leaves dates, times and task numbers")
    func amountMask() {
        let hidden = [
            "R$ 1.234,56", "R$1.234,56", "R$ 7", "-R$ 50,00", "7.500", "1.234,56", "7500,00", "7500 reais",
            "US$ 1,234.56", Money(minor: 750_000).formatted(locale: brazil), "40 BRL",
        ]
        for amount in hidden {
            #expect(AmountMask.hide("O total é \(amount).") == "O total é •••.", "\(amount)")
        }
        #expect(AmountMask.hide("Recebi 400,00 e faltam 7.100,00") == "Recebi ••• e faltam •••")
        let kept = [
            "#12", "#1234", "12/03/2026", "2026-12-07", "07.12.2026", "14:30", "14h30", "12,5%", "12,50 %",
            "3 tarefas", "versão 1.2.3", "2026", "123.456.789-00", "1500",
        ]
        for text in kept {
            #expect(AmountMask.hide("Veja \(text) hoje") == "Veja \(text) hoje", "\(text)")
        }
        #expect(AmountMask.spoken("Valor: •••") == "Valor: valor oculto")
    }

    // MARK: Instalments

    @Test("the four examples of the instalment table close exactly in centavos")
    func installmentTable() throws {
        let first = day("2026-12-10")
        let simple = try amounts(PaymentPlan(mode: .single, firstDue: first), 150_000)
        #expect(simple == [150_000])
        let projectA = try amounts(PaymentPlan(mode: .equal, count: 10, firstDue: first), 1_000_000)
        #expect(projectA == Array(repeating: 100_000, count: 10))
        let projectB = try amounts(
            PaymentPlan(mode: .downPayment, entry: .percent(hundredths: 5_000), count: 6, firstDue: first), 1_200_000)
        #expect(projectB == [600_000] + Array(repeating: 100_000, count: 6))
        let projectC = try amounts(
            PaymentPlan(mode: .downPayment, entry: .percent(hundredths: 3_000), count: 3, firstDue: first), 1_000_000)
        #expect(projectC == [300_000, 233_333, 233_333, 233_334])
        for (lines, total) in [(simple, 150_000), (projectA, 1_000_000), (projectB, 1_200_000), (projectC, 1_000_000)] {
            #expect(lines.reduce(0, +) == total)
        }
    }

    @Test("a down payment of zero or of everything, and a fixed one, are valid plans")
    func downPaymentEdges() throws {
        let first = day("2026-12-10")
        let none = try PaymentPlan(mode: .downPayment, entry: .percent(hundredths: 0), count: 2, firstDue: first)
            .lines(totalMinor: 100_001)
        let noneAmounts: [Int] = none.map(\.amountMinor)
        #expect(noneAmounts == [50_000, 50_001])
        #expect(none.first?.kind == .installment(number: 1, of: 2))
        let all = try PaymentPlan(mode: .downPayment, entry: .percent(hundredths: 10_000), count: 5, firstDue: first)
            .lines(totalMinor: 80_000)
        #expect(all == [PlanLine(kind: .entry, amountMinor: 80_000, dueDay: first)])
        let fixed = try PaymentPlan(
            mode: .downPayment, entry: .fixed(minor: 25_000), count: 3, firstDue: day("2027-01-15"),
            entryDue: day("2026-12-01")
        ).lines(totalMinor: 100_000)
        let fixedAmounts: [Int] = fixed.map(\.amountMinor)
        #expect(fixedAmounts == [25_000, 25_000, 25_000, 25_000])
        // The down payment has its own date, independent of the first instalment.
        let fixedDays: [String] = fixed.map(\.dueDay.iso)
        #expect(fixedDays == ["2026-12-01", "2027-01-15", "2027-02-15", "2027-03-15"])
    }

    @Test("invalid plans are refused: negative, zero instalment, percentage out of range, sum off the total")
    func planValidation() {
        let first = day("2026-12-10")
        #expect(throws: FinanceError.negativeAmount) {
            try PaymentPlan(mode: .single, firstDue: first).lines(totalMinor: -1)
        }
        #expect(throws: FinanceError.zeroAmount) {
            try PaymentPlan(mode: .single, firstDue: first).lines(totalMinor: 0)
        }
        #expect(throws: FinanceError.installmentTooSmall) {
            try PaymentPlan(mode: .equal, count: 10, firstDue: first).lines(totalMinor: 9)
        }
        #expect(throws: FinanceError.invalidCount) {
            try PaymentPlan(mode: .equal, count: 0, firstDue: first).lines(totalMinor: 100)
        }
        #expect(throws: FinanceError.invalidPercent) {
            try PaymentPlan(mode: .downPayment, entry: .percent(hundredths: 10_001), firstDue: first).lines(
                totalMinor: 100)
        }
        var custom = PaymentPlan(mode: .custom, firstDue: first)
        custom.customLines = [
            PlanLine(kind: .custom, amountMinor: 30_000, dueDay: first, note: "Entrega do protótipo"),
            PlanLine(kind: .custom, amountMinor: 50_000, dueDay: day("2027-02-20")),
        ]
        #expect(custom.undistributed(totalMinor: 100_000) == 20_000)
        #expect(throws: FinanceError.planDoesNotMatchTotal(undistributedMinor: 20_000)) {
            try custom.lines(totalMinor: 100_000)
        }
        custom.customLines.append(PlanLine(kind: .custom, amountMinor: 20_000, dueDay: day("2027-03-01")))
        let labels: [String]? = try? custom.lines(totalMinor: 100_000).map(\.label)
        #expect(labels == ["Entrega do protótipo", "Cobrança", "Cobrança"])
    }

    @Test("monthly dates keep the original day as the anchor: 31, last day of February, 31 again")
    func monthlyAnchor() throws {
        let lines = try PaymentPlan(mode: .equal, count: 4, firstDue: day("2027-01-31")).lines(totalMinor: 400)
        let days: [String] = lines.map(\.dueDay.iso)
        #expect(days == ["2027-01-31", "2027-02-28", "2027-03-31", "2027-04-30"])
        let leap = try PaymentPlan(mode: .equal, count: 2, firstDue: day("2028-01-31")).lines(totalMinor: 200)
        #expect(leap.last?.dueDay == day("2028-02-29"))
        let weekly = try PaymentPlan(mode: .equal, count: 3, cadence: .weekly, firstDue: day("2026-12-28"))
            .lines(totalMinor: 300)
        let weeklyDays: [String] = weekly.map(\.dueDay.iso)
        #expect(weeklyDays == ["2026-12-28", "2027-01-04", "2027-01-11"])
    }

    @Test("renegotiating keeps charges with payments and refuses a total below what was received")
    func renegotiationProposal() throws {
        let client = source("Cliente A", .fixedPriceProject)
        let charges = (1...3).map { index in
            Receivable(
                workspaceId: workspace, sourceId: client.id, label: "Parcela \(index) de 3", amountMinor: 100_000,
                dueDay: day("2026-1\(index - 1)-10"), createdAt: created)
        }
        let received = [charges[0].id: 100_000, charges[1].id: 40_000]
        let proposal = try Renegotiation.propose(charges: charges, received: received, newTotalMinor: 350_000)
        #expect(proposal.kept == [charges[0], charges[1]])
        #expect(proposal.replaceable == [charges[2]])
        #expect(proposal.receivedMinor == 140_000)
        #expect(proposal.openMinor == 150_000)
        #expect(throws: FinanceError.totalBelowReceived(receivedMinor: 140_000)) {
            try Renegotiation.propose(charges: charges, received: received, newTotalMinor: 100_000)
        }
        #expect(throws: FinanceError.totalBelowPaidCharges(minor: 200_000)) {
            try Renegotiation.propose(charges: charges, received: received, newTotalMinor: 150_000)
        }
    }

    // MARK: Recurrences

    @Test("a monthly rule on the 31st, with a pause and a raise, produces each charge once (engine)")
    func recurrenceCalendar() {
        var monthly = rule(source("Cliente B", .recurringService), 100_000, from: "2027-01-31")
        monthly.pauses = [RecurrenceRule.Pause(from: day("2027-03-01"), until: day("2027-03-31"))]
        monthly.setAmount(120_000, from: day("2027-05-01"))
        let occurrences = RecurrenceEngine.occurrences(of: monthly, through: day("2027-06-30"))
        let days: [String] = occurrences.map(\.dueDay.iso)
        #expect(days == ["2027-01-31", "2027-02-28", "2027-04-30", "2027-05-31", "2027-06-30"])
        let keys: [String] = occurrences.map(\.key)
        #expect(keys == ["2027-01", "2027-02", "2027-04", "2027-05", "2027-06"])
        let values: [Int] = occurrences.map(\.amountMinor)
        #expect(values == [100_000, 100_000, 100_000, 120_000, 120_000])
        // The same input gives the same list: keys are stable across runs.
        #expect(RecurrenceEngine.occurrences(of: monthly, through: day("2027-06-30")) == occurrences)
        #expect(Set(keys).count == keys.count)
        #expect(monthly.status(on: day("2027-03-15")) == .paused)
        #expect(monthly.status(on: day("2027-01-01")) == .scheduled)
        monthly.endDay = day("2027-05-31")
        #expect(RecurrenceEngine.occurrences(of: monthly, through: day("2027-12-31")).count == 4)
        #expect(monthly.status(on: day("2027-06-01")) == .ended)
    }

    @Test("a project of 12 thousand plus a fee of 1 thousand has an MRR of 1 thousand")
    func mrrIgnoresFixedPrice() {
        var ledger = FinanceLedger()
        let client = source("Cliente A", .recurringService)
        ledger.sources = [client]
        ledger.agreements = [
            FinancialAgreement(
                workspaceId: workspace, sourceId: client.id, title: "Projeto", totalMinor: 1_200_000,
                effectiveFrom: day("2026-01-05"), createdAt: created)
        ]
        ledger.receivables = (0..<12).map { index in
            Receivable(
                workspaceId: workspace, sourceId: client.id, agreementId: ledger.agreements[0].id,
                label: "Parcela \(index + 1) de 12", amountMinor: 100_000,
                dueDay: .civil(monthIndex: day("2026-01-05").monthIndex + index, day: 5), createdAt: created)
        }
        ledger.rules = [rule(client, 100_000)]
        #expect(FinanceMetrics.mrr(ledger, on: day("2026-06-15")).total.minor == 100_000)
        #expect(FinanceMetrics.contracted(ledger).minor == 1_200_000)
    }

    @Test("two salaries stay out of MRR; the documented example gives 3,400 and 9,400")
    func salariesAreNotMRR() {
        var ledger = FinanceLedger()
        let employerA = source("Empresa A", .salary)
        let employerB = source("Empresa B", .salary)
        ledger.sources = [employerA, employerB]
        ledger.rules = [rule(employerA, 400_000), rule(employerB, 200_000)]
        #expect(FinanceMetrics.mrr(ledger, on: day("2026-06-15")).total.minor == 0)
        #expect(FinanceMetrics.recurringIncome(ledger, on: day("2026-06-15")).total.minor == 600_000)

        // Two clients at 1,500 and 900 a month, one quarterly contract of 3,000 and a salary of 6,000.
        var example = FinanceLedger()
        let service = source("Clientes", .recurringService)
        example.sources = [service, employerA]
        example.rules = [
            rule(service, 150_000), rule(service, 90_000), rule(service, 300_000, .quarterly), rule(employerA, 600_000),
        ]
        #expect(FinanceMetrics.mrr(example, on: day("2026-06-15")).total.minor == 340_000)
        #expect(FinanceMetrics.recurringIncome(example, on: day("2026-06-15")).total.minor == 940_000)
    }

    @Test("MRR follows the rule in force on the reference date, and day intervals stay out")
    func mrrByReferenceDate() {
        var ledger = FinanceLedger()
        let service = source("Cliente", .recurringService)
        ledger.sources = [service]
        var fee = rule(service, 100_000)
        fee.setAmount(130_000, from: day("2026-07-01"))
        fee.pauses = [RecurrenceRule.Pause(from: day("2026-09-01"), until: day("2026-09-30"))]
        let weekly = rule(service, 30_000, .weekly)
        let yearly = rule(service, 1_200_000, .yearly)
        let everyTenDays = rule(service, 10_000, .days(10))
        ledger.rules = [fee, weekly, yearly, everyTenDays]
        // 1,000 + 300 × 52 / 12 + 12,000 / 12 = 1,000 + 1,300 + 1,000.
        let june = FinanceMetrics.mrr(ledger, on: day("2026-06-15"))
        #expect(june.total.minor == 330_000)
        #expect(june.excludedRuleIDs == [everyTenDays.id])
        // The raise does not rewrite June, and a pause takes the rule out only while it lasts.
        #expect(FinanceMetrics.mrr(ledger, on: day("2026-08-15")).total.minor == 360_000)
        #expect(FinanceMetrics.mrr(ledger, on: day("2026-09-15")).total.minor == 230_000)
        #expect(FinanceMetrics.mrr(ledger, on: day("2025-12-01")).total.minor == 0)
    }

    // MARK: Net worth

    @Test("assets of 140 thousand less debts of 15.2 thousand are 124.8 thousand, whatever was earned")
    func netWorthIsNotIncome() {
        var ledger = FinanceLedger()
        let account = NetWorthItem(workspaceId: workspace, name: "Conta", category: .bankAccount, createdAt: created)
        let funds = NetWorthItem(
            workspaceId: workspace, name: "Investimentos", category: .investment, createdAt: created)
        let card = NetWorthItem(workspaceId: workspace, name: "Cartão", category: .creditCard, createdAt: created)
        ledger.netWorthItems = [account, funds, card]
        let snapshot = NetWorthSnapshot(
            workspaceId: workspace, day: day("2026-11-30"),
            lines: [
                .init(itemId: account.id, balanceMinor: 4_000_000), .init(itemId: funds.id, balanceMinor: 10_000_000),
                .init(itemId: card.id, balanceMinor: 1_520_000),
            ], createdAt: created)
        let position = NetWorthEngine.position(of: snapshot, items: ledger.netWorthItems, base: .brl)
        #expect(position.assets.minor == 14_000_000)
        #expect(position.liabilities.minor == 1_520_000)
        #expect(position.net.minor == 12_480_000)
        #expect(position.isComplete)

        // Receiving 18,500 afterwards changes no position: only a new snapshot does.
        let employer = source("Empresa", .salary)
        ledger.sources = [employer]
        ledger.snapshots = [snapshot]
        ledger.payments = [
            Payment(
                workspaceId: workspace, sourceId: employer.id, receivedDay: day("2026-12-05"), amountMinor: 1_850_000,
                createdAt: created)
        ]
        let months = NetWorthEngine.monthly(
            snapshots: ledger.snapshots, items: ledger.netWorthItems, base: .brl, from: day("2026-10-01"),
            through: day("2026-12-31"))
        let nets: [Int?] = months.map { $0.position?.net.minor }
        #expect(nets == [nil, 12_480_000, 12_480_000])
        let carried: [Bool] = months.map(\.isCarried)
        #expect(carried == [false, false, true])
        // December shows November's balances with their real date.
        #expect(months[2].position?.day == day("2026-11-30"))
    }

    @Test("moving money between own accounts changes neither income nor consolidated net worth")
    func ownTransfer() {
        var ledger = FinanceLedger()
        let account = NetWorthItem(workspaceId: workspace, name: "Conta", category: .bankAccount, createdAt: created)
        let funds = NetWorthItem(workspaceId: workspace, name: "Reserva", category: .reserve, createdAt: created)
        let slice = NetWorthItem(
            workspaceId: workspace, name: "CDB dentro da reserva", category: .investment, includedInId: funds.id,
            createdAt: created)
        ledger.netWorthItems = [account, funds, slice]
        func snapshot(_ iso: String, _ bank: Int, _ reserve: Int) -> NetWorthSnapshot {
            NetWorthSnapshot(
                workspaceId: workspace, day: day(iso), confirmsNoLiabilities: true,
                lines: [
                    .init(itemId: account.id, balanceMinor: bank), .init(itemId: funds.id, balanceMinor: reserve),
                    .init(itemId: slice.id, balanceMinor: 300_000),
                ], createdAt: created)
        }
        let before = NetWorthEngine.position(
            of: snapshot("2026-11-30", 1_000_000, 500_000), items: ledger.netWorthItems, base: .brl)
        let after = NetWorthEngine.position(
            of: snapshot("2026-12-31", 600_000, 900_000), items: ledger.netWorthItems, base: .brl)
        // The item inside the reserve is not added a second time.
        #expect(before.net.minor == 1_500_000)
        #expect(after.net.minor == 1_500_000)
        #expect(after.isComplete)

        let own = source("Minha conta", .other)
        ledger.sources = [own]
        ledger.payments = [
            Payment(
                workspaceId: workspace, sourceId: own.id, kind: .ownTransfer, receivedDay: day("2026-12-10"),
                amountMinor: 400_000, createdAt: created)
        ]
        let received = FinanceMetrics.received(ledger, balances: LedgerBalances(ledger), in: nil)
        #expect(received.total.minor == 0)
        #expect(received.paymentIDs.isEmpty)
    }

    @Test("a missing rate or a missing balance is flagged and never counted as zero")
    func missingDataIsFlagged() {
        var ledger = FinanceLedger()
        let abroad = source("Cliente no exterior", .oneOffService)
        ledger.sources = [abroad]
        let dollars = Currency(rawValue: "usd")
        ledger.payments = [
            Payment(
                workspaceId: workspace, sourceId: abroad.id, receivedDay: day("2026-12-01"), amountMinor: 50_000,
                createdAt: created),
            Payment(
                workspaceId: workspace, sourceId: abroad.id, receivedDay: day("2026-12-02"), amountMinor: 20_000,
                currency: dollars, createdAt: created),
        ]
        let received = FinanceMetrics.received(ledger, balances: LedgerBalances(ledger), in: nil).total
        #expect(received.minor == 50_000)
        #expect(received.unconverted == [dollars: 20_000])
        #expect(!received.isComplete)

        let account = NetWorthItem(workspaceId: workspace, name: "Conta", category: .bankAccount, createdAt: created)
        let broker = NetWorthItem(workspaceId: workspace, name: "Corretora", category: .investment, createdAt: created)
        let partial = NetWorthSnapshot(
            workspaceId: workspace, day: day("2026-12-31"), lines: [.init(itemId: account.id, balanceMinor: 100_000)],
            createdAt: created)
        let position = NetWorthEngine.position(of: partial, items: [account, broker], base: .brl)
        #expect(position.missingItemIDs == [broker.id])
        #expect(position.lacksLiabilities)
        #expect(!position.isComplete)
        // No history is not the same as zero: the trend has no value before the first record.
        let trend = FinanceMetrics.trend(ledger, balances: LedgerBalances(ledger), months: 3, today: day("2026-12-15"))
        let values: [Int?] = trend.map { $0.received?.minor }
        #expect(values == [nil, nil, 50_000])
        // Growth over a base of zero has no percentage.
        #expect(FinanceChange(current: 50_000, previous: 0).percentHundredths == nil)
        #expect(FinanceChange(current: 150_000, previous: 100_000).percentHundredths == 5_000)
        #expect(FinanceChange(current: 50_000, previous: 100_000).percentHundredths == -5_000)
    }

    // MARK: Periods, forecast, export, reminders

    @Test("periods resolve to whole months and each has its previous equivalent")
    func periods() {
        let today = day("2026-03-15")
        #expect(
            FinancePeriod.thisMonth.span(today: today) == PlannedSpan(start: day("2026-03-01"), end: day("2026-03-31")))
        #expect(
            FinancePeriod.lastMonth.span(today: today) == PlannedSpan(start: day("2026-02-01"), end: day("2026-02-28")))
        #expect(
            FinancePeriod.lastMonths(3).span(today: today)
                == PlannedSpan(start: day("2026-01-01"), end: day("2026-03-31")))
        #expect(
            FinancePeriod.thisYear.span(today: today) == PlannedSpan(start: day("2026-01-01"), end: day("2026-12-31")))
        #expect(FinancePeriod.all.span(today: today) == nil)
        #expect(
            FinancePeriod.thisMonth.previous(today: today)
                == PlannedSpan(start: day("2026-02-01"), end: day("2026-02-28")))
        #expect(
            FinancePeriod.lastMonths(3).previous(today: today)
                == PlannedSpan(start: day("2025-10-01"), end: day("2025-12-31")))
        let week = FinancePeriod.custom(PlannedSpan(start: day("2026-03-09"), end: day("2026-03-15")))
        #expect(week.previous(today: today) == PlannedSpan(start: day("2026-03-02"), end: day("2026-03-08")))
    }

    @Test("the forecast adds charges due and occurrences not written yet, each once, with late ones apart")
    func forecastDeduplicates() {
        var ledger = FinanceLedger()
        let service = source("Cliente", .recurringService)
        ledger.sources = [service]
        let fee = rule(service, 100_000, from: "2026-10-05")
        ledger.rules = [fee]
        // October is late, November was written, December and January are still virtual.
        let written: [String] = ["2026-10", "2026-11"]
        ledger.receivables = written.map { key in
            Receivable(
                workspaceId: workspace, sourceId: service.id, recurrenceId: fee.id, occurrenceKey: key,
                label: "Mensalidade \(key)", amountMinor: 100_000, dueDay: day("\(key)-05"), createdAt: created)
        }
        let span = PlannedSpan(start: day("2026-11-01"), end: day("2027-01-31"))
        let forecast = FinanceMetrics.forecast(
            ledger, balances: LedgerBalances(ledger), in: span, today: day("2026-11-02"))
        #expect(forecast.overdue.minor == 100_000)
        #expect(forecast.scheduled.minor == 100_000)
        #expect(forecast.projected.minor == 200_000)
    }

    @Test("exported fields are quoted, and text that looks like a formula is neutralised")
    func csvEscaping() {
        #expect(FinanceCSV.escape("Cliente, Ltda") == "\"Cliente, Ltda\"")
        #expect(FinanceCSV.escape("disse \"ok\"") == "\"disse \"\"ok\"\"\"")
        #expect(FinanceCSV.escape("=HYPERLINK(\"http://x\")") == "\"'=HYPERLINK(\"\"http://x\"\")\"")
        #expect(FinanceCSV.escape("-400.00") == "-400.00")
        #expect(FinanceCSV.table(["a", "b"], [["1", "2"]]) == "a,b\r\n1,2\r\n")
    }

    @Test("reminders are opt-in, grouped, and never carry an amount")
    func reminders() {
        let client = source("Cliente", .oneOffService)
        func row(_ iso: String, _ amount: Int) -> ReceivableRow {
            let receivable = Receivable(
                workspaceId: workspace, sourceId: client.id, label: "Serviço", amountMinor: amount, dueDay: day(iso),
                createdAt: created)
            return ReceivableRow(
                receivable: receivable, source: client, project: nil, receivedMinor: 0, balanceMinor: amount,
                status: ReceivableStatus(phase: .scheduled), lastReceivedDay: nil)
        }
        let rows = [
            row("2026-12-01", 987_654), row("2026-12-09", 123_456), row("2026-12-10", 55_500), row("2027-02-01", 1),
        ]
        var preference = FinanceReminderPreference()
        let today = day("2026-12-07")
        #expect(FinanceReminders.plan(rows: rows, today: today, preference: preference, isModuleActive: true).isEmpty)
        preference.isEnabled = true
        #expect(FinanceReminders.plan(rows: rows, today: today, preference: preference, isModuleActive: false).isEmpty)
        let planned = FinanceReminders.plan(rows: rows, today: today, preference: preference, isModuleActive: true)
        let kinds: [FinanceReminder.Kind] = planned.map(\.kind)
        #expect(kinds == [.upcoming, .overdue])
        #expect(planned[0].receivableIDs.count == 2)
        #expect(planned[0].body == "Há 2 pagamentos previstos para os próximos dias. Quer revisar?")
        #expect(planned[1].body == "Uma cobrança passou do vencimento e segue em aberto. Quer revisar?")
        let text = planned.map { $0.title + $0.body }.joined()
        for forbidden in ["R$", "987", "123", "555", ","] { #expect(!text.contains(forbidden)) }
    }

    // MARK: Charts and grouping

    func paid(_ source: FinancialSource, _ amount: Int, on iso: String) -> Payment {
        Payment(
            workspaceId: workspace, sourceId: source.id, receivedDay: day(iso), amountMinor: amount, createdAt: created)
    }

    @Test("civil day numbers are exact around leap years and month ends, both ways")
    func civilNumbers() {
        #expect(day("1970-01-01").civilNumber == 0)
        #expect(day("2000-03-01").civilNumber - day("2000-02-28").civilNumber == 2)
        #expect(day("2100-03-01").civilNumber - day("2100-02-28").civilNumber == 1)
        for iso in ["1969-12-31", "2024-02-29", "2026-12-07", "2027-01-01"] {
            #expect(Day(civilNumber: day(iso).civilNumber) == day(iso))
        }
    }

    @Test("weekly, monthly and yearly grouping add the same payments into different buckets")
    func grouping() {
        var ledger = FinanceLedger()
        let client = source("Cliente", .oneOffService)
        ledger.sources = [client]
        // 2026-12-06 is a Sunday and 2026-12-07 a Monday.
        ledger.payments = [
            paid(client, 10_000, on: "2025-03-10"), paid(client, 20_000, on: "2026-12-06"),
            paid(client, 30_000, on: "2026-12-07"), paid(client, 40_000, on: "2026-11-30"),
        ]
        let balances = LedgerBalances(ledger)
        let today = day("2026-12-09")
        func values(_ granularity: FinanceGranularity, months: Int = 3, weekStart: Int = 1) -> [Int?] {
            FinanceMetrics.trend(
                ledger, balances: balances, months: months, today: today, granularity: granularity,
                weekStart: weekStart
            ).map { $0.received?.minor }
        }
        // Sunday weeks: 30/11 falls in the week of 29/11; 6/12 and 7/12 share the week of 6/12.
        let sunday = FinanceMetrics.trend(
            ledger, balances: balances, months: 1, today: today, granularity: .week, weekStart: 1)
        #expect(sunday.map(\.start) == [day("2026-11-29"), day("2026-12-06")])
        #expect(sunday.map { $0.received?.minor } == [40_000, 50_000])
        // Monday weeks: 6/12 closes the week of 30/11 and 7/12 opens the next.
        #expect(values(.week, months: 1, weekStart: 2) == [60_000, 30_000])
        #expect(values(.month) == [0, 40_000, 50_000])
        // Years from the first record: 2025 has a value of its own and 2026 the rest.
        let years = FinanceMetrics.trend(ledger, balances: balances, months: 3, today: today, granularity: .year)
        #expect(years.map(\.start) == [day("2025-01-01"), day("2026-01-01")])
        #expect(years.map { $0.received?.minor } == [10_000, 90_000])
        // Weeks before the first record have no value, never zero.
        var recent = ledger
        recent.payments = [paid(client, 30_000, on: "2026-12-07")]
        let weeks = FinanceMetrics.trend(
            recent, balances: LedgerBalances(recent), months: 1, today: today, granularity: .week, weekStart: 2)
        #expect(weeks.map { $0.received?.minor } == [nil, 30_000])
    }

    @Test("stacked by source: the largest keep their colour, the rest become Outros, totals reconcile")
    func stackedBySource() {
        var ledger = FinanceLedger()
        let sources = (1...7).map { source("Fonte \($0)", .oneOffService) }
        ledger.sources = sources
        ledger.payments = sources.enumerated().map { index, source in
            paid(source, (index + 1) * 1_000, on: "2026-12-02")
        }
        let refund = Refund(
            paymentId: ledger.payments[0].id, day: day("2026-12-03"), amountMinor: 500, reason: "estorno",
            createdAt: created)
        ledger.refunds = [refund]
        let balances = LedgerBalances(ledger)
        let stack = FinanceMetrics.trendBySource(
            ledger, balances: balances, months: 1, today: day("2026-12-09"), top: 3)
        #expect(stack.order == [sources[6].id, sources[5].id, sources[4].id, nil])
        #expect(stack.slices.map(\.received.minor) == [7_000, 6_000, 5_000, 4_000 + 3_000 + 2_000 + 500])
        let total = FinanceMetrics.received(ledger, balances: balances, in: nil).total.minor
        #expect(stack.slices.reduce(0) { $0 + $1.received.minor } == total)
        // One leftover keeps its own name instead of an "Outros" of one.
        let four = FinanceMetrics.trendBySource(
            ledger, balances: balances, months: 1, today: day("2026-12-09"), top: 6)
        #expect(!four.order.contains(nil) && four.order.count == 7)
    }

    @Test("MRR history follows the rule in force each month and is a series apart from what was received")
    func recurringHistory() {
        var ledger = FinanceLedger()
        let client = source("Cliente", .recurringService)
        ledger.sources = [client]
        var fee = rule(client, 100_000, from: "2026-10-05")
        fee.revisions.append(.init(effectiveFrom: day("2026-12-01"), amountMinor: 150_000))
        ledger.rules = [fee]
        let october = Receivable(
            workspaceId: workspace, sourceId: client.id, recurrenceId: fee.id, occurrenceKey: "2026-10",
            label: "Outubro", amountMinor: 100_000, dueDay: day("2026-10-05"), createdAt: created)
        ledger.receivables = [october]
        // October is paid late, in November; November and December are not paid at all.
        let payment = paid(client, 100_000, on: "2026-11-20")
        ledger.payments = [payment]
        ledger.allocations = [PaymentAllocation(paymentId: payment.id, receivableId: october.id, amountMinor: 100_000)]
        let history = FinanceMetrics.recurringHistory(ledger, months: 4, today: day("2026-12-09"))
        #expect(history.map { $0.mrr?.minor } == [nil, 100_000, 100_000, 150_000])
        #expect(history.map { $0.received?.minor } == [nil, 0, 100_000, 0])
    }

    @Test("expected months keep received, due and projected apart; late balances stay out of the months")
    func expectedMonths() {
        var ledger = FinanceLedger()
        let client = source("Cliente", .recurringService)
        ledger.sources = [client]
        let fee = rule(client, 100_000, from: "2026-10-05")
        ledger.rules = [fee]
        let written = ["2026-10", "2026-11", "2026-12"].map { key in
            Receivable(
                workspaceId: workspace, sourceId: client.id, recurrenceId: fee.id, occurrenceKey: key,
                label: key, amountMinor: 100_000, dueDay: day("\(key)-05"), createdAt: created)
        }
        ledger.receivables = written
        let payment = paid(client, 40_000, on: "2026-12-03")
        ledger.payments = [payment]
        ledger.allocations = [
            PaymentAllocation(paymentId: payment.id, receivableId: written[2].id, amountMinor: 40_000)
        ]
        let (points, overdue) = FinanceMetrics.expected(
            ledger, balances: LedgerBalances(ledger), months: 3, today: day("2026-12-04"))
        #expect(points.map(\.month) == [day("2026-12-01"), day("2027-01-01"), day("2027-02-01")])
        #expect(points.map(\.received.minor) == [40_000, 0, 0])
        #expect(points.map(\.scheduled.minor) == [60_000, 0, 0])
        // December was written, so it is not projected again.
        #expect(points.map(\.projected.minor) == [0, 100_000, 100_000])
        #expect(overdue.minor == 200_000)
    }

    @Test("composition by nature gives shares only when every part is positive")
    func composition() {
        var ledger = FinanceLedger()
        let salary = source("Empresa", .salary)
        let client = source("Cliente", .oneOffService)
        ledger.sources = [salary, client]
        ledger.payments = [paid(salary, 600_000, on: "2026-12-05"), paid(client, 200_000, on: "2026-12-06")]
        let balances = LedgerBalances(ledger)
        let december = PlannedSpan(start: day("2026-12-01"), end: day("2026-12-31"))
        let parts = FinanceMetrics.composition(ledger, balances: balances, in: december)
        #expect(parts.map(\.nature) == [.salary, .oneOffService])
        #expect(FinanceMetrics.shares(of: parts) == [7_500, 2_500])
        // A refund in December larger than December's service income: the bar goes below zero, no share.
        let refund = Refund(
            paymentId: ledger.payments[1].id, day: day("2026-12-20"), amountMinor: 200_000, reason: "devolução",
            createdAt: created)
        ledger.refunds = [refund]
        ledger.payments[1].receivedDay = day("2026-11-28")
        let negative = FinanceMetrics.composition(ledger, balances: LedgerBalances(ledger), in: december)
        #expect(negative.map(\.received.minor) == [600_000, -200_000])
        #expect(FinanceMetrics.shares(of: negative) == nil)
    }

    @Test("a layout saved before the charts opens with the person's choices and the new sections hidden")
    func legacyDashboard() throws {
        let saved = """
            {"indicators":["mrr","received"],"defaultPeriod":{"thisMonth":{}},"trendMonths":12,
             "sections":[{"section":"upcoming","isVisible":true,"size":"large"},
                         {"section":"indicators","isVisible":true,"size":"regular"},
                         {"section":"trend","isVisible":false,"size":"compact"},
                         {"section":"sources","isVisible":true,"size":"regular"}]}
            """
        let dashboard = try JSONDecoder().decode(FinanceDashboard.self, from: Data(saved.utf8))
        #expect(dashboard.indicators == [.mrr, .received] && dashboard.trendMonths == 12)
        #expect(dashboard.trendGrouping == .month)
        #expect(dashboard.sections.prefix(4).map(\.section) == [.upcoming, .indicators, .trend, .sources])
        #expect(dashboard.sections[0].size == .large && !dashboard.sections[2].isVisible)
        #expect(dashboard.sections.dropFirst(4).allSatisfy { !$0.isVisible && $0.tint == .standard })
        #expect(Set(dashboard.sections.map(\.section)) == Set(FinanceDashboard.Section.allCases))
        // The default shows four indicators, a trend and the two lists; charts are added on request.
        #expect(
            FinanceDashboard.standard.sections.filter(\.isVisible).map(\.section)
                == [.indicators, .trend, .sources, .upcoming])
        var styled = FinanceDashboard.standard
        styled.sections[1].tint = .indigo
        styled.sections[1].typeface = .serif
        styled.trendGrouping = .week
        let again = try JSONDecoder().decode(FinanceDashboard.self, from: JSONEncoder().encode(styled))
        #expect(again == styled)
    }
}
