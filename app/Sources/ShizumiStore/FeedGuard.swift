import Darwin
import Foundation

/// Keeps the radar on the public internet (SSRF). A feed address could point at the router, a printer
/// or a local service; the guard resolves every host first and refuses private, loopback, link-local,
/// multicast and reserved addresses. Redirects are followed here, one hop at a time, so each target passes
/// the same check. The live session sends no cookies, keeps no cache and gives up after 30 seconds in total.
struct FeedGuard: Sendable {
    /// Every address a host name resolves to, as raw bytes: 4 for IPv4, 16 for IPv6.
    typealias Resolve = @Sendable (String) async throws -> [[UInt8]]

    static let maxRedirects = 5

    var resolve: Resolve
    /// One request, without following redirects.
    var fetch: RadarCollector.Fetch

    enum Refusal: Error, Equatable {
        case privateAddress
        case tooManyRedirects
    }

    func callAsFunction(_ request: URLRequest) async throws -> (Data, URLResponse) {
        var request = request
        for _ in 0...Self.maxRedirects {
            try await check(request.url)
            let (data, response) = try await fetch(request)
            guard let http = response as? HTTPURLResponse, [301, 302, 303, 307, 308].contains(http.statusCode),
                let location = http.value(forHTTPHeaderField: "Location"),
                let next = URL(string: location, relativeTo: request.url)?.absoluteURL
            else { return (data, response) }
            request.url = next
        }
        throw Refusal.tooManyRedirects
    }

    func check(_ url: URL?) async throws {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased()),
            let host = url.host(percentEncoded: false)?.trimmingCharacters(in: CharacterSet(charactersIn: "[]")),
            !host.isEmpty
        else { throw RadarError.invalidURL }
        let addresses = try await resolve(host)
        guard !addresses.isEmpty, addresses.allSatisfy(Self.isPublic) else { throw Refusal.privateAddress }
    }

    /// False for every range that is not the public internet (RFC 6890 and the IPv6 special registry).
    static func isPublic(_ address: [UInt8]) -> Bool {
        let a = address
        if a.count == 16 {
            let zeros = { (range: Range<Int>) in a[range].allSatisfy { $0 == 0 } }
            if zeros(0..<10) && a[10] == 0xff && a[11] == 0xff { return isPublic(Array(a[12...])) }  // ::ffff:v4
            if zeros(0..<12) { return false }  // ::, ::1 and IPv4-compatible
            if a[0...3] == [0x00, 0x64, 0xff, 0x9b] && zeros(4..<12) { return isPublic(Array(a[12...])) }  // NAT64
            if a[0] == 0x20 && a[1] == 0x02 { return isPublic(Array(a[2...5])) }  // 6to4
            if a[0] & 0xfe == 0xfc { return false }  // unique local
            if a[0] == 0xfe && a[1] & 0x80 == 0x80 { return false }  // link-local and old site-local
            if a[0] == 0xff { return false }  // multicast
            if a[0...3] == [0x20, 0x01, 0x0d, 0xb8] { return false }  // documentation
            return true
        }
        guard a.count == 4 else { return false }
        switch (a[0], a[1], a[2]) {
        case (0, _, _), (10, _, _), (127, _, _): return false
        case (100, 64...127, _): return false  // carrier-grade NAT
        case (169, 254, _), (172, 16...31, _), (192, 168, _): return false
        case (192, 0, 0), (192, 0, 2), (198, 18...19, _), (198, 51, 100), (203, 0, 113): return false
        case (224..., _, _): return false  // multicast, reserved and broadcast
        default: return true
        }
    }

    // MARK: Live

    static let live = FeedGuard(resolve: systemResolve) { request in
        let (bytes, response) = try await session.bytes(for: request)
        var data = Data()
        // Stops one byte past the cap: the collector refuses it without downloading the rest.
        for try await byte in bytes {
            data.append(byte)
            if data.count > RadarCollector.maxBytes { break }
        }
        return (data, response)
    }

    // URLSession resolves the host again, so a name that changes its answer between the two lookups
    // (DNS rebinding) is not caught here.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 30
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    private static let systemResolve: Resolve = { host in
        try await Task.detached {
            var hints = addrinfo()
            hints.ai_socktype = SOCK_STREAM
            var list: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else {
                throw URLError(.cannotFindHost)
            }
            defer { freeaddrinfo(first) }
            var addresses: [[UInt8]] = []
            for info in sequence(first: first, next: { $0.pointee.ai_next }) {
                guard let address = info.pointee.ai_addr else { continue }
                switch Int32(address.pointee.sa_family) {
                case AF_INET:
                    var raw = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                    addresses.append(withUnsafeBytes(of: &raw) { Array($0) })
                case AF_INET6:
                    var raw = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                    addresses.append(withUnsafeBytes(of: &raw) { Array($0) })
                default: continue
                }
            }
            return addresses
        }.value
    }
}

/// Hands every 3xx back to `FeedGuard`, which checks the target before following it.
private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? { nil }
}
