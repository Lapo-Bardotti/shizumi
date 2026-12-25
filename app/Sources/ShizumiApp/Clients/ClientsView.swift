import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import ShizumiStore
import SwiftUI

/// The Clients destination: the list of clients and one page per client, with no tabs.
/// Everything here is private until a policy, a publish and a delivery.
public struct ClientsView: View {
    @Bindable var model: ClientsModel
    @State private var isNamingClient = false
    @State private var name = ""

    public init(model: ClientsModel) {
        self.model = model
    }

    public var body: some View {
        HStack(spacing: 0) {
            list
                .frame(width: 220)
            Divider()
            if let client = model.selectedClient {
                ClientDetail(model: model, client: client)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label(L("Nenhum cliente"), systemImage: "person.2")
                } description: {
                    Text(L("Um cliente reúne contatos, projetos e o que você escolhe mostrar no portal."))
                } actions: {
                    Button(L("Novo cliente…")) { startNaming() }
                        .accessibilityIdentifier("client-new-empty")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .szDialog(L("Novo cliente"), isPresented: $isNamingClient) {
            SZChoice(L("Cancelar"), role: .cancel)
            SZChoice(L("Criar")) { create() }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        } message: {
            NameField(name: $name) {
                create()
                isNamingClient = false
            }
            Text(L("Os demais dados podem ser preenchidos depois."))
        }
        .szDialog(
            L("Não foi possível concluir"),
            isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
        ) {
            SZChoice("OK", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .onAppear {
            model.refresh()
            model.runSchedules()
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L("Clientes")).font(.szSection).accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    startNaming()
                } label: {
                    Label(L("Novo cliente"), systemImage: "plus")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help(L("Novo cliente"))
                .accessibilityIdentifier("client-new")
            }
            .padding(Spacing.m)
            List(model.clients, selection: $model.selectedClientID) { client in
                VStack(alignment: .leading, spacing: 2) {
                    Text(client.name).font(.szBody).lineLimit(1)
                    Text(summary(of: client)).font(.szMeta).foregroundStyle(.szSecondary)
                }
                .tag(client.id)
                .accessibilityIdentifier("client-\(client.slug)")
            }
            .listStyle(.sidebar)
        }
    }

    private func summary(of client: ClientOrganization) -> String {
        let projects = model.projects(of: client.id).count
        let people = model.memberships(of: client.id).filter { $0.state != .revoked }.count
        return [
            projects == 1 ? L("1 projeto") : L("{1} projetos", projects),
            people == 1 ? L("1 acesso") : L("{1} acessos", people),
        ].joined(separator: " · ")
    }

    private func startNaming() {
        name = ""
        isNamingClient = true
    }

    private func create() {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        model.createClient(named: name)
        name = ""
    }
}

/// The name of a new client, focused as the dialog opens; Return creates it.
private struct NameField: View {
    @Binding var name: String
    let submit: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(L("Nome"), text: $name, prompt: Text(L("Nome do cliente")))
            .focused($isFocused)
            .onSubmit(submit)
            .onAppear { isFocused = true }
            .accessibilityIdentifier("client-name")
    }
}

/// One page per client, read top to bottom: who they are, the projects and what each shows, the work done,
/// the people with access, the reports and what waits to go to the portal.
private struct ClientDetail: View {
    @Bindable var model: ClientsModel
    let client: ClientOrganization

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Spacing.m) {
                Text(client.name).font(.szPageTitle).accessibilityAddTraits(.isHeader)
                if let notice = model.notice {
                    InlineNotice(notice, systemImage: "info.circle", actionTitle: L("Entendi")) { model.notice = nil }
                }
            }
            .padding(Spacing.l)
            Divider()
            Form {
                OverviewSection(model: model, client: client)
                SharingSection(model: model, client: client)
                ActivitiesSection(model: model, client: client)
                AccessSection(model: model, client: client)
                ReportsSection(model: model, client: client)
                PortalSection(model: model)
            }
            .szForm()
            .toggleStyle(SZSwitchStyle())
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}

// MARK: - Who the client is: logo and contacts

private struct OverviewSection: View {
    let model: ClientsModel
    let client: ClientOrganization
    @State private var contact: ClientContact?
    @State private var choosingLogo = false

    var body: some View {
        Group {
            Section {
                LabeledContent(L("Logo")) {
                    HStack(spacing: Spacing.s) {
                        if let data = client.logo, let image = NSImage(data: data) {
                            Image(nsImage: image)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: 96, maxHeight: 40)
                                .accessibilityLabel(L("Logo de {1}", client.name))
                            Button(L("Remover"), role: .destructive) { model.removeLogo(of: client.id) }
                                .accessibilityIdentifier("logo-remove")
                        }
                        Button(client.logo == nil ? L("Escolher imagem…") : L("Trocar…")) { choosingLogo = true }
                            .accessibilityIdentifier("logo-choose")
                    }
                }
            } footer: {
                Text(
                    L("PNG ou JPEG, reduzido aqui para até 256 pixels. Vai ao portal na próxima publicação ou convite.")
                )
                .foregroundStyle(.szSecondary)
            }
            .fileImporter(isPresented: $choosingLogo, allowedContentTypes: [.png, .jpeg]) { result in
                guard case .success(let url) = result else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                model.setLogo(from: url, of: client.id)
            }
            Section(L("Contatos")) {
                let contacts = model.contacts(of: client.id)
                if contacts.isEmpty {
                    Text(L("Nenhum contato. Contatos são só seus: não ganham acesso ao portal por estarem aqui."))
                        .foregroundStyle(.szSecondary)
                }
                ForEach(contacts) { person in
                    LabeledContent {
                        Button {
                            model.deleteContact(person.id)
                        } label: {
                            Label(L("Remover {1}", person.name), systemImage: "xmark.circle")
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                    } label: {
                        Text(person.name)
                        Text([person.role, person.email].compactMap { $0 }.joined(separator: " · "))
                            .foregroundStyle(.szSecondary)
                    }
                }
                Button(L("Adicionar contato…")) { contact = model.draftContact(for: client.id) }
                    .accessibilityIdentifier("contact-add")
            }
        }
        .sheet(item: $contact) { draft in ContactSheet(model: model, contact: draft) }
    }
}

private struct PortalSection: View {
    let model: ClientsModel

    var body: some View {
        Section {
            LabeledContent(L("Fila")) {
                Text(queueText).foregroundStyle(.szSecondary)
            }
            HStack {
                Button(model.isDelivering ? L("Enviando…") : L("Enviar agora")) { Task { await model.deliver() } }
                    .disabled(model.isDelivering || model.pendingOperations.isEmpty)
                    .accessibilityIdentifier("portal-deliver")
            }
        } header: {
            Text(L("Envio ao portal"))
        } footer: {
            Group {
                Text(
                    model.isPortalConfigured
                        ? L("Endereço e chave do portal ficam em Configurações > Portal.")
                        : L(
                            "O portal ainda não está conectado. Informe o endereço e a chave em Configurações > Portal; até lá, as publicações esperam na fila."
                        )
                )

            }
            .foregroundStyle(.szSecondary)
        }
    }

    private var queueText: String {
        let open = model.pendingOperations
        guard !open.isEmpty else { return L("Nada a enviar") }
        let failing = open.filter { $0.lastError != nil }.count
        let base = open.count == 1 ? L("1 operação esperando") : L("{1} operações esperando", open.count)
        return failing == 0 ? base : L("{1}, {2} com erro na última tentativa", base, failing)
    }
}

private struct ContactSheet: View {
    let model: ClientsModel
    @State var contact: ClientContact
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetFrame(title: L("Contato"), error: model.errorMessage, width: 420) {
            Section {
                TextField(L("Nome"), text: $contact.name)
                TextField(L("Papel"), text: optional(\.role), prompt: Text(L("Ex.: responsável financeiro")))
                TextField("E-mail", text: optional(\.email))
            }
        } actions: {
            Button(L("Cancelar"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Salvar")) { if model.save(contact) { dismiss() } }
                .keyboardShortcut(.defaultAction)
                .disabled(contact.name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private func optional(_ keyPath: WritableKeyPath<ClientContact, String?>) -> Binding<String> {
        Binding(
            get: { contact[keyPath: keyPath] ?? "" },
            set: { contact[keyPath: keyPath] = $0.isEmpty ? nil : $0 })
    }
}

// MARK: - Activities

private struct ActivitiesSection: View {
    let model: ClientsModel
    let client: ClientOrganization
    @State private var logging: LogActivityTarget?
    @State private var showsAll = false
    /// The newest ones; the rest open on request so the page stays short.
    private static let recentCount = 5

    var body: some View {
        let activities = model.activities(of: client.id)
        Section {
            if activities.isEmpty {
                Text(L("Nenhuma atividade registrada. Tudo nasce privado.")).foregroundStyle(.szSecondary)
            }
            ForEach(showsAll ? activities : Array(activities.prefix(Self.recentCount))) { activity in
                ActivityRow(model: model, activity: activity)
            }
            HStack {
                Button(L("Registrar atividade…")) { logging = LogActivityTarget(client: client.id) }
                    .accessibilityIdentifier("activity-new")
                if activities.count > Self.recentCount {
                    Button(showsAll ? L("Mostrar só as recentes") : L("Mostrar todas ({1})", activities.count)) {
                        showsAll.toggle()
                    }
                    .buttonStyle(.borderless)
                }
            }
        } header: {
            Text(L("Atividades"))
        } footer: {
            Text(L("Ficam privadas. Para o cliente ver, aprove a atividade e publique o projeto."))
                .foregroundStyle(.szSecondary)
        }
        .sheet(item: $logging) { target in LogActivitySheet(model: model, target: target) }
    }
}

private struct ActivityRow: View {
    let model: ClientsModel
    let activity: WorkActivity
    @State private var isConfirmingDelete = false

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text(activity.title).font(.szBody)
                Text(caption).font(.szMeta).foregroundStyle(.szSecondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(activity.editorial.title).font(.szMeta.weight(.medium))
                if let status = model.status(of: activity) { PublicationBadge(status: status) }
            }
            SZMenu {
                choices
            } label: {
                Label(L("Ações para {1}", activity.title), systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .fixedSize()
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(activity.editorial.title)
        .accessibilityActions { actions }
        .szDialog(L("Excluir esta atividade?"), isPresented: $isConfirmingDelete) {
            SZChoice(L("Cancelar"), role: .cancel)
            SZChoice(L("Excluir"), role: .destructive) { model.deleteActivity(activity.id) }
        } message: {
            Text(
                activity.editorial == .published || activity.editorial == .corrected
                    ? L("Ela sai do portal na próxima entrega. Dá para desfazer com ⌘Z.")
                    : L("Dá para desfazer com ⌘Z."))
        }
    }

    /// What VoiceOver offers on the row.
    @ViewBuilder
    private var actions: some View {
        ForEach(EditorialState.allCases.filter { activity.editorial.canMove(to: $0) }, id: \.self) { state in
            Button(L("Marcar como {1}", state.title.lowercased())) { model.setEditorial(state, of: activity.id) }
        }
        if activity.editorial == .published || activity.editorial == .corrected {
            Button(L("Retirar do portal")) { model.withdraw(activity: activity.id) }
        }
        Button(L("Excluir…"), role: .destructive) { isConfirmingDelete = true }
    }

    /// The same actions in the app's own menu.
    @ViewBuilder
    private var choices: some View {
        ForEach(EditorialState.allCases.filter { activity.editorial.canMove(to: $0) }, id: \.self) { state in
            SZChoice(L("Marcar como {1}", state.title.lowercased())) { model.setEditorial(state, of: activity.id) }
        }
        if activity.editorial == .published || activity.editorial == .corrected {
            SZChoice(L("Retirar do portal")) { model.withdraw(activity: activity.id) }
        }
        Divider()
        SZChoice(L("Excluir…"), role: .destructive) { isConfirmingDelete = true }
    }

    private var caption: String {
        var parts = [activity.kind.title, activity.occurredAt.formatted(date: .abbreviated, time: .omitted)]
        if let minutes = activity.durationMinutes { parts.append(L("{1} min", minutes)) }
        if let project = model.snapshot.projects.first(where: { $0.id == activity.projectId }) {
            parts.append(project.name)
        }
        if activity.state != .done { parts.append(activity.state == .planned ? L("planejada") : L("cancelada")) }
        if let author = activity.author { parts.append(L("por {1}", author)) }
        if activity.evidence != nil { parts.append(L("com evidência")) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Projects and what each shows

/// The client's projects, each with what leaves for the portal in one line and the actions next to it. What
/// leaves is edited in a sheet, for everyone or for one person.
private struct SharingSection: View {
    let model: ClientsModel
    let client: ClientOrganization
    @State private var editing: Project.ID?
    @State private var previewing: Project.ID?
    @State private var unlinking: Project?

    var body: some View {
        let projects = model.projects(of: client.id)
        Group {
            Section {
                if projects.isEmpty {
                    Text(L("Nenhum projeto ligado. Ligar um projeto não publica nada.")).foregroundStyle(.szSecondary)
                }
                ForEach(projects) { project in
                    row(project)
                }
                if !model.unlinkedProjects.isEmpty {
                    SZMenu(L("Ligar projeto")) {
                        ForEach(model.unlinkedProjects) { project in
                            SZChoice(project.name) { model.link(project.id, to: client.id) }
                        }
                    }
                    .fixedSize()
                    .accessibilityIdentifier("project-link")
                } else if projects.isEmpty {
                    Text(L("Nenhum projeto livre para ligar. Cada projeto pertence a um cliente no máximo."))
                        .foregroundStyle(.szSecondary)
                }
            } header: {
                Text(L("Projetos"))
            } footer: {
                Text(L("Cada pessoa com acesso vê só os projetos do seu acesso, e de cada um só o que está marcado."))
                    .foregroundStyle(.szSecondary)
            }
        }
        .sheet(item: Binding(get: { editing.map(PreviewTarget.init) }, set: { editing = $0?.id })) { target in
            PolicySheet(model: model, client: client, projectID: target.id)
        }
        .sheet(item: Binding(get: { previewing.map(PreviewTarget.init) }, set: { previewing = $0?.id })) { target in
            ClientPreview(model: model, projectID: target.id)
        }
        .szDialog(
            L("Desligar este projeto?"),
            isPresented: Binding(get: { unlinking != nil }, set: { if !$0 { unlinking = nil } })
        ) {
            let project = unlinking
            SZChoice(L("Cancelar"), role: .cancel)
            SZChoice(L("Desligar"), role: .destructive) { if let project { model.unlink(project.id) } }
        } message: {
            if let unlinking {
                Text(L("O que estava publicado de {1} sai do portal na próxima entrega.", unlinking.name))
            }
        }
    }

    private func row(_ project: Project) -> some View {
        let policy = model.draftPolicy(for: project.id, member: nil)
        let status = model.link(of: project.id).flatMap { model.status(of: $0) }
        return VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(alignment: .firstTextBaseline) {
                Text(project.name).font(.szBody.weight(.semibold))
                Spacer()
                PublicationBadge(status: status)
            }
            Text(Self.shown(policy)).foregroundStyle(.szSecondary)
            HStack(spacing: Spacing.s) {
                Button(L("O que sai…")) { editing = project.id }
                    .accessibilityIdentifier("policy-edit-\(project.id)")
                Button(L("Ver como cliente")) { previewing = project.id }
                    .accessibilityIdentifier("preview-\(project.id)")
                Button(L("Publicar")) { model.publish(project.id) }
                    .disabled(policy?.isPrivate ?? true)
                    .accessibilityIdentifier("publish-\(project.id)")
                Spacer()
                SZMenu {
                    SZChoice(L("Retirar do portal"), role: .destructive) { model.withdraw(project: project.id) }
                        .disabled(status == nil)
                    SZChoice(L("Desligar do cliente…"), role: .destructive) { unlinking = project }
                } label: {
                    Label(L("Mais ações para {1}", project.name), systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .fixedSize()
            }
        }
        .padding(.vertical, Spacing.xs)
    }

    /// What leaves, in one line: the names of the fields turned on.
    static func shown(_ policy: PublicationPolicy?) -> String {
        guard let policy else { return L("Nada sai.") }
        var parts = PublishableField.editable.filter { policy.allows($0) }.map(\.title)
        if let detail = policy.scheduleDetail { parts.append(L("cronograma ({1})", detail.title.lowercased())) }
        return parts.isEmpty
            ? L("O cliente vê só o nome e a situação do projeto.")
            : L("O cliente vê: ") + parts.map { $0.lowercased() }.joined(separator: ", ") + "."
    }
}

/// What leaves from one project, for everyone with access or narrowed for one person.
private struct PolicySheet: View {
    let model: ClientsModel
    let client: ClientOrganization
    let projectID: Project.ID
    /// Nil edits the policy for everyone with access; a person edits theirs.
    @State private var audience: PortalMembership.ID?
    @State private var choosing = false
    @State private var noting = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let project = model.projects(of: client.id).first { $0.id == projectID }
        SheetFrame(title: L("O que sai de {1}", project?.name ?? L("projeto")), error: model.errorMessage, width: 520) {
            Section {
                SZSelect(L("Para quem"), selection: $audience, value: audienceName) {
                    Text(L("Todos com acesso")).tag(PortalMembership.ID?.none)
                    ForEach(model.audiences(of: client.id)) { person in
                        Text(person.name).tag(PortalMembership.ID?.some(person.id))
                    }
                }
                .accessibilityIdentifier("policy-audience")
            } footer: {
                Text(
                    audience == nil
                        ? L("Vale para todos com acesso a este projeto. Cada mudança é salva na hora.")
                        : L(
                            "A política desta pessoa só restringe: ela nunca vê mais do que a política de todos deixa sair."
                        )
                )
                .foregroundStyle(.szSecondary)
            }
            if let project {
                PolicyEditor(
                    model: model, project: project, member: audience, showsPublishing: false, preview: {},
                    chooseTasks: { choosing = true }, writeNotes: { noting = true })
            }
        } actions: {
            Spacer()
            Button(L("Fechar")) { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .toggleStyle(SZSwitchStyle())
        .frame(height: 600)
        .sheet(isPresented: $choosing) { TaskChoiceSheet(model: model, projectID: projectID, member: audience) }
        .sheet(isPresented: $noting) { ForecastNotesSheet(model: model, projectID: projectID) }
        .onChange(of: model.audiences(of: client.id).map(\.id)) { _, people in
            if let audience, !people.contains(audience) { self.audience = nil }
        }
    }

    private var audienceName: String {
        model.audiences(of: client.id).first { $0.id == audience }?.name ?? L("Todos com acesso")
    }
}

private struct PreviewTarget: Identifiable {
    let id: Project.ID
}

private struct PolicyEditor: View {
    let model: ClientsModel
    let project: Project
    let member: PortalMembership.ID?
    /// Off in the policy sheet, where publishing is the page's job.
    var showsPublishing = true
    let preview: () -> Void
    let chooseTasks: () -> Void
    let writeNotes: () -> Void

    var body: some View {
        let policy = model.draftPolicy(for: project.id, member: member)
        let status = model.link(of: project.id).flatMap { model.status(of: $0) }
        Section {
            if let policy {
                ForEach(PublishableField.editable, id: \.self) { field in
                    Toggle(field.title, isOn: binding(policy, field))
                    if field == .tasks, policy.allows(.tasks) {
                        Toggle(L("Todas as tarefas do projeto"), isOn: allTasks(policy))
                            .padding(.leading, Spacing.l)
                            .help(L("Desligado, só as tarefas marcadas uma a uma saem"))
                        if !policy.includesAllTasks {
                            LabeledContent {
                                Button(L("Escolher tarefas…"), action: chooseTasks)
                                    .accessibilityIdentifier("choose-tasks-\(project.id)")
                            } label: {
                                Text(chosen(policy))
                            }
                            .padding(.leading, Spacing.l)
                        }
                    }
                    if field == .forecastNotes, policy.allows(.forecastNotes), member == nil {
                        LabeledContent {
                            Button(L("Escrever notas…"), action: writeNotes)
                                .accessibilityIdentifier("forecast-notes-\(project.id)")
                        } label: {
                            Text(L("Cada nota fica no item do cronograma de que fala"))
                        }
                        .padding(.leading, Spacing.l)
                    }
                }
                SZSelect(
                    L("Cronograma"), selection: detail(policy), value: policy.scheduleDetail?.title ?? L("Não mostrar")
                ) {
                    Text(L("Não mostrar")).tag(ScheduleDetail?.none)
                    ForEach(ScheduleDetail.allCases, id: \.self) { Text($0.title).tag(ScheduleDetail?.some($0)) }
                }
            }
            HStack {
                if let member {
                    Text(
                        model.policy(for: project.id, member: member) == nil
                            ? L("Segue a política de todos") : L("Política própria")
                    )
                    .foregroundStyle(.szSecondary)
                    Spacer()
                    Button(L("Voltar à política de todos")) { model.resetPolicy(for: project.id, member: member) }
                        .disabled(model.policy(for: project.id, member: member) == nil)
                        .accessibilityIdentifier("policy-reset-\(project.id)")
                } else if showsPublishing {
                    PublicationBadge(status: status)
                    Spacer()
                    Button(L("Ver como cliente"), action: preview)
                        .accessibilityIdentifier("preview-\(project.id)")
                    Button(L("Publicar")) { model.publish(project.id) }
                        .disabled(policy?.isPrivate ?? true)
                        .accessibilityIdentifier("publish-\(project.id)")
                    Button(L("Retirar"), role: .destructive) { model.withdraw(project: project.id) }
                        .disabled(status == nil)
                }
            }
        } header: {
            Text(project.name)
        } footer: {
            Group {
                Text(
                    member == nil
                        ? L(
                            "Nada marcado quer dizer que só o nome e a situação do projeto saem. Os marcos aparecem no cronograma, quando ele é mostrado. Um campo novo nasce privado."
                        )
                        : L("Vale ao salvar. O portal recebe o novo acesso desta pessoa na próxima entrega.")
                )
            }
            .foregroundStyle(.szSecondary)
        }
    }

    private func chosen(_ policy: PublicationPolicy) -> String {
        let count = policy.selectedTaskIds.count
        return count == 0
            ? L("Nenhuma tarefa escolhida") : count == 1 ? L("1 tarefa escolhida") : L("{1} tarefas escolhidas", count)
    }

    private func binding(_ policy: PublicationPolicy, _ field: PublishableField) -> Binding<Bool> {
        Binding(
            get: { policy.allows(field) },
            set: { isOn in
                var edited = policy
                if isOn { edited.allowedFields.insert(field) } else { edited.allowedFields.remove(field) }
                model.save(edited)
            })
    }

    private func allTasks(_ policy: PublicationPolicy) -> Binding<Bool> {
        Binding(
            get: { policy.includesAllTasks },
            set: {
                var edited = policy
                edited.includesAllTasks = $0
                model.save(edited)
            })
    }

    private func detail(_ policy: PublicationPolicy) -> Binding<ScheduleDetail?> {
        Binding(
            get: { policy.scheduleDetail },
            set: {
                var edited = policy
                edited.scheduleDetail = $0
                model.save(edited)
            })
    }
}

/// The project's tasks, each with its own switch: only the ones turned on leave.
struct TaskChoiceSheet: View {
    let model: ClientsModel
    let projectID: Project.ID
    let member: PortalMembership.ID?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let tasks = model.publicationItems(of: projectID).tasks
        SheetFrame(title: L("Tarefas que saem")) {
            Section {
                if let policy = model.draftPolicy(for: projectID, member: member) {
                    if tasks.isEmpty {
                        Text(L("Este projeto não tem tarefas.")).foregroundStyle(.szSecondary)
                    }
                    ForEach(tasks) { task in
                        Toggle(
                            "#\(task.number) \(task.title)",
                            isOn: Binding(
                                get: { policy.selectedTaskIds.contains(task.id) },
                                set: { model.setTask(task.id, selected: $0, in: policy) }))
                    }
                }
            } footer: {
                Text(L("Só o título e a situação de cada tarefa saem. Descrição, estimativa e prioridade ficam aqui."))
                    .foregroundStyle(.szSecondary)
            }
        } actions: {
            Spacer()
            Button(L("Fechar")) { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .toggleStyle(SZSwitchStyle())
        .frame(height: 480)
    }
}

/// The owner's notes about a changed forecast, one per milestone or task. Each goes out on its
/// schedule item with the next publication, and only while the policy lets notes out.
struct ForecastNotesSheet: View {
    let model: ClientsModel
    let projectID: Project.ID
    @State private var drafts: [String: String]
    @State private var items: PublicationItems
    @Environment(\.dismiss) private var dismiss

    init(model: ClientsModel, projectID: Project.ID) {
        self.model = model
        self.projectID = projectID
        let items = model.publicationItems(of: projectID)
        _items = State(initialValue: items)
        _drafts = State(initialValue: items.notes)
    }

    var body: some View {
        SheetFrame(title: L("Notas de mudança de previsão"), error: model.errorMessage, width: 520) {
            Section(L("Marcos")) {
                if items.milestones.isEmpty { Text(L("Nenhum marco.")).foregroundStyle(.szSecondary) }
                ForEach(items.milestones) { milestone in
                    field(milestone.title, key: ItemKey.milestone(milestone.id))
                }
            }
            Section {
                let dated = items.tasks.filter { $0.plannedDate != nil || $0.dueDate != nil }
                if dated.isEmpty { Text(L("Nenhuma tarefa com data.")).foregroundStyle(.szSecondary) }
                ForEach(dated) { task in field("#\(task.number) \(task.title)", key: ItemKey.task(task.id)) }
            } header: {
                Text(L("Tarefas com data"))
            } footer: {
                Text(L("Escreva só o motivo que você conhece. A nota sai na próxima publicação."))
                    .foregroundStyle(.szSecondary)
            }
        } actions: {
            Button(L("Cancelar"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Salvar")) { save() }.keyboardShortcut(.defaultAction)
        }
        .frame(height: 520)
    }

    private func field(_ title: String, key: String) -> some View {
        TextField(
            title, text: Binding(get: { drafts[key] ?? "" }, set: { drafts[key] = $0 }),
            prompt: Text(L("Sem nota")), axis: .vertical)
    }

    private func save() {
        for (key, text) in drafts where text != (items.notes[key] ?? "") {
            guard model.saveForecastNote(text, for: key, in: projectID) else { return }
        }
        dismiss()
    }
}

/// What each audience would receive, drawn from the same document that would be sent.
struct ClientPreview: View {
    let model: ClientsModel
    let projectID: Project.ID
    @Environment(\.dismiss) private var dismiss
    @State private var showsBytes = false

    var body: some View {
        let documents = model.preview(of: projectID)
        SheetFrame(title: L("Como o cliente veria"), width: 560) {
            if documents.isEmpty {
                Section {
                    Text(L("Nada sairia. Nenhuma política deste projeto deixa algo sair.")).foregroundStyle(
                        .szSecondary)
                }
            } else {
                ForEach(documents, id: \.audience) { document in
                    Section {
                        AudiencePreview(model: model, document: document, showsBytes: showsBytes)
                    }
                }
            }
        } actions: {
            Toggle(L("Mostrar os bytes enviados"), isOn: $showsBytes)
                .toggleStyle(SZCheckboxStyle())
                .fixedSize()
                .accessibilityIdentifier("preview-bytes")
            Spacer()
            Button(L("Fechar")) { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .frame(height: 600)
    }
}

struct AudiencePreview: View {
    let model: ClientsModel
    let document: AudienceDocument
    let showsBytes: Bool

    var body: some View {
        let content = document.document
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text(audienceName).font(.szMeta.weight(.semibold)).foregroundStyle(.szSecondary)
            Text(content.project.name).font(.szSection)
            Text(L("Situação: {1}", Self.words(content.project.status)))
            if let description = content.project.description { Text(description).foregroundStyle(.szSecondary) }
            if let progress = content.project.progress {
                Text(L("{1} de {2} {3}", progress.done, progress.total, progress.method))
            }
            if let steps = content.project.nextSteps {
                Text(L("Próximos passos")).font(.szBody.weight(.semibold))
                ForEach(steps, id: \.self) { Text($0) }
            }
            if !content.tasks.isEmpty {
                Text(L("Tarefas")).font(.szBody.weight(.semibold))
                ForEach(content.tasks, id: \.id) { task in
                    Text(
                        "\(task.payload.title) · \(Self.words(task.payload.status))"
                            + (task.payload.estimatedDate.map { L(" · previsão {1}", Self.date($0)) } ?? ""))
                }
            }
            if !content.activities.isEmpty {
                Text(L("Atividades")).font(.szBody.weight(.semibold))
                ForEach(content.activities, id: \.id) { activity in
                    Text("\(Self.date(activity.payload.occurredOn)) · \(activity.payload.title)")
                }
            }
            if !content.schedule.isEmpty {
                Text(L("Cronograma")).font(.szBody.weight(.semibold))
                ForEach(content.schedule, id: \.id) { item in
                    let mark = item.payload
                    Text(
                        L(
                            "{1}{2} · {3}", Self.date(mark.start), mark.end.map { " a \(Self.date($0))" } ?? "",
                            mark.title)
                            + (mark.dateKind == "fixed" ? L(" · data combinada") : L(" · previsão"))
                            + (mark.note.map { " · \($0)" } ?? ""))
                }
            }
            if showsBytes {
                Text(model.previewBytes(document))
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(Spacing.s)
                    .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: Radius.control))
            }
        }
        .font(.szBody)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The external states in the words the portal uses for them.
    static func words(_ status: String) -> String {
        switch status {
        case "done": L("Concluído")
        case "todo": L("A fazer")
        case "doing": L("Em andamento")
        case "review": L("Em revisão")
        case "waiting": L("Aguardando")
        default: status
        }
    }

    static func date(_ iso: String) -> String {
        Day(iso: iso).map { $0.date(in: .current).formatted(date: .abbreviated, time: .omitted) } ?? iso
    }

    private var audienceName: String {
        L("Para todos com acesso ao projeto. Cada pessoa vê só as seções do seu acesso.")
    }
}

// MARK: - Access

struct AccessSection: View {
    let model: ClientsModel
    let client: ClientOrganization
    @State private var draft: PortalMembership?
    @State private var revoking: PortalMembership?

    var body: some View {
        Group {
            Section {
                let people = model.memberships(of: client.id)
                if people.isEmpty {
                    Text(L("Ninguém tem acesso. Um convite só sai quando você o envia.")).foregroundStyle(.szSecondary)
                }
                ForEach(people) { person in
                    row(person)
                }
                Button(L("Novo acesso…")) { draft = model.draftMembership(for: client.id) }
                    .accessibilityIdentifier("access-new")
                Button(model.isRefreshingServer ? L("Consultando…") : L("Consultar o portal")) {
                    Task { await model.refreshServerState() }
                }
                .disabled(model.isRefreshingServer)
                .help(L("Pergunta ao portal a data de aceite e o último acesso de cada pessoa"))
                .accessibilityIdentifier("access-refresh")
            } header: {
                Text(L("Pessoas com acesso ao portal"))
            } footer: {
                Group {
                    Text(
                        L(
                            "Revogar vale aqui na hora. O portal fica sabendo na próxima entrega; até lá, aparece como pendente."
                        )
                            + (model.serverCheckedAt.map {
                                L(" Portal consultado às {1}.", $0.formatted(date: .omitted, time: .shortened))
                            } ?? "")
                    )
                }
                .foregroundStyle(.szSecondary)
            }
        }
        .sheet(item: $draft) { membership in MembershipSheet(model: model, membership: membership) }
        .sheet(
            isPresented: Binding(get: { model.memberPreview != nil }, set: { if !$0 { model.memberPreview = nil } })
        ) {
            if let preview = model.memberPreview { MemberPreviewSheet(preview: preview) { model.memberPreview = nil } }
        }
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
                Text(
                    L(
                        "{1} perde o acesso e não recebe mais nada. Não dá para desfazer; um novo acesso pede novo convite.",
                        revoking.name)
                )
            }
        }
    }

    private func row(_ person: PortalMembership) -> some View {
        LabeledContent {
            HStack(spacing: Spacing.s) {
                if model.isRevocationPending(person) {
                    StatusBadge(L("Revogação pendente"), systemImage: "clock.badge.exclamationmark", tint: .orange)
                        .font(.szMeta)
                }
                switch person.state {
                case .draft:
                    Button(L("Convidar")) { model.invite(person.id) }
                case .invited:
                    Button(L("Ver como esta pessoa")) { Task { await model.previewAsMember(person.id) } }
                        .accessibilityIdentifier("access-preview-\(person.publicId)")
                    Button(L("Suspender")) { model.setSuspended(true, person.id) }
                        .accessibilityIdentifier("access-suspend-\(person.publicId)")
                    Button(L("Revogar…"), role: .destructive) { revoking = person }
                        .accessibilityIdentifier("access-revoke-\(person.publicId)")
                case .suspended:
                    Button(L("Reativar")) { model.setSuspended(false, person.id) }
                    Button(L("Revogar…"), role: .destructive) { revoking = person }
                case .revoked:
                    EmptyView()
                }
            }
        } label: {
            Text(person.name)
            Text("\(person.email) · \(person.state.title) · \(scope(of: person))")
                .foregroundStyle(.szSecondary)
            if let url = model.inviteURLs[person.publicId] {
                Text(L("Link do convite: {1}", url)).textSelection(.enabled).foregroundStyle(.szSecondary)
            }
            if let server = model.serverState(of: person) {
                Text(Self.serverText(server)).foregroundStyle(.szSecondary)
            }
        }
        .accessibilityValue(person.state.title)
    }

    /// Acceptance and last access as the server logged them. A last access is a technical fact, not reading.
    static func serverText(_ server: WireState.Membership) -> String {
        func when(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .shortened) }
        var parts = [server.acceptedAt.map { L("Aceito em {1}", when($0)) } ?? L("Convite ainda não aceito")]
        parts.append(server.lastAccessAt.map { L("último acesso em {1}", when($0)) } ?? L("nenhum acesso registrado"))
        if let pending = server.pendingInvitation, server.acceptedAt == nil {
            parts.append(L("convite vale até {1}", when(pending.expiresAt)))
        }
        if server.state == "suspended" || server.state == "revoked" {
            parts.append(server.state == "revoked" ? L("revogado no portal") : L("suspenso no portal"))
        }
        return L("No portal: ") + parts.joined(separator: ", ") + "."
    }

    private func scope(of person: PortalMembership) -> String {
        let names = model.snapshot.projects.filter { person.projectIds.contains($0.id) }.map(\.name)
        return names.isEmpty ? L("nenhum projeto") : names.joined(separator: ", ")
    }
}

/// The Acessos log: what people did and what this Mac changed, by person and by project.
/// Lives in Settings > Portal, one client at a time.
struct AccessLogSection: View {
    @Bindable var model: ClientsModel
    let client: ClientOrganization

    var body: some View {
        Section {
            SZSelect(L("Pessoa"), selection: $model.logPerson, value: personName) {
                Text(L("Todas")).tag(String?.none)
                ForEach(model.memberships(of: client.id)) { person in
                    Text(person.name).tag(String?.some(person.publicId))
                }
            }
            .accessibilityIdentifier("log-person")
            SZSelect(L("Projeto"), selection: $model.logProject, value: projectName) {
                Text(L("Todos")).tag(Project.ID?.none)
                ForEach(model.projects(of: client.id)) { project in Text(project.name).tag(Project.ID?.some(project.id))
                }
            }
            .accessibilityIdentifier("log-project")
            let lines = model.filteredAccessLog
            if model.accessLog.isEmpty {
                Text(L("Nada carregado. O registro fica no portal e é lido quando você pede.")).foregroundStyle(
                    .szSecondary)
            } else if lines.isEmpty {
                Text(L("Nada registrado para essa pessoa e esse projeto.")).foregroundStyle(.szSecondary)
            }
            ForEach(lines.prefix(200)) { line in
                LabeledContent {
                    Text(line.at.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.szSecondary)
                } label: {
                    Text(line.text).foregroundStyle(line.isRefusal ? .orange : .primary)
                    Text(subtitle(line)).foregroundStyle(.szSecondary)
                }
            }
            Button(model.isLoadingLog ? L("Carregando…") : L("Carregar registro do portal")) {
                Task { await model.loadAccessLog(for: client.id) }
            }
            .disabled(model.isLoadingLog)
            .accessibilityIdentifier("log-load")
        } header: {
            Text(L("Registro de acessos"))
        } footer: {
            Text(
                L(
                    "Entradas, páginas abertas, convites, publicações, retiradas e revogações. Um acesso registrado não prova que algo foi lido."
                )
            )
            .foregroundStyle(.szSecondary)
        }
    }

    private var personName: String {
        model.memberships(of: client.id).first { $0.publicId == model.logPerson }?.name ?? L("Todas")
    }

    private var projectName: String {
        model.projects(of: client.id).first { $0.id == model.logProject }?.name ?? L("Todos")
    }

    private func subtitle(_ line: AccessLogLine) -> String {
        let who = line.person.flatMap { id in model.memberships(of: client.id).first { $0.publicId == id }?.name }
        return [line.log == .access ? L("Visitante") : L("Este Mac"), who].compactMap { $0 }.joined(separator: " · ")
    }
}

/// What the portal itself would show one person now. Read from `/api/v1/preview`, which logs no visit.
struct MemberPreviewSheet: View {
    let preview: WirePreview
    let close: () -> Void

    var body: some View {
        SheetFrame(title: L("Como {1} vê o portal", preview.member.name), width: 560) {
            Section {
                Text(
                    preview.overview.lastPublishedAt.map {
                        L("Última atualização publicada: {1}", $0.formatted(date: .abbreviated, time: .shortened))
                    } ?? L("Nada publicado para esta pessoa ainda."))
            }
            Section(L("Projetos")) {
                if preview.projects.isEmpty { Text(L("Nenhum projeto.")).foregroundStyle(.szSecondary) }
                ForEach(preview.projects, id: \.id) { project in
                    LabeledContent(project.name, value: AudiencePreview.words(project.status))
                }
            }
            Section(L("Atividades")) {
                if preview.activities.isEmpty { Text(L("Nenhuma atividade.")).foregroundStyle(.szSecondary) }
                ForEach(preview.activities.prefix(30), id: \.id) { item in
                    Text("\(AudiencePreview.date(item.occurredOn)) · \(item.projectName) · \(item.title)")
                }
            }
            Section(L("Cronograma")) {
                if preview.schedule.items.isEmpty { Text(L("Nada no cronograma.")).foregroundStyle(.szSecondary) }
                ForEach(preview.schedule.items, id: \.id) { item in
                    Text(
                        "\(AudiencePreview.date(item.start)) · \(item.title)"
                            + (item.dateKind == "fixed" ? L(" · data combinada") : L(" · previsão"))
                            + (item.note.map { " · \($0)" } ?? ""))
                }
            }
            Section {
                if preview.reports.isEmpty { Text(L("Nenhum relatório.")).foregroundStyle(.szSecondary) }
                ForEach(preview.reports, id: \.id) { Text($0.title) }
            } header: {
                Text(L("Relatórios"))
            } footer: {
                Text(L("Vem do portal, pelo mesmo caminho das páginas dele. Não conta como acesso da pessoa."))
                    .foregroundStyle(.szSecondary)
            }
        } actions: {
            Spacer()
            Button(L("Fechar"), action: close).keyboardShortcut(.cancelAction)
        }
        .frame(height: 600)
    }
}

struct MembershipSheet: View {
    let model: ClientsModel
    @State var membership: PortalMembership
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetFrame(title: L("Novo acesso"), error: model.errorMessage) {
            Section {
                TextField(L("Nome"), text: $membership.name)
                TextField("E-mail", text: $membership.email)
            }
            Section {
                let projects = model.projects(of: membership.clientId)
                if projects.isEmpty { Text(L("Nenhum projeto ligado a este cliente.")).foregroundStyle(.szSecondary) }
                ForEach(projects) { project in
                    Toggle(
                        project.name,
                        isOn: Binding(
                            get: { membership.projectIds.contains(project.id) },
                            set: {
                                if $0 {
                                    membership.projectIds.insert(project.id)
                                } else {
                                    membership.projectIds.remove(project.id)
                                }
                            }))
                }
            } header: {
                Text(L("Projetos que pode ver"))
            } footer: {
                Text(L("Salvar não envia nada. O convite sai quando você toca em Convidar."))
                    .foregroundStyle(.szSecondary)
            }
        } actions: {
            Button(L("Cancelar"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Salvar")) { if model.save(membership) { dismiss() } }.keyboardShortcut(.defaultAction)
        }
        .toggleStyle(SZSwitchStyle())
        .frame(height: 440)
    }
}

// MARK: - Reports

private struct ReportsSection: View {
    let model: ClientsModel
    let client: ClientOrganization
    @State private var title = ""
    @State private var start = Date.now
    @State private var end = Date.now
    @State private var exported: ClientReport?
    @State private var editedSchedule: ReportSchedule?
    @State private var isAttaching = false
    @State private var attachTarget: ClientReport.ID?

    var body: some View {
        Group {
            Section {
                TextField(L("Título"), text: $title, prompt: Text(L("Ex.: resumo de novembro")))
                    .accessibilityIdentifier("report-title")
                DatePicker(L("De"), selection: $start, displayedComponents: .date)
                DatePicker(L("Até"), selection: $end, in: start..., displayedComponents: .date)
                Button(L("Cortar relatório")) {
                    let projects = Set(model.projects(of: client.id).map(\.id))
                    if model.draftReport(
                        for: client.id, title: title, from: model.day(of: start), through: model.day(of: end),
                        projects: projects) != nil
                    {
                        title = ""
                    }
                }
                .accessibilityIdentifier("report-draft")
            } header: {
                Text(L("Novo relatório"))
            } footer: {
                Group {
                    Text(L("Feito só com o que já está publicado no período. Fica em rascunho até você publicar."))

                }
                .foregroundStyle(.szSecondary)
            }
            Section {
                let reports = model.reports(of: client.id)
                if reports.isEmpty { Text(L("Nenhum relatório.")).foregroundStyle(.szSecondary) }
                ForEach(reports) { report in
                    LabeledContent {
                        HStack {
                            PublicationBadge(status: model.status(of: report))
                            SZMenu(L("Ações")) {
                                SZChoice(L("Cortar de novo")) { model.recut(report.id) }
                                SZChoice(L("Pedir redação ao assistente")) {
                                    Task { await model.wordReport(report.id) }
                                }
                                .disabled(
                                    model.wordingReport != nil
                                        || ![.private, .draft, .approved].contains(report.editorial))
                                ForEach(
                                    EditorialState.allCases.filter {
                                        report.editorial.canMove(to: $0) && $0 != .published && $0 != .withdrawn
                                    }, id: \.self
                                ) { state in
                                    SZChoice(L("Marcar como {1}", state.title.lowercased())) {
                                        model.setEditorial(state, ofReport: report.id)
                                    }
                                }
                                SZChoice(L("Publicar")) { model.publish(report: report.id) }
                                SZChoice(L("Anexar arquivo…")) {
                                    attachTarget = report.id
                                    isAttaching = true
                                }
                                .disabled(
                                    report.editorial == .withdrawn
                                        || model.attachments(of: report.id).count >= ReportAttachmentRules.maxPerReport)
                                SZChoice(L("Exportar PDF…")) { exported = report }
                                SZChoice(L("Retirar"), role: .destructive) { model.withdraw(report: report.id) }
                            }
                            .fixedSize()
                        }
                    } label: {
                        Text(report.title)
                        Text(
                            L(
                                "{1} a {2} · versão {3} · {4}", report.periodStart.iso, report.periodEnd.iso,
                                report.version, report.editorial.title)
                                + (report.document.wordedBy == nil
                                    ? "" : L(" · redação do assistente, revise antes de aprovar"))
                                + (model.wordingReport == report.id ? L(" · o assistente está escrevendo…") : "")
                        )
                        .foregroundStyle(.szSecondary)
                    }
                    ForEach(model.attachments(of: report.id)) { file in
                        AttachmentRow(file: file) { model.removeAttachment(file.id) }
                    }
                }
            } header: {
                Text(L("Relatórios"))
            } footer: {
                Text(
                    L(
                        "Anexos: PDF, PNG ou JPEG até 10 MB, no máximo 10 por relatório. Vai a cópia tirada ao anexar, só com o relatório publicado, e só quem lê o relatório baixa. Mudar os anexos volta o relatório para rascunho; o que já saiu muda quando ele for publicado de novo."
                    )
                )
                .foregroundStyle(.szSecondary)
            }
            .fileImporter(
                isPresented: $isAttaching, allowedContentTypes: [.pdf, .png, .jpeg], allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls): if let attachTarget { model.attach(urls, to: attachTarget) }
                case .failure(let error): model.errorMessage = error.localizedDescription
                }
            }
            schedules
        }
        .fileExporter(
            isPresented: Binding(get: { exported != nil }, set: { if !$0 { exported = nil } }),
            document: PDFFile(data: exported.map(model.pdf(of:)) ?? Data()), contentType: .pdf,
            defaultFilename: exported?.title ?? "relatorio"
        ) { result in
            if case .failure(let error) = result { model.errorMessage = error.localizedDescription }
        }
        .sheet(item: $editedSchedule) { schedule in
            ScheduleEditor(model: model, schedule: schedule, projects: model.projects(of: client.id))
        }
    }

    private var schedules: some View {
        Section {
            let schedules = model.schedules(of: client.id)
            if schedules.isEmpty { Text(L("Nenhuma programação.")).foregroundStyle(.szSecondary) }
            ForEach(schedules) { schedule in
                LabeledContent {
                    HStack {
                        Button(L("Editar")) { editedSchedule = schedule }
                        Button(L("Apagar"), role: .destructive) { model.deleteSchedule(schedule.id) }
                    }
                    .fixedSize()
                } label: {
                    Text(schedule.title)
                    Group {
                        Text(
                            L(
                                "{1} · {2}{3}", schedule.cadence.title, schedule.delivery.title,
                                schedule.isEnabled ? "" : L(" · pausada"))
                        )
                        if let outcome = schedule.lastOutcome { Text(outcome) }
                    }
                    .foregroundStyle(.szSecondary)
                }
            }
            Button(L("Nova programação…")) {
                editedSchedule = ReportSchedule(
                    clientId: client.id, title: L("Resumo"), projectIds: Set(model.projects(of: client.id).map(\.id)),
                    createdAt: .now)
            }
            .disabled(model.projects(of: client.id).isEmpty)
            .accessibilityIdentifier("report-schedule-new")
        } header: {
            Text(L("Programação"))
        } footer: {
            Text(
                L(
                    "Ao fim de cada semana ou mês, corta um relatório com o que foi publicado. A publicação automática só acontece com o cliente ativo, o escopo intacto e alguém com acesso; senão o relatório fica para revisão."
                )
            )
            .foregroundStyle(.szSecondary)
        }
    }
}

/// One copy attached to a report, with its size and a way to remove it.
private struct AttachmentRow: View {
    let file: ReportAttachment
    let remove: () -> Void

    var body: some View {
        HStack {
            Label {
                Text(verbatim: file.fileName).lineLimit(1).truncationMode(.middle)
            } icon: {
                Image(systemName: "paperclip")
            }
            Spacer()
            Text(ByteCountFormatter.string(fromByteCount: Int64(file.byteCount), countStyle: .file))
                .foregroundStyle(.szSecondary)
            Button(action: remove) {
                Label(L("Remover anexo {1}", file.fileName), systemImage: "minus.circle")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help(L("Remover anexo"))
            .accessibilityIdentifier("report-attachment-remove")
        }
        .padding(.leading, Spacing.l)
    }
}

/// Cadence, delivery and projects of a scheduled report.
private struct ScheduleEditor: View {
    let model: ClientsModel
    @State var schedule: ReportSchedule
    let projects: [Project]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetFrame(title: L("Programação de relatório"), error: model.errorMessage) {
            Section {
                TextField(L("Título"), text: $schedule.title)
                SZSelect(L("Frequência"), selection: $schedule.cadence, value: schedule.cadence.title) {
                    ForEach(ReportSchedule.Cadence.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                SZSelect(L("Entrega"), selection: $schedule.delivery, value: schedule.delivery.title) {
                    ForEach(ReportSchedule.Delivery.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("report-schedule-delivery")
                Toggle(L("Ativa"), isOn: $schedule.isEnabled)
            }
            Section(L("Projetos")) {
                ForEach(projects) { project in
                    Toggle(
                        project.name,
                        isOn: Binding(
                            get: { schedule.projectIds.contains(project.id) },
                            set: { isOn in
                                if isOn {
                                    schedule.projectIds.insert(project.id)
                                } else {
                                    schedule.projectIds.remove(project.id)
                                }
                            }))
                }
            }
        } actions: {
            Button(L("Cancelar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Salvar")) { if model.save(schedule) { dismiss() } }
                .keyboardShortcut(.defaultAction)
                .disabled(schedule.projectIds.isEmpty)
        }
        .toggleStyle(SZSwitchStyle())
        .frame(height: 520)
    }
}

extension ClientsModel {
    func day(of date: Date) -> Day { Day(date, in: calendar) }
}
