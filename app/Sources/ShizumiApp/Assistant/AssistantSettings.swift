import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// Where the model is, what agents may do, what the companion says, what the assistant remembers,
/// and everything agents proposed or did.
struct AssistantSettings: View {
    @Environment(AppModel.self) private var app
    @State private var config = AssistantConfig()
    @State private var key = ""
    @State private var newMemory = ""

    private var model: AssistantModel { app.assistant }

    var body: some View {
        Form {
            provider
            agents
            companion
            memory
            activity
        }
        .szPane()
        .onAppear {
            model.refresh()
            config = model.config
        }
    }

    // MARK: Provider

    private var provider: some View {
        Section {
            LabeledContent(
                L("Modo"),
                value: app.workspace.aiMode == .off
                    ? L("Desligado") : app.workspace.aiMode == .local ? L("Local") : L("Nuvem"))
            SZSelect(
                L("Servidor local"), selection: $config.localKind,
                value: config.localKind == .lmStudio ? L("LM Studio") : L("Ollama")
            ) {
                Text(L("Ollama")).tag(ProviderKind.ollama)
                Text(L("LM Studio")).tag(ProviderKind.lmStudio)
            }
            .onChange(of: config.localKind) { _, kind in config.localHost = AssistantConfig.defaultHost(for: kind) }
            SZField(L("Endereço"), text: $config.localHost)
            SZField(L("Modelo local"), text: $config.localModel, prompt: L("Nome como aparece no servidor"))
            Toggle(L("Permitir servidor em outro computador"), isOn: $config.allowsNonLoopbackHost)
            SZField(L("Modelo remoto"), text: $config.cloudModel)
            SZField(
                L("Chave do provedor remoto"), text: $key,
                prompt: model.hasRemoteKey ? L("Guardada nas Chaves") : L("Nenhuma guardada"), isSecure: true)
            Toggle(L("Permitir dados financeiros no modelo remoto"), isOn: $config.allowsFinanceInCloud)
            HStack {
                Spacer()
                if model.hasRemoteKey {
                    Button(L("Apagar chave"), role: .destructive) { model.setRemoteKey("") }
                }
                Button(L("Salvar")) {
                    model.save(config)
                    if !key.isEmpty {
                        model.setRemoteKey(key)
                        key = ""
                    }
                }
                .accessibilityIdentifier("assistant-settings-save")
            }
        } header: {
            Text(L("Modelo"))
        } footer: {
            Group {
                Text(
                    L(
                        "O modo é escolhido em Geral. No modo local nada sai deste Mac; um servidor em outro computador só é usado se você permitir. A chave fica nas Chaves do macOS, nunca no banco."
                    )
                )

            }
            .foregroundStyle(.szSecondary)
        }
    }

    // MARK: Agents

    private var agents: some View {
        Section {
            Toggle(
                L("Pausar todos os agentes"),
                isOn: Binding(get: { model.isPaused }, set: { model.setPaused($0) }))
            if model.projects.isEmpty {
                Text(L("Sem projetos. A autonomia é escolhida por projeto.")).foregroundStyle(.szSecondary)
            }
            ForEach(model.projects) { project in
                SZSelect(
                    project.name,
                    selection: Binding(
                        get: { model.autonomy[project.id] ?? .consultive },
                        set: { model.setAutonomy($0, for: project.id) }),
                    value: (model.autonomy[project.id] ?? .consultive).title
                ) {
                    ForEach(AutonomyLevel.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                // What this assisted project lets through without asking.
                if model.autonomy[project.id] == .assisted {
                    ForEach(AssistedAction.allCases, id: \.self) { action in
                        Toggle(
                            action.title,
                            isOn: Binding(
                                get: { model.actions(for: project.id).contains(action) },
                                set: { model.setAssisted(action, $0, for: project.id) })
                        )
                        .padding(.leading, Spacing.l)
                        .accessibilityIdentifier("assisted-\(action.rawValue)")
                    }
                }
            }
        } header: {
            Text(L("Agentes"))
        } footer: {
            Group {
                Text(AutonomyLevel.allCases.map { "\($0.title): \($0.summary)" }.joined(separator: " "))

            }
            .foregroundStyle(.szSecondary)
        }
    }

    // MARK: Companion

    private var companion: some View {
        let follow = Binding(get: { model.follow }, set: { model.save($0) })
        return Section {
            Toggle(L("Lembretes do acompanhante"), isOn: follow.isEnabled)
            SZSelect(L("Resumo"), selection: follow.frequency, value: model.follow.frequency.title) {
                ForEach(FollowPreferences.Frequency.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            SZStepper(
                L("Limite por dia"), value: follow.dailyCap, in: 0...20, shown: "\(model.follow.dailyCap)")
            SZStepper(
                L("Silêncio a partir de"), value: follow.quietStart, in: 0...(23 * 60), step: 30,
                shown: Self.clock(model.follow.quietStart))
            SZStepper(
                L("Silêncio até"), value: follow.quietEnd, in: 0...(23 * 60), step: 30,
                shown: Self.clock(model.follow.quietEnd))
        } header: {
            Text(L("Acompanhante"))
        } footer: {
            Group {
                Text(
                    L(
                        "Lembra só do que está registrado: prazos, bloqueios e propostas pendentes. Nada urgente passa do limite por dia."
                    )
                )

            }
            .foregroundStyle(.szSecondary)
        }
    }

    static func clock(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60, minutes % 60) }

    // MARK: Memory

    private var memory: some View {
        Section {
            ForEach(model.memory) { item in
                MemoryRow(model: model, item: item)
            }
            HStack {
                TextField(L("Lembrar"), text: $newMemory, prompt: Text(L("Uma preferência ou decisão")))
                    .onSubmit(addMemory)
                    .accessibilityIdentifier("memory-new")
                Button(L("Adicionar"), action: addMemory).disabled(
                    newMemory.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } header: {
            Text(L("Memória"))
        } footer: {
            Group {
                Text(
                    L(
                        "Só o que você escreveu, aprovou ou pediu para resumir. Entra nas instruções enquanto for válido; um resumo de conversa vale {1} dias e só entra em conversas do mesmo escopo.",
                        MemoryItem.summaryDays)
                )

            }
            .foregroundStyle(.szSecondary)
        }
    }

    private func addMemory() {
        model.remember(newMemory)
        newMemory = ""
    }

    // MARK: Proposals and history

    private var activity: some View {
        Section {
            if model.pending.isEmpty {
                Text(L("Nenhuma proposta pendente.")).foregroundStyle(.szSecondary)
            }
            ForEach(model.pending) { proposal in
                ProposalCard(model: model, proposal: proposal) { _ in }
            }
        } header: {
            Text(model.pending.isEmpty ? L("Propostas") : L("Propostas pendentes"))
        } footer: {
            Text(L("O histórico completo, com busca, filtros e decisão em lote, fica na aba Registro."))
                .foregroundStyle(.szSecondary)
        }
    }

    static func describe(_ action: String) -> String {
        switch action {
        case "proposal.created": L("Proposta criada")
        case "proposal.applied": L("Proposta aplicada")
        case "proposal.applied.edited": L("Proposta aplicada com edição")
        case "proposal.applied.automatic": L("Aplicada automaticamente")
        case "proposal.rejected": L("Proposta rejeitada")
        case "proposal.refused": L("Pedido inválido recusado; nada mudou")
        case "proposal.undone": L("Mudança automática desfeita")
        case let other where other.hasPrefix("assistant.assisted."): L("Ações assistidas alteradas")
        default: action
        }
    }
}

private struct MemoryRow: View {
    let model: AssistantModel
    let item: MemoryItem
    @State private var text = ""

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                TextField(item.kind.title, text: $text, axis: item.kind == .summary ? .vertical : .horizontal)
                    .onSubmit {
                        var edited = item
                        edited.text = text
                        model.update(edited)
                    }
                // Where a summary came from and until when it is used.
                if item.kind == .summary {
                    Text(origin).font(.szMeta).foregroundStyle(.szSecondary)
                }
            }
            Button {
                model.forget(item.id)
            } label: {
                Label(L("Esquecer"), systemImage: "trash")
            }
            .buttonStyle(SZIconButtonStyle())
        }
        .onAppear { text = item.text }
    }

    private var origin: String {
        let source = item.conversationId.map { L("Resumo de {1}", model.title(of: $0)) } ?? L("Resumo")
        guard let until = item.validUntil else { return source }
        let day = until.date(in: model.calendar).formatted(.dateTime.day().month(.abbreviated))
            .replacingOccurrences(of: ".", with: "")
        return L("{1} · usado até {2}, só em conversas do mesmo escopo", source, day)
    }
}

extension FollowPreferences.Frequency {
    var title: String {
        switch self {
        case .daily: L("Diário")
        case .weekly: L("Semanal")
        }
    }
}
