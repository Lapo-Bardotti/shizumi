import Foundation
import OSLog
import ShizumiCore
import ShizumiLocalization

/// Fetches the person's feeds and stores what is new. Polite by default: one request per source
/// per collection, cache validators sent back, a short timeout and a size cap. Nothing personal is sent.
public struct RadarCollector: Sendable {
    public typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    /// A feed bigger than this is not read: the radar keeps excerpts, not archives.
    public static let maxBytes = 2_000_000
    private static let log = Logger(subsystem: "app.shizumi.mac", category: "radar")

    private let fetch: Fetch

    public init(fetch: @escaping Fetch) {
        self.fetch = fetch
    }

    /// Reaches only public addresses, checks every redirect and stops reading past `maxBytes` (`FeedGuard`).
    public static let live = RadarCollector { request in try await FeedGuard.live(request) }

    public struct Outcome: Equatable, Sendable {
        public var stored = 0
        /// Sources that failed this time, with the reason in words.
        public var failures: [FeedSource.ID: String] = [:]
    }

    /// Collects every active source once, unless the radar is paused.
    public func collect(into database: AppDatabase, workspaceID: Workspace.ID, now: Date) async -> Outcome {
        var outcome = Outcome()
        guard let snapshot = try? database.radar(in: workspaceID), !snapshot.preferences.isPaused else {
            return outcome
        }
        for source in snapshot.sources where !source.isPaused {
            do {
                let result = try await read(source)
                if let entries = result.entries {
                    let ranked = RadarRanker.rank(
                        entries, preferences: snapshot.preferences, isPreferred: source.isPreferred, now: now)
                    outcome.stored += try database.storeRadarEntries(ranked, from: source, at: now)
                }
                try database.recordFetch(
                    of: source.id, etag: result.etag, lastModified: result.lastModified, error: nil, at: now)
            } catch {
                let reason = Self.describe(error)
                outcome.failures[source.id] = reason
                Self.log.error("radar source failed: \(reason, privacy: .public)")
                try? database.recordFetch(of: source.id, etag: nil, lastModified: nil, error: reason, at: now)
            }
        }
        return outcome
    }

    private struct Read {
        /// Nil when the feed did not change since the last request.
        var entries: [FeedEntry]?
        var etag: String?
        var lastModified: String?
    }

    private func read(_ source: FeedSource) async throws -> Read {
        guard let url = URL(string: source.url), ["http", "https"].contains(url.scheme) else {
            throw RadarError.invalidURL
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Shizumi-Radar/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue(
            L("application/rss+xml, application/atom+xml, application/xml;q=0.9, text/xml;q=0.8"),
            forHTTPHeaderField: "Accept")
        if let etag = source.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if let modified = source.lastModified { request.setValue(modified, forHTTPHeaderField: "If-Modified-Since") }

        let (data, response) = try await fetch(request)
        guard let http = response as? HTTPURLResponse else { throw CollectError.status(0) }
        if http.statusCode == 304 { return Read(entries: nil) }
        guard (200..<300).contains(http.statusCode) else { throw CollectError.status(http.statusCode) }
        guard data.count <= Self.maxBytes else { throw CollectError.tooLarge }
        return Read(
            entries: try FeedParser.parse(data), etag: http.value(forHTTPHeaderField: "ETag"),
            lastModified: http.value(forHTTPHeaderField: "Last-Modified"))
    }

    enum CollectError: Error {
        case status(Int)
        case tooLarge
    }

    static func describe(_ error: any Error) -> String {
        switch error {
        case CollectError.status(let code): L("Fonte indisponível (HTTP {1}).", code)
        case CollectError.tooLarge: L("O feed passa de 2 MB e não foi lido.")
        case FeedError.notAFeed: L("O endereço não é um feed RSS ou Atom.")
        case FeedError.malformed: L("O feed veio com XML inválido.")
        case RadarError.invalidURL: L("Endereço inválido.")
        case FeedGuard.Refusal.privateAddress: L("O endereço aponta para a rede local e não é lido.")
        case FeedGuard.Refusal.tooManyRedirects: L("A fonte redireciona demais.")
        case let error as URLError where error.code == .notConnectedToInternet: L("Sem conexão.")
        case let error as URLError where error.code == .timedOut: L("A fonte não respondeu a tempo.")
        default: L("Fonte indisponível.")
        }
    }
}
