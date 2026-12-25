import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// A date field bound to a civil day of the workspace calendar.
struct DayPicker: View {
    let title: String
    let model: FinanceModel
    @Binding var day: Day

    var body: some View {
        DatePicker(
            title, selection: Binding(get: { model.date(of: day) }, set: { day = model.day(of: $0) }),
            displayedComponents: .date)
    }
}

/// Optional method of a payment.
private struct MethodPicker: View {
    @Binding var method: Payment.Method?

    var body: some View {
        SZSelect(L("Método"), selection: $method, value: method?.title ?? L("Não informado")) {
            Text(L("Não informado")).tag(Payment.Method?.none)
            ForEach(Payment.Method.allCases, id: \.self) { Text($0.title).tag(Payment.Method?.some($0)) }
        }
    }
}

// MARK: - Income with no charge waiting

/// "Registrar receita": money that came in, in a few fields.
struct IncomeSheet: View {
    let model: FinanceModel
    @Environment(\.dismiss) private var dismiss
    @State private var sourceID: FinancialSource.ID?
    @State private var newName = ""
    @State private var newNature = RevenueNature.oneOffService
    @State private var newClient: ClientOrganization.ID?
    @State private var label = ""
    @State private var amount = ""
    @State private var day: Day
    @State private var method: Payment.Method?
    @State private var note = ""
    @State private var error: String?

    init(model: FinanceModel) {
        self.model = model
        _sourceID = State(initialValue: model.activeSources.first?.id)
        _day = State(initialValue: model.today)
    }

    var body: some View {
        FinanceSheetFrame(title: L("Registrar receita"), error: error) {
            Section {
                SourceField(
                    model: model, sourceID: $sourceID, newName: $newName, newNature: $newNature, newClient: $newClient)
                TextField(L("Descrição"), text: $label, prompt: Text(L("Ex.: consultoria de dezembro")))
            }
            Section {
                TextField(L("Valor recebido"), text: $amount, prompt: Text("0,00"))
                DayPicker(title: L("Recebido em"), model: model, day: $day)
                MethodPicker(method: $method)
                TextField(L("Observação"), text: $note, prompt: Text(L("Opcional")))
            } footer: {
                // The form dims this text with the system colour, which measures under 4.5:1 in light mode.
                Group {
                    Text(L("Entra como recebido na data informada e conta uma vez."))
                }
                .foregroundStyle(.szSecondary)
            }
        } actions: {
            Button(L("Cancelar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Registrar"), action: save)
                .keyboardShortcut(.defaultAction)
        }
    }

    private func save() {
        guard let minor = model.amount(amount) else {
            error = FinanceError.zeroAmount.message
            return
        }
        guard let source = model.resolveSource(sourceID, newName: newName, nature: newNature, client: newClient),
            model.recordIncome(sourceID: source, label: label, amountMinor: minor, on: day, method: method, note: note)
        else {
            error = model.takeError()
            return
        }
        dismiss()
    }
}

// MARK: - A charge on its own

struct ChargeSheet: View {
    let model: FinanceModel
    @Environment(\.dismiss) private var dismiss
    @State private var sourceID: FinancialSource.ID?
    @State private var newName = ""
    @State private var newNature = RevenueNature.oneOffService
    @State private var newClient: ClientOrganization.ID?
    @State private var label = ""
    @State private var amount = ""
    @State private var due: Day
    @State private var error: String?

    init(model: FinanceModel) {
        self.model = model
        _sourceID = State(initialValue: model.activeSources.first?.id)
        _due = State(initialValue: model.today)
    }

    var body: some View {
        FinanceSheetFrame(title: L("Adicionar cobrança"), error: error) {
            Section {
                SourceField(
                    model: model, sourceID: $sourceID, newName: $newName, newNature: $newNature, newClient: $newClient)
                TextField(L("Descrição"), text: $label, prompt: Text(L("Ex.: manutenção do site")))
                TextField(L("Valor"), text: $amount, prompt: Text("0,00"))
                DayPicker(title: L("Vencimento"), model: model, day: $due)
            } footer: {
                // The form dims this text with the system colour, which measures under 4.5:1 in light mode.
                Group {
                    Text(L("Fica em aberto até você registrar o pagamento. Nada é marcado como recebido sozinho."))
                }
                .foregroundStyle(.szSecondary)
            }
        } actions: {
            Button(L("Cancelar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Adicionar"), action: save)
                .keyboardShortcut(.defaultAction)
        }
    }

    private func save() {
        guard let minor = model.amount(amount) else {
            error = FinanceError.zeroAmount.message
            return
        }
        guard let source = model.resolveSource(sourceID, newName: newName, nature: newNature, client: newClient),
            model.addCharge(sourceID: source, label: label, amountMinor: minor, dueDay: due)
        else {
            error = model.takeError()
            return
        }
        dismiss()
    }
}

// MARK: - Contract: Quanto, como, quando

/// The contract form in three questions, with the schedule it would create shown before saving.
struct AgreementSheet: View {
    @Bindable var model: FinanceModel
    @State private var error: String?
    @State private var hasEntryDate = false

    private var editor: Binding<AgreementEditor> {
        Binding(
            get: { model.editor ?? AgreementEditor(currency: model.ledger.baseCurrency, firstDue: model.today) },
            set: { model.editor = $0 })
    }

    var body: some View {
        let form = editor.wrappedValue
        FinanceSheetFrame(title: L("Novo contrato"), error: error, width: 520) {
            Section(L("Quem paga")) {
                SourceField(
                    model: model, sourceID: editor.sourceId, newName: editor.newSourceName,
                    newNature: editor.newSourceNature, newClient: editor.newSourceClientId,
                    natures: [.fixedPriceProject, .oneOffService, .other])
                TextField(L("Descrição"), text: editor.title, prompt: Text(L("Ex.: site institucional")))
                if !model.ledger.projects.isEmpty {
                    SZSelect(
                        L("Projeto"), selection: editor.projectId,
                        value: model.ledger.projects.first { $0.id == form.projectId }?.name ?? L("Sem projeto")
                    ) {
                        Text(L("Sem projeto")).tag(Project.ID?.none)
                        ForEach(model.ledger.projects) { project in
                            Text(project.name).tag(Project.ID?.some(project.id))
                        }
                    }
                }
            }
            Section(L("Quanto?")) {
                TextField(L("Valor total"), text: editor.amountText, prompt: Text("0,00"))
                    .accessibilityIdentifier("agreement-total")
            }
            Section(L("Como vai receber?")) {
                SZSelect(L("Forma"), selection: editor.mode, value: form.mode.title) {
                    ForEach(PaymentPlan.Mode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if form.mode == .downPayment {
                    SZSelect(
                        L("Entrada em"), selection: editor.entryIsPercent,
                        value: form.entryIsPercent ? L("Percentual") : L("Valor")
                    ) {
                        Text(L("Percentual")).tag(true)
                        Text(L("Valor")).tag(false)
                    }
                    TextField(
                        form.entryIsPercent ? L("Entrada (%)") : L("Valor da entrada"), text: editor.entryText,
                        prompt: Text(form.entryIsPercent ? L("Ex.: 30") : "0,00"))
                }
                if form.mode == .equal || form.mode == .downPayment {
                    CountRow(
                        title: form.mode == .downPayment ? L("Parcelas do saldo") : L("Parcelas"), value: editor.count,
                        range: 1...120)
                    SZSelect(L("Periodicidade"), selection: editor.cadence, value: form.cadence.title) {
                        ForEach(PaymentPlan.Cadence.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
            }
            if form.mode == .custom {
                customLines(form)
            } else {
                Section(L("Quando?")) {
                    DayPicker(
                        title: form.mode == .single ? L("Vencimento") : L("Primeira parcela"), model: model,
                        day: editor.firstDue)
                    if form.mode == .downPayment {
                        Toggle(L("Entrada em outra data"), isOn: $hasEntryDate)
                        if hasEntryDate {
                            DayPicker(
                                title: L("Data da entrada"), model: model,
                                day: Binding(
                                    get: { form.entryDue ?? form.firstDue }, set: { model.editor?.entryDue = $0 }))
                        }
                    }
                }
            }
            preview
            Section {
                TextField(L("Acordo ou observação"), text: editor.terms, prompt: Text(L("Opcional")), axis: .vertical)
                    .lineLimit(1...4)
            }
        } actions: {
            Button(L("Cancelar"), role: .cancel) { model.editor = nil }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Salvar contrato")) {
                if !model.saveAgreement() { error = model.takeError() }
            }
            .keyboardShortcut(.defaultAction)
            .disabled((try? model.preview?.get()) == nil)
        }
        .frame(minHeight: 600)
        .onChange(of: hasEntryDate) { if !hasEntryDate { model.editor?.entryDue = nil } }
    }

    @ViewBuilder
    private func customLines(_ form: AgreementEditor) -> some View {
        Section {
            ForEach(Array(form.customLines.enumerated()), id: \.offset) { index, line in
                CustomLineRow(model: model, line: line, number: index + 1) { edited in
                    if let edited {
                        model.editor?.customLines[index] = edited
                    } else {
                        model.editor?.customLines.remove(at: index)
                    }
                }
            }
            Button(L("Adicionar cobrança")) {
                let last = form.customLines.last?.dueDay ?? form.firstDue
                let rest = max(form.undistributed(locale: model.locale) ?? 0, 0)
                model.editor?.customLines.append(
                    PlanLine(
                        kind: .custom, amountMinor: rest,
                        dueDay: form.customLines.isEmpty
                            ? last : .civil(monthIndex: last.monthIndex + 1, day: last.dayOfMonth)))
            }
            .accessibilityIdentifier("agreement-add-line")
        } header: {
            Text(L("Quando? Cobranças uma a uma"))
        } footer: {
            // The form dims this text with the system colour, which measures under 4.5:1 in light mode.
            Group {
                if let rest = form.undistributed(locale: model.locale), rest != 0 {
                    Text(
                        rest > 0
                            ? L("Falta distribuir {1}.", model.display(minor: rest, form.currency))
                            : L("As cobranças passam do total em {1}.", model.display(minor: -rest, form.currency)))
                }
            }
            .foregroundStyle(.szSecondary)
        }
    }

    /// The schedule the answers produce, and its total, before anything is written.
    @ViewBuilder
    private var preview: some View {
        Section {
            switch model.preview {
            case .success(let lines):
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    LabeledContent {
                        AmountText(model: model, minor: line.amountMinor, currency: model.editor?.currency)
                    } label: {
                        Text("\(line.label) · \(model.text(line.dueDay))")
                    }
                }
            case .failure(let failure):
                Text(failure == .zeroAmount ? L("Informe o valor total para ver a agenda.") : failure.message)
                    .foregroundStyle(.szSecondary)
            case nil:
                EmptyView()
            }
        } header: {
            Text(L("Agenda resultante"))
        } footer: {
            // The form dims this text with the system colour, which measures under 4.5:1 in light mode.
            Group {
                if case .success(let lines) = model.preview {
                    let total = lines.reduce(0) { $0 + $1.amountMinor }
                    Text(
                        L(
                            "{1}, somando {2}. A diferença de arredondamento fica na última parcela.",
                            lines.count == 1 ? L("1 cobrança") : L("{1} cobranças", lines.count),
                            model.display(minor: total, model.editor?.currency))
                    )
                }
            }
            .foregroundStyle(.szSecondary)
        }
    }
}

/// One line of a custom schedule: amount and date, or removal.
private struct CustomLineRow: View {
    let model: FinanceModel
    let line: PlanLine
    let number: Int
    /// The edited line, or nil to remove it.
    let commit: (PlanLine?) -> Void
    @State private var amount = ""

    var body: some View {
        HStack {
            TextField(L("Valor da cobrança {1}", number), text: $amount, prompt: Text("0,00"))
                .labelsHidden()
                .frame(maxWidth: 120)
                .onChange(of: amount) {
                    var edited = line
                    edited.amountMinor = model.amount(amount) ?? 0
                    if edited != line { commit(edited) }
                }
            DatePicker(
                L("Vencimento da cobrança {1}", number),
                selection: Binding(
                    get: { model.date(of: line.dueDay) },
                    set: {
                        var edited = line
                        edited.dueDay = model.day(of: $0)
                        commit(edited)
                    }), displayedComponents: .date
            )
            .labelsHidden()
            Spacer()
            Button {
                commit(nil)
            } label: {
                Label(L("Remover cobrança {1}", number), systemImage: "minus.circle")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
        }
        .onAppear { amount = line.amountMinor > 0 ? model.fieldText(minor: line.amountMinor) : "" }
    }
}

// MARK: - Payment

/// "Registrar pagamento": the balance today by default; partial, total, or more than the balance.
struct PaymentSheet: View {
    @Bindable var model: FinanceModel
    @State private var error: String?
    @State private var picksReceipt = false
    @State private var isReading = false

    private var form: Binding<PaymentForm>? {
        guard let current = model.payment else { return nil }
        return Binding(get: { model.payment ?? current }, set: { model.payment = $0 })
    }

    var body: some View {
        if let form {
            let value = form.wrappedValue
            FinanceSheetFrame(title: L("Registrar pagamento"), error: error) {
                Section {
                    LabeledContent(L("Saldo em aberto")) {
                        AmountText(model: model, minor: value.balanceMinor, currency: value.currency)
                    }
                    TextField(L("Valor recebido"), text: form.amountText, prompt: Text("0,00"))
                        .accessibilityIdentifier("payment-amount")
                    DayPicker(title: L("Recebido em"), model: model, day: form.day)
                    MethodPicker(method: form.method)
                    TextField(L("Observação"), text: form.note, prompt: Text(L("Opcional")))
                } footer: {
                    // The form dims this text with the system colour, which measures under 4.5:1 in light mode.
                    Group {
                        Text(
                            L(
                                "Um valor menor que o saldo deixa o resto em aberto. A data é a do dinheiro, não a do vencimento."
                            )
                        )
                    }
                    .foregroundStyle(.szSecondary)
                }
                Section {
                    HStack {
                        Button(L("Ler comprovante…")) { picksReceipt = true }
                            .accessibilityIdentifier("payment-read-receipt")
                            .disabled(isReading)
                        if isReading { ProgressView().controlSize(.small) }
                    }
                    if let note = model.receiptNote { Text(note) }
                } footer: {
                    // The form dims this text with the system colour, which measures under 4.5:1 in light mode.
                    Group {
                        Text(
                            L(
                                "A leitura é feita neste Mac e só preenche o formulário. Nada é registrado sem você confirmar."
                            )
                        )
                    }
                    .foregroundStyle(.szSecondary)
                }
                .fileImporter(isPresented: $picksReceipt, allowedContentTypes: [.image, .pdf]) { result in
                    guard case .success(let url) = result else { return }
                    isReading = true
                    Task {
                        await model.readReceipt(at: url)
                        isReading = false
                    }
                }
                if let excess = model.paymentExcessMinor {
                    Section {
                        Toggle(L("Guardar a diferença como crédito não alocado"), isOn: form.keepsCredit)
                    } header: {
                        Text(L("O valor passa do saldo em {1}", model.display(minor: excess, value.currency)))
                    } footer: {
                        // The form dims this text with the system colour, which measures under 4.5:1 in light mode.
                        Group {
                            Text(
                                L(
                                    "O crédito conta uma vez como dinheiro recebido e pode quitar outra cobrança da mesma fonte. Se foi engano, corrija o valor."
                                )
                            )
                        }
                        .foregroundStyle(.szSecondary)
                    }
                }
            } actions: {
                Button(L("Cancelar"), role: .cancel) { model.payment = nil }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(L("Registrar")) {
                    if !model.registerPayment() { error = model.takeError() }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }
}

// MARK: - Correction, refund, cancellation

/// Changes a payment and keeps how it was and why.
struct CorrectionSheet: View {
    let model: FinanceModel
    let paymentID: Payment.ID
    @Environment(\.dismiss) private var dismiss
    @State private var amount: String
    @State private var day: Day
    @State private var method: Payment.Method?
    @State private var note: String
    @State private var reason = ""
    @State private var error: String?

    init(model: FinanceModel, paymentID: Payment.ID) {
        self.model = model
        self.paymentID = paymentID
        let payment = model.ledger.payments.first { $0.id == paymentID }
        _amount = State(initialValue: payment.map { model.fieldText(minor: $0.amountMinor, $0.currency) } ?? "")
        _day = State(initialValue: payment?.receivedDay ?? model.today)
        _method = State(initialValue: payment?.method)
        _note = State(initialValue: payment?.note ?? "")
    }

    var body: some View {
        FinanceSheetFrame(title: L("Corrigir pagamento"), error: error) {
            Section {
                TextField(L("Valor recebido"), text: $amount, prompt: Text("0,00"))
                DayPicker(title: L("Recebido em"), model: model, day: $day)
                MethodPicker(method: $method)
                TextField(L("Observação"), text: $note, prompt: Text(L("Opcional")))
            }
            Section {
                TextField(L("Motivo da correção"), text: $reason, prompt: Text(L("Ex.: valor digitado errado")))
            } footer: {
                // The form dims this text with the system colour, which measures under 4.5:1 in light mode.
                Group {
                    Text(L("A versão anterior fica guardada no histórico do pagamento, com o motivo."))
                }
                .foregroundStyle(.szSecondary)
            }
        } actions: {
            Button(L("Cancelar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Salvar correção"), action: save)
                .keyboardShortcut(.defaultAction)
        }
    }

    private func save() {
        guard let minor = model.amount(amount) else {
            error = FinanceError.zeroAmount.message
            return
        }
        let (day, method, note) = (day, method, note)
        let done = model.correctPayment(paymentID, reason: reason) {
            $0.amountMinor = minor
            $0.receivedDay = day
            $0.method = method
            $0.note = note
        }
        if done { dismiss() } else { error = model.takeError() }
    }
}

/// Money given back, on its own date. The payment stays in the history.
struct RefundSheet: View {
    let model: FinanceModel
    let paymentID: Payment.ID
    @Environment(\.dismiss) private var dismiss
    @State private var amount = ""
    @State private var day: Day
    @State private var reason = ""
    @State private var error: String?

    init(model: FinanceModel, paymentID: Payment.ID) {
        self.model = model
        self.paymentID = paymentID
        _day = State(initialValue: model.today)
    }

    var body: some View {
        let payment = model.ledger.payments.first { $0.id == paymentID }
        FinanceSheetFrame(title: L("Registrar estorno"), error: error) {
            Section {
                if let payment {
                    LabeledContent(L("Ainda no pagamento")) {
                        AmountText(model: model, minor: model.balances.net(of: payment), currency: payment.currency)
                    }
                }
                TextField(L("Valor devolvido"), text: $amount, prompt: Text("0,00"))
                DayPicker(title: L("Devolvido em"), model: model, day: $day)
                TextField(L("Motivo"), text: $reason, prompt: Text(L("Ex.: serviço cancelado")))
            } footer: {
                // The form dims this text with the system colour, which measures under 4.5:1 in light mode.
                Group {
                    Text(
                        L(
                            "O estorno reduz o recebido na data em que aconteceu e reabre o saldo da cobrança. O pagamento original continua no histórico."
                        )
                    )
                }
                .foregroundStyle(.szSecondary)
            }
        } actions: {
            Button(L("Cancelar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Registrar estorno"), action: save)
                .keyboardShortcut(.defaultAction)
        }
    }

    private func save() {
        guard let minor = model.amount(amount, model.ledger.payments.first { $0.id == paymentID }?.currency) else {
            error = FinanceError.zeroAmount.message
            return
        }
        if model.refund(paymentID, amountMinor: minor, on: day, reason: reason) {
            dismiss()
        } else {
            error = model.takeError()
        }
    }
}

struct CancelChargeSheet: View {
    let model: FinanceModel
    let chargeID: Receivable.ID
    @Environment(\.dismiss) private var dismiss
    @State private var reason = ""
    @State private var error: String?

    var body: some View {
        FinanceSheetFrame(title: L("Cancelar cobrança"), error: error) {
            Section {
                TextField(L("Motivo"), text: $reason, prompt: Text(L("Ex.: escopo reduzido em comum acordo")))
            } footer: {
                // The form dims this text with the system colour, which measures under 4.5:1 in light mode.
                Group {
                    Text(
                        L(
                            "A cobrança sai do que há a receber e fica no histórico com o motivo. Pagamentos já registrados não mudam. Dá para reabrir depois."
                        )
                    )
                }
                .foregroundStyle(.szSecondary)
            }
        } actions: {
            Button(L("Voltar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Cancelar cobrança"), role: .destructive) {
                if model.setChargeCanceled(chargeID, reason: reason) { dismiss() } else { error = model.takeError() }
            }
        }
    }
}

// MARK: - Renegotiation

/// A new total for a contract: charges with payment stay, the open rest is redistributed.
struct RenegotiationSheet: View {
    let model: FinanceModel
    let agreementID: FinancialAgreement.ID
    @Environment(\.dismiss) private var dismiss
    @State private var total: String
    @State private var count = 1
    @State private var firstDue: Day
    @State private var reason = ""
    @State private var error: String?

    init(model: FinanceModel, agreementID: FinancialAgreement.ID) {
        self.model = model
        self.agreementID = agreementID
        let agreement = model.ledger.agreements.first { $0.id == agreementID }
        _total = State(initialValue: agreement.map { model.fieldText(minor: $0.totalMinor, $0.currency) } ?? "")
        _firstDue = State(initialValue: model.today)
    }

    private var agreement: FinancialAgreement? { model.ledger.agreements.first { $0.id == agreementID } }

    /// The proposal for the total typed, and the new open charges it leads to.
    private var outcome: Result<(Renegotiation, [PlanLine]), FinanceError>? {
        guard let agreement, let minor = Money.parse(total, currency: agreement.currency, locale: model.locale)?.minor
        else { return nil }
        switch model.renegotiationProposal(for: agreementID, newTotalMinor: minor) {
        case .failure(let failure): return .failure(failure)
        case .success(let proposal):
            guard proposal.openMinor > 0 else { return .success((proposal, [])) }
            do throws(FinanceError) {
                let plan = PaymentPlan(mode: count == 1 ? .single : .equal, count: count, firstDue: firstDue)
                return .success((proposal, try plan.lines(totalMinor: proposal.openMinor)))
            } catch {
                return .failure(error)
            }
        }
    }

    var body: some View {
        let currency = agreement?.currency
        FinanceSheetFrame(title: L("Renegociar contrato"), error: error, width: 520) {
            Section {
                TextField(L("Novo valor total"), text: $total, prompt: Text("0,00"))
                CountRow(title: L("Cobranças para o que falta"), value: $count, range: 1...120)
                DayPicker(title: L("Primeiro vencimento"), model: model, day: $firstDue)
                TextField(L("Motivo"), text: $reason, prompt: Text(L("Ex.: aditivo de escopo")))
            }
            switch outcome {
            case .success(let (proposal, lines)):
                Section {
                    LabeledContent(L("Já recebido")) {
                        AmountText(model: model, minor: proposal.receivedMinor, currency: currency)
                    }
                    ValueRow(L("Cobranças com pagamento, que ficam como estão"), "\(proposal.kept.count)")
                    ValueRow(L("Cobranças em aberto que serão substituídas"), "\(proposal.replaceable.count)")
                    LabeledContent(L("A redistribuir")) {
                        AmountText(model: model, minor: proposal.openMinor, currency: currency)
                    }
                } header: {
                    Text(L("O que muda"))
                }
                if !lines.isEmpty {
                    Section(L("Novas cobranças")) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                            LabeledContent {
                                AmountText(model: model, minor: line.amountMinor, currency: currency)
                            } label: {
                                Text("\(line.label) · \(model.text(line.dueDay))")
                            }
                        }
                    }
                }
            case .failure(let failure):
                Section { Text(failure.message).foregroundStyle(.szSecondary) }
            case nil:
                Section { Text(L("Informe o novo valor total.")).foregroundStyle(.szSecondary) }
            }
        } actions: {
            Button(L("Cancelar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Renegociar"), action: save)
                .keyboardShortcut(.defaultAction)
                .disabled((try? outcome?.get()) == nil)
        }
        .frame(minHeight: 520)
    }

    private func save() {
        guard let agreement, let (_, lines) = try? outcome?.get(),
            let minor = Money.parse(total, currency: agreement.currency, locale: model.locale)?.minor
        else { return }
        if model.renegotiate(agreementID, newTotalMinor: minor, lines: lines, reason: reason) {
            dismiss()
        } else {
            error = model.takeError()
        }
    }
}
