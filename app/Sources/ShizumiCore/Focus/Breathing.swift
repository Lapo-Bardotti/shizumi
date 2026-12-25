import Foundation
import ShizumiLocalization

/// One movement of a breathing pattern. `from` and `to` are how full the breath is, 0 empty and 1 full:
/// the stone on screen grows and shrinks with it.
public struct BreathStep: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case inhale, hold, exhale, rest
    }

    public var kind: Kind
    public var seconds: Double
    public var from: Double
    public var to: Double

    public init(_ kind: Kind, _ seconds: Double, from: Double, to: Double) {
        self.kind = kind
        self.seconds = seconds
        self.from = from
        self.to = to
    }

    public static func inhale(_ seconds: Double, from: Double = 0, to: Double = 1) -> BreathStep {
        BreathStep(.inhale, seconds, from: from, to: to)
    }

    public static func hold(_ seconds: Double) -> BreathStep { BreathStep(.hold, seconds, from: 1, to: 1) }
    public static func rest(_ seconds: Double) -> BreathStep { BreathStep(.rest, seconds, from: 0, to: 0) }

    public static func exhale(_ seconds: Double, from: Double = 1) -> BreathStep {
        BreathStep(.exhale, seconds, from: from, to: 0)
    }

    /// The word under the stone.
    public var cue: String {
        switch kind {
        case .inhale: L("Inspire")
        case .hold: L("Segure")
        case .exhale: L("Expire")
        case .rest: L("Descanse")
        }
    }
}

/// The techniques of Breathe. A pattern repeats until the session's minutes are over; Silence has no
/// pattern, only a bell at the start and at the end.
public enum BreathingTechnique: String, CaseIterable, Identifiable, Codable, Sendable {
    case box, fourSevenEight, coherent, sigh, silence

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .box: L("Respiração quadrada")
        case .fourSevenEight: "4-7-8"
        case .coherent: L("Respiração coerente")
        case .sigh: L("Suspiro fisiológico")
        case .silence: L("Sentar em silêncio")
        }
    }

    /// What it is good for, in one line.
    public var purpose: String {
        switch self {
        case .box: L("Acalma antes de uma tarefa difícil.")
        case .fourSevenEight: L("Desacelera no fim do dia.")
        case .coherent: L("Equilibra, num ritmo lento, de cerca de cinco respirações e meia por minuto.")
        case .sigh: L("Alívio rápido: duas inspirações e uma expiração longa.")
        case .silence: L("Só você e o sino, no começo e no fim.")
        }
    }

    /// The rhythm in numbers, as it is known.
    public var rhythm: String {
        switch self {
        case .box: "4 · 4 · 4 · 4"
        case .fourSevenEight: "4 · 7 · 8"
        case .coherent: "5,5 · 5,5"
        case .sigh: "2 + 1 · 6"
        case .silence: L("livre")
        }
    }

    public var pattern: [BreathStep] {
        switch self {
        case .box: [.inhale(4), .hold(4), .exhale(4), .rest(4)]
        case .fourSevenEight: [.inhale(4), .hold(7), .exhale(8)]
        case .coherent: [.inhale(5.5), .exhale(5.5)]
        // The second, short inhale tops the lungs up from where the first one left them.
        case .sigh: [.inhale(2, to: 0.75), .inhale(1, from: 0.75, to: 1), .exhale(6)]
        case .silence: []
        }
    }

    /// The length the session starts with; the person changes it.
    public var defaultMinutes: Int {
        switch self {
        case .box, .coherent: 3
        case .fourSevenEight: 2
        case .sigh: 1
        case .silence: 5
        }
    }

    public var cycleSeconds: Double { pattern.reduce(0) { $0 + $1.seconds } }

    /// Where the breath is `elapsed` seconds into the session.
    public func moment(at elapsed: TimeInterval) -> BreathMoment {
        let steps = pattern
        guard cycleSeconds > 0, let first = steps.first else {
            return BreathMoment(step: nil, stepIndex: 0, stepProgress: 0, fullness: 0.5, secondsLeftInStep: 0)
        }
        var into = max(0, elapsed).truncatingRemainder(dividingBy: cycleSeconds)
        for (index, step) in steps.enumerated() {
            if into < step.seconds {
                let progress = into / step.seconds
                return BreathMoment(
                    step: step, stepIndex: index, stepProgress: progress,
                    fullness: step.from + (step.to - step.from) * Self.ease(progress),
                    secondsLeftInStep: step.seconds - into)
            }
            into -= step.seconds
        }
        return BreathMoment(
            step: first, stepIndex: 0, stepProgress: 0, fullness: first.from, secondsLeftInStep: first.seconds)
    }

    /// Breath is not linear: it starts and ends gently.
    static func ease(_ t: Double) -> Double { 0.5 - cos(.pi * min(1, max(0, t))) / 2 }
}

public struct BreathMoment: Equatable, Sendable {
    /// Nil for Silence.
    public var step: BreathStep?
    public var stepIndex: Int
    public var stepProgress: Double
    /// 0 empty, 1 full.
    public var fullness: Double
    public var secondsLeftInStep: Double
}
