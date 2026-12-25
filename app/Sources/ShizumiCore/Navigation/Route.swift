import Foundation

/// A place the app can open: a destination, the assistant panel or a settings section.
public enum Route: Equatable, Sendable {
    case module(ModuleID, section: String? = nil)
    case assistant
    case settings(section: SettingsSection)

    /// Maps destinations that existed in the older navigation to their current home.
    /// Unknown IDs return nil so the caller can fall back without opening anything by accident.
    public static func migrating(legacyID: String) -> Route? {
        switch legacyID {
        case "inbox": .module(.home, section: "triage")
        case "chat": .assistant
        case "agenda": .module(.schedule, section: "calendar")
        // The audit timeline once called "Atividade" is the Log tab of Settings.
        case "activity": .settings(section: .log)
        case "home", "activities", "schedule", "projects", "finance", "clients": .module(ModuleID(rawValue: legacyID))
        default: nil
        }
    }
}

/// The sections of Settings, in their order.
public enum SettingsSection: String, Sendable, CaseIterable {
    case profile, general, navigation, modules, assistant, radar, calendars, integrations, portal, privacy, log
}
