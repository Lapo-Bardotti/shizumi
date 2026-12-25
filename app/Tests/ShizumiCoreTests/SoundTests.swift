import Foundation
import ShizumiCore
import Testing

@Suite("Sound preferences and ambience rule")
struct SoundTests {
    let start = Date(timeIntervalSince1970: 1_796_100_000)

    @Test("saved preferences missing newer fields keep the defaults instead of failing")
    func oldPreferences() throws {
        let decoded = try JSONDecoder().decode(SoundPreferences.self, from: Data(#"{"effectsOn":true}"#.utf8))
        #expect(decoded.effectsOn)
        #expect(!decoded.ambienceOn)
        #expect(decoded.collection == .nature)
        #expect(decoded.ambienceMinutes == nil)
        #expect(try JSONDecoder().decode(SoundPreferences.self, from: Data("{}".utf8)) == SoundPreferences())
    }

    @Test("each cue names its file by collection")
    func fileNames() {
        #expect(SoundCue.ambience.fileName(in: .office) == "office-ambience.caf")
        #expect(SoundCue.destructive.fileName(in: .nature) == "nature-destructive.caf")
    }

    @Test("the ambience plays only on, on screen, not in low power, and within its timer")
    func ambienceRule() {
        var preferences = SoundPreferences()
        let plays = { (onScreen: Bool, lowPower: Bool, at: Date) in
            SoundCue.ambiencePlays(preferences, homeOnScreen: onScreen, lowPower: lowPower, startedAt: start, now: at)
        }
        #expect(!plays(true, false, start), "off by default")
        preferences.ambienceOn = true
        #expect(plays(true, false, start))
        #expect(!plays(false, false, start))
        #expect(!plays(true, true, start))
        preferences.ambienceMinutes = 15
        #expect(plays(true, false, start.addingTimeInterval(14 * 60)))
        #expect(!plays(true, false, start.addingTimeInterval(15 * 60)))
    }
}
