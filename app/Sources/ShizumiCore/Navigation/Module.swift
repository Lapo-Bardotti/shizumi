import Foundation
import ShizumiLocalization

/// Stable module identifier. A struct, not an enum, so IDs from a newer or older version survive a round trip.
public struct ModuleID: RawRepresentable, Hashable, Sendable, Codable, ExpressibleByStringLiteral,
    CustomStringConvertible
{
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }

    public var description: String { rawValue }

    public static let home: ModuleID = "home"
    public static let activities: ModuleID = "activities"
    public static let schedule: ModuleID = "schedule"
    public static let projects: ModuleID = "projects"
    public static let finance: ModuleID = "finance"
    public static let clients: ModuleID = "clients"
    public static let focus: ModuleID = "focus"
}

public struct ModuleDescriptor: Identifiable, Equatable, Sendable {
    public enum Kind: Sendable { case core, optional }

    public enum Placement: Equatable, Sendable {
        case sidebar
        /// Lives inside another destination, opened as a section of it.
        case nested(in: ModuleID)
    }

    public let id: ModuleID
    /// Portuguese text doubles as the localization key.
    public let title: String
    public let systemImage: String
    public let kind: Kind
    public let placement: Placement
    public let defaultVisible: Bool
    public let defaultState: OperationalState
    /// Modules this one cannot work without. Turning one of them off is refused while this one is on.
    public let dependencies: [ModuleID]
    /// An optional module that joins an existing sidebar visible, because the person asked for it by name.
    /// Others join hidden.
    public let showsWhenAdded: Bool

    public init(
        id: ModuleID,
        title: String,
        systemImage: String,
        kind: Kind,
        placement: Placement = .sidebar,
        defaultVisible: Bool = true,
        defaultState: OperationalState = .active,
        dependencies: [ModuleID] = [],
        showsWhenAdded: Bool = false
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.kind = kind
        self.placement = placement
        self.defaultVisible = defaultVisible
        self.defaultState = defaultState
        self.dependencies = dependencies
        self.showsWhenAdded = showsWhenAdded
    }

    /// Where the app opens this module: its own destination, or a section of the one it lives in.
    public var route: Route {
        switch placement {
        case .sidebar: .module(id)
        case .nested(let parent): .module(parent, section: id.rawValue)
        }
    }
}

/// operation is independent from visibility. Hiding never disables.
public enum OperationalState: String, Codable, Sendable {
    case active, disabled
}

public enum ModuleError: Error, Equatable {
    /// Core modules can be hidden but never turned off.
    case cannotDisableCoreModule(ModuleID)
    case unknownModule(ModuleID)
    /// Turning on a module whose dependency is off.
    case missingDependency(ModuleID, needs: ModuleID)
    /// Turning off a module another active module depends on.
    case requiredBy(ModuleID, dependent: ModuleID)
}

/// Central catalogue of internal modules. Not a third-party plugin system.
public struct ModuleRegistry: Sendable {
    /// Declaration order is the default sidebar order.
    public let modules: [ModuleDescriptor]

    public init(modules: [ModuleDescriptor]) {
        self.modules = modules
    }

    public static let standard = ModuleRegistry(modules: [
        // Icons name what each destination shows: the ambient window, a task list, a timeline, folders, money received.
        ModuleDescriptor(id: .home, title: L("Início"), systemImage: "sun.horizon", kind: .core),
        ModuleDescriptor(id: .activities, title: L("Atividades"), systemImage: "checklist", kind: .core),
        ModuleDescriptor(id: .schedule, title: L("Cronograma"), systemImage: "calendar.day.timeline.left", kind: .core),
        ModuleDescriptor(id: .projects, title: L("Projetos"), systemImage: "folder", kind: .core),
        ModuleDescriptor(id: .finance, title: L("Financeiro"), systemImage: "banknote", kind: .optional),
        // The portal needs a server, so it starts disabled until the owner configures it.
        ModuleDescriptor(
            id: .clients, title: L("Clientes"), systemImage: "person.2", kind: .optional,
            defaultState: .disabled, dependencies: [.projects]
        ),
        // Pomodoro and breathing. It joins sidebars saved before it existed.
        ModuleDescriptor(id: .focus, title: L("Foco"), systemImage: "wind", kind: .optional, showsWhenAdded: true),
    ])

    public var sidebarModules: [ModuleDescriptor] {
        modules.filter { $0.placement == .sidebar }
    }

    public func descriptor(for id: ModuleID) -> ModuleDescriptor? {
        modules.first { $0.id == id }
    }

    /// Effective state: the stored choice, or the module default.
    public func state(of id: ModuleID, in states: [ModuleID: OperationalState]) -> OperationalState {
        states[id] ?? descriptor(for: id)?.defaultState ?? .disabled
    }

    /// - Parameter states: the stored states, to check dependencies against.
    public func validateStateChange(
        _ id: ModuleID, to state: OperationalState, states: [ModuleID: OperationalState] = [:]
    ) throws(ModuleError) {
        guard let descriptor = descriptor(for: id) else { throw .unknownModule(id) }
        switch state {
        case .disabled:
            if descriptor.kind == .core { throw .cannotDisableCoreModule(id) }
            if let dependent = modules.first(where: {
                $0.dependencies.contains(id) && self.state(of: $0.id, in: states) == .active
            }) {
                throw .requiredBy(id, dependent: dependent.id)
            }
        case .active:
            if let missing = descriptor.dependencies.first(where: { self.state(of: $0, in: states) != .active }) {
                throw .missingDependency(id, needs: missing)
            }
        }
    }
}
