import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// Project > Finance: contracted, received, balance, next charges and receipts, all read from
/// the project's contracts. The project keeps no copy of any amount.
struct ProjectFinanceSection: View {
    let model: FinanceModel
    let projectID: Project.ID
    /// Opens Finance destination filtered to this project.
    let openInFinance: () -> Void
    @State private var preview: URL?

    var body: some View {
        let finance = model.projectFinance(for: projectID)
        Form {
            if finance.isPaused {
                Section {
                    Text(
                        L("Financeiro pausado. Os contratos seguem ligados; novas cobranças e alertas estão suspensos.")
                    )
                    .foregroundStyle(.szSecondary)
                }
            }
            Section(L("Resumo")) {
                LabeledContent(L("Contratado")) { amount(finance.contracted) }
                LabeledContent(L("Recebido")) { amount(finance.received) }
                LabeledContent(L("Saldo a receber")) { amount(finance.balance) }
            }
            contracts
            Section(L("Próximos vencimentos")) {
                if finance.upcoming.isEmpty {
                    Text(L("Nenhuma cobrança em aberto.")).foregroundStyle(.szSecondary)
                }
                ForEach(finance.upcoming.prefix(6)) { row in
                    LabeledContent {
                        AmountText(model: model, minor: row.balanceMinor, currency: row.receivable.currency)
                    } label: {
                        Text(row.receivable.label)
                        Text(L("vence {1} · {2}", model.text(row.receivable.dueDay), row.status.title))
                            .foregroundStyle(.szSecondary)
                    }
                    .accessibilityIdentifier("project-charge-\(row.receivable.label)")
                }
                Button(L("Abrir no Financeiro"), action: openInFinance)
                    .accessibilityIdentifier("project-open-finance")
            }
            Section(L("Comprovantes")) {
                if finance.attachments.isEmpty {
                    Text(L("Nenhum comprovante.")).foregroundStyle(.szSecondary)
                }
                ForEach(finance.attachments) { file in
                    Button {
                        preview = model.attachmentURL(of: file)
                    } label: {
                        Label(file.fileName, systemImage: "doc")
                    }
                    .buttonStyle(.link)
                    .help(L("Ver com Quick Look"))
                }
            }
        }
        .szForm()
        .quickLookPreview($preview)
    }

    private var contracts: some View {
        Section {
            ForEach(model.agreements(of: projectID)) { agreement in
                LabeledContent {
                    HStack {
                        AmountText(model: model, minor: agreement.totalMinor, currency: agreement.currency)
                        Button {
                            model.link(agreement.id, to: nil)
                        } label: {
                            Label(L("Desligar {1} do projeto", agreement.title), systemImage: "link.badge.minus")
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help(L("Desligar do projeto. O contrato continua no Financeiro."))
                    }
                } label: {
                    Text(agreement.title)
                    Text(model.ledger.sources.first { $0.id == agreement.sourceId }?.name ?? "")
                        .foregroundStyle(.szSecondary)
                }
                .accessibilityIdentifier("project-agreement-\(agreement.title)")
            }
            HStack {
                Button(L("Novo contrato…")) { model.beginAgreement(projectID: projectID) }
                    .accessibilityIdentifier("project-new-agreement")
                if !model.unlinkedAgreements.isEmpty {
                    Menu(L("Ligar contrato existente")) {
                        ForEach(model.unlinkedAgreements) { agreement in
                            Button(agreement.title) { model.link(agreement.id, to: projectID) }
                        }
                    }
                    .fixedSize()
                    .accessibilityIdentifier("project-link-agreement")
                }
            }
            .disabled(!model.isModuleActive)
        } header: {
            Text(L("Contratos"))
        } footer: {
            Group {
                Text(
                    L(
                        "Os valores vêm do contrato. Mudar o contrato ou as cobranças muda esta tela e o Financeiro juntos."
                    )
                )
            }
            .foregroundStyle(.szSecondary)
        }
    }

    private func amount(_ aggregate: Aggregate) -> some View {
        Text(model.display(aggregate)).monospacedDigit().foregroundStyle(.primary).hiddenValueLabel(model)
    }
}
