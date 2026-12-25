import Testing

@testable import ShizumiCore

@Suite("Navigation layout")
struct NavigationLayoutTests {
    let registry = ModuleRegistry.standard

    @Test("the complete default offers six destinations, Foco included")
    func defaultOrder() {
        let layout = NavigationLayout(registry: registry)
        #expect(layout.visibleModules(in: registry) == [.home, .activities, .schedule, .projects, .finance, .focus])
    }

    @Test("hiding the active destination selects the next one, then the previous, then nothing")
    func selectionAfterHiding() {
        var layout = NavigationLayout(registry: registry)
        #expect(layout.selection(afterRemoving: .schedule, in: registry) == .projects)
        #expect(layout.selection(afterRemoving: .finance, in: registry) == .focus)
        #expect(layout.selection(afterRemoving: .focus, in: registry) == .finance)

        for id in [ModuleID.home, .activities, .projects, .finance, .focus] { layout.setVisible(id, false) }
        #expect(layout.selection(afterRemoving: .schedule, in: registry) == nil)
    }

    @Test("hiding every destination leaves an empty sidebar and keeps the items recoverable")
    func hideAll() {
        var layout = NavigationLayout(registry: registry)
        for module in registry.sidebarModules { layout.setVisible(module.id, false) }
        #expect(layout.visibleModules(in: registry).isEmpty)
        #expect(layout.knownItems(in: registry).count == 7)
    }

    @Test("moving reorders known destinations and leaves unknown IDs where they were")
    func moveKeepsUnknownIDs() {
        let stored = [
            NavigationItem(moduleID: .home, isVisible: true),
            NavigationItem(moduleID: "future-module", isVisible: true),
            NavigationItem(moduleID: .activities, isVisible: true),
        ]
        var layout = NavigationLayout(registry: registry, stored: stored)
        layout.move(.activities, to: 0, in: registry)

        #expect(layout.items.map(\.moduleID).prefix(3) == [.activities, "future-module", .home])
        #expect(!layout.visibleModules(in: registry).contains("future-module"))
    }

    @Test("moving before an anchor matches what drag and drop reports")
    func moveBeforeAnchor() {
        var layout = NavigationLayout(registry: registry)
        layout.move(.finance, before: .activities, in: registry)
        #expect(layout.visibleModules(in: registry) == [.home, .finance, .activities, .schedule, .projects, .focus])

        layout.move(.home, before: nil, in: registry)
        #expect(layout.visibleModules(in: registry).last == .home)

        let unchanged = layout
        layout.move(.home, before: .home, in: registry)
        #expect(layout == unchanged)
    }

    @Test("a module added after the user has a layout: core appears, optional stays hidden")
    func newModulesRespectExistingLayout() {
        let stored = [NavigationItem(moduleID: .home, isVisible: true, isExplicit: true)]
        let layout = NavigationLayout(registry: registry, stored: stored)
        let visible = layout.visibleModules(in: registry)
        #expect(visible.contains(.activities))
        #expect(!visible.contains(.finance))
        // Focus was asked for by name, so it shows up in a sidebar saved before it existed.
        #expect(visible.contains(.focus))
    }

    @Test("duplicated stored IDs collapse to the first occurrence")
    func duplicatesAreRemoved() {
        let stored = [
            NavigationItem(moduleID: .home, isVisible: false),
            NavigationItem(moduleID: .home, isVisible: true),
        ]
        let layout = NavigationLayout(registry: registry, stored: stored)
        #expect(layout.items.filter { $0.moduleID == .home }.count == 1)
        #expect(!layout.visibleModules(in: registry).contains(.home))
    }

    @Test(
        "presets change visibility only",
        arguments: [
            (NavigationPreset.essential, [ModuleID.home, .activities, .schedule]),
            (.productivity, [.home, .activities, .schedule, .projects, .focus]),
            (.complete, [.home, .activities, .schedule, .projects, .finance, .focus]),
        ])
    func presets(preset: NavigationPreset, expected: [ModuleID]) {
        var layout = NavigationLayout(registry: registry)
        layout.apply(preset, in: registry)
        #expect(layout.visibleModules(in: registry) == expected)
    }

    @Test("the complete preset does not show a disabled module")
    func completeDoesNotEnable() {
        var layout = NavigationLayout(registry: registry)
        layout.apply(.complete, in: registry)
        let visible = layout.visibleModules(in: registry, states: [.finance: .disabled])
        #expect(!visible.contains(.finance))
    }

    @Test("restoring the default keeps unknown IDs and resets order and visibility")
    func reset() {
        var layout = NavigationLayout(
            registry: registry, stored: [NavigationItem(moduleID: "future-module", isVisible: true)]
        )
        layout.setVisible(.home, false)
        layout.move(.finance, to: 0, in: registry)
        layout.resetToDefault(in: registry)

        #expect(layout.visibleModules(in: registry) == [.home, .activities, .schedule, .projects, .finance, .focus])
        #expect(layout.items.contains { $0.moduleID == "future-module" })
    }
}

@Suite("Modules and routes")
struct ModuleTests {
    let registry = ModuleRegistry.standard

    @Test("core modules cannot be disabled, optional ones can")
    func disableRules() throws {
        #expect(throws: ModuleError.cannotDisableCoreModule(.activities)) {
            try registry.validateStateChange(.activities, to: .disabled)
        }
        try registry.validateStateChange(.finance, to: .disabled)
        #expect(throws: ModuleError.unknownModule("nope")) {
            try registry.validateStateChange("nope", to: .active)
        }
    }

    @Test("Clientes is its own destination, starts disabled and shows only while on")
    func clientsModule() {
        #expect(registry.sidebarModules.contains { $0.id == .clients })
        #expect(registry.state(of: .clients, in: [:]) == .disabled)
        #expect(registry.state(of: .clients, in: [.clients: .active]) == .active)
        let fresh = NavigationLayout(registry: registry)
        #expect(!fresh.visibleModules(in: registry).contains(.clients))
        #expect(fresh.visibleModules(in: registry, states: [.clients: .active]).suffix(2) == [.clients, .focus])
    }

    @Test("a layout from before Clientes left Projetos gets it visible, shown once the module is on")
    func clientsJoinsStoredLayout() {
        let stored = registry.sidebarModules.filter { $0.id != .clients }.map {
            NavigationItem(moduleID: $0.id, isVisible: true)
        }
        let layout = NavigationLayout(registry: registry, stored: stored)
        #expect(layout.items.last == NavigationItem(moduleID: .clients, isVisible: true))
        #expect(!layout.visibleModules(in: registry).contains(.clients))
        #expect(layout.visibleModules(in: registry, states: [.clients: .active]).contains(.clients))
    }

    @Test(
        "older destinations map to their current home",
        arguments: [
            ("inbox", Route.module(.home, section: "triage")),
            ("chat", .assistant),
            ("agenda", .module(.schedule, section: "calendar")),
            ("clients", .module(.clients)),
            ("activity", .settings(section: .log)),
            ("finance", .module(.finance)),
        ])
    func legacyRoutes(legacy: String, expected: Route) {
        #expect(Route.migrating(legacyID: legacy) == expected)
    }

    @Test("an unknown legacy route opens nothing")
    func unknownLegacyRoute() {
        #expect(Route.migrating(legacyID: "plugins") == nil)
    }

    @Test("adopting a profile takes its order and visibility and keeps destinations it does not name")
    func adoptProfile() {
        let profile = NavigationProfile(
            name: "Estudos",
            items: [
                NavigationItem(moduleID: .projects, isVisible: true), NavigationItem(moduleID: .home, isVisible: true),
                NavigationItem(moduleID: .finance, isVisible: false),
            ])
        var layout = NavigationLayout(registry: registry)
        layout.adopt(profile, in: registry)
        #expect(layout.visibleModules(in: registry) == [.projects, .home, .activities, .schedule, .focus])
        #expect(layout.items.allSatisfy { !profile.items.map(\.moduleID).contains($0.moduleID) || $0.isExplicit })
    }

    @Test("every module has a route")
    func routes() {
        #expect(registry.descriptor(for: .finance)?.route == .module(.finance))
        #expect(registry.descriptor(for: .clients)?.route == .module(.clients))
        #expect(registry.descriptor(for: .clients)?.route == Route.migrating(legacyID: "clients"))
        #expect(registry.descriptor(for: .clients)?.dependencies == [.projects])
    }

    @Test("a module cannot be turned on without its dependencies, nor a dependency off under an active module")
    func dependencies() throws {
        let registry = ModuleRegistry(modules: [
            ModuleDescriptor(id: "notes", title: "Notas", systemImage: "note", kind: .optional),
            ModuleDescriptor(
                id: "journal", title: "Diário", systemImage: "book", kind: .optional, defaultState: .disabled,
                dependencies: ["notes"]),
        ])
        #expect(throws: ModuleError.missingDependency("journal", needs: "notes")) {
            try registry.validateStateChange("journal", to: .active, states: ["notes": .disabled])
        }
        try registry.validateStateChange("journal", to: .active)
        #expect(throws: ModuleError.requiredBy("notes", dependent: "journal")) {
            try registry.validateStateChange("notes", to: .disabled, states: ["journal": .active])
        }
        try registry.validateStateChange("notes", to: .disabled)
    }

    @Test("an older layout opens with its destinations renamed, in place, without duplicates")
    func legacyLayout() {
        let stored = [
            NavigationItem(moduleID: "agenda", isVisible: false, isExplicit: true),
            NavigationItem(moduleID: "inbox", isVisible: true),
            NavigationItem(moduleID: .home, isVisible: false, isExplicit: true),
            NavigationItem(moduleID: "chat", isVisible: true),
            NavigationItem(moduleID: .projects, isVisible: true),
        ]
        let layout = NavigationLayout(registry: registry, stored: stored)
        let known = layout.knownItems(in: registry)
        #expect(known.map(\.moduleID) == [.schedule, .home, .projects, .activities, .finance, .clients, .focus])
        // The choices made in an older version survive the rename; the old Inbox does not beat Home.
        #expect(known[0] == NavigationItem(moduleID: .schedule, isVisible: false, isExplicit: true))
        #expect(known[1].isVisible == false)
        // A destination that became the assistant panel is not a sidebar entry, and is kept for a downgrade.
        #expect(layout.items.contains { $0.moduleID == "chat" })
        #expect(!layout.items.contains { $0.moduleID == "inbox" || $0.moduleID == "agenda" })
    }
}
