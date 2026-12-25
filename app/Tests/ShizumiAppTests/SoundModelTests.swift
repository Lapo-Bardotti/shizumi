import Foundation
import ShizumiCore
import ShizumiStore
import Testing

@testable import ShizumiApp

@MainActor
@Suite("Sound model: stored choices and installed sets")
struct SoundModelTests {
    let now = Date(timeIntervalSince1970: 1_796_100_000)

    @Test("choices survive a new model, and a set counts as installed only with every file")
    func storedAndInstalled() throws {
        let database = try AppDatabase.inMemory()
        let workspace = try database.loadOrCreateWorkspace(now: now)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let model = SoundModel(database: database, workspaceID: workspace.id, resources: folder) { now }
        #expect(!model.isInstalled(.office))
        #expect(model.notificationSound == nil)
        model.preferences.collection = .office
        model.preferences.effectsOn = true

        for cue in SoundCue.allCases.dropLast() {
            try Data().write(to: folder.appending(path: cue.fileName(in: .office)))
        }
        #expect(!model.isInstalled(.office), "one file missing")
        try Data().write(to: folder.appending(path: SoundCue.allCases.last!.fileName(in: .office)))
        #expect(model.isInstalled(.office))
        #expect(model.notificationSound == "office-notify.caf")

        let reopened = SoundModel(database: database, workspaceID: workspace.id, resources: folder) { now }
        #expect(reopened.preferences.collection == .office)
        #expect(reopened.preferences.effectsOn)
    }
}
