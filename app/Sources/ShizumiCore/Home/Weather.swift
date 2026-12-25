import Foundation

public enum WeatherCondition: String, Codable, Sendable, CaseIterable {
    case clear, cloudy, rain, snow, fog
    /// Heavy rain under a dark sky. Drawn without flashes, which could hurt.
    case storm
}

public enum SkyLight: String, Codable, Sendable, CaseIterable {
    case dawn, day, dusk, night
}

/// The season of the landscape, by whole months: the year turns on the first of the month.
public enum Season: String, Codable, Sendable, CaseIterable {
    case spring, summer, autumn, winter

    /// South of the equator the year runs the other way round.
    public init(month: Int, isSouthern: Bool) {
        let northern: [Season] = [.winter, .spring, .summer, .autumn]
        self = northern[(month % 12 / 3 + (isSouthern ? 2 : 0)) % 4]
    }
}

/// The eight scenarios a person can pick by hand, plus the advanced ones.
public enum Scenery: String, Codable, Sendable, CaseIterable {
    case clear, cloudy, rain, snow, fog, dawn, dusk, night, storm

    public var light: SkyLight {
        switch self {
        case .dawn: .dawn
        case .dusk: .dusk
        case .night: .night
        default: .day
        }
    }

    public var weather: WeatherCondition {
        WeatherCondition(rawValue: rawValue) ?? .clear
    }
}

/// Weather as last observed for the chosen city. Optional fields are absent when the provider has no value.
public struct WeatherSnapshot: Codable, Equatable, Sendable {
    public var condition: WeatherCondition
    public var temperatureCelsius: Double?
    /// 0 to 1.
    public var cloudCover: Double?
    public var precipitationMillimetres: Double?
    public var windKilometresPerHour: Double?
    public var observedAt: Date
    /// Zone of the city, used for the light of the scene.
    public var timeZoneIdentifier: String
    public var sunrise: Date?
    public var sunset: Date?
    /// 0 new, 0.5 full.
    public var moonPhase: Double?
    /// Where the city is. Only with it does the scene place the Moon in the sky.
    public var latitude: Double?
    public var longitude: Double?
    public var source: String
    public var expiresAt: Date

    public init(
        condition: WeatherCondition, temperatureCelsius: Double? = nil, cloudCover: Double? = nil,
        precipitationMillimetres: Double? = nil, windKilometresPerHour: Double? = nil, observedAt: Date,
        timeZoneIdentifier: String, sunrise: Date? = nil, sunset: Date? = nil, moonPhase: Double? = nil,
        source: String, expiresAt: Date, latitude: Double? = nil, longitude: Double? = nil
    ) {
        self.condition = condition
        self.temperatureCelsius = temperatureCelsius
        self.cloudCover = cloudCover
        self.precipitationMillimetres = precipitationMillimetres
        self.windKilometresPerHour = windKilometresPerHour
        self.observedAt = observedAt
        self.timeZoneIdentifier = timeZoneIdentifier
        self.sunrise = sunrise
        self.sunset = sunset
        self.moonPhase = moonPhase
        self.source = source
        self.expiresAt = expiresAt
        self.latitude = latitude
        self.longitude = longitude
    }
}

public enum WeatherError: Error, Equatable, Sendable {
    /// No provider is set up in this build.
    case notConfigured
    case cityNotFound
    case unavailable
}

/// The only door to weather data, so the provider can change without touching the Home.
public protocol WeatherProvider: Sendable {
    /// Text the provider requires next to its data. Empty when there is none.
    var attribution: String { get }
    func snapshot(forCity city: String) async throws -> WeatherSnapshot
}

/// Stands in until a real provider can be validated. The Home then follows local time or a chosen scenario.
public struct NoWeatherProvider: WeatherProvider {
    public let attribution = ""

    public init() {}

    public func snapshot(forCity city: String) async throws -> WeatherSnapshot {
        throw WeatherError.notConfigured
    }
}

public enum SceneMode: Codable, Hashable, Sendable {
    /// Follows the weather when there is a valid snapshot, local time otherwise.
    case automatic
    case chosen(Scenery)
    case off
}

/// What the scene shows and why, so the caption never claims more than is known.
public struct SceneState: Equatable, Sendable {
    public enum Basis: Equatable, Sendable {
        case weather, chosen, localTime
    }

    public var light: SkyLight
    public var weather: WeatherCondition
    public var basis: Basis
    /// Present only when the Moon is drawn: placed by its real position, or stylised in a chosen night.
    public var moon: MoonSky?

    public init(light: SkyLight, weather: WeatherCondition, basis: Basis, moon: MoonSky? = nil) {
        self.light = light
        self.weather = weather
        self.basis = basis
        self.moon = moon
    }
}

public enum SceneResolver {
    /// Nil when the scene is off.
    public static func scene(mode: SceneMode, snapshot: WeatherSnapshot?, now: Date, calendar: Calendar) -> SceneState?
    {
        switch mode {
        case .off:
            return nil
        case .chosen(let scenery):
            // A night the person chose shows today's phase, stylised and never placed.
            let moon = scenery == .night ? MoonEngine.sky(at: now) : nil
            return SceneState(light: scenery.light, weather: scenery.weather, basis: .chosen, moon: moon)
        case .automatic:
            guard let snapshot, snapshot.expiresAt > now else {
                return SceneState(light: light(at: now, calendar: calendar), weather: .clear, basis: .localTime)
            }
            // Light follows the city's own clock, not the person's.
            var cityCalendar = calendar
            cityCalendar.timeZone = TimeZone(identifier: snapshot.timeZoneIdentifier) ?? calendar.timeZone
            let light = light(at: now, sunrise: snapshot.sunrise, sunset: snapshot.sunset, calendar: cityCalendar)
            return SceneState(
                light: light, weather: snapshot.condition, basis: .weather,
                moon: light == .night ? visibleMoon(snapshot, now: now) : nil)
        }
    }

    /// The Moon only where it really is: the city is known, it is above the horizon and the sky is clear
    /// enough to see it. Otherwise nothing, never a Moon just because it is night.
    static func visibleMoon(_ snapshot: WeatherSnapshot, now: Date) -> MoonSky? {
        guard snapshot.condition == .clear || snapshot.condition == .cloudy, (snapshot.cloudCover ?? 0) < 0.7
        else { return nil }
        let sky = MoonEngine.sky(at: now, latitude: snapshot.latitude, longitude: snapshot.longitude)
        guard let altitude = sky.altitude, altitude > 0 else { return nil }
        return sky
    }

    /// With sunrise and sunset, dawn and dusk sit around them; without, they follow the clock.
    public static func light(at now: Date, sunrise: Date? = nil, sunset: Date? = nil, calendar: Calendar) -> SkyLight {
        if let sunrise, let sunset {
            if now >= sunrise.addingTimeInterval(-30 * 60), now < sunrise.addingTimeInterval(45 * 60) { return .dawn }
            if now >= sunset.addingTimeInterval(-45 * 60), now < sunset.addingTimeInterval(30 * 60) { return .dusk }
            return now >= sunrise && now < sunset ? .day : .night
        }
        switch calendar.component(.hour, from: now) {
        case 5..<7: return .dawn
        case 7..<17: return .day
        case 17..<19: return .dusk
        default: return .night
        }
    }
}

/// When to ask the provider again: on open if the cache expired, about every 45 minutes while visible,
/// and with a growing wait after failures.
public enum WeatherRefresh {
    public static let visibleInterval: TimeInterval = 45 * 60

    public static func backoff(failures: Int) -> TimeInterval {
        guard failures > 0 else { return 0 }
        return min(5 * 60 * pow(2, Double(failures - 1)), 60 * 60)
    }

    public static func isDue(
        snapshot: WeatherSnapshot?, lastFailureAt: Date? = nil, failures: Int = 0, now: Date
    ) -> Bool {
        if let lastFailureAt, now < lastFailureAt.addingTimeInterval(backoff(failures: failures)) { return false }
        guard let snapshot else { return true }
        return now >= snapshot.expiresAt || now >= snapshot.observedAt.addingTimeInterval(visibleInterval)
    }
}

public enum SceneAnimation {
    /// The decorative loop only runs while it can be seen and nothing asks for stillness.
    public static func isRunning(isVisible: Bool, reduceMotion: Bool, lowPower: Bool, isFrozen: Bool) -> Bool {
        isVisible && !reduceMotion && !lowPower && !isFrozen
    }
}

/// Home choices that survive relaunch.
public struct HomePreferences: Codable, Equatable, Sendable {
    public var sceneMode: SceneMode = .automatic
    public var isSceneFrozen = false
    /// Home without the scene, for small windows or by choice.
    public var isCompact = false
    /// Off shows the salutation without the name and without a rotating line.
    public var isGreetingPersonalised = true
    /// Off by default.
    public var hapticsEnabled = false

    public init() {}
}
