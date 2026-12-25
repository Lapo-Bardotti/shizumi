import Foundation
import ShizumiLocalization

/// The person's card in Settings > Profile. One number decides the whole look, so the same number always
/// draws the same card and only the number is stored. Nothing on it says anything about the person: the name and
/// the date come from the workspace, the nickname and the art are drawn by lot.
public struct ProfileCard: Codable, Equatable, Sendable {
    /// The paper and ink of a card.
    public enum Ink: String, CaseIterable, Sendable {
        case mist, night, forest, dawn, clay, plum
    }

    public let seed: Int

    public init(seed: Int) { self.seed = seed }

    /// The card a workspace starts with: always the same one for it.
    public init(for workspace: Workspace.ID) {
        seed = workspace.rawValue.uuidString.utf8.reduce(5381) { ($0 &* 33) ^ Int($1) }
    }

    public var ink: Ink { pick(Ink.allCases, salt: 1) }

    /// The landscape of the art, one of the videos the app ships.
    public var clip: SceneClip {
        SceneClip(light: pick(SkyLight.allCases, salt: 3), weather: pick([.clear, .cloudy], salt: 4))
    }

    /// Where the art is cut from the landscape, from its left edge (0) to its right one (1).
    public var focus: Double { Double(draw(101, salt: 5)) / 100 }

    public var nickname: String {
        let noun = pick(Self.nouns, salt: 6)
        let adjective = pick(Self.adjectives, salt: 7)
        let chosen = noun.isFeminine ? adjective.feminine : adjective.masculine
        // English puts the adjective first: "Quiet River", where Portuguese says "Rio Quieto".
        return AppLanguage.current == .english ? "\(chosen) \(noun.word)" : "\(noun.word) \(chosen)"
    }

    /// Another card, with another nickname, paper and landscape.
    public func shuffled() -> ProfileCard {
        while true {
            let new = ProfileCard(seed: .random(in: 0...Int.max))
            if new.nickname != nickname, new.ink != ink, new.clip != clip { return new }
        }
    }

    private func pick<T>(_ options: [T], salt: UInt64) -> T { options[draw(options.count, salt: salt)] }

    /// SplitMix64, written out because the order of the standard generator may change between Swift versions.
    private func draw(_ count: Int, salt: UInt64) -> Int {
        var mixed = UInt64(bitPattern: Int64(seed)) &+ salt &* 0x9E37_79B9_7F4A_7C15
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return Int((mixed ^ (mixed >> 31)) % UInt64(count))
    }

    private static let nouns: [(word: String, isFeminine: Bool)] = [
        (L("Rio"), false), (L("Pinheiro"), false), (L("Vale"), false), (L("Cume"), false), (L("Farol"), false),
        (L("Orvalho"), false),
        (L("Musgo"), false), (L("Vento"), false), (L("Riacho"), false), (L("Granito"), false), (L("Luar"), false),
        (L("Atalho"), false),
        (L("Névoa"), true), (L("Trilha"), true), (L("Serra"), true), (L("Brisa"), true), (L("Clareira"), true),
        (L("Aurora"), true),
        (L("Raiz"), true), (L("Lareira"), true), (L("Lanterna"), true), (L("Maré"), true), (L("Neblina"), true),
        (L("Pedra"), true),
    ]

    private static let adjectives: [(masculine: String, feminine: String)] = [
        (L("Quieto"), L("Quieta")), (L("Sereno"), L("Serena")), (L("Curioso"), L("Curiosa")),
        (L("Atento"), L("Atenta")),
        (L("Paciente"), L("Paciente")), (L("Veloz"), L("Veloz")), (L("Discreto"), L("Discreta")),
        (L("Audaz"), L("Audaz")),
        (L("Sonhador"), L("Sonhadora")), (L("Leve"), L("Leve")), (L("Inquieto"), L("Inquieta")),
        (L("Secreto"), L("Secreta")),
        (L("Valente"), L("Valente")), (L("Noturno"), L("Noturna")),
    ]
}
