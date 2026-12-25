import AVFoundation
import AppKit
import ShizumiCore
import Testing

@testable import ShizumiApp

@Suite("Profile card image")
@MainActor
struct ProfileCardImageTests {
    @Test("the saved image has the card at four times its size, with the landscape on it")
    func rendersThePNG() async throws {
        let card = ProfileCard(seed: 42)
        let clip = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Resources/Scenes/\(card.clip.fileName)")
        let art = try await AVAssetImageGenerator(asset: AVURLAsset(url: clip)).image(at: .zero).image
        let plain = try #require(try NSBitmapImageRep(data: face(card, art: nil).png()))
        let drawn = try #require(try NSBitmapImageRep(data: face(card, art: art).png()))

        #expect(drawn.pixelsWide == 1024 && drawn.pixelsHigh == 1616)
        #expect(drawn.colorAt(x: 512, y: 300) != plain.colorAt(x: 512, y: 300))
        // The corners outside the card stay clear.
        #expect(drawn.colorAt(x: 0, y: 0)?.alphaComponent == 0)
    }

    private func face(_ card: ProfileCard, art: CGImage?) -> ProfileCardFace {
        ProfileCardFace(card: card, name: "Ana", since: Date(timeIntervalSince1970: 1_790_000_000), art: art)
    }
}
