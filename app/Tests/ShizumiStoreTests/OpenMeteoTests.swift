import Foundation
import ShizumiCore
import Testing

@testable import ShizumiStore

@Suite("Open-Meteo")
struct OpenMeteoTests {
    private static let place = #"{"results":[{"latitude":-30.03283,"longitude":-51.23019,"name":"Porto Alegre"}]}"#
    private static let forecast = """
        {"timezone":"America/Sao_Paulo",
         "current":{"time":1797170400,"weather_code":61,"temperature_2m":24.3,"cloud_cover":80,"precipitation":0.4,
                    "wind_speed_10m":11.2},
         "daily":{"sunrise":[1797150000],"sunset":[1797201000]}}
        """

    /// Answers by host and keeps the cities asked for.
    private final class Service: @unchecked Sendable {
        var urls: [URL] = []
        var status = 200
        var forecast = OpenMeteoTests.forecast
        /// Names the geocoder does not know.
        var unknown: Set<String> = []

        var provider: OpenMeteoProvider {
            OpenMeteoProvider { [self] url in
                urls.append(url)
                let name = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                    .first { $0.name == "name" }?.value
                let body = name.map { unknown.contains($0) ? "{}" : OpenMeteoTests.place } ?? forecast
                let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
                return (Data(body.utf8), response)
            }
        }
    }

    @Test("a city becomes a snapshot with the weather, the Sun's times and the place")
    func snapshot() async throws {
        let service = Service()
        let snapshot = try await service.provider.snapshot(forCity: "Porto Alegre")
        #expect(snapshot.condition == .rain)
        #expect(snapshot.temperatureCelsius == 24.3)
        #expect(snapshot.cloudCover == 0.8)
        #expect(snapshot.windKilometresPerHour == 11.2)
        #expect(snapshot.timeZoneIdentifier == "America/Sao_Paulo")
        #expect(snapshot.sunrise == Date(timeIntervalSince1970: 1_797_150_000))
        #expect(snapshot.latitude == -30.03283)
        #expect(snapshot.expiresAt == snapshot.observedAt.addingTimeInterval(OpenMeteoProvider.lifetime))
        #expect(service.urls.map { $0.host() } == ["geocoding-api.open-meteo.com", "api.open-meteo.com"])
        #expect(service.urls.allSatisfy { $0.scheme == "https" })
    }

    @Test("a suffix the geocoder does not know is dropped; an unknown city says so")
    func cityNames() async throws {
        let service = Service()
        service.unknown = ["Porto Alegre, RS", "Nenhures"]
        #expect(try await service.provider.snapshot(forCity: "Porto Alegre, RS").condition == .rain)
        await #expect(throws: WeatherError.cityNotFound) { try await service.provider.snapshot(forCity: "Nenhures") }
    }

    @Test("a refusal or an unknown code is no weather, never a guess")
    func failures() async {
        let service = Service()
        service.forecast = Self.forecast.replacingOccurrences(of: "\"weather_code\":61", with: "\"weather_code\":42")
        await #expect(throws: WeatherError.unavailable) { try await service.provider.snapshot(forCity: "X") }
        service.status = 429
        await #expect(throws: WeatherError.unavailable) { try await service.provider.snapshot(forCity: "X") }
    }

    @Test("a day without sunrise leaves the light to the clock")
    func polarDay() async throws {
        let service = Service()
        service.forecast = Self.forecast.replacingOccurrences(of: "[1797150000]", with: "[null]")
        #expect(try await service.provider.snapshot(forCity: "X").sunrise == nil)
        service.forecast = Self.forecast.replacingOccurrences(of: "1797201000", with: "1797150000")
        let snapshot = try await service.provider.snapshot(forCity: "X")
        #expect(snapshot.sunrise == nil && snapshot.sunset == nil)
    }

    @Test(
        "each WMO code maps to the scene's weather",
        arguments: [
            (0, WeatherCondition.clear), (2, .cloudy), (3, .cloudy), (48, .fog), (55, .rain), (67, .rain), (75, .snow),
            (82, .rain), (86, .snow), (95, .storm), (99, .storm),
        ])
    func codes(code: Int, condition: WeatherCondition) {
        #expect(WeatherCondition(wmoCode: code) == condition)
    }
}
