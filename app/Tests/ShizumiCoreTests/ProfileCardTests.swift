import Foundation
import Testing

@testable import ShizumiCore

@Suite("Profile card")
struct ProfileCardTests {
    @Test("the same number always draws the same card, also after being stored")
    func isStable() throws {
        let card = ProfileCard(seed: 42)
        let stored = try JSONDecoder().decode(ProfileCard.self, from: JSONEncoder().encode(card))
        #expect(stored == card)
        // Written down: a change here would silently redraw everyone's card.
        #expect(card.nickname == "Musgo Leve" && card.ink == .night)
    }

    @Test("a workspace starts with its own card, the same every time")
    func startsFromTheWorkspace() {
        let id = Workspace.ID()
        #expect(ProfileCard(for: id) == ProfileCard(for: id))
        #expect(Set((0..<50).map { _ in ProfileCard(for: Workspace.ID()).nickname }).count > 25)
    }

    @Test("the dice always change the nickname, the paper and the landscape")
    func shuffles() {
        var card = ProfileCard(seed: -7)
        for _ in 0..<300 {
            let next = card.shuffled()
            #expect(next.nickname != card.nickname && next.ink != card.ink && next.clip != card.clip)
            #expect((0...1).contains(next.focus))
            card = next
        }
    }

    @Test("every landscape a card can draw is among the shipped videos")
    func usesShippedClips() {
        let scenes = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Resources/Scenes")
        for seed in 0..<400 {
            let file = scenes.appending(path: ProfileCard(seed: seed).clip.fileName)
            #expect(FileManager.default.fileExists(atPath: file.path))
        }
    }
}
