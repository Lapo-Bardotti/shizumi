import QuickLook
import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI
import UniformTypeIdentifiers

/// Receitas: every charge, grouped, with its state in words and the three amounts side by side.
struct FinanceIncome: View {
    @Bindable var model: FinanceModel
    let open: (FinanceSheet) -> Void

    var body: some View {
        VStack(spacing: 0) {
            IncomeFilterBar(model: model)
                .padding(.horizontal, Spacing.l)
                .padding(.vertical, Spacing.m)
            Divider()
            if model.ledger.receivables.isEmpty {
                ContentUnavailableView {
                    Label(L("Nenhuma cobrança"), systemImage: "list.bullet.rectangle")
                } description: {
                    Text(
                        L(
                            "Cobranças nascem de uma receita registrada, de um contrato com parcelas ou de uma mensalidade."
                        )
                    )
                } actions: {
                    Button(L("Registrar receita…")) { open(.income) }
                    Button(L("Adicionar cobrança…")) { open(.charge) }
                }
                .disabled(!model.isModuleActive)
            } else if model.rows.isEmpty {
                ContentUnavailableView {
                    Label(L("Nenhuma cobrança com esses filtros"), systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text(
                        L(
                            "O período em vista é {1}. Cobranças canceladas só aparecem quando o filtro de estado as inclui.",
                            model.filter.period.title.lowercased())
                    )
                } actions: {
                    Button(L("Ver todo o período")) { model.filter.period = .all }
                        .accessibilityIdentifier("income-all-period")
                    if !model.filter.isEmpty {
                        Button(L("Limpar filtros")) { model.clearFilters() }
                    }
                }
            } else {
                List(selection: $model.inspectedChargeID) {
                    ForEach(model.groups) { group in
                        Section {
                            ForEach(group.rows) { row in
                                ChargeRow(model: model, row: row)
                                    .tag(row.id)
                                    // The separator spans the row instead of starting at the amount.
                                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                                    .contextMenu { ChargeActions(model: model, row: row) }
                            }
                        } header: {
                            // The list dims headers with the system colour, under 4.5:1 in light mode.
                            HStack {
                                Text(model.title(of: group))
                                Spacer()
                                Text(
                                    L("Recebido {1} de {2}", model.display(group.received), model.display(group.amount))
                                )
                                .monospacedDigit()
                                .hiddenValueLabel(model)
                            }
                            .foregroundStyle(.szSecondary)
                        }
                    }
                }
                .listStyle(.inset)
                .motion(Motion.content, value: model.rows.map(\.id))
            }
        }
    }
}

private struct IncomeFilterBar: View {
    @Bindable var model: FinanceModel

    var body: some View {
        // One row when it fits; in a narrow window the second group drops below instead of truncating.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Spacing.s) {
                filters
                Spacer(minLength: Spacing.m)
                controls
            }
            VStack(alignment: .leading, spacing: Spacing.s) {
                FlowLayout(spacing: Spacing.s) { filters }
                FlowLayout(spacing: Spacing.s) { controls }
            }
        }
        .menuStyle(.button)
        .buttonStyle(SZActionStyle())
        .controlSize(.small)
    }

    @ViewBuilder
    private var filters: some View {
        Group {
            PeriodMenu(model: model)
            Menu {
                ForEach(ReceivableStatus.Phase.allCases, id: \.self) { phase in
                    Toggle(phase.title, isOn: membership(\.phases, phase))
                }
            } label: {
                FilterChip(L("Estado"), activeCount: model.filter.phases.count)
            }
            if !model.ledger.sources.isEmpty {
                Menu {
                    ForEach(model.ledger.sources) { source in
                        Toggle(source.name, isOn: membership(\.sourceIDs, source.id))
                    }
                    Divider()
                    ForEach(RevenueNature.allCases, id: \.self) { nature in
                        Toggle(nature.title, isOn: membership(\.natures, nature))
                    }
                } label: {
                    FilterChip(L("Origem"), activeCount: model.filter.sourceIDs.count + model.filter.natures.count)
                }
            }
            if !model.ledger.clients.isEmpty {
                Menu {
                    ForEach(model.ledger.clients) { client in
                        Toggle(client.name, isOn: membership(\.clientIDs, client.id))
                    }
                } label: {
                    FilterChip(L("Cliente"), activeCount: model.filter.clientIDs.count)
                }
                .accessibilityIdentifier("income-client-filter")
            }
            if !model.ledger.projects.isEmpty {
                Menu {
                    ForEach(model.ledger.projects) { project in
                        Toggle(project.name, isOn: membership(\.projectIDs, project.id))
                    }
                } label: {
                    FilterChip(L("Projeto"), activeCount: model.filter.projectIDs.count)
                }
            }
            if !model.filter.isEmpty {
                Button(L("Limpar filtros")) { model.clearFilters() }
                    .buttonStyle(.link)
                    .accessibilityIdentifier("income-clear-filters")
            }
        }
        .fixedSize()
    }

    @ViewBuilder
    private var controls: some View {
        TextField(L("Buscar"), text: $model.filter.text, prompt: Text(L("Buscar cobrança, fonte ou projeto")))
            .textFieldStyle(SZInputStyle())
            .frame(minWidth: 140, idealWidth: 220, maxWidth: 260)
            .accessibilityLabel(L("Buscar em receitas"))
        SZSelect(L("Agrupar por"), selection: $model.grouping, value: L("Por {1}", model.grouping.title.lowercased())) {
            ForEach(FinanceGrouping.allCases, id: \.self) { Text(L("Por {1}", $0.title.lowercased())).tag($0) }
        }
        .labelsHidden()
        .fixedSize()
        .accessibilityLabel(L("Agrupar por"))
    }

    private func membership<Value: Hashable>(_ keyPath: WritableKeyPath<FinanceFilter, Set<Value>>, _ value: Value)
        -> Binding<Bool>
    {
        Binding(
            get: { model.filter[keyPath: keyPath].contains(value) },
            set: { isOn in
                if isOn {
                    model.filter[keyPath: keyPath].insert(value)
                } else {
                    model.filter[keyPath: keyPath].remove(value)
                }
            })
    }
}

/// One charge: what it is, when it is due, its state, and original, received and balance.
private struct ChargeRow: View {
    let model: FinanceModel
    let row: ReceivableRow

    var body: some View {
        let charge = row.receivable
        HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(charge.label).font(.szBody).lineLimit(1)
                Text(caption).font(.szMeta).foregroundStyle(.szSecondary).lineLimit(1)
            }
            Spacer(minLength: Spacing.s)
            ChargeStatusBadge(status: row.status).font(.szMeta)
            VStack(alignment: .trailing, spacing: 2) {
                AmountText(model: model, minor: charge.amountMinor, currency: charge.currency).font(.szBody)
                if row.status.phase != .canceled, row.receivedMinor > 0, row.balanceMinor > 0 {
                    Text(L("faltam {1}", model.display(minor: row.balanceMinor, charge.currency)))
                        .font(.szMeta)
                        .foregroundStyle(.szSecondary)
                        .monospacedDigit()
                }
            }
            .frame(minWidth: 96, alignment: .trailing)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(charge.label), \(caption)")
        .accessibilityValue(spoken)
        .accessibilityIdentifier("charge-\(charge.label)")
        // The same actions as the context menu, for VoiceOver and the keyboard.
        .accessibilityActions { ChargeActions(model: model, row: row) }
    }

    private var caption: String {
        var parts: [String] = []
        if let source = row.source { parts.append(source.name) }
        if let project = row.project { parts.append(project.name) }
        parts.append(L("vence {1}", model.text(row.receivable.dueDay)))
        if let received = row.lastReceivedDay { parts.append(L("recebida em {1}", model.text(received))) }
        return parts.joined(separator: " · ")
    }

    private var spoken: String {
        let currency = row.receivable.currency
        return [
            row.status.title,
            L("valor {1}", model.spoken(Money(minor: row.receivable.amountMinor, currency: currency))),
            L("recebido {1}", model.spoken(Money(minor: row.receivedMinor, currency: currency))),
            L("saldo {1}", model.spoken(Money(minor: row.balanceMinor, currency: currency))),
        ].joined(separator: ", ")
    }
}

/// What can be done to a charge from a menu.
struct ChargeActions: View {
    let model: FinanceModel
    let row: ReceivableRow

    var body: some View {
        Button(L("Abrir detalhes")) { model.inspectedChargeID = row.id }
        if row.balanceMinor > 0, row.status.phase != .canceled {
            Button(L("Registrar pagamento…")) { model.beginPayment(for: row.id) }
                .disabled(!model.isModuleActive)
        }
    }
}

// MARK: - Detail of a charge

/// Forms the detail of a charge opens.
private enum ChargeDetailSheet: Identifiable {
    case correction(Payment.ID)
    case refund(Payment.ID)
    case cancel
    case renegotiate(FinancialAgreement.ID)

    var id: String {
        switch self {
        case .correction(let id): "correction-\(id)"
        case .refund(let id): "refund-\(id)"
        case .cancel: "cancel"
        case .renegotiate(let id): "renegotiate-\(id)"
        }
    }
}

/// The charge in the right panel: amounts, payments with their trail, and receipts.
struct ChargeInspectorView: View {
    @Bindable var model: FinanceModel
    @State private var sheet: ChargeDetailSheet?
    @State private var isImporting = false
    @State private var preview: URL?
    @State private var attachNotice: String?

    var body: some View {
        if let id = model.inspectedChargeID, let row = model.row(id) {
            let charge = row.receivable
            Form {
                Section {
                    LabeledContent(L("Estado")) { ChargeStatusBadge(status: row.status) }
                    amount(L("Valor"), charge.amountMinor, charge.currency)
                    amount(L("Recebido"), row.receivedMinor, charge.currency)
                    amount(L("Saldo"), row.balanceMinor, charge.currency)
                    DatePicker(
                        L("Vencimento"),
                        selection: Binding(
                            get: { model.date(of: charge.dueDay) },
                            set: { date in
                                let day = model.day(of: date)
                                model.updateCharge(id) { $0.dueDay = day }
                            }), displayedComponents: .date
                    )
                    .disabled(!model.isModuleActive)
                    if let source = row.source {
                        ValueRow(L("Fonte"), source.name)
                        Picker(
                            L("Cliente da fonte"),
                            selection: Binding(
                                get: { source.clientId }, set: { model.setClient($0, ofSource: source.id) })
                        ) {
                            Text(L("Nenhum")).tag(ClientOrganization.ID?.none)
                            ForEach(model.ledger.clients) { client in
                                Text(client.name).tag(ClientOrganization.ID?.some(client.id))
                            }
                        }
                        .disabled(!model.isModuleActive)
                        .help(L("Muda o cliente de todas as cobranças desta fonte"))
                        .accessibilityIdentifier("source-client")
                    }
                    if let project = row.project { ValueRow(L("Projeto"), project.name) }
                    if let reason = charge.cancelReason, charge.canceledAt != nil {
                        ValueRow(L("Motivo do cancelamento"), reason.isEmpty ? L("Não informado") : reason)
                    }
                } header: {
                    HStack {
                        Text(charge.label)
                        Spacer()
                        Button {
                            model.inspectedChargeID = nil
                        } label: {
                            Label(L("Fechar detalhes da cobrança"), systemImage: "xmark")
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help(L("Fechar detalhes (Esc)"))
                        .accessibilityIdentifier("close-charge")
                    }
                }
                actions(row)
                payments(row)
                receipts(row)
            }
            .szForm()
            .onExitCommand { model.inspectedChargeID = nil }
            .sheet(item: $sheet) { sheet in
                switch sheet {
                case .correction(let payment): CorrectionSheet(model: model, paymentID: payment)
                case .refund(let payment): RefundSheet(model: model, paymentID: payment)
                case .cancel: CancelChargeSheet(model: model, chargeID: id)
                case .renegotiate(let agreement): RenegotiationSheet(model: model, agreementID: agreement)
                }
            }
            .fileImporter(isPresented: $isImporting, allowedContentTypes: [.pdf, .image]) { result in
                if case .success(let url) = result { attach([url], to: id) }
            }
            // Dropping a receipt from the Finder keeps it next to the charge. It registers no payment.
            .dropDestination(for: URL.self) { urls, _ in
                attach(urls, to: id)
                return !urls.isEmpty
            }
            .quickLookPreview($preview)
        } else {
            ContentUnavailableView(
                L("Cobrança indisponível"), systemImage: "banknote",
                description: Text(L("Ela não existe mais ou saiu do recorte.")))
        }
    }

    private func amount(_ title: String, _ minor: Int, _ currency: Currency) -> some View {
        LabeledContent(title) { AmountText(model: model, minor: minor, currency: currency) }
    }

    @ViewBuilder
    private func actions(_ row: ReceivableRow) -> some View {
        let charge = row.receivable
        let credits = model.credits(of: charge.sourceId).filter { $0.payment.currency == charge.currency }
        Section {
            if charge.canceledAt != nil {
                Button(L("Reabrir cobrança")) { model.setChargeCanceled(charge.id, reason: nil) }
                    .accessibilityIdentifier("reopen-charge")
            } else {
                if row.balanceMinor > 0 {
                    Button(L("Registrar pagamento…")) { model.beginPayment(for: charge.id) }
                        .accessibilityIdentifier("register-payment")
                    ForEach(credits) { credit in
                        let use = min(credit.minor, row.balanceMinor)
                        Button(L("Usar {1} de crédito não alocado", model.display(minor: use, charge.currency))) {
                            model.allocate(credit.payment.id, to: charge.id, amountMinor: use)
                        }
                        .help(
                            L(
                                "Crédito do pagamento de {1}. Não conta como nova receita.",
                                model.text(credit.payment.receivedDay))
                        )
                    }
                }
                if let agreement = charge.agreementId {
                    Button(L("Renegociar o contrato…")) { sheet = .renegotiate(agreement) }
                        .accessibilityIdentifier("renegotiate")
                }
                Button(L("Cancelar cobrança…")) { sheet = .cancel }
                    .accessibilityIdentifier("cancel-charge")
            }
        } footer: {
            // The form dims this text with the system colour, which measures under 4.5:1 in light mode.
            Group {
                if charge.recurrenceId != nil {
                    Text(L("Criada por uma recorrência. Pode ser cancelada, não apagada."))
                }
            }
            .foregroundStyle(.szSecondary)
        }
        .disabled(!model.isModuleActive)
    }

    @ViewBuilder
    private func payments(_ row: ReceivableRow) -> some View {
        let payments = model.payments(of: row.id)
        Section(L("Pagamentos")) {
            if payments.isEmpty {
                Text(L("Nenhum pagamento registrado.")).foregroundStyle(.szSecondary)
            }
            ForEach(payments) { entry in
                PaymentEntry(model: model, entry: entry, charge: row.receivable) { sheet = $0 }
            }
        }
    }

    @ViewBuilder
    private func receipts(_ row: ReceivableRow) -> some View {
        let files = model.receipts(of: row.id)
        Section {
            if files.isEmpty {
                Text(L("Nenhum comprovante.")).foregroundStyle(.szSecondary)
            }
            ForEach(files) { file in
                HStack {
                    Button {
                        preview = model.attachmentURL(of: file)
                    } label: {
                        Label(file.fileName, systemImage: "doc")
                    }
                    .buttonStyle(.link)
                    .help(L("Ver com Quick Look"))
                    Spacer()
                    Button {
                        model.removeAttachment(file.id)
                    } label: {
                        Label(L("Remover {1}", file.fileName), systemImage: "xmark.circle")
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .disabled(!model.isModuleActive)
                }
            }
            Button(L("Anexar comprovante…")) { isImporting = true }
                .accessibilityIdentifier("attach-receipt")
                .disabled(!model.isModuleActive)
            if let attachNotice {
                Text(attachNotice).font(.szMeta).foregroundStyle(.szSecondary)
            }
        } header: {
            Text(L("Comprovantes"))
        } footer: {
            // The form dims this text with the system colour, which measures under 4.5:1 in light mode.
            Group {
                Text(
                    L(
                        "PDF ou imagem, guardado no app com conferência de integridade. Anexar não marca a cobrança como recebida."
                    )
                )
            }
            .foregroundStyle(.szSecondary)
        }
    }

    private func attach(_ urls: [URL], to id: Receivable.ID) {
        let results = model.attach(files: urls, to: id)
        guard !results.isEmpty else { return }
        attachNotice =
            results.contains { $0.duplicateOf != nil }
            ? L("Este mesmo arquivo já estava anexado. Os dois anexos ficaram guardados; remova um se for repetido.")
            : nil
    }
}

/// One payment of a charge: when, how much, how, and everything that happened to it afterwards.
private struct PaymentEntry: View {
    let model: FinanceModel
    let entry: ChargePayment
    let charge: Receivable
    let open: (ChargeDetailSheet) -> Void
    @State private var showsTrail = false

    var body: some View {
        let payment = entry.payment
        let revisions = model.revisions(of: payment.id)
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("Recebido em {1}", model.text(payment.receivedDay)))
                    Text(caption(payment)).font(.szMeta).foregroundStyle(.szSecondary)
                }
                Spacer()
                AmountText(model: model, minor: entry.allocatedMinor, currency: payment.currency)
            }
            ForEach(entry.refunds) { refund in
                HStack {
                    Label(
                        L(
                            "Estorno em {1}{2}", model.text(refund.day),
                            refund.reason.isEmpty ? "" : ": \(refund.reason)"),
                        systemImage: "arrow.uturn.backward"
                    )
                    .font(.szMeta)
                    Spacer()
                    Text("-\(model.display(minor: refund.amountMinor, payment.currency))")
                        .font(.szMeta)
                        .monospacedDigit()
                        .hiddenValueLabel(model)
                }
            }
            if !revisions.isEmpty {
                DisclosureGroup(L("Histórico de correções ({1})", revisions.count), isExpanded: $showsTrail) {
                    ForEach(revisions) { revision in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(
                                L(
                                    "Antes: {1} em {2}",
                                    model.display(minor: revision.previous.amountMinor, revision.previous.currency),
                                    model.text(revision.previous.receivedDay))
                            )
                            Text(
                                L(
                                    "Corrigido em {1}. Motivo: {2}",
                                    revision.createdAt.formatted(date: .abbreviated, time: .shortened),
                                    revision.reason.isEmpty ? L("não informado") : revision.reason)
                            )
                            .foregroundStyle(.szSecondary)
                        }
                        .font(.szMeta)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .font(.szMeta)
            }
            HStack {
                Button(L("Corrigir…")) { open(.correction(payment.id)) }
                    .accessibilityIdentifier("correct-payment")
                Button(L("Estornar…")) { open(.refund(payment.id)) }
                    .accessibilityIdentifier("refund-payment")
            }
            // Link style: the borderless one draws its text at 3.95:1 in light mode.
            .buttonStyle(.link)
            .controlSize(.small)
            .disabled(!model.isModuleActive)
        }
    }

    private func caption(_ payment: Payment) -> String {
        var parts: [String] = []
        if let method = payment.method { parts.append(method.title) }
        if payment.amountMinor != entry.allocatedMinor {
            parts.append(L("pagamento de {1}", model.display(minor: payment.amountMinor, payment.currency)))
        }
        if !payment.note.isEmpty { parts.append(payment.note) }
        if let converted = model.conversionNote(.payment, payment.id.description) { parts.append(converted) }
        return parts.isEmpty ? L("Sem método informado") : parts.joined(separator: " · ")
    }
}
