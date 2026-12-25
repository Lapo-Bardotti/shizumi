import Foundation

/// Interface sounds and the Home ambience: off by default, their own
/// volumes, a soft fade, an optional timer, paused while the Home is not on screen. Never the only signal
/// of a state: every cue plays next to a visible change.
public struct SoundPreferences: Codable, Equatable, Sendable {
    /// Two sets of real-world sounds generated for the app.
    public enum Collection: String, Codable, CaseIterable, Sendable {
        case nature, office
    }

    public var collection: Collection = .nature
    public var effectsOn = false
    public var effectsVolume = 0.5
    public var ambienceOn = false
    public var ambienceVolume = 0.35
    /// Minutes of ambience per visit to the Home; nil plays while the Home is on screen.
    public var ambienceMinutes: Int?

    public init() {}

    // Every field is optional on read, so a preference added later never resets the saved ones.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = SoundPreferences()
        collection = try container.decodeIfPresent(Collection.self, forKey: .collection) ?? defaults.collection
        effectsOn = try container.decodeIfPresent(Bool.self, forKey: .effectsOn) ?? defaults.effectsOn
        effectsVolume = try container.decodeIfPresent(Double.self, forKey: .effectsVolume) ?? defaults.effectsVolume
        ambienceOn = try container.decodeIfPresent(Bool.self, forKey: .ambienceOn) ?? defaults.ambienceOn
        ambienceVolume = try container.decodeIfPresent(Double.self, forKey: .ambienceVolume) ?? defaults.ambienceVolume
        ambienceMinutes = try container.decodeIfPresent(Int.self, forKey: .ambienceMinutes)
    }
}

/// One sound of a collection. The file is `<collection>-<cue>.caf` in the app's resources: CAF because the notification center plays only AIFF, WAV or CAF, and PCM loops without the MP3 gap.
public enum SoundCue: String, CaseIterable, Sendable {
    /// Moving to another destination.
    case navigate
    /// A task finished.
    case complete
    /// Something kept in the inbox.
    case capture
    /// A reminder the app posts.
    case notify
    /// Discarding or deleting.
    case destructive
    /// The Home background, looped.
    case ambience

    public func fileName(in collection: SoundPreferences.Collection) -> String {
        "\(collection.rawValue)-\(rawValue).caf"
    }

    /// Whether the ambience should be playing now. Low power and an elapsed timer both silence it.
    public static func ambiencePlays(
        _ preferences: SoundPreferences, homeOnScreen: Bool, lowPower: Bool, startedAt: Date?, now: Date
    ) -> Bool {
        guard preferences.ambienceOn, homeOnScreen, !lowPower else { return false }
        guard let minutes = preferences.ambienceMinutes, let startedAt else { return true }
        return now.timeIntervalSince(startedAt) < Double(minutes) * 60
    }
}
