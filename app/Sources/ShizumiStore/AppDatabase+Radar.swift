import Foundation
import GRDB
import ShizumiCore

/// Sources, items and preferences of the knowledge radar. Collection lives in `RadarCollector`.
extension AppDatabase {
    static let radarPreferencesKey = "radar.preferences"
    /// Items kept per workspace, saved ones excluded. Old ones go first: the radar keeps no archive.
    static let radarRetention = 300

    public func radar(in workspaceID: Workspace.ID) throws -> RadarSnapshot {
        try read { db in
            var snapshot = RadarSnapshot()
            snapshot.sources = try FeedSource.filter(Column("workspaceId") == workspaceID).order(Column("title"))
                .fetchAll(db)
            snapshot.items = try RadarItem.filter(
                Column("workspaceId") == workspaceID && Column("state") != "dismissed"
            )
            .order(Column("score").desc, Column("collectedAt").desc).fetchAll(db)
            snapshot.preferences =
                try String.fetchOne(
                    db, sql: "SELECT value FROM setting WHERE workspaceId = ? AND key = ?",
                    arguments: [workspaceID, Self.radarPreferencesKey]
                ).flatMap { try? JSONDecoder().decode(RadarPreferences.self, from: Data($0.utf8)) }
                ?? RadarPreferences()
            snapshot.noteProjects = try Project.filter(
                Column("workspaceId") == workspaceID && Column("status") != Project.Status.archived.rawValue
            )
            .order(Column("name").collating(.localizedCaseInsensitiveCompare)).fetchAll(db)
            return snapshot
        }
    }

    public func saveRadarPreferences(_ preferences: RadarPreferences, for workspaceID: Workspace.ID) throws {
        try saveSetting(preferences, key: Self.radarPreferencesKey, for: workspaceID)
    }

    /// Adds or edits a source. Only http and https addresses are accepted.
    @discardableResult
    public func saveFeedSource(_ source: FeedSource, context: ChangeContext) throws -> FeedSource {
        var cleaned = source
        cleaned.title = cleaned.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = FeedParser.canonicalURL(cleaned.url) else { throw RadarError.invalidURL }
        cleaned.url = url
        if cleaned.title.isEmpty { cleaned.title = URLComponents(string: url)?.host ?? url }
        let source = cleaned
        return try write("radar.source.save") { db in
            let duplicate = try FeedSource.filter(
                Column("workspaceId") == source.workspaceId && Column("url") == url && Column("id") != source.id
            ).fetchCount(db)
            guard duplicate == 0 else { throw RadarError.duplicateSource }
            try source.save(db)
            try Self.log(db, context, source.workspaceId, "feedSource", source.id.description, "radar.source.save")
            return source
        }
    }

    /// Removes the source and everything collected from it.
    public func deleteFeedSource(_ id: FeedSource.ID, context: ChangeContext) throws {
        try write("radar.source.delete") { db in
            guard let source = try FeedSource.fetchOne(db, id: id) else { return }
            try source.delete(db)
            try Self.log(db, context, source.workspaceId, "feedSource", id.description, "radar.source.delete")
        }
    }

    public func setRadarItemState(_ state: RadarItem.State, item id: RadarItem.ID) throws {
        try write("radar.item.state") { db in
            try db.execute(sql: "UPDATE radarItem SET state = ? WHERE id = ?", arguments: [state.rawValue, id])
        }
    }

    /// Forgets every collected item, saved ones included. Sources and preferences stay.
    public func clearRadarHistory(in workspaceID: Workspace.ID, context: ChangeContext) throws {
        try write("radar.history.clear") { db in
            try RadarItem.filter(Column("workspaceId") == workspaceID).deleteAll(db)
            try Self.log(db, context, workspaceID, "radar", workspaceID.description, "radar.history.clear")
        }
    }

    /// Records how the last request to a source went. A failure keeps what was collected before.
    public func recordFetch(
        of id: FeedSource.ID, etag: String?, lastModified: String?, error: String?, at date: Date
    ) throws {
        try write("radar.source.fetch") { db in
            guard var source = try FeedSource.fetchOne(db, id: id) else { return }
            if error == nil {
                source.etag = etag ?? source.etag
                source.lastModified = lastModified ?? source.lastModified
            }
            source.lastError = error
            source.lastFetchedAt = date
            try source.update(db)
        }
    }

    /// Stores ranked entries that are new by canonical URL and by headline. Dismissed items count as
    /// seen, so they never come back. Returns how many were stored.
    @discardableResult
    public func storeRadarEntries(
        _ ranked: [RadarRanker.Ranked], from source: FeedSource, at date: Date
    ) throws -> Int {
        try write("radar.items.store") { db in
            var stored = 0
            for item in ranked {
                let key = FeedParser.contentKey(item.entry.title)
                let seen = try RadarItem.filter(
                    Column("workspaceId") == source.workspaceId
                        && (Column("url") == item.entry.link || Column("contentKey") == key)
                ).fetchCount(db)
                guard seen == 0 else { continue }
                try RadarItem(
                    workspaceId: source.workspaceId, sourceId: source.id, title: item.entry.title,
                    summary: item.entry.summary, url: item.entry.link, contentKey: key,
                    publishedAt: item.entry.published, collectedAt: date, themes: item.themes, score: item.score,
                    isOpinion: item.entry.isOpinion
                ).insert(db)
                stored += 1
            }
            try db.execute(
                sql: """
                    DELETE FROM radarItem WHERE workspaceId = ? AND state <> 'saved' AND id NOT IN (
                        SELECT id FROM radarItem WHERE workspaceId = ? AND state <> 'saved'
                        ORDER BY collectedAt DESC LIMIT ?)
                    """, arguments: [source.workspaceId, source.workspaceId, Self.radarRetention])
            return stored
        }
    }
}

/// Everything the radar shows, read in one transaction.
public struct RadarSnapshot: Equatable, Sendable {
    public var sources: [FeedSource] = []
    /// Not dismissed, best first.
    public var items: [RadarItem] = []
    public var preferences = RadarPreferences()
    /// Projects a note made from an item can go to: every one not archived.
    public var noteProjects: [Project] = []

    public init() {}
}

public enum RadarError: Error, Equatable, Sendable {
    case invalidURL
    case duplicateSource
}
