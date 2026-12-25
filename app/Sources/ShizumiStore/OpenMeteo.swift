import Foundation
import ShizumiCore
import ShizumiLocalization

/// Weather from Open-Meteo, which needs no key. Two requests: the city's name becomes coordinates, and
/// the coordinates become the weather. Only the city the person typed leaves the Mac.
public struct OpenMeteoProvider: WeatherProvider {
    public typealias Load = @Sendable (URL) async throws -> (Data, URLResponse)

    public let attribution = L("Clima: Open-Meteo.com")

    /// Older than this, the weather no longer drives the scene. Two refreshes may fail before that.
    static let lifetime: TimeInterval = 2 * 3600

    private let load: Load

    /// - Parameter load: the one door to the network. Tests put fixtures behind it.
    public init(load: @escaping Load = { try await OpenMeteoProvider.session.data(from: $0) }) {
        self.load = load
    }

    public static let session: URLSession = {
        // No cookies and no cache on disk, as for the other sources.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        return URLSession(configuration: configuration)
    }()

    public func snapshot(forCity city: String) async throws -> WeatherSnapshot {
        let place = try await place(named: city)
        let forecast: Forecast = try await get(
            "https://api.open-meteo.com/v1/forecast",
            [
                "latitude": String(place.latitude), "longitude": String(place.longitude),
                "current": "temperature_2m,weather_code,cloud_cover,precipitation,wind_speed_10m",
                "daily": "sunrise,sunset", "forecast_days": "1", "timezone": "auto", "timeformat": "unixtime",
            ])
        let current = forecast.current
        guard let condition = WeatherCondition(wmoCode: current.weatherCode) else { throw WeatherError.unavailable }
        let observedAt = Date(timeIntervalSince1970: current.time)
        var sunrise = forecast.daily.sunrise.first?.map { Date(timeIntervalSince1970: $0) }
        var sunset = forecast.daily.sunset.first?.map { Date(timeIntervalSince1970: $0) }
        // Where the Sun does not rise or set that day, the pair means nothing and the clock decides.
        if let rise = sunrise, let set = sunset, rise >= set { (sunrise, sunset) = (nil, nil) }
        return WeatherSnapshot(
            condition: condition, temperatureCelsius: current.temperature,
            cloudCover: current.cloudCover.map { $0 / 100 }, precipitationMillimetres: current.precipitation,
            windKilometresPerHour: current.windSpeed, observedAt: observedAt,
            timeZoneIdentifier: forecast.timezone, sunrise: sunrise, sunset: sunset, source: "Open-Meteo",
            expiresAt: observedAt.addingTimeInterval(Self.lifetime), latitude: place.latitude,
            longitude: place.longitude)
    }

    /// The first match for the city. "Porto Alegre, RS" that finds nothing is tried again without the suffix.
    private func place(named city: String) async throws -> Place {
        let short = city.split(separator: ",").first.map(String.init) ?? city
        for name in short == city ? [city] : [city, short] {
            let found: Places = try await get(
                "https://geocoding-api.open-meteo.com/v1/search", ["name": name, "count": "1", "language": "pt"])
            if let place = found.results?.first { return place }
        }
        throw WeatherError.cityNotFound
    }

    private func get<Answer: Decodable>(_ address: String, _ query: [String: String]) async throws -> Answer {
        var components = URLComponents(string: address)!
        components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        let (data, response) = try await load(components.url!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw WeatherError.unavailable }
        return try JSONDecoder().decode(Answer.self, from: data)
    }

    private struct Places: Decodable { var results: [Place]? }

    private struct Place: Decodable {
        var latitude: Double
        var longitude: Double
    }

    private struct Forecast: Decodable {
        struct Current: Decodable {
            var time: TimeInterval
            var weatherCode: Int
            var temperature: Double?
            var cloudCover: Double?
            var precipitation: Double?
            var windSpeed: Double?

            enum CodingKeys: String, CodingKey {
                case time, precipitation
                case weatherCode = "weather_code"
                case temperature = "temperature_2m"
                case cloudCover = "cloud_cover"
                case windSpeed = "wind_speed_10m"
            }
        }
        struct Daily: Decodable {
            var sunrise: [TimeInterval?]
            var sunset: [TimeInterval?]
        }
        var timezone: String
        var current: Current
        var daily: Daily
    }
}

extension WeatherCondition {
    /// From the WMO code the weather service reports. Nil for a code it does not document.
    public init?(wmoCode: Int) {
        switch wmoCode {
        case 0, 1: self = .clear
        case 2, 3: self = .cloudy
        case 45, 48: self = .fog
        case 51...67, 80...82: self = .rain
        case 71...77, 85, 86: self = .snow
        case 95...99: self = .storm
        default: return nil
        }
    }
}
