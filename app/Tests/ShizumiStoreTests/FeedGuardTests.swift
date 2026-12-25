import Foundation
import Synchronization
import Testing

@testable import ShizumiStore

/// The radar must not reach the person's own network (SSRF). Fake DNS and fake HTTP: no network.
@Suite("Radar address guard")
struct FeedGuardTests {
    static let hosts: [String: [[UInt8]]] = [
        "feeds.example.com": [[93, 184, 216, 34]],
        "other.example.com": [[93, 184, 216, 35]],
        "router.example.com": [[192, 168, 0, 1]],
        "mixed.example.com": [[93, 184, 216, 34], [10, 0, 0, 1]],
        "127.0.0.1": [[127, 0, 0, 1]],
        "::1": [[0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]],
    ]

    final class Requested: Sendable {
        let urls = Mutex<[String]>([])
        var all: [String] { urls.withLock { $0 } }
    }

    /// Answers each URL with the given status and `Location`, and records what was requested.
    func guarded(_ answers: [String: (Int, String?)]) -> (FeedGuard, Requested) {
        let requested = Requested()
        let feedGuard = FeedGuard(
            resolve: { host in
                guard let addresses = Self.hosts[host] else { throw URLError(.cannotFindHost) }
                return addresses
            },
            fetch: { [requested] request in
                let url = request.url!.absoluteString
                requested.urls.withLock { $0.append(url) }
                let (status, location) = answers[url] ?? (200, nil)
                let response = HTTPURLResponse(
                    url: request.url!, statusCode: status, httpVersion: nil,
                    headerFields: location.map { ["Location": $0] } ?? [:])!
                return (Data("ok".utf8), response)
            })
        return (feedGuard, requested)
    }

    func request(_ url: String) -> URLRequest { URLRequest(url: URL(string: url)!) }

    @Test("private, loopback, link-local, multicast and reserved addresses are refused; public ones pass")
    func ranges() {
        let refused: [[UInt8]] = [
            [0, 0, 0, 0], [10, 1, 2, 3], [100, 64, 0, 1], [127, 0, 0, 1], [169, 254, 169, 254], [172, 16, 0, 1],
            [172, 31, 255, 255], [192, 168, 1, 1], [192, 0, 2, 1], [198, 18, 0, 1], [224, 0, 0, 1],
            [255, 255, 255, 255],
            [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1],  // ::1
            [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, 127, 0, 0, 1],  // ::ffff:127.0.0.1
            [0x20, 0x02, 10, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],  // 6to4 of 10.0.0.1
            [0xfd, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1],  // unique local
            [0xfe, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1],  // link-local
            [0xff, 0x02, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1],  // multicast
            [1, 2, 3],
        ]
        for address in refused { #expect(!FeedGuard.isPublic(address), "\(address)") }
        let allowed: [[UInt8]] = [
            [8, 8, 8, 8], [93, 184, 216, 34], [172, 32, 0, 1], [100, 128, 0, 1],
            [0x26, 0x06, 0x47, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x11, 0x11],
            [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, 8, 8, 8, 8],
        ]
        for address in allowed { #expect(FeedGuard.isPublic(address), "\(address)") }
    }

    @Test("a host that resolves to the local network is never requested, even when one answer is public")
    func privateHosts() async {
        let (feedGuard, requested) = guarded([:])
        for url in [
            "http://router.example.com/feed", "https://mixed.example.com/rss", "http://127.0.0.1:8080/",
            "http://[::1]/feed",
        ] {
            await #expect(throws: FeedGuard.Refusal.privateAddress, "\(url)") { _ = try await feedGuard(request(url)) }
        }
        await #expect(throws: RadarError.invalidURL) { _ = try await feedGuard(request("file:///etc/passwd")) }
        #expect(requested.all.isEmpty)
    }

    @Test("redirects are followed only to public hosts, and only a few times")
    func redirects() async throws {
        let (feedGuard, requested) = guarded([
            "https://feeds.example.com/a": (301, "https://other.example.com/b"),
            "https://other.example.com/b": (302, "/c"),
            "https://feeds.example.com/evil": (307, "http://router.example.com/admin"),
            "https://feeds.example.com/loop": (302, "https://feeds.example.com/loop"),
        ])
        let (_, response) = try await feedGuard(request("https://feeds.example.com/a"))
        #expect(response.url?.absoluteString == "https://other.example.com/c")

        await #expect(throws: FeedGuard.Refusal.privateAddress) {
            _ = try await feedGuard(request("https://feeds.example.com/evil"))
        }
        #expect(!requested.all.contains("http://router.example.com/admin"))

        await #expect(throws: FeedGuard.Refusal.tooManyRedirects) {
            _ = try await feedGuard(request("https://feeds.example.com/loop"))
        }
        #expect(requested.all.count { $0.hasSuffix("/loop") } == FeedGuard.maxRedirects + 1)
    }

    @Test("a refused source says why in words")
    func reasons() {
        #expect(RadarCollector.describe(FeedGuard.Refusal.privateAddress).contains("rede local"))
        #expect(RadarCollector.describe(FeedGuard.Refusal.tooManyRedirects).contains("redireciona"))
    }
}
