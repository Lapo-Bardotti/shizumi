import Foundation

#if canImport(FoundationXML)
    import FoundationXML
#endif
#if canImport(NaturalLanguage)
    import NaturalLanguage
#endif

// Knowledge radar: a small, deliberate feed. Sources are registered by the person,
// items are deduplicated, ranked with the reason shown, and never invented when nothing is new.

/// An RSS or Atom feed the person chose.
public struct FeedSource: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<FeedSource>

    /// What kind of source this is, as the person says.
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case primary, secondary, opinion
    }

    public var id: ID
    public var workspaceId: Workspace.ID
    public var title: String
    public var url: String
    /// Nil until the person says. The radar never guesses it.
    public var kind: Kind?
    /// Preferred sources rank a little higher: official and primary sources first.
    public var isPreferred: Bool
    public var isPaused: Bool
    /// Cache validators from the last answer, sent back so an unchanged feed costs nothing.
    public var etag: String?
    public var lastModified: String?
    public var lastFetchedAt: Date?
    /// Why the last collection failed, in words. Nil after a success.
    public var lastError: String?
    public var createdAt: Date

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, title: String, url: String, kind: Kind? = nil,
        isPreferred: Bool = false, isPaused: Bool = false, etag: String? = nil, lastModified: String? = nil,
        lastFetchedAt: Date? = nil,
        lastError: String? = nil, createdAt: Date
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.title = title
        self.url = url
        self.kind = kind
        self.isPreferred = isPreferred
        self.isPaused = isPaused
        self.etag = etag
        self.lastModified = lastModified
        self.lastFetchedAt = lastFetchedAt
        self.lastError = lastError
        self.createdAt = createdAt
    }
}

/// What the person wants from the radar. Stored as one setting per workspace.
public struct RadarPreferences: Equatable, Codable, Sendable {
    public var themes: [String] = []
    public var excludedWords: [String] = []
    /// Hours between collections. Daily by default.
    public var frequencyHours = 24
    /// Most items shown per theme, so one topic never fills the radar.
    public var perTheme = 3
    public var isPaused = false
    /// ISO 639-1 codes ("pt", "en"). Empty means any language.
    public var languages: [String] = []

    public init() {}

    // Every key is optional, so preferences saved before a new field still read.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        themes = try container.decodeIfPresent([String].self, forKey: .themes) ?? []
        excludedWords = try container.decodeIfPresent([String].self, forKey: .excludedWords) ?? []
        frequencyHours = try container.decodeIfPresent(Int.self, forKey: .frequencyHours) ?? 24
        perTheme = try container.decodeIfPresent(Int.self, forKey: .perTheme) ?? 3
        isPaused = try container.decodeIfPresent(Bool.self, forKey: .isPaused) ?? false
        languages = try container.decodeIfPresent([String].self, forKey: .languages) ?? []
    }
}

/// One entry read from a feed, before it is ranked or stored.
public struct FeedEntry: Equatable, Sendable {
    public var title: String
    public var link: String
    /// Plain text excerpt, already stripped of markup and shortened.
    public var summary: String
    public var published: Date?
    /// ISO 639-1 code the feed declares, or the one read from the text. Nil when neither is known.
    public var language: String?
    /// The feed files it under opinion, editorial or column.
    public var isOpinion: Bool

    public init(
        title: String, link: String, summary: String = "", published: Date? = nil, language: String? = nil,
        isOpinion: Bool = false
    ) {
        self.title = title
        self.link = link
        self.summary = summary
        self.published = published
        self.language = language
        self.isOpinion = isOpinion
    }
}

/// An item kept for the radar: metadata and a short excerpt, never the whole article.
public struct RadarItem: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<RadarItem>

    public enum State: String, Codable, Sendable {
        case new, read, saved, dismissed
    }

    public var id: ID
    public var workspaceId: Workspace.ID
    public var sourceId: FeedSource.ID
    public var title: String
    public var summary: String
    /// Canonical URL of the original. The item always links back to it.
    public var url: String
    /// Normalized title, the second dedup key: the same story under two URLs is kept once.
    public var contentKey: String
    public var publishedAt: Date?
    public var collectedAt: Date
    public var themes: [String]
    public var score: Double
    public var state: State
    /// The feed filed it under opinion, editorial or column.
    public var isOpinion: Bool

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, sourceId: FeedSource.ID, title: String, summary: String, url: String,
        contentKey: String, publishedAt: Date?, collectedAt: Date, themes: [String], score: Double, state: State = .new,
        isOpinion: Bool = false
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.sourceId = sourceId
        self.title = title
        self.summary = summary
        self.url = url
        self.contentKey = contentKey
        self.publishedAt = publishedAt
        self.collectedAt = collectedAt
        self.themes = themes
        self.score = score
        self.state = state
        self.isOpinion = isOpinion
    }
}

public enum FeedError: Error, Equatable, Sendable {
    case notAFeed
    case malformed(String)
}

/// Reads RSS 2.0 and Atom. Feed content is data: it is shortened to text and never interpreted.
public enum FeedParser {
    public static let excerptLength = 280

    public static func parse(_ data: Data) throws(FeedError) -> [FeedEntry] {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse() else {
            throw .malformed(parser.parserError?.localizedDescription ?? "XML inválido")
        }
        guard delegate.isFeed else { throw .notAFeed }
        return delegate.entries.compactMap { raw in
            let title = text(raw.title)
            guard !title.isEmpty, let link = canonicalURL(raw.link) else { return nil }
            let summary = excerpt(raw.summary)
            return FeedEntry(
                title: title, link: link, summary: summary, published: date(raw.published),
                language: languageCode(raw.language ?? delegate.feedLanguage) ?? detectLanguage(title + ". " + summary),
                isOpinion: isOpinion(categories: raw.categories, link: link))
        }
    }

    /// "pt-BR" and "pt_br" read as "pt". Nil for anything that is not a two or three letter code.
    static func languageCode(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let code =
            raw.trimmingCharacters(in: .whitespaces).lowercased()
            .split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        return (2...3).contains(code.count) && code.allSatisfy(\.isLetter) ? code : nil
    }

    /// The language the text is most likely in, only when the guess is confident.
    static func detectLanguage(_ text: String) -> String? {
        #if canImport(NaturalLanguage)
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(text)
            guard let (language, probability) = recognizer.languageHypotheses(withMaximum: 1).first,
                probability >= 0.6, language != .undetermined
            else { return nil }
            return languageCode(language.rawValue)
        #else
            return nil
        #endif
    }

    /// Words feeds use for opinion sections, folded: "Opinião", "Opinion", "Editorial", "Colunas", "Columns".
    static let opinionMarkers = ["opini", "editorial", "colun", "column", "op-ed"]

    /// From the item's categories or a path segment of its link. The feed says it; nothing is inferred
    /// from the text.
    static func isOpinion(categories: [String], link: String) -> Bool {
        let segments = URLComponents(string: link)?.path.split(separator: "/").map(String.init) ?? []
        return (categories + segments).map(RadarRanker.fold).contains { word in
            opinionMarkers.contains(where: word.contains)
        }
    }

    /// Markup removed, entities decoded, whitespace collapsed.
    public static func text(_ html: String) -> String {
        var text = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        for (entity, character) in [
            ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
            ("&amp;", "&"),
        ] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func excerpt(_ html: String) -> String {
        let plain = text(html)
        guard plain.count > excerptLength else { return plain }
        let cut = plain.prefix(excerptLength)
        let word = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return word + "…"
    }

    /// Lowercase scheme and host, no `www.`, no fragment, no tracking parameters, no trailing slash.
    /// Only http and https: anything else is not a link the radar opens.
    public static func canonicalURL(_ raw: String) -> String? {
        guard var parts = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
            let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
            let host = parts.host?.lowercased(), !host.isEmpty
        else { return nil }
        parts.scheme = scheme
        parts.host = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        parts.fragment = nil
        let tracking = ["fbclid", "gclid", "mc_cid", "mc_eid", "ref"]
        let kept = parts.queryItems?.filter { item in
            !item.name.lowercased().hasPrefix("utm_") && !tracking.contains(item.name.lowercased())
        }
        parts.queryItems = kept?.isEmpty == false ? kept : nil
        if parts.path.count > 1, parts.path.hasSuffix("/") { parts.path.removeLast() }
        return parts.string
    }

    /// Lowercase, no accents, letters and digits only: the same headline matches across sources.
    public static func contentKey(_ title: String) -> String {
        title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init).joined()
    }

    static func date(_ raw: String) -> Date? {
        let raw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if let iso = try? Date(raw, strategy: .iso8601) { return iso }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz", "dd MMM yyyy HH:mm:ss Z"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: raw) { return date }
        }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: raw)
    }

    private struct Raw {
        var title = ""
        var link = ""
        var summary = ""
        var published = ""
        var categories: [String] = []
        var language: String?
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var entries: [Raw] = []
        var isFeed = false
        /// RSS `<language>` or the Atom feed's `xml:lang`.
        var feedLanguage: String?
        private var current: Raw?
        private var buffer = ""
        private var hasSummary = false

        func parser(
            _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
            attributes: [String: String] = [:]
        ) {
            buffer = ""
            switch name {
            case "rss", "rdf:RDF": isFeed = true
            case "feed":
                isFeed = true
                feedLanguage = attributes["xml:lang"]
            case "item", "entry":
                current = Raw()
                current?.language = attributes["xml:lang"]
                hasSummary = false
            // Atom puts the category in an attribute; RSS in the text, read at the end of the element.
            case "category" where current != nil:
                if let term = attributes["term"] { current?.categories.append(term) }
            case "link" where current != nil:
                // Atom: the alternate link, or the first one without a rel.
                if let href = attributes["href"], attributes["rel"] == nil || attributes["rel"] == "alternate" {
                    if current?.link.isEmpty == true { current?.link = href }
                }
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { buffer += string }

        func parser(_ parser: XMLParser, foundCDATA cdataBlock: Data) {
            buffer += String(decoding: cdataBlock, as: UTF8.self)
        }

        func parser(
            _ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?
        ) {
            guard current != nil else {
                if name == "language" || name == "dc:language" { feedLanguage = buffer }
                buffer = ""
                return
            }
            switch name {
            case "title": current?.title = buffer
            case "category" where !buffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
                current?.categories.append(buffer)
            case "link" where current?.link.isEmpty == true: current?.link = buffer
            // The summary wins over the full content, which is longer than the radar keeps.
            case "description", "summary":
                current?.summary = buffer
                hasSummary = true
            case "content",
                "content:encoded" where !hasSummary:
                current?.summary = buffer
            case "pubDate", "published", "dc:date": current?.published = buffer
            case "updated" where current?.published.isEmpty == true: current?.published = buffer
            case "item", "entry":
                if let current { entries.append(current) }
                current = nil
            default: break
            }
            buffer = ""
        }
    }
}

/// Orders new entries by interest, novelty, source and diversity, and says why each one is there.
public enum RadarRanker {
    public struct Ranked: Equatable, Sendable {
        public var entry: FeedEntry
        public var themes: [String]
        public var score: Double

        public init(entry: FeedEntry, themes: [String], score: Double) {
            self.entry = entry
            self.themes = themes
            self.score = score
        }
    }

    /// Entries older than this are not news anymore.
    public static let maxAgeDays = 14.0

    /// - Returns: entries that match at least one theme and no excluded word, best first, at most
    ///   `perTheme` per theme. Without themes, nothing: the radar does not guess interests.
    public static func rank(
        _ entries: [FeedEntry], preferences: RadarPreferences, isPreferred: Bool, now: Date
    ) -> [Ranked] {
        let themes = preferences.themes.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let excluded = preferences.excludedWords.map(fold).filter { !$0.isEmpty }
        let ranked = entries.compactMap { entry -> Ranked? in
            // An item whose language is unknown stays: dropping it would hide news on a guess.
            if !preferences.languages.isEmpty, let language = entry.language,
                !preferences.languages.contains(language)
            {
                return nil
            }
            let text = fold(entry.title + " " + entry.summary)
            guard !excluded.contains(where: text.contains) else { return nil }
            let matched = themes.filter { text.contains(fold($0)) }
            guard !matched.isEmpty else { return nil }
            let age = entry.published.map { now.timeIntervalSince($0) / 86_400 } ?? maxAgeDays / 2
            guard age <= maxAgeDays else { return nil }
            let novelty = max(0, 1 - max(age, 0) / maxAgeDays)
            let score = Double(matched.count) * 2 + novelty + (isPreferred ? 1 : 0)
            return Ranked(entry: entry, themes: matched, score: (score * 100).rounded() / 100)
        }
        .sorted { ($0.score, $0.entry.title) > ($1.score, $1.entry.title) }
        return capped(ranked, perTheme: preferences.perTheme) { $0.themes }
    }

    /// Keeps the best of each theme first, so the feed stays varied.
    public static func capped<T>(_ items: [T], perTheme limit: Int, themes: (T) -> [String]) -> [T] {
        var counts: [String: Int] = [:]
        return items.filter { item in
            let keys = themes(item)
            guard keys.contains(where: { counts[$0, default: 0] < limit }) else { return false }
            for key in keys { counts[key, default: 0] += 1 }
            return true
        }
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
    }
}
