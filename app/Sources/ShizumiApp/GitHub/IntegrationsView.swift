import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import ShizumiStore
import SwiftUI

/// Integrations hub: connect accounts, see what each can read, choose what is read, and
/// reach each project's settings. Local mode only: this Mac holds the token and reads GitHub itself.
struct IntegrationsView: View {
    @Bindable var model: GitHubModel
    @State private var token = ""
    @State private var configuring: ConfiguredProject?

    var body: some View {
        Form {
            connect
            if model.snapshot.connections.isEmpty {
                Section {
                    Text(
                        L(
                            "Nenhuma conta conectada. Evidências do GitHub aparecem nas tarefas depois de conectar e escolher os repositórios."
                        )
                    )
                    .foregroundStyle(.szSecondary)
                }
            }
            ForEach(model.snapshot.connections) { connection in
                ConnectionSection(model: model, connection: connection)
            }
            if !model.snapshot.connections.isEmpty {
                IdentitiesSection(model: model)
                projects
                PendingSection(model: model, proposals: model.snapshot.pendingProposals())
            }
            ConnectedModeSection(model: model)
        }
        .szPane()
        .sheet(item: $configuring) { project in
            ProjectIntegrationsSheet(model: model, projectID: project.id)
        }
        .szDialog(L("Não foi possível concluir"), isPresented: .constant(model.errorMessage != nil)) {
            SZChoice("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var connect: some View {
        Section {
            if let device = model.device {
                LabeledContent(L("Código para digitar no GitHub")) {
                    Text(device.code.userCode)
                        .font(.szMetric)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("device-code")
                }
                HStack {
                    Link(L("Abrir github.com/login/device"), destination: device.code.verificationURL)
                    Spacer()
                    ProgressView().controlSize(.small).accessibilityLabel(L("Aguardando a autorização"))
                    Button(L("Cancelar")) { model.cancelDeviceFlow() }
                        .accessibilityIdentifier("device-cancel")
                }
            } else {
                SZField(L("Token de acesso"), text: $token, prompt: "github_pat_…", isSecure: true)
                    .accessibilityIdentifier("github-token")
                HStack {
                    Spacer()
                    Button(L("Conectar com token")) {
                        let pasted = token
                        token = ""
                        Task { await model.connect(pastedToken: pasted) }
                    }
                    .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("github-connect-token")
                }
                SZField(L("Client ID do seu GitHub App"), text: $model.clientID, prompt: L("Opcional"))
                    .accessibilityIdentifier("github-client-id")
                HStack {
                    Spacer()
                    Button(L("Entrar pelo navegador")) { Task { await model.startDeviceFlow() } }
                        .disabled(model.clientID.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("github-device-start")
                }
            }
            if let notice = model.notice {
                InlineNotice(notice, systemImage: "info.circle", actionTitle: L("Entendi")) { model.notice = nil }
            }
        } header: {
            Text(L("Conectar conta do GitHub"))
        } footer: {
            Group {
                Text(
                    L(
                        "Somente leitura: o app nunca escreve no GitHub. Crie um token refinado só com leitura de Metadata, Contents, Pull requests, Issues e Checks. Um token clássico que pode escrever é recusado; o GitHub não informa as permissões de um token refinado, então confira-as ao criá-lo. O token fica no Keychain deste Mac e nunca no banco de dados."
                    )
                )

            }
            .foregroundStyle(.szSecondary)
        }
    }

    private var projects: some View {
        Section {
            if model.projects.isEmpty {
                Text(L("Crie um projeto em Atividades para ligar repositórios a ele.")).foregroundStyle(.szSecondary)
            }
            ForEach(model.projects) { project in
                LabeledContent {
                    HStack {
                        Text(model.policy(of: project.id).mode.title).foregroundStyle(.szSecondary)
                        Button(L("Configurar…")) { configuring = ConfiguredProject(id: project.id) }
                            .accessibilityIdentifier("configure-project-\(project.name)")
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(project.name)
                        let count = model.bindings(of: project.id).count
                        Text(
                            count == 0
                                ? L("Nenhum repositório")
                                : count == 1 ? L("1 repositório") : L("{1} repositórios", count)
                        )
                        .font(.szMeta)
                        .foregroundStyle(.szSecondary)
                    }
                }
            }
        } header: {
            Text(L("Projetos"))
        }
    }
}

/// The connected mode: the portal's service receives GitHub's webhooks while this Mac is off,
/// and this Mac pulls what it saw. Off by default.
private struct ConnectedModeSection: View {
    let model: GitHubModel
    @Environment(\.openURL) private var openURL

    var body: some View {
        Section {
            Toggle(
                L("Receber eventos pelo serviço do portal"),
                isOn: Binding(
                    get: { model.isConnectedMode },
                    set: { on in Task { await model.setConnectedMode(on) } })
            )
            .disabled(!model.isConnectedMode && !model.isServiceAvailable)
            .accessibilityIdentifier("github-connected-mode")
            if let status = model.connectedStatus {
                Text(status)
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
                    .accessibilityIdentifier("github-connected-status")
            }
            if model.isConnectedMode {
                HStack {
                    Spacer()
                    Button(L("Autorizar no navegador…")) {
                        Task { if let url = await model.authorizationURL() { openURL(url) } }
                    }
                    .accessibilityIdentifier("github-connected-authorize")
                    Button(L("Buscar agora")) { Task { await model.syncConnected() } }
                        .accessibilityIdentifier("github-connected-sync")
                }
            }
        } header: {
            Text(L("Modo conectado"))
        } footer: {
            Group {
                Text(
                    model.isServiceAvailable
                        ? L(
                            "O serviço do portal recebe os webhooks de uma GitHub App registrada por você e guarda só os repositórios ligados a projetos aqui. Este Mac busca o que chegou ao abrir ou voltar à frente e decide sozinho vínculos e propostas. Ainda não há GitHub App registrada para este projeto: sem ela, nada chega ao serviço."
                        )
                        : L(
                            "Precisa do endereço e da chave do portal, em Clientes. Sem isso, só o modo local funciona."
                        )
                )
            }
            .foregroundStyle(.szSecondary)
        }
    }
}

/// A project chosen for its integration sheet.
private struct ConfiguredProject: Identifiable {
    let id: Project.ID
}

/// One account: its state, what GitHub lets it reach, and which of those repositories are read.
private struct ConnectionSection: View {
    let model: GitHubModel
    let connection: IntegrationConnection
    @State private var nickname = ""
    @State private var isConfirmingDisconnect = false

    var body: some View {
        Section {
            SZField(L("Apelido"), text: $nickname)
                .onSubmit { model.rename(connection.id, to: nickname) }
                .accessibilityIdentifier("connection-nickname-\(connection.login)")
            LabeledContent(L("Estado")) {
                Warning(
                    connection.status.title, systemImage: connection.status.systemImage,
                    isAlert: connection.status != .active)
            }
            LabeledContent(L("Última leitura")) {
                Text(
                    connection.lastSyncAt.map { $0.formatted(date: .abbreviated, time: .shortened) }
                        ?? L("Ainda não lido")
                )
            }
            if let error = connection.lastError {
                Warning(error)
            }
            ForEach(model.grants(of: connection.id)) { grant in
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        "\(grant.ownerLogin), \(grant.ownerType == .organization ? L("organização") : L("conta pessoal"))"
                    )
                    Text(grant.status.title).font(.szMeta).foregroundStyle(.szSecondary)
                    if !grant.writePermissions.isEmpty {
                        Warning(
                            L(
                                "Pode escrever em {1}. Esta integração só lê.",
                                grant.writePermissions.joined(separator: ", "))
                        )
                        .font(.szMeta)
                    }
                }
            }
            let repositories = model.repositories(of: connection.id)
            if repositories.isEmpty {
                Text(L("Nenhum repositório autorizado para esta conta.")).foregroundStyle(.szSecondary)
            }
            ForEach(repositories) { repository in
                Toggle(isOn: Binding(get: { repository.isMonitored }, set: { model.setMonitored(repository.id, $0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(repository.fullName)
                        Text(repositoryCaption(repository)).font(.szMeta).foregroundStyle(.szSecondary)
                    }
                }
                .accessibilityIdentifier("monitor-\(repository.fullName)")
            }
            HStack {
                Button(L("Ler agora")) { Task { await model.sync(connection.id) } }
                    .disabled(model.syncing.contains(connection.id) || connection.status != .active)
                    .accessibilityIdentifier("sync-\(connection.login)")
                if model.syncing.contains(connection.id) {
                    ProgressView().controlSize(.small).accessibilityLabel(L("Lendo o GitHub"))
                }
                Spacer()
                Button(L("Desconectar…"), role: .destructive) { isConfirmingDisconnect = true }
                    .accessibilityIdentifier("disconnect-\(connection.login)")
            }
        } header: {
            Text(L("Conta {1}", connection.login))
        }
        .onAppear { nickname = connection.nickname }
        .szDialog(L("Desconectar {1}?", connection.login), isPresented: $isConfirmingDisconnect) {
            SZChoice(L("Cancelar"), role: .cancel)
            SZChoice(L("Desconectar"), role: .destructive) { model.disconnect(connection.id) }
        } message: {
            let impact = model.disconnectImpact(connection.id)
            Text(
                L(
                    "{1} repositórios deixam de ser lidos e {2} projetos perdem acesso a eles. Outras contas não mudam, e nada é desinstalado no GitHub. O token sai do Keychain deste Mac.",
                    impact.repositories, impact.projects)
            )
        }
    }

    private func repositoryCaption(_ repository: ExternalRepository) -> String {
        var parts = [
            repository.isPrivate ? L("privado") : L("público"), L("branch padrão {1}", repository.defaultBranch),
        ]
        if let error = repository.lastError { parts.append(error) }
        return parts.joined(separator: " · ")
    }
}

/// The ways the person appears in Git history.
private struct IdentitiesSection: View {
    let model: GitHubModel
    @State private var login = ""
    @State private var email = ""

    var body: some View {
        Section {
            ForEach(model.snapshot.identities) { identity in
                LabeledContent {
                    Button {
                        model.removeIdentity(identity.id)
                    } label: {
                        Label(L("Remover identidade"), systemImage: "xmark.circle")
                    }
                    .buttonStyle(SZIconButtonStyle())
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(identity.login ?? identity.emailAlias ?? "")
                        Text(identity.verification == .account ? L("conta conectada") : L("confirmada por você"))
                            .font(.szMeta)
                            .foregroundStyle(.szSecondary)
                    }
                }
            }
            SZField(L("Login do GitHub"), text: $login, prompt: L("Outra conta sua"))
                .accessibilityIdentifier("identity-login")
            SZField(L("E-mail de commit"), text: $email, prompt: L("Inclusive o noreply"))
                .accessibilityIdentifier("identity-email")
            HStack {
                Spacer()
                Button(L("Adicionar identidade")) {
                    model.addIdentity(login: login, email: email, project: nil)
                    (login, email) = ("", "")
                }
                .disabled(
                    login.trimmingCharacters(in: .whitespaces).isEmpty
                        && email.trimmingCharacters(in: .whitespaces).isEmpty
                )
                .accessibilityIdentifier("identity-add")
            }
        } header: {
            Text(L("Suas identidades no Git"))
        } footer: {
            Group {
                Text(
                    L(
                        "Só o que é seu por conta verificada ou e-mail confirmado conta como trabalho próprio. O resto é equipe, revisão, bot ou ambíguo."
                    )
                )

            }
            .foregroundStyle(.szSecondary)
        }
    }
}

/// Proposals waiting for the person, with what they rest on and what is still missing.
struct PendingSection: View {
    let model: GitHubModel
    let proposals: [StatusProposal]

    var body: some View {
        Section {
            if proposals.isEmpty {
                Text(L("Nenhuma proposta pendente.")).foregroundStyle(.szSecondary)
            }
            ForEach(proposals) { proposal in
                ProposalRow(model: model, proposal: proposal, showsTask: true)
            }
        } header: {
            Text(L("Propostas pendentes"))
        }
    }
}

struct ProposalRow: View {
    let model: GitHubModel
    let proposal: StatusProposal
    let showsTask: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack(alignment: .firstTextBaseline) {
                Text(proposal.kind.title).font(.szBody.weight(.semibold))
                if showsTask, let task = model.task(proposal.taskId) {
                    Text(verbatim: "#\(task.number) \(task.title)").lineLimit(1).foregroundStyle(.szSecondary)
                }
                Spacer()
                if proposal.state == .pending {
                    Button(L("Recusar")) { model.reject(proposal.id) }
                        .accessibilityIdentifier("reject-\(proposal.id)")
                    Button(L("Aplicar")) { model.apply(proposal.id) }
                        .accessibilityIdentifier("apply-\(proposal.id)")
                } else if proposal.state == .applied {
                    Button(L("Desfazer")) { model.undo(proposal.id) }
                        .accessibilityIdentifier("undo-\(proposal.id)")
                }
            }
            Text(proposal.reason).font(.szMeta)
            if let policy = proposal.policy {
                Text(policy.summary).font(.szMeta).foregroundStyle(.szSecondary)
            }
            if proposal.wouldAutoConclude {
                Text(
                    proposal.state == .applied && proposal.decidedBy == .automation
                        ? L("Concluída pela conclusão automática. Desfazer conta como recusa.")
                        : L("No modo sombra: a conclusão automática concluiria esta tarefa.")
                )
                .font(.szMeta).foregroundStyle(.szSecondary)
            }
            ForEach(proposal.missing, id: \.self) { gap in
                Warning(gap).font(.szMeta)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
    }
}

/// A warning in words. Orange stays on the icon: orange text on white measures about 2.2:1.
struct Warning: View {
    let text: String
    let systemImage: String
    let isAlert: Bool

    init(_ text: String, systemImage: String = "exclamationmark.triangle", isAlert: Bool = true) {
        self.text = text
        self.systemImage = systemImage
        self.isAlert = isAlert
    }

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(isAlert ? AnyShapeStyle(.orange) : AnyShapeStyle(Color.szSecondary))
        }
    }
}
