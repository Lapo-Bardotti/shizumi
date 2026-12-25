import ShizumiCore
import ShizumiLocalization
import SwiftUI

extension Snapshots {
    /// The Finance with made-up sources and amounts around today. It exists only inside this tool.
    static func financeScenes(window: CGSize) throws -> [SnapshotScene] {
        func finance(seeded: Bool = true, _ configure: (FinanceModel, AppModel) -> Void = { _, _ in }) throws
            -> FinanceModel
        {
            let app = try model { $0.completeOnboarding(preset: nil) }
            if seeded { seed(app.finance) }
            configure(app.finance, app)
            app.finance.refresh()
            return app.finance
        }
        func screen(_ name: String, size: CGSize? = nil, _ model: FinanceModel) -> SnapshotScene {
            SnapshotScene(name: name, size: size ?? window, view: AnyView(FinanceView(model: model)))
        }
        func sheet(_ name: String, height: CGFloat, width: CGFloat = 480, _ view: some View) -> SnapshotScene {
            SnapshotScene(name: name, size: CGSize(width: width, height: height), view: AnyView(view))
        }

        let overview = try finance()
        let forms = try finance { model, _ in
            model.beginAgreement()
            model.editor?.newSourceName = L("Atelier Prisma")
            model.editor?.title = L("Identidade visual")
            model.editor?.amountText = model.fieldText(minor: 1_000_000)
            model.editor?.mode = .downPayment
            model.editor?.entryText = "30"
            model.editor?.count = 3
            // An open charge with a payment larger than its balance, to show the credit choice.
            if let open = model.upcoming.first {
                model.beginPayment(for: open.id)
                model.payment?.amountText = model.fieldText(minor: open.balanceMinor + 25_000)
                model.inspectedChargeID = model.ledger.receivables.first { $0.label == L("Parcela 1 de 3") }?.id
            }
        }
        let custom = try finance { model, _ in
            model.beginAgreement()
            model.editor?.newSourceName = L("Atelier Prisma")
            model.editor?.amountText = model.fieldText(minor: 900_000)
            model.editor?.mode = .custom
            let today = model.today
            model.editor?.customLines = [
                PlanLine(
                    kind: .custom, amountMinor: 400_000, dueDay: today.addingCivil(days: 10),
                    note: L("Aprovação do conceito")),
                PlanLine(kind: .custom, amountMinor: 300_000, dueDay: today.addingCivil(days: 40), note: L("Entrega")),
            ]
        }
        let pending = try finance(seeded: false) { model, _ in
            guard let source = model.createSource(named: L("Estúdio Norte"), nature: .recurringService) else { return }
            var rule = model.draftRecurrence(sourceID: source.id, nature: .recurringService)
            rule.title = L("Manutenção mensal")
            rule.startDay = .civil(monthIndex: model.today.monthIndex - 2, day: 10)
            rule.revisions = [.init(effectiveFrom: rule.startDay, amountMinor: 150_000)]
            model.save(rule)
        }
        let movements = try finance { model, _ in
            model.tab = .movements
            model.filter.period = .all
            let today = model.today
            let entries: [(Movement.Kind, String, Int, Int, String)] = [
                (.expense, L("Aluguel do escritório"), 180_000, -20, L("Conta corrente")),
                (.expense, L("Assinatura de software"), 9_900, -12, L("Cartão")),
                (.ownTransfer, L("Para a reserva"), 300_000, -8, L("Conta corrente")),
                (.contribution, L("Tesouro Selic"), 150_000, -3, L("Corretora")),
            ]
            for (kind, label, minor, offset, account) in entries {
                var movement = model.draftMovement(kind)
                movement.label = label
                movement.amountMinor = minor
                movement.day = today.addingCivil(days: offset)
                movement.account = account
                model.save(movement)
            }
            var foreign = model.draftMovement(.expense)
            foreign.label = L("Hospedagem do site")
            foreign.amountMinor = 2_000
            foreign.currency = Currency(rawValue: "USD")
            foreign.day = today.addingCivil(days: -1)
            model.save(foreign)
            let csv = [
                L("Data;Descrição;Valor"),
                L("{1};Pix Clínica Aurora;{2}", model.fieldDate(-2), model.fieldText(minor: 233_334)),
                "\(model.fieldDate(-2));Mercado;-86,40",
                L("{1};Transferência para reserva;-500,00", model.fieldDate(-1)),
                L("{1};Linha sem valor;", model.fieldDate(-1)),
            ].joined(separator: "\n")
            model.beginImport(text: csv, fileName: "extrato-novembro.csv")
            model.setDestination(.ownTransfer, forLine: 2)
        }
        // Every chart turned on, with a colour and a typeface of the person's choice on two of them.
        func charts(_ grouping: FinanceGranularity, isPrivate: Bool = false) throws -> FinanceModel {
            try finance { model, _ in
                var dashboard = model.dashboard
                for index in dashboard.sections.indices { dashboard.sections[index].isVisible = true }
                if let trend = dashboard.sections.firstIndex(where: { $0.section == .trend }) {
                    dashboard.sections[trend].tint = .teal
                    dashboard.sections[trend].typeface = .rounded
                }
                if let mix = dashboard.sections.firstIndex(where: { $0.section == .composition }) {
                    dashboard.sections[mix].tint = .indigo
                    dashboard.sections[mix].typeface = .serif
                }
                dashboard.trendGrouping = grouping
                model.dashboard = dashboard
                model.isPrivate = isPrivate
            }
        }
        let tall = CGSize(width: window.width, height: 3_000)
        let rule = overview.ledger.rules.first { $0.nature == .recurringService }
        let agreement = overview.ledger.agreements.first
        var scenes = [
            screen("finance-overview", overview),
            screen("finance-overview-compact", size: CGSize(width: 760, height: 620), overview),
            screen("finance-overview-empty", try finance(seeded: false)),
            screen("finance-overview-privacy", try finance { model, _ in model.isPrivate = true }),
            screen("finance-overview-charts", size: tall, try charts(.month)),
            screen("finance-overview-charts-weekly", size: tall, try charts(.week)),
            screen("finance-overview-charts-yearly", size: tall, try charts(.year)),
            screen("finance-overview-charts-privacy", size: tall, try charts(.month, isPrivate: true)),
            screen(
                "finance-overview-off",
                try finance { _, app in app.setState(.disabled, for: .finance) }),
            screen(
                "finance-overview-reminders",
                try finance { model, _ in
                    model.updatePreferences { $0.reminders.isEnabled = true }
                }),
            screen(
                "finance-income",
                try finance { model, _ in
                    model.tab = .income
                    model.filter.period = .all
                }),
            screen(
                "finance-income-by-source",
                try finance { model, _ in
                    model.tab = .income
                    model.filter.period = .lastMonths(3)
                    model.grouping = .source
                }),
            screen("finance-income-empty", try finance(seeded: false) { model, _ in model.tab = .income }),
            screen(
                "finance-income-no-match",
                try finance { model, _ in
                    model.tab = .income
                    model.filter.text = L("nada com esse texto")
                }),
            screen(
                "finance-income-privacy",
                try finance { model, _ in
                    model.tab = .income
                    model.filter.period = .all
                    model.isPrivate = true
                }),
            screen(
                "finance-recurrences",
                try finance { model, _ in
                    model.tab = .recurrences
                    if let fee = model.ledger.rules.first(where: { $0.nature == .recurringService }) {
                        model.pause(fee.id, from: model.today.addingCivil(days: 5))
                    }
                }),
            screen("finance-recurrences-empty", try finance(seeded: false) { model, _ in model.tab = .recurrences }),
            screen("finance-net-worth", try finance { model, _ in model.tab = .netWorth }),
            screen("finance-net-worth-empty", try finance(seeded: false) { model, _ in model.tab = .netWorth }),
            screen("finance-recomposition-notice", pending),
            screen("finance-movements", movements),
            screen("finance-movements-empty", try finance(seeded: false) { model, _ in model.tab = .movements }),
            sheet("finance-import", height: 900, width: 680, ImportSheet(model: movements)),
            sheet("finance-rates", height: 520, width: 560, RatesSheet(model: movements)),
            sheet("finance-scenario", height: 720, width: 600, ScenarioSheet(model: overview)),
            sheet("finance-movement-sheet", height: 560, MovementSheet(model: overview, movementID: nil)),
            sheet("finance-agreement", height: 900, width: 520, AgreementSheet(model: forms)),
            sheet("finance-agreement-custom", height: 900, width: 520, AgreementSheet(model: custom)),
            sheet("finance-payment", height: 560, PaymentSheet(model: forms)),
            sheet("finance-charge-inspector", height: 1000, width: 360, ChargeInspectorView(model: forms)),
            sheet("finance-income-sheet", height: 480, IncomeSheet(model: overview)),
            sheet("finance-customize", height: 1_300, width: 520, CustomizeSheet(model: overview)),
            sheet("finance-snapshot-sheet", height: 640, width: 540, SnapshotSheet(model: overview)),
            sheet("finance-item-sheet", height: 340, NetWorthItemSheet(model: overview)),
            sheet("finance-recomposition", height: 420, RecompositionSheet(model: pending)),
            sheet(
                "finance-recurrence-sheet", height: 520,
                RecurrenceSheet(model: overview, ruleID: nil, nature: .recurringService)),
        ]
        if let rule {
            scenes.append(sheet("finance-adjust", height: 520, AdjustSheet(model: overview, ruleID: rule.id)))
            scenes.append(sheet("finance-pause", height: 340, PauseSheet(model: overview, ruleID: rule.id)))
        }
        var paidProject: Project.ID?
        let projectFinance = try finance { model, app in
            paidProject = app.projects.createProject(ProjectDraft(name: L("Site da clínica")))?.id
            if let paidProject, let contract = model.ledger.agreements.first {
                model.link(contract.id, to: paidProject)
            }
        }
        if let paidProject {
            scenes.append(
                sheet(
                    "finance-project-section", height: 900, width: 620,
                    ProjectFinanceSection(model: projectFinance, projectID: paidProject) {}))
        }
        if let agreement {
            scenes.append(
                sheet(
                    "finance-renegotiate", height: 720, width: 520,
                    RenegotiationSheet(model: overview, agreementID: agreement.id)))
        }
        return scenes
    }

    /// A contract with a down payment, a monthly fee, a salary, one loose income and three positions of
    /// net worth: every state the screens draw appears at least once.
    private static func seed(_ finance: FinanceModel) {
        let today = finance.today
        func pay(_ id: Receivable.ID, minor: Int? = nil, on day: Day) {
            finance.beginPayment(for: id)
            if let minor { finance.payment?.amountText = finance.fieldText(minor: minor) }
            finance.payment?.day = day
            finance.payment?.method = .pix
            finance.registerPayment()
        }
        func charge(_ label: String) -> Receivable? { finance.ledger.receivables.first { $0.label == label } }

        finance.beginAgreement()
        finance.editor?.newSourceName = L("Clínica Aurora")
        finance.editor?.title = L("Site institucional")
        finance.editor?.amountText = finance.fieldText(minor: 1_000_000)
        finance.editor?.mode = .downPayment
        finance.editor?.entryText = "30"
        finance.editor?.count = 3
        finance.editor?.entryDue = today.addingCivil(days: -45)
        finance.editor?.firstDue = today.addingCivil(days: -12)
        finance.saveAgreement()
        if let entry = charge(L("Entrada")) { pay(entry.id, on: today.addingCivil(days: -44)) }
        // Late and partly received at the same time.
        if let first = charge(L("Parcela 1 de 3")) { pay(first.id, minor: 100_000, on: today.addingCivil(days: -4)) }

        func recurring(_ name: String, _ title: String, _ nature: RevenueNature, _ minor: Int, monthsAgo: Int, day: Int)
        {
            guard let source = finance.createSource(named: name, nature: nature) else { return }
            var rule = finance.draftRecurrence(sourceID: source.id, nature: nature)
            rule.title = title
            rule.startDay = .civil(monthIndex: today.monthIndex - monthsAgo, day: day)
            rule.revisions = [.init(effectiveFrom: rule.startDay, amountMinor: minor)]
            finance.save(rule)
        }
        recurring(L("Estúdio Norte"), L("Manutenção mensal"), .recurringService, 150_000, monthsAgo: 3, day: 10)
        recurring(L("Empresa Atlas"), L("Salário"), .salary, 600_000, monthsAgo: 5, day: 5)
        finance.applyRecomposition()
        let generated = finance.ledger.receivables.filter { $0.recurrenceId != nil && $0.dueDay < today }
            .sorted { $0.dueDay < $1.dueDay }
        // The last monthly fee stays open, so the list has one charge simply late.
        let lastFee = generated.last { $0.amountMinor == 150_000 }
        for item in generated where item.id != lastFee?.id { pay(item.id, on: item.dueDay) }

        if let workshop = finance.createSource(named: L("Oficina Vértice"), nature: .oneOffService) {
            finance.recordIncome(
                sourceID: workshop.id, label: L("Consultoria de processos"), amountMinor: 120_000,
                on: today.addingCivil(days: -6), method: .transfer)
        }

        let items: [(String, NetWorthItem.Category)] = [
            (L("Conta corrente"), .bankAccount), (L("Reserva"), .reserve), (L("Investimentos"), .investment),
            (L("Cartão a pagar"), .creditCard),
        ]
        for (name, category) in items { finance.save(finance.draftItem(named: name, category: category)) }
        func position(_ day: Day, _ balances: [Int]) {
            var snapshot = finance.draftSnapshot(on: day)
            snapshot.lines = zip(items, balances).compactMap { item, minor in
                finance.ledger.netWorthItems.first { $0.name == item.0 }.map {
                    .init(itemId: $0.id, balanceMinor: minor)
                }
            }
            finance.save(snapshot)
        }
        position(.civil(monthIndex: today.monthIndex - 4, day: 28), [1_200_000, 4_000_000, 7_600_000, 1_100_000])
        position(.civil(monthIndex: today.monthIndex - 2, day: 28), [1_450_000, 4_300_000, 7_900_000, 1_350_000])
        position(today.addingCivil(days: -2), [1_800_000, 4_500_000, 7_700_000, 1_520_000])
    }
}
