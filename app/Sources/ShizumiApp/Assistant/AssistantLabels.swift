import Foundation
import ShizumiCore
import ShizumiLocalization

extension AgentRole {
    var title: String {
        switch self {
        case .assistant: L("Assistente")
        case .planner: L("Planejador")
        case .organizer: L("Organizador")
        case .companion: L("Acompanhante")
        case .finance: L("Assistente financeiro")
        }
    }
}

extension SourceKind {
    var title: String {
        switch self {
        case .tasks: L("Tarefas")
        case .schedule: L("Cronograma")
        case .documents: L("Documentos")
        case .inbox: L("Caixa de entrada")
        }
    }
}

extension AutonomyLevel {
    var title: String {
        switch self {
        case .off: L("Só manual")
        case .consultive: L("Consultivo")
        case .assisted: L("Assistido")
        }
    }

    var summary: String {
        switch self {
        case .off: L("Nada do projeto chega a um modelo.")
        case .consultive: L("Responde e propõe; nada muda sem você aplicar.")
        case .assisted:
            L(
                "Também aplica sozinho o que você liberar no projeto (tags, iniciar ou voltar tarefas), com histórico e desfazer; concluir e cancelar ficam com você."
            )
        }
    }
}

extension AssistedAction {
    var title: String {
        switch self {
        case .tags: L("Aplicar tags")
        case .progress: L("Iniciar ou voltar tarefas")
        }
    }
}

extension ChatMessage.Status {
    /// Said next to an answer that did not end normally. Nil for one that did.
    var note: String? {
        switch self {
        case .complete: nil
        case .streaming: L("Escrevendo…")
        case .canceled: L("Interrompida")
        case .failed: L("Falhou")
        }
    }
}

extension MemoryItem.Kind {
    var title: String {
        switch self {
        case .preference: L("Preferência")
        case .decision: L("Decisão")
        case .summary: L("Resumo")
        }
    }
}

extension AssistantModel {
    /// Two civil days in words, as the schedule writes them.
    func span(_ span: PlannedSpan) -> String {
        func day(_ value: Day) -> String {
            value.date(in: calendar).formatted(.dateTime.day().month(.abbreviated)).replacingOccurrences(
                of: ".", with: "")
        }
        return span.start == span.end ? day(span.start) : L("{1} a {2}", day(span.start), day(span.end))
    }

    /// The proposal as a title and the lines of its diff, in words. The payload itself is what gets applied.
    func describe(_ payload: ProposalPayload) -> (title: String, lines: [String]) {
        func task(_ id: TaskItem.ID) -> String {
            (try? database.taskDetail(id)?.task).map { "#\($0.number) \($0.title)" } ?? L("tarefa removida")
        }
        func day(_ value: Day) -> String {
            value.date(in: calendar).formatted(.dateTime.day().month(.abbreviated)).replacingOccurrences(
                of: ".", with: "")
        }
        func project(_ id: Project.ID?) -> String? { id.flatMap { id in projects.first { $0.id == id }?.name } }
        switch payload {
        case .task(let new):
            var lines = [L("Título: {1}", new.title)]
            if let name = project(new.projectId) { lines.append(L("Projeto: {1}", name)) }
            if let due = new.dueDate { lines.append(L("Prazo: {1}", day(due))) }
            if let minutes = new.estimateMinutes { lines.append(L("Estimativa: {1} min", minutes)) }
            if !new.details.isEmpty { lines.append(new.details) }
            return (L("Criar tarefa"), lines)
        case .statusChange(let change):
            var lines = [L("{1} passa para {2}", task(change.taskId), change.status.title.lowercased())]
            lines += change.criteria.sorted { $0.key < $1.key }.map {
                L("Critério {1}: {2}", $0.key, $0.value.rawValue)
            }
            return (L("Mudar situação"), lines)
        case .tags(let tags):
            return (
                L("Tags"),
                ["\(task(tags.taskId)): \(tags.tags.isEmpty ? L("sem tags") : tags.tags.joined(separator: ", "))"]
            )
        case .plan(let plan):
            var lines = [L("Objetivo: {1}", plan.goal)]
            lines += plan.questions.map { L("Pergunta: {1}", $0) }
            lines += (plan.assumptions ?? []).map { L("Premissa: {1}", $0) }
            for (index, step) in plan.steps.enumerated() {
                var effort = step.estimateMinutes.map { L(", {1} min", $0) } ?? L(", sem estimativa")
                if let low = step.estimateLowMinutes, let high = step.estimateHighMinutes {
                    effort += L(" (de {1} a {2} min)", low, high)
                }
                lines.append("\(index + 1). \(step.title)\(effort)")
                lines += (step.criteria ?? []).map { L("   Aceite: {1}", $0) }
            }
            return (L("Plano"), lines)
        case .risk(let risk):
            var lines = [L("{1} em {2}", risk.title, project(risk.projectId) ?? L("projeto removido"))]
            if let p = risk.probability, let i = risk.impact { lines.append(L("Probabilidade {1}, impacto {2}", p, i)) }
            if !risk.responsePlan.isEmpty { lines.append(L("Resposta: {1}", risk.responsePlan)) }
            return (L("Registrar risco"), lines)
        case .triage(let triage):
            guard !triage.discards else { return (L("Triagem"), [L("Descartar o item capturado")]) }
            var lines = [L("Virar tarefa: {1}", triage.task.title)]
            if let name = project(triage.task.projectId) { lines.append(L("Projeto: {1}", name)) }
            if let kind = triage.task.kind { lines.append(L("Categoria: {1}", kind.title)) }
            if let minutes = triage.task.estimateMinutes { lines.append(L("Estimativa: {1} min", minutes)) }
            if let step = triage.task.nextStep, !step.isEmpty { lines.append(L("Próximo passo: {1}", step)) }
            return (L("Triagem"), lines)
        case .replan(let replan):
            // Before and after side by side; once applied, the current dates are the "after".
            return (
                L("Novas datas"),
                replan.moves.map { move in
                    let current = (try? database.taskDetail(move.taskId)?.task.plannedDays) ?? nil
                    let before = current.map { span($0) } ?? L("sem data")
                    let after = span(PlannedSpan(start: move.start, end: move.end))
                    return current == PlannedSpan(start: move.start, end: move.end)
                        ? "\(task(move.taskId)): \(after)"
                        : L("{1}: {2} (antes: {3})", task(move.taskId), after, before)
                }
            )
        case .memory(let memory):
            return (L("Lembrar"), ["\(memory.kind.title): \(memory.text)"])
        case .payment(let payment):
            let ledger = try? database.finance(for: workspaceID)
            let charge = ledger?.receivables.first { $0.id == payment.receivableId }
            let currency = charge?.currency ?? .brl
            var lines = [
                L("Cobrança: {1}", charge.map { L("{1}, vence {2}", $0.label, day($0.dueDay)) } ?? L("removida")),
                L("Valor: {1}", money(payment.amountMinor, currency)), L("Recebido em {1}", day(payment.receivedDay)),
            ]
            if let source = charge.flatMap({ ledger?.source($0.sourceId) }) {
                lines.insert(L("Fonte: {1}", source.name), at: 1)
            }
            if let method = payment.method { lines.append(L("Forma: {1}", method.title)) }
            if !payment.note.isEmpty { lines.append(payment.note) }
            return (L("Registrar recebimento"), lines)
        case .agreementChange(let change):
            let agreement = (try? database.finance(for: workspaceID))?.agreements.first { $0.id == change.agreementId }
            let currency = agreement?.currency ?? .brl
            var lines = [
                L("Contrato: {1}", agreement?.title ?? L("removido")),
                L(
                    "Total: {1} para {2}", agreement.map { money($0.totalMinor, currency) } ?? "?",
                    money(change.newTotalMinor, currency)),
            ]
            // The new charges are laid out from the records as they are now, the same way applying will.
            if let split = try? database.renegotiation(
                of: change.agreementId, newTotalMinor: change.newTotalMinor, in: workspaceID)
            {
                if !split.kept.isEmpty { lines.append(L("Ficam como estão: {1} com pagamento", split.kept.count)) }
                let new = split.openMinor > 0 ? (try? change.plan.lines(totalMinor: split.openMinor)) : []
                if let new {
                    lines += new.map {
                        L("{1}: {2}, vence {3}", $0.label, money($0.amountMinor, currency), day($0.dueDay))
                    }
                } else {
                    lines.append(L("O plano não fecha com o saldo em aberto de agora."))
                }
            }
            return (L("Renegociar contrato"), lines)
        }
    }

    /// The same mark Finance uses while its privacy mode is on.
    static let hiddenAmount = AmountMask.mask

    private func money(_ minor: Int, _ currency: Currency) -> String {
        hidesAmounts() ? Self.hiddenAmount : Money(minor: minor, currency: currency).formatted(locale: .current)
    }
}
