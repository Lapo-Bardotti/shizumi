import Foundation
import ShizumiCore
import ShizumiLocalization

extension FinanceDashboard.Indicator {
    var title: String {
        switch self {
        case .received: L("Recebido")
        case .receivable: L("A receber")
        case .mrr: "MRR"
        case .netWorth: L("Patrimônio")
        case .contracted: L("Contratado")
        case .recurringIncome: L("Renda recorrente")
        case .recurringReceived: L("Recorrente recebida")
        case .forecast: L("Previsão")
        }
    }

    /// One sentence saying what the number is and what it is not.
    var definition: String {
        switch self {
        case .received: L("Dinheiro que entrou no período, pela data em que entrou, menos estornos.")
        case .receivable:
            L("Saldo de todas as cobranças em aberto, vencidas e a vencer, em qualquer data: ")
                + L("não segue o período escolhido. Não é dinheiro recebido.")
        case .mrr:
            L("Valor mensal contratado dos serviços recorrentes ativos hoje. Não é pagamento recebido nem garantia.")
        case .netWorth: L("Ativos menos dívidas na última posição informada. Não é a soma das receitas.")
        case .contracted: L("Valor em vigor dos contratos ativos. Não é caixa nem patrimônio.")
        case .recurringIncome: L("MRR mais salários e outras fontes recorrentes incluídas. Não diz que foi recebido.")
        case .recurringReceived:
            L("Pagamentos de serviços recorrentes no período, pela data real. Pode diferir do MRR.")
        case .forecast:
            L("Cobranças a vencer e recorrências previstas até o fim do mês que vem. Não é promessa de caixa.")
        }
    }
}

extension RevenueNature {
    var title: String {
        switch self {
        case .salary: L("Salário")
        case .recurringService: L("Serviço recorrente")
        case .oneOffService: L("Serviço pontual")
        case .fixedPriceProject: L("Projeto de valor fechado")
        case .other: L("Outra receita")
        }
    }
}

extension ReceivableStatus {
    /// The state in words. Late and partly received are said together when both are true.
    var title: String {
        let base =
            switch phase {
            case .scheduled: L("A vencer")
            case .dueToday: L("Vence hoje")
            case .overdue: L("Atrasada")
            case .received: L("Recebida")
            case .canceled: L("Cancelada")
            }
        return isPartial ? L("{1}, parcialmente recebida", base) : base
    }
}

extension RecurrenceRule.Status {
    var title: String {
        switch self {
        case .scheduled: L("Agendada")
        case .active: L("Ativa")
        case .paused: L("Pausada")
        case .ended: L("Encerrada")
        }
    }
}

extension FinanceError {
    /// What happened and what to do, without blame.
    var message: String {
        switch self {
        case .emptyName: L("Dê um nome antes de salvar.")
        case .negativeAmount: L("O valor não pode ser negativo.")
        case .zeroAmount: L("Informe um valor maior que zero.")
        case .invalidPercent: L("A entrada em percentual vai de 0 a 100.")
        case .invalidCount: L("Informe ao menos uma parcela.")
        case .installmentTooSmall: L("O saldo é pequeno demais para esse número de parcelas.")
        case .emptyPlan: L("Adicione ao menos uma cobrança.")
        case .planDoesNotMatchTotal(let rest):
            rest > 0
                ? L("Ainda falta distribuir parte do total entre as cobranças.")
                : L("As cobranças passam do total. Ajuste os valores para fechar a conta.")
        case .currencyMismatch: L("A moeda do pagamento é diferente da moeda da cobrança.")
        case .sourceNotFound: L("A fonte não existe mais.")
        case .agreementNotFound: L("O contrato não existe mais.")
        case .receivableNotFound: L("A cobrança não existe mais.")
        case .paymentNotFound: L("O pagamento não existe mais.")
        case .recurrenceNotFound: L("A recorrência não existe mais.")
        case .itemNotFound: L("O item não existe mais.")
        case .receivableCanceled: L("Esta cobrança está cancelada. Reabra antes de registrar pagamento.")
        case .allocationExceedsBalance: L("O valor passa do saldo em aberto da cobrança.")
        case .allocationExceedsPayment: L("O valor passa do que resta do pagamento.")
        case .exceedsBalance:
            L("O pagamento é maior que o saldo. Corrija o valor ou guarde a diferença como crédito não alocado.")
        case .totalBelowReceived:
            L("O novo total fica abaixo do que já foi recebido. Registre um estorno ou ajuste antes de reduzir.")
        case .totalBelowPaidCharges:
            L("O novo total fica abaixo das cobranças que já têm pagamento. Ajuste essas cobranças antes.")
        case .refundExceedsPayment: L("O estorno passa do valor que resta do pagamento.")
        case .amountBelowAllocated: L("Já há pagamento ligado a este registro. Estorne ou ajuste antes.")
        case .versionConflict: L("Este registro mudou depois da ação. Nada foi sobrescrito; confira e repita.")
        case .invalidInterval: L("Confira as datas e a frequência.")
        case .moduleDisabled: L("O Financeiro está desativado. Reative em Configurações para alterar.")
        case .attachmentUnreadable: L("Não foi possível ler o arquivo.")
        case .invalidRate: L("Informe uma taxa maior que zero entre moedas diferentes.")
        case .chargeIsGenerated: L("Cobrança criada por uma recorrência não é apagada. Cancele a cobrança.")
        case .missingRateOrigin: L("Informe a origem da taxa, por exemplo Banco Central, PTAX venda.")
        }
    }
}
