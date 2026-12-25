import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// Content area for the selected destination.
struct DestinationView: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: ModuleID?
    @Binding var isCustomizing: Bool
    @State private var isSearching = false

    private var moduleID: ModuleID? { selection }

    var body: some View {
        // The page gets a fresh identity per destination so it plays its entrance, and the switch itself
        // never animates: the page that leaves is gone before the next one comes in.
        page
            .pageEntrance()
            .modifier(ToolbarSurface())
            .id(moduleID)
            .modifier(PageSearch(selection: moduleID, model: model, isSearching: $isSearching))
            .transaction(value: moduleID) {
                $0.animation = nil
                $0.disablesAnimations = true
            }
    }

    /// The action only while its destination is in the sidebar, so the Home never links to a hidden one.
    private func visible(_ id: ModuleID, _ action: @escaping () -> Void) -> (() -> Void)? {
        model.visibleModules.contains { $0.id == id } ? action : nil
    }

    @ViewBuilder private var page: some View {
        if moduleID == .home {
            // Fades its own scroll content, so the landscape behind it stays whole.
            homePage
        } else {
            otherPage.modifier(FullScreenToolbarFade())
        }
    }

    private var homePage: some View {
        HomeView(
            model: model.home, assistant: model.assistant, github: model.github,
            // A hidden Finance keeps its cards off the Home.
            finance: model.visibleModules.contains { $0.id == .finance } ? model.finance : nil,
            openFinance: { selection = .finance },
            newTask: visible(.activities) {
                model.activities.requestsNewTask = true
                selection = .activities
            },
            newProject: visible(.projects) {
                model.projects.requestsNewProject = true
                selection = .projects
            },
            openCalendar: visible(.schedule) {
                model.schedule.layout.mode = .calendar
                selection = .schedule
            },
            openProjects: visible(.projects) { selection = .projects },
            openTask: { taskID in
                // Same record, shown where it is worked on.
                model.activities.inspectedTaskID = taskID
                model.activities.selection = [taskID]
                selection = .activities
            },
            focus: model.visibleModules.contains { $0.id == .focus } ? model.focus : nil,
            openFocus: { selection = .focus })
    }

    @ViewBuilder private var otherPage: some View {
        if moduleID == .activities {
            ActivitiesView(model: model.activities, github: model.github, isSearching: $isSearching)
        } else if moduleID == .schedule {
            // The same task and the same inspector as Activities; no copy lives here.
            // The work log belongs to Clients, so a commitment offers it only with the module on.
            ScheduleView(
                model: model.schedule, clients: model.state(of: .clients) == .active ? model.clients : nil,
                calendars: model.calendars
            ) { taskID in
                model.activities.inspectedTaskID = taskID
            }
        } else if moduleID == .projects {
            // Shortcuts open the other destinations cut to the project; the records are the same.
            ProjectsView(
                model: model.projects, showsClients: model.state(of: .clients) == .active, clients: model.clients,
                finance: model.finance, github: model.github, assistant: model.assistant
            ) { jump in
                switch jump {
                case .activities(let filter):
                    model.activities.filter = filter
                    selection = .activities
                case .schedule(let filter):
                    model.schedule.filter = filter
                    selection = .schedule
                case .task(let id):
                    model.activities.inspectedTaskID = id
                    model.activities.selection = [id]
                    selection = .activities
                case .finance(let id):
                    var filter = FinanceFilter()
                    filter.period = .all
                    filter.projectIDs = [id]
                    model.finance.filter = filter
                    model.finance.tab = .income
                    selection = .finance
                case .clients:
                    selection = .clients
                }
            }
        } else if moduleID == .clients {
            ClientsView(model: model.clients)
        } else if moduleID == .finance {
            FinanceView(model: model.finance)
        } else if moduleID == .focus {
            FocusView(
                model: model.focus,
                openTask: visible(.activities) {
                    guard let id = model.focus.task?.id else { return }
                    model.activities.inspectedTaskID = id
                    model.activities.selection = [id]
                    selection = .activities
                })
        } else if let module = moduleID.flatMap(model.registry.descriptor(for:)) {
            UnavailableDestinationView(module: module)
        } else {
            // Every destination hidden: a neutral state with the way back.
            ContentUnavailableView {
                Label(L("Nenhum destino na sidebar"), systemImage: "sidebar.left")
            } description: {
                Text(L("Todos os destinos estão ocultos. Seus dados continuam guardados."))
            } actions: {
                Button(L("Personalizar sidebar…")) { isCustomizing = true }
            }
        }
    }
}

/// Shown for a module without a screen.
private struct UnavailableDestinationView: View {
    let module: ModuleDescriptor

    var body: some View {
        ContentUnavailableView {
            Label(module.title, systemImage: module.systemImage)
        } description: {
            Text(L("Este destino não está disponível."))
        }
    }
}

/// On macOS 26 the toolbar shows a grey hard pocket over the page unless a scroll view touches the top edge.
/// Every page gets an empty scroll view behind it, so the theme runs up to the toolbar.
private struct ToolbarSurface: ViewModifier {
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .background {
                // Disabled scrolling does not count, so it stays enabled with nothing to scroll. The system
                // picks the scroll view only when one is inserted, so a new width (the sidebar opening)
                // inserts it again.
                ScrollView { Color.clear }
                    .scrollBounceBehavior(.basedOnSize)
                    .accessibilityHidden(true)
                    .id(width)
            }
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width
            } action: {
                width = $0
            }
    }
}

/// The window's only search field. AppKit allows one search item per toolbar and SwiftUI adds one per
/// `.searchable`, so two pages each with their own crashed the app ("already contains an item with the
/// identifier com.apple.SwiftUI.search") when both were in the window for a moment. Here the field
/// stays put while the page under it changes; only its text and prompt follow the page.
private struct PageSearch: ViewModifier {
    let selection: ModuleID?
    let model: AppModel
    @Binding var isSearching: Bool

    func body(content: Content) -> some View {
        if let text {
            content.searchable(text: text, isPresented: $isSearching, placement: .toolbar, prompt: Text(prompt))
        } else {
            content
        }
    }

    private var text: Binding<String>? {
        switch selection {
        case .activities: Binding(get: { model.activities.filter.text }, set: { model.activities.filter.text = $0 })
        case .schedule: Binding(get: { model.schedule.filter.text }, set: { model.schedule.filter.text = $0 })
        case .projects: Binding(get: { model.projects.searchText }, set: { model.projects.searchText = $0 })
        default: nil
        }
    }

    private var prompt: String { selection == .projects ? L("Buscar em notas e arquivos") : L("Buscar tarefas") }
}
