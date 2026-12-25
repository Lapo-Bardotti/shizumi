import Foundation
import Testing

@testable import ShizumiCore

@Suite("Knowledge radar")
struct RadarTests {
    let now = Date(timeIntervalSince1970: 1_796_000_000)

    let rss = Data(
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/">
          <channel>
            <title>Blog</title>
            <item>
              <title>Modelos locais &amp; privacidade</title>
              <link>https://www.Example.com/posts/local/?utm_source=rss&amp;id=7#top</link>
              <description><![CDATA[<p>Rodar <b>IA local</b> no Mac.</p>]]></description>
              <content:encoded><![CDATA[<p>Texto completo que não deve ser guardado.</p>]]></content:encoded>
              <pubDate>Mon, 30 Nov 2026 10:00:00 +0000</pubDate>
            </item>
            <item>
              <title>Sem link</title>
            </item>
            <item>
              <title>Link perigoso</title>
              <link>javascript:alert(1)</link>
            </item>
          </channel>
        </rss>
        """.utf8)

    let atom = Data(
        """
        <?xml version="1.0" encoding="utf-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title>Notas</title>
          <entry>
            <title>Design de interfaces calmas</title>
            <link rel="self" href="https://example.org/feed/1"/>
            <link rel="alternate" href="https://example.org/notas/design/"/>
            <summary>Menos ruído, mais foco.</summary>
            <updated>2026-12-01T08:30:00Z</updated>
          </entry>
        </feed>
        """.utf8)

    @Test("RSS keeps title, canonical link, a plain excerpt and the date; unusable entries are dropped")
    func rssEntries() throws {
        let entries = try FeedParser.parse(rss)
        #expect(entries.count == 1)
        let entry = try #require(entries.first)
        #expect(entry.title == "Modelos locais & privacidade")
        #expect(entry.link == "https://example.com/posts/local?id=7")
        #expect(entry.summary == "Rodar IA local no Mac.")
        #expect(entry.published == Date(timeIntervalSince1970: 1_796_032_800))
    }

    @Test("Atom uses the alternate link and the summary")
    func atomEntries() throws {
        let entry = try #require(try FeedParser.parse(atom).first)
        #expect(entry.link == "https://example.org/notas/design")
        #expect(entry.summary == "Menos ruído, mais foco.")
        #expect(entry.published != nil)
    }

    @Test("a page that is not a feed, or broken XML, is refused instead of read as empty")
    func notAFeed() {
        #expect(throws: FeedError.notAFeed) { try FeedParser.parse(Data("<html><body>oi</body></html>".utf8)) }
        #expect(throws: FeedError.self) { try FeedParser.parse(Data("<rss><channel>".utf8)) }
    }

    @Test("long excerpts stop at a word and the same headline gives the same key")
    func excerptAndKey() {
        let long = String(repeating: "palavra ", count: 80)
        let excerpt = FeedParser.excerpt(long)
        #expect(excerpt.count <= FeedParser.excerptLength + 1)
        #expect(excerpt.hasSuffix("…"))
        #expect(
            FeedParser.contentKey("Modelos Locais: Privacidade!") == FeedParser.contentKey("modelos locais privacidade")
        )
    }

    @Test("ranking needs a theme, drops excluded words and old news, and says which themes matched")
    func ranking() {
        var preferences = RadarPreferences()
        preferences.themes = ["IA local", "design"]
        preferences.excludedWords = ["patrocinado"]
        preferences.perTheme = 1
        let day: TimeInterval = 86_400
        let entries = [
            FeedEntry(title: "IA local no Mac", link: "https://a.com/1", published: now - day),
            FeedEntry(title: "Outra de IA local", link: "https://a.com/2", published: now - 2 * day),
            FeedEntry(title: "Design calmo", link: "https://a.com/3", published: now - day),
            FeedEntry(title: "IA local patrocinado", link: "https://a.com/4", published: now),
            FeedEntry(title: "Design antigo", link: "https://a.com/5", published: now - 30 * day),
            FeedEntry(title: "Culinária", link: "https://a.com/6", published: now),
        ]
        let ranked = RadarRanker.rank(entries, preferences: preferences, isPreferred: false, now: now)
        // Same score: the tie is broken by title, so the order never depends on the feed's order.
        #expect(ranked.map(\.entry.link) == ["https://a.com/1", "https://a.com/3"])
        #expect(ranked.first { $0.entry.link == "https://a.com/1" }?.themes == ["IA local"])
        #expect(RadarRanker.rank(entries, preferences: RadarPreferences(), isPreferred: false, now: now).isEmpty)
    }

    @Test("the declared language wins, codes are shortened, and the text is read only when nothing is declared")
    func languages() throws {
        let rss = Data(
            """
            <rss version="2.0"><channel><title>Blog</title><language>en-US</language>
              <item><title>Local models</title><link>https://example.com/a</link></item>
            </channel></rss>
            """.utf8)
        #expect(try FeedParser.parse(rss).first?.language == "en")
        let atom = Data(
            """
            <feed xmlns="http://www.w3.org/2005/Atom" xml:lang="pt-BR"><title>Notas</title>
              <entry><title>A</title><link href="https://example.org/a"/></entry>
              <entry xml:lang="es"><title>B</title><link href="https://example.org/b"/></entry>
            </feed>
            """.utf8)
        #expect(try FeedParser.parse(atom).map(\.language) == ["pt", "es"])
        let undeclared = Data(
            """
            <rss version="2.0"><channel><title>Blog</title>
              <item><title>Como rodar modelos de linguagem no próprio computador sem enviar dados</title>
                <link>https://example.com/b</link>
                <description>Um guia passo a passo para quem quer privacidade e não quer pagar por uso.</description></item>
            </channel></rss>
            """.utf8)
        #expect(try FeedParser.parse(undeclared).first?.language == "pt")
        #expect(FeedParser.languageCode("pt_BR") == "pt")
        #expect(FeedParser.languageCode("x1") == nil)
    }

    @Test("with languages chosen, other languages leave and unknown ones stay")
    func languageFilter() {
        var preferences = RadarPreferences()
        preferences.themes = ["IA"]
        preferences.languages = ["pt"]
        let entries = [
            FeedEntry(title: "IA em português", link: "https://a.com/1", language: "pt"),
            FeedEntry(title: "IA in English", link: "https://a.com/2", language: "en"),
            FeedEntry(title: "IA sem idioma", link: "https://a.com/3"),
        ]
        let ranked = RadarRanker.rank(entries, preferences: preferences, isPreferred: false, now: now)
        #expect(Set(ranked.map(\.entry.link)) == ["https://a.com/1", "https://a.com/3"])
    }

    @Test("opinion comes from the feed's categories or the link's path, never from the text")
    func opinion() throws {
        let feed = Data(
            """
            <rss version="2.0"><channel><title>Jornal</title>
              <item><title>A</title><link>https://jornal.com/mercado/a</link><category>Opinião</category></item>
              <item><title>B</title><link>https://jornal.com/colunas/fulano/b</link></item>
              <item><title>C, uma opinião forte</title><link>https://jornal.com/mercado/c</link></item>
            </channel></rss>
            """.utf8)
        #expect(try FeedParser.parse(feed).map(\.isOpinion) == [true, true, false])
        let atom = Data(
            """
            <feed xmlns="http://www.w3.org/2005/Atom"><title>N</title>
              <entry><title>D</title><link href="https://n.com/d"/><category term="editorial"/></entry>
            </feed>
            """.utf8)
        #expect(try FeedParser.parse(atom).first?.isOpinion == true)
    }

    @Test("preferences saved before the languages field still read, with their values")
    func oldPreferences() throws {
        let old = Data(#"{"themes":["IA"],"excludedWords":[],"frequencyHours":12,"perTheme":2,"isPaused":true}"#.utf8)
        let preferences = try JSONDecoder().decode(RadarPreferences.self, from: old)
        #expect(preferences.themes == ["IA"])
        #expect(preferences.frequencyHours == 12)
        #expect(preferences.isPaused)
        #expect(preferences.languages.isEmpty)
    }
}
