import Foundation

/// The three stretches of the day the greeting follows.
public enum DayPeriod: String, Codable, Sendable, CaseIterable {
    case morning, afternoon, evening

    public init(hour: Int) {
        switch hour {
        case 5..<12: self = .morning
        case 12..<18: self = .afternoon
        default: self = .evening
        }
    }

    public func salutation(in language: GreetingLanguage = .portuguese) -> String {
        switch (self, language) {
        case (.morning, .portuguese): "Bom dia"
        case (.afternoon, .portuguese): "Boa tarde"
        case (.evening, .portuguese): "Boa noite"
        case (.morning, .english): "Good morning"
        case (.afternoon, .english): "Good afternoon"
        case (.evening, .english): "Good evening"
        }
    }

    /// "Bom dia, Ana." or "Bom dia." when there is no name or personalisation is off.
    public func salutation(name: String?, in language: GreetingLanguage = .portuguese) -> String {
        let salutation = salutation(in: language)
        guard let name, !name.isEmpty else { return salutation + "." }
        return "\(salutation), \(name)."
    }
}

/// Languages the greeting speaks. The rest of the interface stays in Portuguese.
public enum GreetingLanguage: String, Codable, Sendable, CaseIterable {
    case portuguese = "pt-BR"
    case english = "en"

    /// The workspace's language code. Anything not English is Portuguese, the default.
    public init(code: String) {
        self = code.lowercased().hasPrefix("en") ? .english : .portuguese
    }
}

/// One curated line shown under the salutation.
public struct GreetingLine: Identifiable, Equatable, Sendable {
    public let id: String
    public let text: String
    public let english: String
    /// Nil fits any period.
    public let period: DayPeriod?

    public func text(in language: GreetingLanguage) -> String {
        language == .english ? english : text
    }
}

/// Local library of curated lines. No assumed feelings, health or intent; no guilt, no praise.
/// Lines never state facts about the person's work, so none of them needs data to be true.
public enum GreetingLibrary {
    public static let lines: [GreetingLine] = [
        GreetingLine(
            id: "attention", text: "O que merece sua atenção agora?", english: "What deserves your attention now?",
            period: nil),
        GreetingLine(
            id: "matters", text: "Que tal começar pelo que realmente importa?",
            english: "How about starting with what really matters?", period: nil),
        GreetingLine(id: "one-thing", text: "Uma coisa de cada vez.", english: "One thing at a time.", period: nil),
        GreetingLine(id: "next-step", text: "Qual é o próximo passo?", english: "What is the next step?", period: nil),
        GreetingLine(
            id: "where-start", text: "Por onde você quer começar?", english: "Where do you want to start?", period: nil),
        GreetingLine(
            id: "off-paper", text: "O que precisa sair do papel primeiro?",
            english: "What needs to get off the page first?", period: nil),
        GreetingLine(
            id: "pick-one", text: "Escolha uma coisa e comece por ela.", english: "Pick one thing and start there.",
            period: nil),
        GreetingLine(
            id: "can-wait", text: "O que pode esperar, e o que não pode?", english: "What can wait, and what cannot?",
            period: nil),
        GreetingLine(
            id: "small-step", text: "Um passo pequeno já move o projeto.",
            english: "A small step already moves the project.", period: nil),
        GreetingLine(
            id: "see-done", text: "O que você quer ver pronto?", english: "What do you want to see finished?",
            period: nil),
        GreetingLine(
            id: "deadline-first", text: "Comece pelo que tem prazo.", english: "Start with what has a deadline.",
            period: nil),
        GreetingLine(
            id: "write-down", text: "Há algo para tirar da cabeça e anotar?",
            english: "Is there something to get out of your head and write down?", period: nil),
        GreetingLine(
            id: "unlock", text: "Que decisão destrava o resto?", english: "Which decision unlocks the rest?",
            period: nil),
        GreetingLine(
            id: "m-one-at-a-time", text: "Hoje pode começar por uma coisa de cada vez.",
            english: "Today can start with one thing at a time.", period: .morning),
        GreetingLine(
            id: "m-whole-day", text: "O dia ainda está inteiro.", english: "The day is still whole.", period: .morning),
        GreetingLine(
            id: "m-first", text: "Qual é a primeira coisa de hoje?", english: "What is the first thing today?",
            period: .morning),
        GreetingLine(
            id: "a-still-time", text: "Ainda dá tempo de avançar em uma coisa.",
            english: "There is still time to move one thing forward.", period: .afternoon),
        GreetingLine(
            id: "a-close-day", text: "O que falta para fechar o dia?", english: "What is left to close the day?",
            period: .afternoon),
        GreetingLine(
            id: "a-review", text: "Vale rever as prioridades de hoje?", english: "Worth a look at today's priorities?",
            period: .afternoon),
        GreetingLine(
            id: "e-tomorrow", text: "Quer preparar o próximo passo de amanhã?",
            english: "Want to set up tomorrow's next step?", period: .evening),
        GreetingLine(
            id: "e-restart", text: "Que tal deixar anotado por onde recomeçar?",
            english: "How about noting where to pick up again?", period: .evening),
        GreetingLine(
            id: "e-leave", text: "O que fica para amanhã?", english: "What stays for tomorrow?", period: .evening),
    ]

    public static func lines(for period: DayPeriod) -> [GreetingLine] {
        lines.filter { $0.period == nil || $0.period == period }
    }
}

/// What is remembered between launches, so a line holds for its period and does not come back soon.
public struct GreetingState: Codable, Equatable, Sendable {
    public var currentID: String?
    public var period: DayPeriod?
    public var day: Day?
    /// Most recent last.
    public var recent: [String] = []

    public init() {}
}

public enum GreetingRotation {
    /// How many past lines are kept out of the draw.
    public static let memory = 12

    /// The line for this period of this day. Returning in the same period keeps the line;
    /// a new period draws one that is not among the last twelve, when the library allows it.
    public static func line(
        state: inout GreetingState, period: DayPeriod, day: Day, using generator: inout some RandomNumberGenerator
    ) -> GreetingLine {
        let pool = GreetingLibrary.lines(for: period)
        if state.period == period, state.day == day, let current = pool.first(where: { $0.id == state.currentID }) {
            return current
        }
        var candidates = pool.filter { !state.recent.contains($0.id) }
        if candidates.isEmpty { candidates = pool.filter { $0.id != state.currentID } }
        let line = candidates.randomElement(using: &generator) ?? pool[0]
        state.currentID = line.id
        state.period = period
        state.day = day
        state.recent = Array((state.recent + [line.id]).suffix(memory))
        return line
    }
}
