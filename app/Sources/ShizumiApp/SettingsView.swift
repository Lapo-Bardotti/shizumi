import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// Settings: the sections in a sidebar like the window's, the chosen one beside it.
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 0) {
            SettingsSidebar(selection: $model.settingsSection)
            VStack(alignment: .leading, spacing: 0) {
                Text(model.settingsSection.title)
                    .font(.szPageTitle)
                    .foregroundStyle((model.workspace.appearance == .forest ? Palette.forest : .standard).title)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, Spacing.xxl)
                    .padding(.top, Spacing.xxl)
                    .padding(.bottom, Spacing.xl)
                pane
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .id(model.settingsSection)
                    .pageEntrance()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ThemeBackground())
        // Up to the top edge, under the window's buttons.
        .ignoresSafeArea()
        .frame(width: 860, height: 612)
        // An empty bar, so the window's buttons sit inside the sidebar panel, as in the main window.
        .toolbar {
            ToolbarItem { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
                .sharedBackgroundVisibility(.hidden)
        }
        .background(UnifiedToolbar())
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .navigationTitle(L("Configurações"))
        .szDialog(L("Algo não foi salvo"), isPresented: .constant(model.errorMessage != nil)) {
            SZChoice("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .modifier(PaletteReader(isForest: model.workspace.appearance == .forest))
        .preferredColorScheme(model.workspace.appearance.colorScheme)
        .environment(\.prefersReducedMotion, model.reducesMotion)
    }

    @ViewBuilder
    private var pane: some View {
        switch model.settingsSection {
        case .profile: ProfileSettings()
        case .general: GeneralSettings()
        // Settings → Appearance and navigation → Customize sidebar. The window that shows the
        // destination follows on its own when one is hidden here.
        case .navigation: CustomizeSidebarView(selection: .constant(nil), isSheet: false)
        case .modules: ModuleSettings()
        case .assistant: AssistantSettings()
        case .radar: RadarSettings(model: model.home.radar)
        case .calendars: CalendarSettings(model: model.calendars)
        case .integrations: IntegrationsView(model: model.github)
        case .portal: PortalAccessSettings(model: model.clients)
        case .privacy: PrivacySettings()
        // The audit is not Activities: the timeline lives here, not as a destination.
        case .log: AuditTimelineView(model: model.audit, assistant: model.assistant)
        }
    }
}

/// A `Settings` scene always gets the tall preferences toolbar and ignores `windowToolbarStyle` (macOS 26.5),
/// so the window is told directly.
private struct UnifiedToolbar: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }

    func updateNSView(_ view: NSView, context: Context) { view.window?.toolbarStyle = .unified }

    private final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.toolbarStyle = .unified
        }
    }
}

private struct SettingsSidebar: View {
    @Binding var selection: SettingsSection
    @Environment(\.palette) private var palette
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 2) {
            ForEach(SettingsSection.allCases, id: \.self) { section in
                let active = selection == section
                Button {
                    selection = section
                } label: {
                    HStack(spacing: Spacing.m) {
                        Image(systemName: section.systemImage)
                            .font(.system(size: 15, weight: .light))
                            .frame(width: 22)
                            .accessibilityHidden(true)
                        Text(section.title).font(.szBody).lineLimit(1)
                    }
                    .foregroundStyle(palette.title)
                    .padding(.horizontal, Spacing.m)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 34)
                    .background(active ? palette.sidebarSelected : .clear, in: .rect(cornerRadius: Radius.card))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityIdentifier("settings-\(section.rawValue)")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Spacing.s)
        // Below the window's buttons, which float over the panel.
        .padding(.top, 48)
        .padding(.bottom, Spacing.s)
        .frame(width: 204)
        .background(palette.sidebar, in: .rect(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(palette.title.opacity(0.1)) }
        .padding(Spacing.s)
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .onMoveCommand { direction in
            let all = SettingsSection.allCases
            guard direction == .up || direction == .down, let index = all.firstIndex(of: selection) else { return }
            let next = index + (direction == .up ? -1 : 1)
            if all.indices.contains(next) { selection = all[next] }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Seções de Configurações"))
    }
}

extension SettingsSection {
    var title: String {
        switch self {
        case .profile: L("Perfil")
        case .general: L("Geral")
        case .navigation: L("Navegação")
        case .modules: L("Módulos")
        case .assistant: L("Assistente")
        case .radar: L("Radar")
        case .calendars: L("Calendários")
        case .integrations: L("Integrações")
        case .portal: L("Portal")
        case .privacy: L("Privacidade")
        case .log: L("Registro")
        }
    }

    var systemImage: String {
        switch self {
        case .profile: "person.crop.circle"
        case .general: "gearshape"
        case .navigation: "sidebar.left"
        case .modules: "square.grid.2x2"
        case .assistant: "bubble.left.and.text.bubble.right"
        case .radar: "dot.radiowaves.left.and.right"
        case .calendars: "calendar"
        case .integrations: "point.3.connected.trianglepath.dotted"
        case .portal: "person.badge.key"
        case .privacy: "hand.raised"
        case .log: "clock.arrow.circlepath"
        }
    }
}

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(MenuBarCapture.visibilityKey) private var showsMenuBarCapture = true

    var body: some View {
        Form {
            SZSelect(L("Aparência"), selection: value(\.appearance), value: Text(model.workspace.appearance.title)) {
                ForEach(Appearance.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            SZSelect(L("IA"), selection: value(\.aiMode), value: Text(model.workspace.aiMode.title)) {
                ForEach(AIMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Section(L("Início")) {
                @Bindable var home = model.home
                Toggle(L("Saudação com nome e frase do período"), isOn: $home.preferences.isGreetingPersonalised)
                SZSelect(L("Cena ambiente"), selection: $home.preferences.sceneMode, value: sceneTitle) {
                    Text(L("Automática")).tag(SceneMode.automatic)
                    ForEach(Scenery.allCases, id: \.self) { Text($0.title).tag(SceneMode.chosen($0)) }
                    Text(L("Desligada")).tag(SceneMode.off)
                }
                Toggle(L("Congelar movimento da cena"), isOn: $home.preferences.isSceneFrozen)
                Toggle(L("Início compacto, sem cena"), isOn: $home.preferences.isCompact)
            }
            Section {
                @Bindable var model = model
                Toggle(L("Reduzir movimento"), isOn: $model.reducesMotion)
                    .accessibilityIdentifier("settings-reduce-motion")
            } header: {
                Text(L("Movimento"))
            } footer: {
                Text(
                    L(
                        "Soma-se ao Reduzir movimento do macOS: com qualquer um ligado, as transições viram um esmaecimento curto e a cena do Início para."
                    )
                )
                .foregroundStyle(.szSecondary)
            }
            Section(L("Barra de menus")) {
                Toggle(L("Captura rápida na barra de menus"), isOn: $showsMenuBarCapture)
                    .accessibilityIdentifier("settings-menubar-capture")
            }
            Section(L("Resposta tátil")) {
                @Bindable var home = model.home
                Toggle(L("Ao concluir uma tarefa"), isOn: $home.preferences.hapticsEnabled)
            }
            SoundSettings(model: model.sound)
        }
        .szPane()
    }

    private var sceneTitle: String {
        switch model.home.preferences.sceneMode {
        case .automatic: L("Automática")
        case .off: L("Desligada")
        case .chosen(let scene): scene.title
        }
    }

    private func value<T>(_ keyPath: WritableKeyPath<Workspace, T>) -> Binding<T> {
        Binding(
            get: { model.workspace[keyPath: keyPath] },
            set: { new in model.updateWorkspace { $0[keyPath: keyPath] = new } }
        )
    }
}

/// Turning a module off is separate from hiding it in the sidebar.
struct ModuleSettings: View {
    @Environment(AppModel.self) private var model
    @State private var confirmsClientsOff = false

    var body: some View {
        Form {
            Section {
                moduleToggle(.finance)
            } footer: {
                Group {
                    Text(L("Desativar suspende novas cobranças e alertas do módulo. O histórico fica guardado."))

                }
                .foregroundStyle(.szSecondary)
            }
            Section {
                moduleToggle(.clients)
                    .szDialog(L("Desativar Clientes?"), isPresented: $confirmsClientsOff) {
                        SZChoice(L("Cancelar"), role: .cancel)
                        SZChoice(L("Desativar")) { model.setState(.disabled, for: .clients) }
                    } message: {
                        // the portal is a separate service, so turning the module off does not reach it.
                        Text(
                            L(
                                "Novas publicações, relatórios e envios ao portal param. O que já foi publicado e os acessos continuam valendo no portal até você suspender ou revogar cada acesso. Isso continua disponível em Configurações > Portal com o módulo desativado."
                            )
                        )
                    }
            } footer: {
                Group {
                    Text(
                        L(
                            "Ligado, aparece a aba Clientes em Projetos. Nada sai deste Mac sem o endereço e a chave do portal."
                        )
                    )
                }
                .foregroundStyle(.szSecondary)
            }
        }
        .szPane()
    }

    @ViewBuilder
    private func moduleToggle(_ id: ModuleID) -> some View {
        if let module = model.registry.descriptor(for: id) {
            Toggle(
                module.title,
                isOn: Binding(
                    get: { model.state(of: id) == .active },
                    set: { on in
                        if !on, id == .clients {
                            confirmsClientsOff = true
                        } else {
                            model.setState(on ? .active : .disabled, for: id)
                        }
                    }
                )
            )
        }
    }
}

/// Interface sounds and the Home ambience: both off by default, each with its own volume.
private struct SoundSettings: View {
    @Bindable var model: SoundModel

    var body: some View {
        Section {
            SZSelect(
                L("Conjunto"), selection: $model.preferences.collection,
                value: model.preferences.collection == .nature ? L("Natureza") : L("Escritório")
            ) {
                Text(L("Natureza")).tag(SoundPreferences.Collection.nature)
                Text(L("Escritório")).tag(SoundPreferences.Collection.office)
            }
            Toggle(L("Sons da interface"), isOn: $model.preferences.effectsOn)
                .accessibilityIdentifier("settings-sound-effects")
            SZSlider(L("Volume da interface"), value: $model.preferences.effectsVolume)
                .disabled(!model.preferences.effectsOn)
            Toggle(L("Som ambiente no Início"), isOn: $model.preferences.ambienceOn)
                .accessibilityIdentifier("settings-sound-ambience")
            SZSlider(L("Volume do ambiente"), value: $model.preferences.ambienceVolume)
                .disabled(!model.preferences.ambienceOn)
            SZSelect(
                L("Tocar por"), selection: $model.preferences.ambienceMinutes,
                value: model.preferences.ambienceMinutes.map { L("{1} minutos", $0) }
                    ?? L("Enquanto o Início estiver aberto")
            ) {
                Text(L("Enquanto o Início estiver aberto")).tag(Int?.none)
                ForEach([15, 30, 60], id: \.self) { Text(L("{1} minutos", $0)).tag(Int?.some($0)) }
            }
            .disabled(!model.preferences.ambienceOn)
        } header: {
            Text(L("Som"))
        } footer: {
            Text(
                model.isInstalled(model.preferences.collection)
                    ? L(
                        "Navegar, concluir, guardar, lembrar e descartar têm um som curto; o ambiente para quando o Início sai da tela, com o app oculto e em baixa energia. Nenhum estado depende só do som."
                    )
                    : L(
                        "Os sons deste conjunto não estão instalados. As opções ficam guardadas e valem assim que os arquivos forem instalados."
                    )
            )
            .foregroundStyle(.szSecondary)
        }
    }
}
