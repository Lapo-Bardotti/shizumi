import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// Destinations in user order, with the two utility actions pinned to the footer.
/// Shizumi look: the stone and the name on top, the active item on soft moss with a moss rule at its left.
/// One bar that narrows into a rail of icons and widens back, sliding: the button at the top or ⌃⌘S switches it.
/// It is the first view of the window's row (RootView), not a split view column, because the floating sidebar of
/// macOS 26 keeps a width of its own and only shows or hides.
struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: ModuleID?
    @Binding var isCustomizing: Bool
    @Binding var isCollapsed: Bool
    @Environment(\.palette) private var palette

    static let expandedWidth: CGFloat = 216
    /// Room for the window's three buttons, which FullScreenToolbarSurface centres on the rail.
    static let collapsedWidth: CGFloat = 80
    /// The rows' side margin.
    private static let inset: CGFloat = Spacing.m

    /// The change of width (applied in RootView), slow enough to see the bar slide and the names fold away.
    static let animation = Animation.spring(duration: 0.42, bounce: 0.12)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(model.visibleModules) { module in
                    let active = selection == module.id
                    Button {
                        selection = module.id
                    } label: {
                        SidebarRow(
                            title: module.title, systemImage: module.systemImage, isActive: active,
                            isRail: isCollapsed, status: status(of: module.id))
                    }
                    .buttonStyle(.plain)
                    .help(isCollapsed ? status(of: module.id).map { "\(module.title) · \($0)" } ?? module.title : "")
                    .accessibilityLabel(module.title)
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .accessibilityIdentifier("sidebar-\(module.id.rawValue)")
                    .contextMenu {
                        Button(L("Ocultar {1}", module.title)) {
                            selection = model.setVisible(module.id, false, current: selection)
                        }
                        Divider()
                        profileMenu
                        Button(L("Personalizar sidebar…")) { isCustomizing = true }
                    }
                }
                favorites
            }
            .padding(.horizontal, Self.inset)
        }
        .scrollIndicators(.never)
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .frame(width: isCollapsed ? Self.collapsedWidth : Self.expandedWidth, alignment: .leading)
        // Names that do not fit yet slide under the edge instead of spilling over the content.
        .clipped()
        .background(palette.sidebar.ignoresSafeArea())
        .overlay(alignment: .trailing) {
            Rectangle().fill(palette.divider).frame(width: 1).ignoresSafeArea()
        }
        .onMoveCommand { direction in
            guard direction == .up || direction == .down else { return }
            let ids = model.visibleModules.map(\.id)
            guard let current = selection, let index = ids.firstIndex(of: current) else { return }
            let next = index + (direction == .up ? -1 : 1)
            if ids.indices.contains(next) { selection = ids[next] }
        }
        .contextMenu {
            profileMenu
            Button(L("Personalizar sidebar…")) { isCustomizing = true }
        }
    }

    /// The pomodoro or breathing clock beside Focus while one runs.
    private func status(of id: ModuleID) -> String? {
        id == .focus ? model.focus.shortStatus : nil
    }

    /// The logotype, and the button that collapses or expands the bar. On the rail the button goes under the stone.
    private var header: some View {
        let layout =
            isCollapsed
            ? AnyLayout(VStackLayout(alignment: .center, spacing: Spacing.s))
            : AnyLayout(HStackLayout(alignment: .center, spacing: Spacing.s))
        return layout {
            BrandLogotype(showsName: !isCollapsed)
            if !isCollapsed { Spacer(minLength: 0) }
            Button {
                isCollapsed.toggle()
            } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(palette.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(isCollapsed ? L("Expandir barra lateral (⌃⌘S)") : L("Recolher barra lateral (⌃⌘S)"))
            .accessibilityLabel(isCollapsed ? L("Expandir barra lateral") : L("Recolher barra lateral"))
            .accessibilityIdentifier("sidebar-toggle")
        }
        .frame(maxWidth: .infinity, alignment: isCollapsed ? .center : .leading)
        .padding(.horizontal, isCollapsed ? Spacing.s : Spacing.l)
        .padding(.top, Spacing.s)
        .padding(.bottom, Spacing.l)
    }

    /// Projects pinned from their context menu, while Projects is in the sidebar.
    @ViewBuilder
    private var favorites: some View {
        let pinned = model.sidebarFavorites
        if !pinned.isEmpty {
            ZStack(alignment: .leading) {
                Rectangle().fill(palette.divider).frame(height: 1).opacity(isCollapsed ? 1 : 0)
                Text(L("Favoritos"))
                    .font(.szMeta.weight(.semibold))
                    .foregroundStyle(palette.secondary)
                    .fixedSize()
                    .padding(.leading, Spacing.m)
                    .opacity(isCollapsed ? 0 : 1)
            }
            .frame(height: 28, alignment: .leading)
            .padding(.top, Spacing.l)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L("Favoritos"))
            .accessibilityAddTraits(.isHeader)
            ForEach(pinned) { project in
                Button {
                    model.projects.open(project.id)
                    selection = .projects
                } label: {
                    SidebarRow(
                        title: project.name, systemImage: "folder", isActive: false, isRail: isCollapsed,
                        isSmall: true)
                }
                .buttonStyle(.plain)
                .help(isCollapsed ? project.name : "")
                .accessibilityLabel(project.name)
                .contextMenu {
                    Button(L("Remover dos favoritos")) { model.projects.toggleFavorite(project.id) }
                }
            }
        }
    }

    /// Quick switch between saved sidebars. Absent until one is saved.
    @ViewBuilder
    private var profileMenu: some View {
        if !model.profiles.isEmpty {
            Menu(L("Perfil de navegação")) {
                ForEach(model.profiles) { profile in
                    Button(profile.name) { model.applyProfile(profile.id) }
                }
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 2) {
            SettingsLink {
                SidebarRow(title: L("Configurações"), systemImage: "gearshape", isActive: false, isRail: isCollapsed)
            }
            .help(isCollapsed ? L("Configurações (⌘,)") : "")
            .accessibilityLabel(L("Configurações"))
            Button {
                isCustomizing = true
            } label: {
                SidebarRow(
                    title: L("Personalizar sidebar"), systemImage: "slider.horizontal.3", isActive: false,
                    isRail: isCollapsed, isSmall: true)
            }
            .help(isCollapsed ? L("Personalizar sidebar") : "")
            .accessibilityLabel(L("Personalizar sidebar"))
        }
        .buttonStyle(.plain)
        .padding(.top, Spacing.s)
        .overlay(alignment: .top) { Rectangle().fill(palette.divider).frame(height: 1) }
        .padding(.horizontal, Self.inset)
        .padding(.bottom, Spacing.m)
    }
}

/// One line of the sidebar. The icon keeps its place on the left and the name stays laid out at full length: as the
/// bar narrows the icon slides to the rail's centre and the name fades and slips under the edge, so the bar
/// deforms instead of jumping between two layouts.
private struct SidebarRow: View {
    let title: String
    let systemImage: String
    let isActive: Bool
    let isRail: Bool
    var isSmall = false
    /// A clock running in this destination, such as the pomodoro in Focus: at the row's end on the bar, a moss dot
    /// on the icon on the rail.
    var status: String? = nil
    @Environment(\.palette) private var palette

    /// On the rail the icon's 20 pt sit in the middle of the row.
    private var leading: CGFloat {
        isRail ? (SidebarView.collapsedWidth - 2 * Spacing.m - 20) / 2 : Spacing.m
    }

    var body: some View {
        HStack(spacing: Spacing.m - 1) {
            Image(systemName: systemImage)
                .font(.system(size: isSmall ? 14 : 16, weight: .light))
                .foregroundStyle(isActive || status != nil ? palette.accent : palette.secondary)
                .frame(width: 20)
                .overlay(alignment: .topTrailing) {
                    if status != nil {
                        Circle().fill(palette.accent).frame(width: 6, height: 6).offset(x: 4, y: -2)
                            .opacity(isRail ? 1 : 0)
                    }
                }
                .accessibilityHidden(true)
            Text(title)
                .font(isSmall ? .szBody : .szNavigation)
                .foregroundStyle(palette.title)
                .lineLimit(1)
                .fixedSize()
                .opacity(isRail ? 0 : 1)
                .blur(radius: isRail ? 3 : 0)
                .offset(x: isRail ? -8 : 0)
        }
        .padding(.leading, leading)
        // No minimum: the name's full length must not make the row, and so the rail, wider than the bar.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .trailing) {
            if let status {
                Text(verbatim: status)
                    .font(.szMeta.monospacedDigit())
                    .foregroundStyle(.szSecondary)
                    .fixedSize()
                    .padding(.trailing, Spacing.m)
                    .opacity(isRail ? 0 : 1)
            }
        }
        .frame(height: isSmall ? 32 : 36)
        .clipped()
        .accessibilityValue(status.map { L("{1} restantes", $0) } ?? "")
        .background(isActive ? palette.sidebarSelected : .clear, in: .rect(cornerRadius: Radius.card))
        // The moss rule marks the active item without relying on the fill alone.
        .overlay(alignment: .leading) {
            if isActive {
                RoundedRectangle(cornerRadius: 1.5).fill(palette.accent).frame(width: 3, height: 20)
            }
        }
        .contentShape(.rect)
    }
}
