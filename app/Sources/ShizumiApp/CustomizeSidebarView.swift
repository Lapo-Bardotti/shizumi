import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// Order and visibility of destinations, by mouse or keyboard.
/// A sheet over the window, and a pane of Settings where it has no "Concluir".
struct CustomizeSidebarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @Binding var selection: ModuleID?
    var isSheet = true
    @State private var isNamingProfile = false
    @State private var profileName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                // In Settings the pane already has its title.
                if isSheet {
                    Text(L("Personalizar sidebar")).font(.szHomeTitle).foregroundStyle(palette.title)
                }
                Text(L("Ocultar um destino não apaga dados nem desliga o módulo."))
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
            }

            // A list only for the drag that reorders it; what it draws is the theme's.
            List {
                ForEach(model.sidebarEntries) { entry in
                    row(entry)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
                .onMove { model.moveEntry(fromOffsets: $0, toOffset: $1) }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            // The system insets the rows by this much; without it they line up with the text above.
            .padding(.horizontal, -Spacing.s)

            HStack {
                SZMenu(L("Aplicar preset")) {
                    ForEach(NavigationPreset.allCases, id: \.self) { preset in
                        SZChoice(preset.title) { model.apply(preset) }
                    }
                }
                SZMenu(L("Perfis")) {
                    if !model.profiles.isEmpty {
                        Section {
                            ForEach(model.profiles) { profile in
                                SZChoice(profile.name) { model.applyProfile(profile.id) }
                            }
                        }
                    }
                    SZChoice(L("Salvar como perfil…")) {
                        profileName = model.currentProfile?.name ?? ""
                        isNamingProfile = true
                    }
                    ForEach(model.profiles) { profile in
                        SZChoice(L("Apagar {1}", profile.name), role: .destructive) { model.deleteProfile(profile.id) }
                    }
                }
                .accessibilityIdentifier("navigation-profiles")
                Button(L("Restaurar padrão")) { model.resetLayout() }
                Spacer()
                // The sheet has its own undo stack, so this goes through the model to the window's.
                Button(L("Desfazer")) { model.undo() }
                    .disabled(!model.canUndo)
                if isSheet {
                    Button(L("Concluir")) { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(.horizontal, isSheet ? Spacing.xl : Spacing.xxl)
        .padding(.top, isSheet ? Spacing.xl : 0)
        .padding(.bottom, Spacing.xl)
        .frame(width: isSheet ? 560 : nil, height: isSheet ? 420 : nil)
        .controlSize(.small).szSurface()
        .szDialog(L("Salvar sidebar como perfil"), isPresented: $isNamingProfile) {
            SZChoice(L("Cancelar"), role: .cancel)
            SZChoice(L("Salvar")) { model.saveProfile(named: profileName) }
                .keyboardShortcut(.defaultAction)
                .disabled(profileName.trimmedOrNil == nil)
        } message: {
            TextField(L("Nome, como Trabalho ou Estudos"), text: $profileName)
            Text(L("Guarda só a ordem e o que aparece. Trocar de perfil não muda dados, módulos nem permissões."))
        }
        .onChange(of: model.visibleModules.map(\.id)) { _, visible in
            if let current = selection, !visible.contains(current) { selection = visible.first }
        }
    }

    private func row(_ entry: SidebarEntry) -> some View {
        let entries = model.sidebarEntries
        let index = entries.firstIndex(of: entry) ?? 0
        let title = entry.descriptor.title

        return HStack(spacing: Spacing.m) {
            Image(systemName: entry.descriptor.systemImage)
                .font(.system(size: 16, weight: .light))
                .frame(width: 24)
                .accessibilityHidden(true)
            Text(title).font(.szBody)
            if !entry.isOperational {
                Text(L("Desativado"))
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
            }
            Spacer()
            // Icon-only controls keep their full name for VoiceOver and tooltips.
            Group {
                Button {
                    model.nudge(entry.id, by: -1)
                } label: {
                    Label(L("Mover {1} para cima", title), systemImage: "chevron.up")
                }
                .disabled(index == 0)
                .help(L("Mover {1} para cima", title))
                Button {
                    model.nudge(entry.id, by: 1)
                } label: {
                    Label(L("Mover {1} para baixo", title), systemImage: "chevron.down")
                }
                .disabled(index == entries.count - 1)
                .help(L("Mover {1} para baixo", title))
            }
            .buttonStyle(SZIconButtonStyle())
            Toggle(
                L("Mostrar {1}", title),
                isOn: Binding(
                    get: { entry.isVisible },
                    set: { selection = model.setVisible(entry.id, $0, current: selection) }
                )
            )
            .toggleStyle(SZSwitchStyle())
            .labelsHidden()
        }
        .foregroundStyle(palette.title)
        .padding(.vertical, Spacing.s)
        .overlay(alignment: .bottom) { Rectangle().fill(palette.title.opacity(0.08)).frame(height: 1) }
    }
}
