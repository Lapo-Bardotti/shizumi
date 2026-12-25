import Foundation

/// One video of the landscape: the painted valley of Shizumi, the same mountain, pines and river
/// seen from the same place; only the light and the weather change. The season does not show yet, so a clip has
/// none; `Season` stays for when the seasons are painted.
public struct SceneClip: Hashable, Sendable {
    public var light: SkyLight
    public var weather: WeatherCondition

    public init(light: SkyLight, weather: WeatherCondition) {
        self.light = light
        self.weather = weather
    }

    public var fileName: String { "scene-\(light.rawValue)-\(weather.rawValue).mp4" }

    /// The clips the app ships: morning, day, afternoon and night, each clear, cloudy and in rain.
    public static let shipped: [SceneClip] = SkyLight.allCases.flatMap { light in
        [WeatherCondition.clear, .cloudy, .rain].map { SceneClip(light: light, weather: $0) }
    }

    /// The clips that may stand for a scene, best first. The weather weighs more than the hour, but a night never
    /// shows a day nor a day a night.
    public static func candidates(light: SkyLight, weather: WeatherCondition) -> [SceneClip] {
        let weathers: [WeatherCondition] =
            switch weather {
            case .clear: [.clear, .cloudy]
            case .cloudy: [.cloudy, .clear]
            case .rain: [.rain, .storm, .cloudy, .clear]
            case .storm: [.storm, .rain, .cloudy, .clear]
            case .snow: [.snow, .cloudy, .clear]
            case .fog: [.fog, .cloudy, .clear]
            }
        let lights: [SkyLight] =
            switch light {
            case .day: [.day]
            case .night: [.night]
            case .dawn: [.dawn, .dusk, .day]
            case .dusk: [.dusk, .dawn, .day]
            }
        return weathers.flatMap { weather in lights.map { SceneClip(light: $0, weather: weather) } }
    }
}

extension Season {
    /// The season where the person is: by the latitude of the weather's city, or by the reference city of the
    /// time zone when there is none.
    public init(at date: Date, calendar: Calendar, latitude: Double?) {
        let isSouthern = latitude.map { $0 < 0 } ?? Self.southernZones.contains(calendar.timeZone.identifier)
        self.init(month: calendar.component(.month, from: date), isSouthern: isSouthern)
    }

    /// Zones whose reference city lies south of the equator, from the table macOS ships with the time zones.
    /// Each line has country, position ("-2332-04637") and zone, separated by tabs.
    private static let southernZones: Set<String> = {
        let table = (try? String(contentsOfFile: "/usr/share/zoneinfo/zone.tab", encoding: .utf8)) ?? ""
        return Set(
            table.split(separator: "\n").compactMap { line in
                let fields = line.split(separator: "\t")
                guard fields.count > 2, fields[1].hasPrefix("-") else { return nil }
                return String(fields[2])
            })
    }()
}
