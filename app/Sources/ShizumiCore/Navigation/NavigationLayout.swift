import Foundation
import ShizumiLocalization

public struct NavigationItem: Hashable, Codable, Sendable {
    public var moduleID: ModuleID
    public var isVisible: Bool
    /// True once the user touched this item; defaults never override an explicit choice.
    public var isExplicit: Bool

    public init(moduleID: ModuleID, isVisible: Bool, isExplicit: Bool = false) {
        self.moduleID = moduleID
        self.isVisible = isVisible
        self.isExplicit = isExplicit
    }
}

/// presets change presentation only, never permissions or module operation.
public enum NavigationPreset: String, CaseIterable, Sendable {
    case essential, productivity, complete

    public var title: String {
        switch self {
        case .essential: L("Essencial")
        case .productivity: L("Produtividade")
        case .complete: L("Completo")
        }
    }

    func shows(_ id: ModuleID) -> Bool {
        switch self {
        case .essential: [.home, .activities, .schedule].contains(id)
        case .productivity: [.home, .activities, .schedule, .projects, .focus].contains(id)
        case .complete: true
        }
    }
}

/// Order and visibility of sidebar destinations. Array order is the rank.
public struct NavigationLayout: Equatable, Sendable {
    /// Includes IDs the registry does not know, kept so a downgrade or a removed module loses nothing.
    public private(set) var items: [NavigationItem]

    /// Merges what was stored with the current registry.
    /// - A fresh install (nothing stored) gets the registry defaults.
    /// - A module that appeared after the user already had a layout joins at the end:
    ///   core modules visible, optional ones hidden until the user asks, unless the module
    ///   `showsWhenAdded`. A module that moved out of another destination joins visible, since the person
    ///   already reached it there; it still shows only while it is on.
    /// - older destinations that became a current one are renamed to it, unless it is already there.
    public init(registry: ModuleRegistry, stored: [NavigationItem] = []) {
        var seen = Set<ModuleID>()
        var merged = Self.migratingLegacyIDs(stored, in: registry).filter { seen.insert($0.moduleID).inserted }
        let isFreshInstall = stored.isEmpty
        for module in registry.sidebarModules where !seen.contains(module.id) {
            let visible =
                isFreshInstall
                ? module.defaultVisible
                : module.kind == .core || module.showsWhenAdded || Self.promoted.contains(module.id)
            merged.append(NavigationItem(moduleID: module.id, isVisible: visible))
        }
        items = merged
    }

    /// Modules that used to live inside another destination and now have their own.
    static let promoted: Set<ModuleID> = [.clients]

    /// An ID the registry does not know but `Route.migrating` maps to a sidebar destination takes that
    /// destination's ID, keeping its place and visibility. When the destination is already stored the old entry
    /// goes away, so the explicit choice made on the current one wins. Other unknown IDs stay as they are.
    static func migratingLegacyIDs(_ stored: [NavigationItem], in registry: ModuleRegistry) -> [NavigationItem] {
        let sidebar = Set(registry.sidebarModules.map(\.id))
        var present = Set(stored.map(\.moduleID).filter { registry.descriptor(for: $0) != nil })
        return stored.compactMap { item in
            guard registry.descriptor(for: item.moduleID) == nil,
                case .module(let target, _) = Route.migrating(legacyID: item.moduleID.rawValue),
                sidebar.contains(target)
            else { return item }
            guard present.insert(target).inserted else { return nil }
            return NavigationItem(moduleID: target, isVisible: item.isVisible, isExplicit: item.isExplicit)
        }
    }

    /// Sidebar destinations the registry knows, in user order.
    public func knownItems(in registry: ModuleRegistry) -> [NavigationItem] {
        let sidebar = Set(registry.sidebarModules.map(\.id))
        return items.filter { sidebar.contains($0.moduleID) }
    }

    /// What the sidebar shows: known, visible and operational.
    public func visibleModules(
        in registry: ModuleRegistry,
        states: [ModuleID: OperationalState] = [:]
    ) -> [ModuleID] {
        knownItems(in: registry)
            .filter { $0.isVisible && registry.state(of: $0.moduleID, in: states) == .active }
            .map(\.moduleID)
    }

    public mutating func setVisible(_ id: ModuleID, _ visible: Bool) {
        guard let index = items.firstIndex(where: { $0.moduleID == id }) else { return }
        items[index].isVisible = visible
        items[index].isExplicit = true
    }

    /// Moves a known destination to `position` among the known destinations. Unknown IDs keep their slots.
    public mutating func move(_ id: ModuleID, to position: Int, in registry: ModuleRegistry) {
        var known = knownItems(in: registry)
        guard let from = known.firstIndex(where: { $0.moduleID == id }) else { return }
        var item = known.remove(at: from)
        item.isExplicit = true
        known.insert(item, at: min(max(position, 0), known.count))

        let sidebar = Set(registry.sidebarModules.map(\.id))
        var next = known.makeIterator()
        items = items.map { sidebar.contains($0.moduleID) ? (next.next() ?? $0) : $0 }
    }

    /// Moves a destination so it sits right before `anchor`, or at the end when `anchor` is nil.
    /// This is the shape drag and drop reports, both in the sidebar and in the customization list.
    public mutating func move(_ id: ModuleID, before anchor: ModuleID?, in registry: ModuleRegistry) {
        guard id != anchor else { return }
        let others = knownItems(in: registry).map(\.moduleID).filter { $0 != id }
        let position = anchor.flatMap { others.firstIndex(of: $0) } ?? others.count
        move(id, to: position, in: registry)
    }

    public mutating func apply(_ preset: NavigationPreset, in registry: ModuleRegistry) {
        for module in registry.sidebarModules {
            setVisible(module.id, preset.shows(module.id))
        }
    }

    /// Takes the order and visibility of a saved profile. Destinations the profile does not know keep
    /// their state and go after its own; nothing but presentation changes.
    public mutating func adopt(_ profile: NavigationProfile, in registry: ModuleRegistry) {
        let named = Set(profile.items.map(\.moduleID))
        let saved = profile.items.map {
            NavigationItem(moduleID: $0.moduleID, isVisible: $0.isVisible, isExplicit: true)
        }
        items =
            NavigationLayout(registry: registry, stored: saved + items.filter { !named.contains($0.moduleID) }).items
    }

    /// Restores presentation only. Module states, data and policies are untouched.
    public mutating func resetToDefault(in registry: ModuleRegistry) {
        let unknown = items.filter { registry.descriptor(for: $0.moduleID) == nil }
        items = NavigationLayout(registry: registry).items + unknown
    }

    /// Where the selection goes when `current` leaves the sidebar: next visible, else previous, else nothing.
    public func selection(
        afterRemoving current: ModuleID,
        in registry: ModuleRegistry,
        states: [ModuleID: OperationalState] = [:]
    ) -> ModuleID? {
        let visible = visibleModules(in: registry, states: states)
        guard let index = visible.firstIndex(of: current) else { return visible.first }
        if index + 1 < visible.count { return visible[index + 1] }
        if index > 0 { return visible[index - 1] }
        return nil
    }
}

/// A sidebar saved under a name, such as "Trabalho" or "Estudos", to switch to quickly.
/// Order and visibility only: switching never touches module states, permissions or data.
public struct NavigationProfile: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var name: String
    public var items: [NavigationItem]

    public init(id: UUID = UUID(), name: String, items: [NavigationItem]) {
        self.id = id
        self.name = name
        self.items = items
    }
}
