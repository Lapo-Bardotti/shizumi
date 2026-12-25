import Foundation
import ShizumiCore
import ShizumiLocalization
import ShizumiStore

/// Errors of the integration in words. Never a token, a URL with a token or a raw response body.
func describeGitHub(_ error: any Error) -> String {
    switch error {
    case GitHubError.connectionNotFound: L("A conexão não existe mais.")
    case GitHubError.repositoryNotFound: L("O repositório não está mais na lista.")
    case GitHubError.bindingNotFound: L("Este vínculo já foi removido.")
    case GitHubError.evidenceNotFound: L("A evidência não está mais disponível.")
    case GitHubError.proposalNotFound: L("A proposta já foi decidida.")
    case GitHubError.ruleNotFound: L("A regra não existe mais.")
    case GitHubError.notAuthorized:
        L("Nenhuma conexão ativa dá acesso a este repositório. Nada dele é lido, mostrado ou aplicado.")
    case GitHubError.excessiveScope(let scopes):
        L(
            "O token pode mais do que ler ({1}). Crie um token só de leitura e cole de novo.",
            scopes.joined(separator: ", "))
    case GitHubError.identityMismatch: L("O token é de outra conta do GitHub, não desta conexão.")
    case GitHubError.emptyIdentity: L("Informe um login ou um e-mail de commit.")
    case GitHubError.proposalOutdated:
        L("A tarefa ou a evidência mudou depois da proposta. Nada foi alterado.")
    case GitHubError.cannotUndo: L("A tarefa mudou depois da proposta aplicada. Desfazer sobrescreveria essa mudança.")
    case GitHubError.invalidRule: L("A regra cita um repositório que este projeto não lê.")
    case GitHubError.autoConclusionNotEvaluated:
        L(
            "Use antes o modo sombra. A conclusão automática só liga depois de {1} conclusões que você confirmou, sem nenhuma recusa.",
            AutoConclusionEvaluation.requiredAgreements)
    case GitHubError.noMatchingStage:
        L("O fluxo desta tarefa não tem uma coluna com esse significado. Ajuste o fluxo em Atividades.")
    case GitHubError.notAGitRepository: L("A pasta não é um repositório Git com um branch ativo. Nada foi ligado.")
    case LocalGitError.unreachable: L("A pasta do repositório não está mais acessível. Ligue-a de novo.")
    case LocalGitError.gitNotFound: L("O git não foi encontrado neste Mac. Instale as Command Line Tools.")
    case LocalGitError.failed: L("O git não conseguiu ler este repositório. Confira os branches lidos.")
    case LocalGitError.timedOut: L("O git demorou demais para ler este repositório. Nada foi alterado.")
    case GitHubAPIError.unauthorized: L("O GitHub recusou o token. Conecte de novo.")
    case GitHubAPIError.forbidden: L("O GitHub negou acesso: falta permissão ou aprovação da organização.")
    case GitHubAPIError.notFound: L("O GitHub não encontrou o que foi pedido.")
    case GitHubAPIError.rateLimited: L("Limite de leituras do GitHub atingido. Tente mais tarde.")
    case GitHubAPIError.repositoryChanged: L("O nome aponta agora para outro repositório. Nada dele foi lido.")
    case GitHubAPIError.http(let status): L("O GitHub respondeu com erro {1}. Nada foi alterado.", status)
    case GitHubAPIError.malformed: L("A resposta do GitHub não pôde ser lida. Nada foi alterado.")
    case is URLError: L("Sem conexão com o GitHub agora. Os dados guardados continuam aqui.")
    case is KeychainError: L("O Keychain deste Mac recusou guardar o token.")
    default: describe(error)
    }
}

extension IntegrationConnection.Status {
    var title: String {
        switch self {
        case .active: L("Ativa")
        case .pendingApproval: L("Aguardando aprovação")
        case .suspended: L("Suspensa")
        case .revoked: L("Revogada")
        case .needsReconnect: L("Conectar de novo")
        }
    }

    var systemImage: String {
        switch self {
        case .active: "checkmark.circle"
        case .pendingApproval: "hourglass"
        case .suspended: "pause.circle"
        case .revoked: "xmark.circle"
        case .needsReconnect: "exclamationmark.triangle"
        }
    }
}

extension InstallationGrant.Status {
    var title: String {
        switch self {
        case .active: L("Ativa")
        case .pendingApproval: L("Aguardando aprovação do administrador")
        case .suspended: L("Suspensa")
        case .revoked: L("Revogada")
        }
    }
}

extension ProjectGitHubPolicy.Mode {
    var title: String {
        switch self {
        case .off: L("Desligado")
        case .observer: L("Observador")
        case .assisted: L("Assistido")
        case .autonomous: L("Autônomo")
        }
    }

    var explanation: String {
        switch self {
        case .off: L("Nada deste projeto é lido ou processado.")
        case .observer: L("Só registra evidências. Nenhuma proposta.")
        case .assisted: L("Registra evidências e propõe mudanças de status para você aprovar.")
        case .autonomous:
            L(
                "Regras ativas aplicam sozinhas início, revisão e bloqueio. Reabrir continua proposta; concluir só com a conclusão automática ativa."
            )
        }
    }
}

extension ProjectGitHubPolicy.AutoConclusion {
    var title: String {
        switch self {
        case .off: L("Desligada")
        case .shadow: L("Modo sombra")
        case .active: L("Ativa")
        }
    }
}

extension AutoConclusionEvaluation {
    /// What the shadow mode measured so far, and what turning it on still needs.
    var summary: String {
        let required = Self.requiredAgreements
        let base =
            L(
                "Modo sombra: {1} confirmada{2} por você, {3} recusada{4}.", agreed, agreed == 1 ? "" : "s", disagreed,
                disagreed == 1 ? "" : "s")
        if allowsActivation { return base + L(" Pode ativar.") }
        if disagreed > 0 { return base + L(" Com recusa, a conclusão automática não pode ser ativada.") }
        return base + L(" Faltam {1} para poder ativar.", required - agreed)
    }
}

extension StatusProposal.Label {
    var title: String {
        switch self {
        case .done: L("Estava entregue")
        case .notDone: L("Não estava entregue")
        }
    }
}

extension AutoConclusionReport {
    /// The measures of the labelled set, the threshold it sets, and how far it is.
    var summary: String {
        guard labeled > 0 else { return L("Nenhuma conclusão rotulada ainda.") }
        func percent(_ value: Double?) -> String {
            value.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? L("sem dado")
        }
        let required = Self.requiredConclusions()
        let share = Self.maxWrongfulShare.formatted(.percent.precision(.fractionLength(0)))
        var text =
            L(
                "{1} rotulada{2}: precisão {3}, abstenção {4}, conclusão indevida {5} ({6} de {7} não entregue{8}). ",
                labeled, labeled == 1 ? "" : "s", percent(precision), percent(abstentionRate),
                percent(wrongfulCompletionRate), wrongful, notDone, notDone == 1 ? "" : "s")
        text +=
            L(
                "Limiar pelo conjunto: {1} conclusões certas sem nenhuma indevida, para conclusão indevida abaixo de {2} com 95% de confiança. ",
                required, share)
        if wrongful > 0 {
            text += L("Com conclusão indevida no conjunto, o limiar não é atingido.")
        } else if meetsThreshold {
            text += L("Atingido.")
        } else {
            text += L("Faltam {1}.", required - correct)
        }
        return text
    }
}

extension AutomationRule.Trigger {
    var title: String {
        switch self {
        case .commitReferenced: L("Commit cita a tarefa")
        case .pullRequestOpened: L("PR aberto para a tarefa")
        case .checkFailed: L("Check falhou no PR da tarefa")
        }
    }
}

extension StatusProposal.Policy {
    /// The policy responsible for a proposal, in one line.
    var summary: String {
        var parts = [L("modo {1}", mode.title)]
        switch autoConclusion {
        case .off: break
        case .shadow: parts.append(L("conclusão automática em modo sombra"))
        case .active: parts.append(L("conclusão automática ativa"))
        }
        if let rule {
            parts.append(L("regra “{1}”, versão {2}", rule.name.isEmpty ? rule.trigger.title : rule.name, rule.version))
        }
        return L("Política: ") + parts.joined(separator: "; ") + "."
    }
}

extension StatusProposal.Kind {
    var title: String {
        switch self {
        case .start: L("Começar")
        case .review: L("Mover para revisão")
        case .block: L("Marcar como bloqueada")
        case .conclude: L("Concluir")
        case .reopen: L("Reabrir")
        }
    }
}

extension StatusProposal.State {
    var title: String {
        switch self {
        case .pending: L("Pendente")
        case .applied: L("Aplicada")
        case .rejected: L("Recusada")
        case .undone: L("Desfeita")
        case .superseded: L("Substituída")
        case .canceled: L("Cancelada")
        }
    }
}

extension Evidence.Kind {
    var title: String {
        switch self {
        case .commit: L("Commit")
        case .pullRequest: L("Pull request")
        case .review: L("Revisão")
        case .checkRun: L("Check")
        case .issue: L("Issue")
        }
    }

    var systemImage: String {
        switch self {
        case .commit: "smallcircle.filled.circle"
        case .pullRequest: "arrow.triangle.pull"
        case .review: "eye"
        case .checkRun: "checkmark.seal"
        case .issue: "exclamationmark.circle"
        }
    }
}

extension Evidence.State {
    var title: String {
        switch self {
        case .none: ""
        case .open: L("aberto")
        case .draft: L("rascunho")
        case .closed: L("fechado")
        case .merged: L("integrado")
        case .success: L("passou")
        case .failure: L("falhou")
        case .pending: L("em andamento")
        case .approved: L("aprovado")
        case .changesRequested: L("pediu mudanças")
        case .commented: L("comentou")
        }
    }
}

extension Attribution {
    var title: String {
        switch self {
        case .own: L("Própria")
        case .team: L("Equipe")
        case .coauthored: L("Coautoria")
        case .review: L("Revisão ou merge")
        case .bot: L("Bot")
        case .ambiguous: L("Ambígua")
        }
    }
}

extension Attribution.Basis {
    var title: String {
        switch self {
        case .accountId: L("conta verificada")
        case .confirmedEmail: L("e-mail confirmado")
        case .coAuthorTrailer: L("linha Co-authored-by")
        case .otherAccount: L("outra conta")
        case .botAccount: L("conta de bot")
        case .reviewAction: L("ação de revisão")
        case .mergeAction: L("ação de merge")
        case .unlinkedEmail: L("e-mail sem conta ligada")
        case .corrected: L("corrigida por você")
        }
    }
}

extension Evidence {
    /// "PR #128 Login, integrado" or "Commit abc1234 Login".
    var line: String {
        let head =
            switch kind {
            case .commit: L("Commit {1}", shortSha ?? "")
            case .pullRequest, .issue: "\(kind.title) #\(number ?? 0)"
            case .review: L("Revisão do PR #{1}", number ?? 0)
            case .checkRun: L("Check {1}", title)
            }
        let state = state.title
        let body = kind == .checkRun ? head : "\(head) \(title)"
        return state.isEmpty ? body : "\(body), \(state)"
    }
}
