import Foundation
import ShizumiCore
import Testing

@testable import ShizumiStore

@Suite("Radar store and collection, no network")
struct RadarStoreTests {
    let database: AppDatabase
    let workspace: Workspace
    let now = Date(timeIntervalSince1970: 1_796_100_000)

    var context: ChangeContext { ChangeContext(now: now, source: "test") }

    init() throws {
        database = try AppDatabase.inMemory()
        workspace = try database.loadOrCreateWorkspace(now: now)
        var preferences = RadarPreferences()
        preferences.themes = ["IA local"]
        try database.saveRadarPreferences(preferences, for: workspace.id)
    }

    static let feed = Data(
        """
        <rss version="2.0"><channel><title>Blog</title>
          <item><title>IA local no Mac</title><link>https://example.com/a?utm_medium=x</link>
            <pubDate>Mon, 30 Nov 2026 10:00:00 +0000</pubDate></item>
          <item><title>IA LOCAL no Mac!</title><link>https://mirror.example.net/a</link>
            <pubDate>Mon, 30 Nov 2026 09:00:00 +0000</pubDate></item>
          <item><title>Receitas</title><link>https://example.com/b</link></item>
        </channel></rss>
        """.utf8)

    /// Answers every request with `status`, the fixture feed and an ETag, and checks the cache header.
    func collector(status: Int, expectingETag etag: String? = nil) -> RadarCollector {
        RadarCollector { request in
            #expect(request.value(forHTTPHeaderField: "If-None-Match") == etag)
            #expect(request.value(forHTTPHeaderField: "User-Agent") == "Shizumi-Radar/1.0")
            let response = HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["ETag": "v1"])!
            return (status == 200 ? Self.feed : Data(), response)
        }
    }

    func source() throws -> FeedSource {
        try database.saveFeedSource(
            FeedSource(
                workspaceId: workspace.id, title: " Blog ", url: "https://www.example.com/feed/", createdAt: now),
            context: context)
    }

    @Test("a source needs an http address and is kept once")
    func sources() throws {
        let saved = try source()
        #expect(saved.url == "https://example.com/feed")
        #expect(saved.title == "Blog")
        #expect(throws: RadarError.invalidURL) {
            try database.saveFeedSource(
                FeedSource(workspaceId: workspace.id, title: "x", url: "file:///etc/passwd", createdAt: now),
                context: context)
        }
        #expect(throws: RadarError.duplicateSource) {
            try database.saveFeedSource(
                FeedSource(workspaceId: workspace.id, title: "x", url: "https://example.com/feed", createdAt: now),
                context: context)
        }
    }

    @Test("collection stores new matching items once, honours the cache and keeps items when a source fails")
    func collection() async throws {
        let blog = try source()
        let first = await collector(status: 200).collect(into: database, workspaceID: workspace.id, now: now)
        #expect(first.stored == 1)
        let items = try database.radar(in: workspace.id).items
        #expect(items.map(\.url) == ["https://example.com/a"])
        #expect(items.first?.themes == ["IA local"])

        let unchanged = await collector(status: 304, expectingETag: "v1")
            .collect(into: database, workspaceID: workspace.id, now: now)
        #expect(unchanged.stored == 0)

        let failed = await collector(status: 503, expectingETag: "v1")
            .collect(into: database, workspaceID: workspace.id, now: now)
        #expect(failed.failures[blog.id] == "Fonte indisponível (HTTP 503).")
        let after = try database.radar(in: workspace.id)
        #expect(after.sources.first?.lastError == "Fonte indisponível (HTTP 503).")
        #expect(after.items.count == 1)
    }

    @Test("a dismissed item never comes back, and removing the source removes its items")
    func dismissAndRemove() async throws {
        let blog = try source()
        _ = await collector(status: 200).collect(into: database, workspaceID: workspace.id, now: now)
        let item = try #require(try database.radar(in: workspace.id).items.first)
        try database.setRadarItemState(.dismissed, item: item.id)
        // A new request without the validator, as if the cache had been lost.
        var fresh = try #require(try database.radar(in: workspace.id).sources.first)
        fresh.etag = nil
        try database.saveFeedSource(fresh, context: context)
        _ = await collector(status: 200).collect(into: database, workspaceID: workspace.id, now: now)
        #expect(try database.radar(in: workspace.id).items.isEmpty)

        try database.deleteFeedSource(blog.id, context: context)
        #expect(try database.radar(in: workspace.id).sources.isEmpty)
    }

    @Test("a paused radar sends no request")
    func paused() async throws {
        _ = try source()
        var preferences = try database.radar(in: workspace.id).preferences
        preferences.isPaused = true
        try database.saveRadarPreferences(preferences, for: workspace.id)
        let silent = RadarCollector { _ in
            Issue.record("no request expected")
            throw URLError(.cancelled)
        }
        let outcome = await silent.collect(into: database, workspaceID: workspace.id, now: now)
        #expect(outcome == RadarCollector.Outcome())
    }

    @Test("the source kind and the opinion mark are kept, and notes go to projects not archived")
    func kindOpinionAndNoteProjects() throws {
        var saved = try source()
        saved.kind = .secondary
        try database.saveFeedSource(saved, context: context)
        let ranked = RadarRanker.Ranked(
            entry: FeedEntry(title: "IA local", link: "https://example.com/opiniao/x", isOpinion: true),
            themes: ["IA local"], score: 1)
        try database.storeRadarEntries([ranked], from: saved, at: now)
        let open = try database.createProject(named: "Estudos", in: workspace.id, context: context)
        let archived = try database.createProject(named: "Antigo", in: workspace.id, context: context)
        try database.updateProject(archived.id, context: context) { $0.status = .archived }

        let snapshot = try database.radar(in: workspace.id)
        #expect(snapshot.sources.first?.kind == .secondary)
        #expect(snapshot.items.first?.isOpinion == true)
        #expect(snapshot.noteProjects.map(\.id) == [open.id])
    }
}
