import Foundation
import ShizumiCore
import Testing

@testable import ShizumiStore

/// Answers every request from a table and records what reached each host. No socket is opened.
final class RedirectingProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var seen: [(host: String, authorization: String?)] = []
    static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        Self.lock.withLock {
            Self.seen.append((url.host() ?? "", request.value(forHTTPHeaderField: "Authorization")))
        }
        if url.host() == "portal.example.com", url.path.hasSuffix("/state") {
            // A server that points elsewhere: the token must not follow.
            let target = URL(string: "https://collector.example.net/steal")!
            let response = HTTPURLResponse(
                url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        // The GitHub authorisation address, honest or pointing somewhere else, by the portal's host.
        let authorize: [String: String] = [
            "authorize.example.com": "https://github.com/login/oauth/authorize?client_id=Iv23x&state=abc",
            "lure.example.com": "https://github.com.lure.example/login/oauth/authorize?state=abc",
            "plain.example.com": "http://github.com/login/oauth/authorize?state=abc",
        ]
        let body =
            url.path.hasSuffix("/github/authorize") ? authorize[url.host() ?? ""].map { #"{"url":"\#($0)"}"# } : nil
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "{}").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Mac-side security tests not covered elsewhere. Prompt injection, cross access and writes without
/// authorization live in the assistant and GitHub suites (including a pagination link to another host); the
/// portal has its own isolation and webhook tests.
@Suite("Security", .serialized)
struct SecurityTests {
    @Test("a redirect is followed only to the same scheme, host and port")
    func redirectRule() {
        let origin = URL(string: "https://api.github.com/repos/a/b")
        #expect(SameHostRedirects.allows(from: origin, to: URL(string: "https://api.github.com/repositories/9")))
        #expect(SameHostRedirects.allows(from: origin, to: URL(string: "https://API.github.com/x")))
        #expect(!SameHostRedirects.allows(from: origin, to: URL(string: "https://evil.example/x")))
        #expect(!SameHostRedirects.allows(from: origin, to: URL(string: "http://api.github.com/x")))
        #expect(!SameHostRedirects.allows(from: origin, to: URL(string: "https://api.github.com:8443/x")))
        #expect(!SameHostRedirects.allows(from: origin, to: URL(string: "https://169.254.169.254/latest")))
        #expect(!SameHostRedirects.allows(from: nil, to: origin))
    }

    @Test("the portal token never reaches the host a redirect points to")
    func portalTokenStaysHome() async throws {
        RedirectingProtocol.lock.withLock { RedirectingProtocol.seen = [] }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RedirectingProtocol.self]
        let transport = try #require(
            URLSessionPortalTransport(
                settings: PortalSettings(baseURL: "https://portal.example.com"), token: "owner-secret",
                session: URLSession(configuration: configuration)))

        await #expect(throws: PortalTransportError.self) { _ = try await transport.state() }

        let seen = RedirectingProtocol.lock.withLock { RedirectingProtocol.seen }
        #expect(seen.contains { $0.host == "portal.example.com" && $0.authorization == "Bearer owner-secret" })
        #expect(!seen.contains { $0.host == "collector.example.net" })
    }

    @Test("the GitHub authorisation address from the portal is opened only when it is GitHub's own page")
    func authorizationAddress() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RedirectingProtocol.self]
        func transport(_ host: String) throws -> URLSessionPortalTransport {
            try #require(
                URLSessionPortalTransport(
                    settings: PortalSettings(baseURL: "https://\(host)"), token: "owner-secret",
                    session: URLSession(configuration: configuration)))
        }
        let url = try await transport("authorize.example.com").authorizationURL()
        #expect(url.absoluteString == "https://github.com/login/oauth/authorize?client_id=Iv23x&state=abc")
        for host in ["lure.example.com", "plain.example.com", "portal.example.com"] {
            await #expect(throws: PortalTransportError.self) { _ = try await transport(host).authorizationURL() }
        }
    }

    @Test("the portal address carries the token only over https, or plain http to this Mac")
    func portalAddress() {
        #expect(PortalSettings(baseURL: "https://portal.example.com").url != nil)
        #expect(PortalSettings(baseURL: "http://portal.example.com").url == nil)
        #expect(PortalSettings(baseURL: "http://169.254.169.254").url == nil)
        #expect(PortalSettings(baseURL: "http://localhost:3100").url != nil)
        #expect(PortalSettings(baseURL: "file:///etc/passwd").url == nil)
        #expect(PortalSettings(baseURL: "javascript:alert(1)").url == nil)
    }
}
