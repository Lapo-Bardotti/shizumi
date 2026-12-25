import Foundation
import ShizumiCore
import ShizumiStore
import Testing

@testable import ShizumiApp

@MainActor
@Suite("Radar model, no network")
struct RadarModelTests {
    let now = Date(timeIntervalSince1970: 1_796_100_000)

    @Test("a note made from an item lands in the chosen project with the excerpt and the original link")
    func createNote() throws {
        let database = try AppDatabase.inMemory()
        let workspace = try database.loadOrCreateWorkspace(now: now)
        let context = ChangeContext(now: now, source: "test")
        let project = try database.createProject(named: "Estudos", in: workspace.id, context: context)
        let source = try database.saveFeedSource(
            FeedSource(workspaceId: workspace.id, title: "Blog", url: "https://example.com/feed", createdAt: now),
            context: context)
        let ranked = RadarRanker.Ranked(
            entry: FeedEntry(title: "IA local", link: "https://example.com/a", summary: "Rodar no Mac."),
            themes: ["IA"], score: 1)
        try database.storeRadarEntries([ranked], from: source, at: now)
        let model = RadarModel(
            database: database, workspaceID: workspace.id,
            collector: RadarCollector { _ in
                Issue.record("no request expected")
                throw URLError(.notConnectedToInternet)
            }, now: { now })
        let item = try #require(model.snapshot.items.first)

        let note = try #require(model.createNote(from: item, in: project))

        #expect(note.projectId == project.id)
        #expect(note.title == "IA local")
        #expect(note.body == "Rodar no Mac.\n\nOriginal: https://example.com/a\nFonte: Blog")
        #expect(model.snapshot.items.first?.state == .read)
        #expect(try database.projects(for: workspace.id).notes.map(\.id) == [note.id])
    }
}
