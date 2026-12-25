import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// Settings > Portal: the connection to the portal, the state of every access,
/// suspend and revoke, with the Clients module on or off. Sending from here carries access changes only,
/// never content.
struct PortalAccessSettings: View {
    let model: ClientsModel
    @State private var revoking: PortalMembership?
    @State private var logClient: ClientOrganization.ID?

    var body: some View {
        Form {
            PortalConnectionSection(model: model)
            let clients = model.clients.filter { !model.memberships(of: $0.id).isEmpty }
            if clients.isEmpty {
                Text(L("Ninguém tem acesso ao portal.")).foregroundStyle(.szSecondary)
            }
            ForEach(clients) { client in
                Section(client.name) {
                    ForEach(model.memberships(of: client.id)) { person in row(person) }
                }
            }
            Section {
                LabeledContent(L("Mudanças de acesso na fila")) {
                    Text("\(model.pendingAccessOperations.count)").foregroundStyle(.szSecondary)
                }
                HStack {
                    Button(model.isDelivering ? L("Enviando…") : L("Enviar mudanças de acesso")) {
                        Task { await model.deliver(securityOnly: true) }
                    }
                    .disabled(model.isDelivering || model.pendingAccessOperations.isEmpty)
                    .accessibilityIdentifier("settings-access-deliver")
                    Button(model.isRefreshingServer ? L("Consultando…") : L("Consultar o portal")) {
                        Task { await model.refreshServerState() }
                    }
                    .disabled(model.isRefreshingServer)
                    .help(L("Pergunta ao portal a data de aceite e o último acesso de cada pessoa"))
                    .accessibilityIdentifier("settings-access-refresh")
                    Button(L("Reconciliar servidor")) { Task { await model.reconcile() } }
                        .help(L("Depois de restaurar o servidor: põe na fila de novo o que ele deve ter"))
                        .accessibilityIdentifier("portal-reconcile")
                }
                if let notice = model.notice {
                    InlineNotice(notice, systemImage: "info.circle", actionTitle: L("Entendi")) { model.notice = nil }
                        .accessibilityIdentifier("settings-access-notice")
                }
            } header: {
                Text(L("Envio"))
            } footer: {
                Text(
                    L(
                        "Funciona com o módulo Clientes ligado ou desligado. Daqui só saem suspensões, reativações e revogações; publicações ficam na fila. Revogado só vale no portal depois que ele confirma. Reconciliar serve depois de restaurar o servidor."
                    )
                )
                .foregroundStyle(.szSecondary)
            }
            if !model.clients.isEmpty {
                Section {
                    SZSelect(L("Cliente"), selection: $logClient, value: logClientName) {
                        Text(L("Escolha")).tag(ClientOrganization.ID?.none)
                        ForEach(model.clients) { Text($0.name).tag(ClientOrganization.ID?.some($0.id)) }
                    }
                    .accessibilityIdentifier("log-client")
                }
                if let client = model.clients.first(where: { $0.id == logClient }) {
                    AccessLogSection(model: model, client: client)
                }
            }
        }
        .onChange(of: logClient) { model.resetAccessLog() }
        .szPane()
        .szDialog(
            L("Revogar o acesso?"),
            isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } })
        ) {
            // Read while the dialog is open: closing it clears the choice before the action runs.
            let person = revoking
            SZChoice(L("Cancelar"), role: .cancel)
            SZChoice(L("Revogar"), role: .destructive) { if let person { model.revoke(person.id) } }
        } message: {
            if let revoking {
                Text(L("{1} perde o acesso e não recebe mais nada. Não dá para desfazer.", revoking.name))
            }
        }
    }

    private var logClientName: String {
        model.clients.first { $0.id == logClient }?.name ?? L("Escolha")
    }

    private func row(_ person: PortalMembership) -> some View {
        LabeledContent {
            HStack(spacing: Spacing.s) {
                if model.isRevocationPending(person) {
                    StatusBadge(L("Revogação pendente"), systemImage: "clock.badge.exclamationmark", tint: .orange)
                        .font(.szMeta)
                }
                switch person.state {
                case .invited:
                    Button(L("Suspender")) { model.setSuspended(true, person.id) }
                    Button(L("Revogar…"), role: .destructive) { revoking = person }
                case .suspended:
                    Button(L("Reativar")) { model.setSuspended(false, person.id) }
                    Button(L("Revogar…"), role: .destructive) { revoking = person }
                case .draft, .revoked:
                    EmptyView()
                }
            }
        } label: {
            Text(person.name)
            Text("\(person.email) · \(person.state.title)").foregroundStyle(.szSecondary)
            if let server = model.serverState(of: person) {
                Text(AccessSection.serverText(server)).foregroundStyle(.szSecondary)
            }
        }
        .accessibilityValue(person.state.title)
    }
}

/// Where the portal lives and the key this Mac uses to speak to it. Lives in Settings so the portal can be
/// connected before any client exists, with the Clients module on or off.
struct PortalConnectionSection: View {
    let model: ClientsModel
    @State private var address = ""
    @State private var token = ""

    var body: some View {
        Section {
            TextField(L("Endereço do portal"), text: $address, prompt: Text("Ex.: https://portal.seudominio.com"))
                .onSubmit { model.savePortalAddress(address) }
                .accessibilityIdentifier("portal-address")
            // The token is typed once and goes to the Keychain; the field is emptied and never shows it again.
            SecureField(
                L("Chave do portal"), text: $token,
                prompt: Text(model.hasOwnerToken ? L("Guardada no Chaveiro") : L("Cole a chave do servidor"))
            )
            .onSubmit { saveToken() }
            .accessibilityIdentifier("portal-token")
            HStack {
                Button(model.isTestingConnection ? L("Testando…") : L("Salvar e testar conexão")) {
                    model.savePortalAddress(address)
                    saveToken()
                    Task { await model.testConnection() }
                }
                .disabled(model.isTestingConnection || address.trimmingCharacters(in: .whitespaces).isEmpty)
                .accessibilityIdentifier("portal-test")
                if model.hasOwnerToken {
                    Button(L("Apagar chave"), role: .destructive) { model.saveOwnerToken("") }
                        .accessibilityIdentifier("portal-token-delete")
                }
            }
            if let result = model.connectionText {
                InlineNotice(
                    result, systemImage: result.hasPrefix("Conectado") ? "checkmark.circle" : "exclamationmark.triangle"
                )
                .accessibilityIdentifier("portal-test-result")
            }
        } header: {
            Text(L("Conexão"))
        } footer: {
            Text(
                model.isPortalConfigured
                    ? L("Conectado a este endereço. A chave fica no Chaveiro deste Mac, nunca no banco.")
                    : L("Sem endereço com https e sem a chave, nada sai deste Mac. As publicações esperam na fila.")
            )
            .foregroundStyle(.szSecondary)
        }
        .onAppear { address = model.snapshot.settings.baseURL }
    }

    /// A pasted key counts even if Return was never pressed: testing saves it first.
    private func saveToken() {
        let typed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return }
        model.saveOwnerToken(typed)
        token = ""
    }
}
