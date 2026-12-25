import Foundation

public enum Appearance: String, Codable, Sendable, CaseIterable {
    /// Forest is a dark green theme chosen by name.
    case system, light, dark, forest
}

/// the three AI modes. `off` must leave every manual flow working.
public enum AIMode: String, Codable, Sendable, CaseIterable {
    case off, local, cloud
}

public struct Workspace: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<Workspace>

    public var id: ID
    /// Optional: the greeting works without a name.
    public var treatmentName: String?
    public var languageCode: String
    public var timeZoneIdentifier: String
    public var appearance: Appearance
    public var aiMode: AIMode
    /// Manual city for weather; nil means the scene uses a chosen scenario.
    public var city: String?
    public var onboardingCompletedAt: Date?
    public var createdAt: Date

    public init(
        id: ID = ID(),
        treatmentName: String? = nil,
        languageCode: String = "pt-BR",
        timeZoneIdentifier: String = TimeZone.current.identifier,
        appearance: Appearance = .system,
        aiMode: AIMode = .off,
        city: String? = nil,
        onboardingCompletedAt: Date? = nil,
        createdAt: Date
    ) {
        self.id = id
        self.treatmentName = treatmentName
        self.languageCode = languageCode
        self.timeZoneIdentifier = timeZoneIdentifier
        self.appearance = appearance
        self.aiMode = aiMode
        self.city = city
        self.onboardingCompletedAt = onboardingCompletedAt
        self.createdAt = createdAt
    }
}
