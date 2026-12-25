import Foundation
import ShizumiCore
import ShizumiStore
import Testing

@testable import ShizumiApp

@MainActor
@Suite("Finance model")
struct FinanceModelTests {
    let database: AppDatabase
    let workspace: Workspace
    let model: FinanceModel
    let undoManager = UndoManager()
    let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return calendar
    }()
    /// Monday 2026-12-07, 09:00 in São Paulo.
    let now: Date

    var context: ChangeContext { ChangeContext(now: now, source: "test") }

    init() throws {
        database = try AppDatabase.inMemory()
        let start = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 9))!
        now = start
        workspace = try database.loadOrCreateWorkspace(now: start)
        model = FinanceModel(
            database: database, workspaceID: workspace.id, calendar: calendar, locale: Locale(identifier: "pt_BR"),
            defaults: nil, now: { start })
        undoManager.groupsByEvent = false
        model.undoManager = undoManager
    }

    func day(_ iso: String) -> Day { Day(iso: iso)! }

    func indicator(_ kind: FinanceDashboard.Indicator) throws -> IndicatorValue {
        try #require(model.indicators.first { $0.indicator == kind })
    }

    func rule(_ source: FinancialSource, _ amount: Int, from start: String) -> RecurrenceRule {
        var rule = model.draftRecurrence(sourceID: source.id, nature: source.nature)
        rule.title = source.name
        rule.startDay = day(start)
        rule.revisions = [.init(effectiveFrom: day(start), amountMinor: amount)]
        return rule
    }

    @Test("a source's client changes from the screen, and undoes")
    func sourceClient() throws {
        let clinic = try database.saveClient(
            ClientOrganization(workspaceId: workspace.id, name: "Clínica", createdAt: now), context: context)
        let office = try database.saveClient(
            ClientOrganization(workspaceId: workspace.id, name: "Escritório", createdAt: now), context: context)
        let source = try #require(model.createSource(named: "Site", nature: .fixedPriceProject, clientID: clinic.id))
        model.setClient(office.id, ofSource: source.id)
        #expect(model.ledger.source(source.id)?.clientId == office.id)
        undoManager.undo()
        #expect(model.ledger.source(source.id)?.clientId == clinic.id)
        model.setClient(nil, ofSource: source.id)
        #expect(model.ledger.source(source.id)?.clientId == nil)

    }

    @Test("the contract form previews its schedule, saves it only when it closes, and undoes it")
    func agreementEditor() throws {
        model.beginAgreement()
        var editor = try #require(model.editor)
        #expect(editor.firstDue == day("2026-12-07"))
        editor.newSourceName = "Clínica Aurora"
        editor.title = "Site"
        editor.amountText = "10.000,00"
        editor.mode = .downPayment
        editor.entryText = "30"
        editor.count = 0
        editor.firstDue = day("2027-01-10")
        editor.entryDue = day("2026-12-15")
        model.editor = editor
        #expect(model.preview == .failure(.invalidCount))
        #expect(!model.saveAgreement())
        #expect(model.errorMessage == FinanceError.invalidCount.message)
        // An invalid plan writes nothing, not even the new source.
        #expect(model.ledger.sources.isEmpty)

        model.editor?.count = 3
        let preview: [Int] = try #require(try? model.preview?.get()).map(\.amountMinor)
        #expect(preview == [300_000, 233_333, 233_333, 233_334])
        #expect(model.saveAgreement())
        #expect(model.editor == nil)
        let names: [String] = model.ledger.sources.map(\.name)
        #expect(names == ["Clínica Aurora"])
        #expect(model.ledger.agreements.count == 1)
        #expect(model.ledger.receivables.count == 4)
        #expect(try indicator(.receivable).amount?.minor == 1_000_000)

        undoManager.undo()
        #expect(model.ledger.agreements.isEmpty)
        #expect(model.ledger.receivables.isEmpty)
        undoManager.redo()
        #expect(model.ledger.receivables.count == 4)

        // In the custom mode the form says what is still to distribute.
        model.beginAgreement(sourceID: model.ledger.sources[0].id)
        model.editor?.amountText = "1.000"
        model.editor?.mode = .custom
        model.editor?.customLines = [PlanLine(kind: .custom, amountMinor: 40_000, dueDay: day("2027-01-05"))]
        #expect(model.editor?.undistributed(locale: model.locale) == 60_000)
        #expect(model.preview == .failure(.planDoesNotMatchTotal(undistributedMinor: 60_000)))
    }

    @Test("registering a payment starts from the balance and today, in three steps, and can be undone")
    func paymentFlow() throws {
        let client = try #require(model.createSource(named: "Cliente A", nature: .oneOffService))
        #expect(
            model.addCharge(sourceID: client.id, label: "Consultoria", amountMinor: 100_000, dueDay: day("2026-12-20")))
        let charge = try #require(model.rows.first)

        model.beginPayment(for: charge.id)
        #expect(model.payment?.amountText == "1000,00")
        #expect(model.payment?.day == day("2026-12-07"))
        model.payment?.amountText = "400"
        #expect(model.paymentExcessMinor == nil)
        #expect(model.registerPayment())
        #expect(model.payment == nil)
        #expect(model.rows.first?.balanceMinor == 60_000)
        #expect(model.rows.first?.status == ReceivableStatus(phase: .scheduled, isPartial: true))
        #expect(try indicator(.received).amount?.minor == 40_000)

        undoManager.undo()
        #expect(model.rows.first?.balanceMinor == 100_000)
        #expect(model.ledger.payments.isEmpty)
        undoManager.redo()
        #expect(model.rows.first?.balanceMinor == 60_000)

        // More than the balance is not accepted silently: correct it, or keep the rest as credit.
        model.beginPayment(for: charge.id)
        #expect(model.payment?.amountText == "600,00")
        model.payment?.amountText = "700,00"
        #expect(model.paymentExcessMinor == 10_000)
        #expect(!model.registerPayment())
        #expect(model.errorMessage == FinanceError.exceedsBalance(creditMinor: 10_000).message)
        #expect(model.payment != nil)
        model.payment?.keepsCredit = true
        #expect(model.registerPayment())
        #expect(model.rows.first?.status.phase == .received)
        #expect(try indicator(.received).amount?.minor == 110_000)

        // A refund is its own record and its undo removes only the refund.
        let payment = try #require(model.ledger.payments.first { $0.amountMinor == 70_000 })
        #expect(model.refund(payment.id, amountMinor: 10_000, reason: "Devolução do excedente"))
        #expect(try indicator(.received).amount?.minor == 100_000)
        undoManager.undo()
        #expect(model.ledger.refunds.isEmpty)
        #expect(model.ledger.payments.count == 2)

        // A correction is undone by another correction, and both stay on the trail.
        #expect(model.correctPayment(payment.id, reason: "Método errado") { $0.method = .pix })
        undoManager.undo()
        #expect(model.ledger.payments.first { $0.id == payment.id }?.method == nil)
        #expect(try database.paymentRevisions(for: payment.id).count == 2)
    }

    @Test("the overview shows four indicators by default, each as defined, and privacy mode hides amounts")
    func overviewAndPrivacy() throws {
        let service = try #require(model.createSource(named: "Cliente B", nature: .recurringService))
        let employer = try #require(model.createSource(named: "Empresa", nature: .salary))
        #expect(model.save(rule(service, 150_000, from: "2026-10-05")))
        #expect(model.save(rule(employer, 600_000, from: "2026-10-05")))
        // Charges from before today are not written behind the person's back; the ones ahead are.
        #expect(model.ledger.receivables.count == 6)
        #expect(model.recomposition.count == 6)
        #expect(model.recomposition.allSatisfy { $0.occurrence.dueDay < model.today })
        #expect(model.applyRecomposition())
        #expect(model.recomposition.isEmpty)
        #expect(model.ledger.receivables.count == 12)
        // Accepting again writes nothing more.
        model.applyRecomposition()
        #expect(model.ledger.receivables.count == 12)

        let kinds: [FinanceDashboard.Indicator] = model.indicators.map(\.indicator)
        #expect(kinds == [.received, .receivable, .mrr, .netWorth])
        var all = FinanceFilter()
        all.period = .all
        model.filter = all
        let november = try #require(
            model.rows.first { $0.receivable.sourceId == service.id && $0.receivable.occurrenceKey == "2026-11" })
        model.filter = FinanceFilter()
        model.beginPayment(for: november.id)
        #expect(model.registerPayment())

        let received = try indicator(.received)
        #expect(received.amount?.minor == 150_000)
        // Nothing was received the month before, so there is no percentage to show.
        #expect(received.change == FinanceChange(current: 150_000, previous: 0))
        #expect(received.change?.percentHundredths == nil)
        #expect(received.paymentIDs.count == 1)
        #expect(try indicator(.receivable).amount?.minor == 5 * 150_000 + 6 * 600_000)
        // The salary is not MRR, and an unpaid month does not lower it.
        let mrr = try indicator(.mrr)
        #expect(mrr.amount?.minor == 150_000)
        #expect(mrr.change?.absoluteMinor == 0)
        #expect(mrr.ruleIDs.count == 1)
        // No position was ever entered: there is no net worth to show, and it is not zero.
        #expect(try indicator(.netWorth).amount == nil)
        #expect(model.display(try indicator(.netWorth).amount) == "Sem dados")

        model.dashboard.indicators = [.recurringIncome, .recurringReceived, .contracted, .forecast]
        #expect(try indicator(.recurringIncome).amount?.minor == 750_000)
        #expect(try indicator(.recurringReceived).amount?.minor == 150_000)
        #expect(try indicator(.contracted).amount?.minor == 0)
        // Open charges due from today to the end of next month: one of each rule in January.
        #expect(try indicator(.forecast).amount?.minor == 750_000)
        model.restoreDashboard()
        #expect(model.indicators.map(\.indicator) == kinds)

        let next = try #require(model.recurrences.first { $0.rule.sourceId == service.id })
        #expect(next.next?.key == "2027-01")
        #expect(next.receivedMinor == 150_000)
        #expect(next.pendingMinor == 5 * 150_000)
        #expect(next.status == .active)

        let amount = Money(minor: 150_000)
        #expect(model.display(amount).replacingOccurrences(of: "\u{a0}", with: " ") == "R$ 1.500,00")
        model.isPrivate = true
        #expect(model.display(amount) == "•••")
        #expect(model.display(received.amount) == "•••")
        #expect(model.spoken(amount) == "Valor oculto")
    }

    @Test("with the module off nothing asks for attention and nothing is written")
    func moduleOff() throws {
        let service = try #require(model.createSource(named: "Cliente B", nature: .recurringService))
        #expect(model.addCharge(sourceID: service.id, label: "Serviço", amountMinor: 50_000, dueDay: day("2026-12-10")))
        model.updatePreferences {
            $0.reminders.isEnabled = true
            $0.showsHomeSummary = true
        }
        #expect(model.reminders.count == 1)
        #expect(model.homeSummary?.upcomingCount == 1)
        // A rule is saved through the store while the screen is closed, with charges owed from before today.
        try database.saveRecurrence(rule(service, 100_000, from: "2026-11-05"), context: context)

        try database.setModuleState(.disabled, for: .finance, in: workspace.id, now: now)
        model.reconcile()
        #expect(!model.isModuleActive)
        #expect(model.reminders.isEmpty)
        #expect(model.homeSummary == nil)
        #expect(model.recomposition.isEmpty)
        #expect(model.ledger.receivables.count == 1)
        #expect(!model.addCharge(sourceID: service.id, label: "Outra", amountMinor: 10_000, dueDay: day("2026-12-20")))
        #expect(model.errorMessage == FinanceError.moduleDisabled.message)
        #expect(model.ledger.receivables.count == 1)
        // What is stored can still be read and exported on purpose.
        #expect(model.csv(.charges).split(separator: "\r\n").count == 2)
        #expect(model.projectFinance(for: Project.ID()).isPaused)

        try database.setModuleState(.active, for: .finance, in: workspace.id, now: now)
        model.reconcile()
        // Back on: the charges due during the pause are proposed and written once when accepted;
        // the ones ahead are written at once, since nothing about them is retroactive.
        #expect(model.reminders.count == 1)
        let proposed: [String] = model.recomposition.map(\.occurrence.key)
        #expect(proposed == ["2026-11", "2026-12"])
        #expect(model.ledger.receivables.count == 4)
        #expect(model.applyRecomposition())
        #expect(model.ledger.receivables.count == 6)
        model.reconcile()
        #expect(model.ledger.receivables.count == 6)
    }

    @Test("pausing, resuming and raising a recurrence show what they affect before anything changes")
    func recurrenceEdits() throws {
        let service = try #require(model.createSource(named: "Cliente B", nature: .recurringService))
        let fee = rule(service, 100_000, from: "2026-12-07")
        #expect(model.save(fee))
        // Nothing is owed from before today, so the charges up to the horizon are written at once.
        let due: [String] = model.ledger.receivables.map(\.dueDay.iso)
        #expect(due == ["2026-12-07", "2027-01-07", "2027-02-07", "2027-03-07"])
        #expect(model.recomposition.isEmpty)

        #expect(model.pause(fee.id, from: day("2027-02-01")))
        #expect(model.recurrences.first?.rule.status(on: day("2027-02-10")) == .paused)
        // Pausing cancels nothing by itself: the written charges are listed for review.
        let paused: [String] = model.chargesToReview(for: fee.id).map(\.receivable.dueDay.iso)
        #expect(paused == ["2027-02-07", "2027-03-07"])
        #expect(model.ledger.receivables.allSatisfy { $0.canceledAt == nil })
        #expect(model.resume(fee.id, on: day("2027-03-01")))
        let afterResume: [String] = model.chargesToReview(for: fee.id).map(\.receivable.dueDay.iso)
        #expect(afterResume == ["2027-02-07"])

        let affected: [String] = model.adjustmentPreview(for: fee.id, from: day("2027-01-01")).map(
            \.receivable.dueDay.iso)
        #expect(affected == ["2027-01-07", "2027-02-07", "2027-03-07"])
        #expect(model.adjust(fee.id, amountMinor: 120_000, from: day("2027-01-01")))
        var amounts: [Int] = model.ledger.receivables.map(\.amountMinor)
        #expect(amounts == [100_000, 120_000, 120_000, 120_000])
        #expect(try indicator(.mrr).amount?.minor == 100_000)
        undoManager.undo()
        amounts = model.ledger.receivables.map(\.amountMinor)
        #expect(amounts == [100_000, 100_000, 100_000, 100_000])
        #expect(model.ledger.rules.first?.amount(on: day("2027-01-07")) == 100_000)
        undoManager.redo()
        amounts = model.ledger.receivables.map(\.amountMinor)
        #expect(amounts == [100_000, 120_000, 120_000, 120_000])

        #expect(model.end(fee.id, on: day("2027-01-31")))
        #expect(model.recurrences.first?.rule.status(on: day("2027-02-01")) == .ended)
        #expect(model.ledger.receivables.count == 4)
    }

    @Test("updating net worth starts from the last balances, and a position is never added to income")
    func netWorth() throws {
        #expect(model.save(model.draftItem(named: "Conta", category: .bankAccount)))
        #expect(model.save(model.draftItem(named: "Cartão", category: .creditCard)))
        let account = try #require(model.ledger.netWorthItems.first { $0.kind == .asset })
        let card = try #require(model.ledger.netWorthItems.first { $0.kind == .liability })
        var first = model.draftSnapshot(on: day("2026-11-30"))
        // No balance was ever given, so none is assumed.
        #expect(first.lines.isEmpty)
        first.lines = [
            .init(itemId: account.id, balanceMinor: 14_000_000), .init(itemId: card.id, balanceMinor: 1_520_000),
        ]
        #expect(model.save(first))
        #expect(model.position?.net.minor == 12_480_000)
        #expect(model.position?.isComplete == true)
        let months: [Int?] = model.netWorth.map { $0.position?.net.minor }
        #expect(months == [nil, nil, nil, nil, 12_480_000, 12_480_000])
        #expect(model.netWorth.last?.isCarried == true)
        #expect(try indicator(.netWorth).change == nil)

        var second = model.draftSnapshot()
        #expect(second.lines == first.lines)
        second.lines[0].balanceMinor = 14_500_000
        #expect(model.save(second))
        let value = try indicator(.netWorth)
        #expect(value.amount?.minor == 12_980_000)
        #expect(value.change == FinanceChange(current: 12_980_000, previous: 12_480_000))
        #expect(value.change?.percentHundredths == 401)
        #expect(model.netWorth.last?.isCarried == false)
        undoManager.undo()
        #expect(model.position?.net.minor == 12_480_000)

        // A partial position is said to be partial.
        var partial = model.draftSnapshot()
        partial.lines.removeLast()
        #expect(model.save(partial))
        #expect(try indicator(.netWorth).isIncomplete)
        #expect(model.csv(.netWorth).split(separator: "\r\n").count == 4)
    }

    @Test("a paid project reads its contract, and the exported tables match the screen")
    func projectAndExport() throws {
        let project = try database.createProject(named: "Site da clínica", in: workspace.id, context: context)
        model.refresh()
        model.beginAgreement(projectID: project.id)
        model.editor?.newSourceName = "Clínica Aurora"
        model.editor?.title = "Site"
        model.editor?.amountText = "10000"
        model.editor?.mode = .downPayment
        model.editor?.entryText = "30"
        model.editor?.count = 3
        model.editor?.firstDue = day("2027-01-10")
        model.editor?.entryDue = day("2026-12-15")
        #expect(model.saveAgreement())
        var all = FinanceFilter()
        all.period = .all
        model.filter = all
        let entry = try #require(model.rows.first)
        #expect(entry.project?.id == project.id)
        model.beginPayment(for: entry.id)
        #expect(model.registerPayment())

        let finance = model.projectFinance(for: project.id)
        #expect(finance.contracted.minor == 1_000_000)
        #expect(finance.received.minor == 300_000)
        #expect(finance.balance.minor == 700_000)
        #expect(finance.upcoming.count == 3)
        #expect(!finance.isPaused)

        model.grouping = .project
        let titles: [String] = model.groups.map(\.title)
        #expect(titles == ["Site da clínica"])
        #expect(model.groups.first?.received.minor == 300_000)
        #expect(model.csv(.charges).split(separator: "\r\n").count == model.rows.count + 1)
        let receipts = model.csv(.receipts).split(separator: "\r\n")
        #expect(receipts.count == 2)
        #expect(receipts.last?.contains("3000.00") == true)
        model.clearFilters()
        #expect(model.filter.period == .all)
        #expect(model.filter.isEmpty)

        // Untying the contract turns the project free without touching the contract; undo ties it back.
        let contract = try #require(model.agreements(of: project.id).first)
        #expect(model.isPaid(project.id))
        #expect(model.link(contract.id, to: nil))
        #expect(!model.isPaid(project.id))
        #expect(model.unlinkedAgreements.map(\.id) == [contract.id])
        #expect(model.projectFinance(for: project.id).contracted.minor == 0)
        undoManager.undo()
        #expect(model.isPaid(project.id))
    }

    @Test("a contract for a project with a client starts on that client, and a new source takes its name")
    func contractForClientProject() throws {
        let clinic = try database.saveClient(
            ClientOrganization(workspaceId: workspace.id, name: "Clínica Aurora", createdAt: now), context: context)
        let project = try database.createProject(named: "Site", in: workspace.id, context: context)
        try database.linkProject(project.id, to: clinic.id, context: context)
        model.refresh()
        model.beginAgreement(projectID: project.id)
        #expect(model.editor?.sourceId == nil)
        #expect(model.editor?.newSourceClientId == clinic.id)
        model.editor?.title = "Site"
        model.editor?.amountText = "1000"
        #expect(model.saveAgreement())
        let source = try #require(model.ledger.sources.first)
        #expect(source.name == "Clínica Aurora")
        #expect(source.clientId == clinic.id)
        // The next contract of the same project reuses that source.
        model.beginAgreement(projectID: project.id)
        #expect(model.editor?.sourceId == source.id)
    }

    @Test("tab, filters, grouping and privacy mode survive a relaunch")
    func stateSurvivesRelaunch() throws {
        let suite = "finance-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let start = now
        let first = FinanceModel(
            database: database, workspaceID: workspace.id, calendar: calendar, defaults: defaults, now: { start })
        first.tab = .recurrences
        first.grouping = .client
        first.filter.period = .lastMonths(6)
        first.filter.text = "clínica"
        first.isPrivate = true

        let second = FinanceModel(
            database: database, workspaceID: workspace.id, calendar: calendar, defaults: defaults, now: { start })
        #expect(second.tab == .recurrences)
        #expect(second.grouping == .client)
        #expect(second.filter.period == .lastMonths(6))
        #expect(second.filter.text == "clínica")
        #expect(second.isPrivate)
    }

    @Test("the detail of a charge lists its payments, their corrections and refunds, and credit can settle it")
    func chargeDetail() throws {
        let source = try #require(model.createSource(named: "Clínica Aurora", nature: .oneOffService))
        #expect(
            model.addCharge(sourceID: source.id, label: "Diagnóstico", amountMinor: 100_000, dueDay: day("2026-12-10")))
        #expect(
            model.addCharge(sourceID: source.id, label: "Relatório", amountMinor: 50_000, dueDay: day("2026-12-20")))
        let first = try #require(model.ledger.receivables.first { $0.label == "Diagnóstico" })
        let second = try #require(model.ledger.receivables.first { $0.label == "Relatório" })

        // More than the balance, with the difference kept as credit.
        model.beginPayment(for: first.id)
        model.payment?.amountText = "1.200,00"
        #expect(model.paymentExcessMinor == 20_000)
        model.payment?.keepsCredit = true
        #expect(model.registerPayment())
        let entry = try #require(model.payments(of: first.id).first)
        #expect(entry.allocatedMinor == 100_000)
        #expect(entry.payment.amountMinor == 120_000)
        let credits: [Int] = model.credits(of: source.id).map(\.minor)
        #expect(credits == [20_000])

        #expect(model.allocate(entry.id, to: second.id, amountMinor: 20_000))
        #expect(model.credits(of: source.id).isEmpty)
        #expect(model.row(second.id)?.balanceMinor == 30_000)

        #expect(model.revisions(of: entry.id).isEmpty)
        #expect(model.correctPayment(entry.id, reason: "Data errada") { $0.receivedDay = Day(iso: "2026-12-06")! })
        let trail = model.revisions(of: entry.id)
        #expect(trail.count == 1)
        #expect(trail.first?.reason == "Data errada")
        #expect(trail.first?.previous.receivedDay == day("2026-12-07"))

        #expect(model.refund(entry.id, amountMinor: 10_000, reason: "Desconto"))
        let refunded: Int =
            model.payments(of: first.id).flatMap(\.refunds).map(\.amountMinor).reduce(0, +)
            + model.payments(of: second.id).flatMap(\.refunds).map(\.amountMinor).reduce(0, +)
        #expect(refunded == 10_000)
    }

    @Test(
        "charts are computed only once turned on, grouping changes the buckets, and colours and fonts are kept"
    )
    func chartsAndCustomisation() throws {
        let client = try #require(model.createSource(named: "Clínica Aurora", nature: .oneOffService))
        let fee = try #require(model.createSource(named: "Cliente B", nature: .recurringService))
        #expect(model.save(rule(fee, 150_000, from: "2026-12-05")))
        for (amount, iso) in [(200_000, "2026-11-10"), (300_000, "2026-12-03")] {
            try database.recordIncome(
                sourceId: client.id, label: "Serviço", amountMinor: amount, on: day(iso), in: workspace.id,
                context: context)
        }
        model.refresh()
        // Off by default: four indicators, the trend and the two lists, nothing else computed.
        #expect(model.sourceSlices.isEmpty && model.recurringHistory.isEmpty && model.expected.isEmpty)
        #expect(model.composition.isEmpty)
        #expect(model.trend.map { $0.received?.minor } == [nil, nil, nil, nil, 200_000, 300_000])

        var dashboard = model.dashboard
        for index in dashboard.sections.indices { dashboard.sections[index].isVisible = true }
        model.dashboard = dashboard
        #expect(model.sourceOrder == [client.id] && model.sourceSlices.map(\.received.minor) == [200_000, 300_000])
        #expect(model.recurringHistory.last?.mrr?.minor == 150_000)
        #expect(model.expected.first?.received.minor == 300_000)
        // January is due or still to be written, once either way.
        #expect(model.expected.dropFirst().first.map { $0.scheduled.minor + $0.projected.minor } == 150_000)
        // "Este mês" by default: December's income, all of one nature.
        #expect(model.composition.map(\.nature) == [.oneOffService])

        model.dashboard.trendGrouping = .week
        // Sunday weeks (the test calendar's first weekday) from the week of 1 July to the week of 6 December.
        #expect(model.trend.first?.start == day("2026-06-28") && model.trend.last?.start == day("2026-12-06"))
        #expect(model.trend.compactMap { $0.received?.minor }.reduce(0, +) == 500_000)
        #expect(model.bucketTitle(day("2026-12-06")).hasPrefix("semana de 6"))
        model.dashboard.trendGrouping = .year
        #expect(model.trend.map(\.start) == [day("2026-01-01")])
        #expect(model.bucketLabel(day("2026-01-01")) == "2026")

        let trend = try #require(model.dashboard.sections.firstIndex { $0.section == .trend })
        model.dashboard.sections[trend].tint = .indigo
        model.dashboard.sections[trend].typeface = .serif
        #expect(try database.finance(for: workspace.id).preferences.dashboard.sections[trend].tint == .indigo)
        model.restoreDashboard()
        #expect(model.dashboard == .standard && model.sourceSlices.isEmpty)
    }

    @Test("a receipt dropped from the Finder is kept as a copy, settles nothing, and opens in Quick Look")
    func droppedReceipt() throws {
        let client = try #require(model.createSource(named: "Cliente A", nature: .oneOffService))
        #expect(
            model.addCharge(sourceID: client.id, label: "Consultoria", amountMinor: 100_000, dueDay: day("2026-12-20")))
        let charge = try #require(model.rows.first)
        let folder = FileManager.default.temporaryDirectory.appending(path: "finance-drop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pdf = Data("%PDF-1.4\nrecibo\n%%EOF".utf8)
        let original = folder.appending(path: "recibo.pdf")
        try pdf.write(to: original)

        // Two files dropped at once, one of them gone before it could be read: the readable one is kept.
        let results = model.attach(files: [original, folder.appending(path: "sumiu.pdf")], to: charge.id)
        #expect(results.count == 1 && results.first?.duplicateOf == nil)
        #expect(model.errorMessage == FinanceError.attachmentUnreadable.message)
        #expect(model.receipts(of: charge.id).map(\.fileName) == ["recibo.pdf"])
        // Attaching is not receiving.
        #expect(model.ledger.payments.isEmpty)
        #expect(model.rows.first?.balanceMinor == 100_000)

        // Quick Look opens the app's copy, so the receipt survives the original being moved or deleted.
        let receipt = try #require(model.receipts(of: charge.id).first)
        let preview = model.attachmentURL(of: receipt)
        try FileManager.default.removeItem(at: original)
        #expect(preview != original)
        #expect(try Data(contentsOf: preview) == pdf)

        // The same file dropped again is flagged, and a receipt kept with a payment shows on its charge too.
        try pdf.write(to: original)
        model.beginPayment(for: charge.id)
        #expect(model.registerPayment())
        let payment = try #require(model.ledger.payments.first)
        let again = try #require(model.attach(fileAt: original, to: .payment(payment.id)))
        #expect(again.duplicateOf?.id == receipt.id)
        #expect(model.notice?.contains("já estava anexado") == true)
        #expect(model.receipts(of: charge.id).count == 2)
    }

    @Test("amounts, changes and group titles are written by the model, and privacy mode leaves none of them readable")
    func screenText() throws {
        #expect(model.display(minor: 123_456) == Money(minor: 123_456, currency: .brl).formatted(locale: model.locale))
        #expect(model.fieldText(minor: 123_456) == "1234,56")
        #expect(model.amount("1.234,56") == 123_456)
        #expect(model.amount("0") == nil)
        #expect(model.amount("abc") == nil)
        #expect(model.text(FinanceChange(current: 150, previous: 100)) == "+50% sobre o período anterior")
        #expect(model.text(FinanceChange(current: 100, previous: 100)) == nil)
        // No base to compare with: the movement is said as an amount, never as a made-up percentage.
        #expect(model.text(FinanceChange(current: 5_000, previous: 0))?.hasPrefix("+") == true)
        #expect(model.text(FinanceChange(current: 5_000, previous: 0))?.contains("%") == false)

        let source = try #require(model.createSource(named: "Estúdio Norte", nature: .oneOffService))
        #expect(model.addCharge(sourceID: source.id, label: "Oficina", amountMinor: 80_000, dueDay: day("2026-12-15")))
        let group = try #require(model.groups.first)
        #expect(model.title(of: group) == "dezembro de 2026")
        model.grouping = .source
        #expect(model.groups.first.map(model.title(of:)) == "Estúdio Norte")

        model.isPrivate = true
        #expect(model.display(minor: 123_456) == "•••")
        #expect(model.spoken(Money(minor: 123_456, currency: .brl)) == "Valor oculto")
        #expect(model.text(FinanceChange(current: 150, previous: 100)) == nil)
    }
}
