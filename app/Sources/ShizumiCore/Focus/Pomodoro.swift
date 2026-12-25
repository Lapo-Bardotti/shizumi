import Foundation
import ShizumiLocalization

/// The Focus destination's timers: focus cycles with short and long breaks. Pure: the clock comes in
/// from outside, so a test moves time by hand.
public struct FocusPreferences: Codable, Equatable, Sendable {
    public var focusMinutes = 25
    public var shortBreakMinutes = 5
    public var longBreakMinutes = 15
    /// Focus cycles before a long break.
    public var cyclesPerRound = 4
    /// A soft bell when a phase ends. Its own switch: the interface sounds are off by default.
    public var bellOn = true
    public var bellVolume = 0.6
    /// The break suggests a minute of breathing; never starts it.
    public var suggestsBreathing = true
    /// The next phase starts by itself when one ends.
    public var autoStartsNext = false

    public static let minuteRange = 1...120
    public static let cycleRange = 2...8

    public init() {}

    public func minutes(of phase: FocusPhase) -> Int {
        switch phase {
        case .focus: focusMinutes
        case .shortBreak: shortBreakMinutes
        case .longBreak: longBreakMinutes
        }
    }

    // Every field is optional on read, so a preference added later never resets the saved ones.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let base = FocusPreferences()
        focusMinutes = try container.decodeIfPresent(Int.self, forKey: .focusMinutes) ?? base.focusMinutes
        shortBreakMinutes =
            try container.decodeIfPresent(Int.self, forKey: .shortBreakMinutes) ?? base.shortBreakMinutes
        longBreakMinutes = try container.decodeIfPresent(Int.self, forKey: .longBreakMinutes) ?? base.longBreakMinutes
        cyclesPerRound = try container.decodeIfPresent(Int.self, forKey: .cyclesPerRound) ?? base.cyclesPerRound
        bellOn = try container.decodeIfPresent(Bool.self, forKey: .bellOn) ?? base.bellOn
        bellVolume = try container.decodeIfPresent(Double.self, forKey: .bellVolume) ?? base.bellVolume
        suggestsBreathing =
            try container.decodeIfPresent(Bool.self, forKey: .suggestsBreathing) ?? base.suggestsBreathing
        autoStartsNext = try container.decodeIfPresent(Bool.self, forKey: .autoStartsNext) ?? base.autoStartsNext
    }
}

public enum FocusPhase: String, Codable, Sendable, CaseIterable {
    case focus, shortBreak, longBreak

    public var title: String {
        switch self {
        case .focus: L("Foco")
        case .shortBreak: L("Pausa")
        case .longBreak: L("Pausa longa")
        }
    }

    public var isBreak: Bool { self != .focus }
}

/// One pomodoro round: which phase, how many focus cycles are behind, and whether the clock runs.
public struct PomodoroTimer: Equatable, Sendable {
    public enum Clock: Equatable, Sendable {
        /// Ready to start, with the whole phase ahead.
        case idle
        case running(endsAt: Date)
        case paused(remaining: TimeInterval)
    }

    /// A phase that reached its end, as the model hears about it.
    public struct Completion: Equatable, Sendable {
        public var phase: FocusPhase
        public var minutes: Int
        public var endedAt: Date
    }

    public private(set) var phase: FocusPhase = .focus
    /// Focus cycles finished in this round, 0 up to `cyclesPerRound`.
    public private(set) var cyclesDone = 0
    public private(set) var clock: Clock = .idle
    public var preferences: FocusPreferences

    public init(preferences: FocusPreferences = FocusPreferences()) {
        self.preferences = preferences
    }

    public var duration: TimeInterval { TimeInterval(preferences.minutes(of: phase) * 60) }

    public var isRunning: Bool {
        if case .running = clock { true } else { false }
    }

    public var isIdle: Bool { clock == .idle }

    /// Seconds left, never below zero.
    public func remaining(at now: Date) -> TimeInterval {
        switch clock {
        case .idle: duration
        case .running(let end): max(0, end.timeIntervalSince(now))
        case .paused(let left): left
        }
    }

    /// 0 at the start of the phase, 1 at its end.
    public func progress(at now: Date) -> Double {
        guard duration > 0 else { return 1 }
        return min(1, max(0, 1 - remaining(at: now) / duration))
    }

    /// The cycle the person is in or about to start, from 1.
    public var currentCycle: Int { min(cyclesDone + (phase == .focus ? 1 : 0), preferences.cyclesPerRound) }

    public mutating func start(at now: Date) {
        switch clock {
        case .idle: clock = .running(endsAt: now.addingTimeInterval(duration))
        case .paused(let left): clock = .running(endsAt: now.addingTimeInterval(left))
        case .running: break
        }
    }

    public mutating func pause(at now: Date) {
        guard case .running = clock else { return }
        clock = .paused(remaining: remaining(at: now))
    }

    /// Back to the start of the current phase, stopped.
    public mutating func restartPhase() {
        clock = .idle
    }

    /// A new round from the first focus cycle.
    public mutating func reset() {
        phase = .focus
        cyclesDone = 0
        clock = .idle
    }

    /// Ends the phase early without counting it, and gets the next one ready.
    public mutating func skip() {
        moveToNextPhase(countingFocus: false)
    }

    /// When the running phase has reached its end: the next phase is ready (or running, with auto start) and
    /// the finished one comes back so the model can ring, log time and count it. Nil while time is left.
    public mutating func completeIfDue(at now: Date) -> Completion? {
        guard case .running(let end) = clock, end <= now else { return nil }
        let done = Completion(phase: phase, minutes: preferences.minutes(of: phase), endedAt: end)
        moveToNextPhase(countingFocus: true)
        if preferences.autoStartsNext { clock = .running(endsAt: end.addingTimeInterval(duration)) }
        return done
    }

    /// The phase after this one: a break after focus (long once the round is done), focus after a break.
    public static func next(
        after phase: FocusPhase, cyclesDone: Int, cyclesPerRound: Int
    ) -> FocusPhase {
        switch phase {
        case .focus: cyclesDone >= cyclesPerRound ? .longBreak : .shortBreak
        case .shortBreak, .longBreak: .focus
        }
    }

    private mutating func moveToNextPhase(countingFocus: Bool) {
        if phase == .focus, countingFocus { cyclesDone += 1 }
        let following = Self.next(after: phase, cyclesDone: cyclesDone, cyclesPerRound: preferences.cyclesPerRound)
        // A skipped focus still moves to a break, but only the round's last cycle earns the long one.
        if phase == .longBreak { cyclesDone = 0 }
        phase = following
        clock = .idle
    }
}

/// Focus cycles finished per day, kept for a month: the Home shows today's count.
public struct FocusLog: Codable, Equatable, Sendable {
    public var cyclesByDay: [String: Int] = [:]
    public var minutesByDay: [String: Int] = [:]

    public static let keptDays = 31

    public init() {}

    public func cycles(on day: Day) -> Int { cyclesByDay[day.description] ?? 0 }
    public func minutes(on day: Day) -> Int { minutesByDay[day.description] ?? 0 }

    public mutating func record(minutes: Int, on day: Day) {
        cyclesByDay[day.description, default: 0] += 1
        minutesByDay[day.description, default: 0] += minutes
        let keep = Set(cyclesByDay.keys.sorted().suffix(Self.keptDays))
        cyclesByDay = cyclesByDay.filter { keep.contains($0.key) }
        minutesByDay = minutesByDay.filter { keep.contains($0.key) }
    }
}
