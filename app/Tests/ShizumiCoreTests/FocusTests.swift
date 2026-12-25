import Foundation
import Testing

@testable import ShizumiCore

@Suite("Foco: pomodoro (21/12)")
struct PomodoroTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("a focus cycle runs its minutes and then a short break is ready")
    func focusThenBreak() {
        var timer = PomodoroTimer()
        timer.start(at: start)
        #expect(timer.remaining(at: start.addingTimeInterval(60)) == 24 * 60)
        #expect(timer.completeIfDue(at: start.addingTimeInterval(24 * 60)) == nil)

        let done = timer.completeIfDue(at: start.addingTimeInterval(25 * 60 + 3))
        #expect(done == .init(phase: .focus, minutes: 25, endedAt: start.addingTimeInterval(25 * 60)))
        #expect(timer.phase == .shortBreak && timer.cyclesDone == 1 && timer.isIdle)
    }

    @Test("the last cycle of the round earns the long break, which starts a new round")
    func longBreak() {
        var preferences = FocusPreferences()
        preferences.cyclesPerRound = 2
        var timer = PomodoroTimer(preferences: preferences)
        var now = start
        func finish() {
            timer.start(at: now)
            now += timer.duration
            _ = timer.completeIfDue(at: now)
        }
        finish()
        #expect(timer.phase == .shortBreak)
        finish()
        #expect(timer.phase == .focus)
        finish()
        #expect(timer.phase == .longBreak && timer.cyclesDone == 2)
        finish()
        #expect(timer.phase == .focus && timer.cyclesDone == 0 && timer.currentCycle == 1)
    }

    @Test("pausing keeps the time left, and resuming carries on from it")
    func pauseResume() {
        var timer = PomodoroTimer()
        timer.start(at: start)
        timer.pause(at: start.addingTimeInterval(600))
        #expect(timer.remaining(at: start.addingTimeInterval(5000)) == 15 * 60)
        timer.start(at: start.addingTimeInterval(5000))
        #expect(timer.remaining(at: start.addingTimeInterval(5060)) == 14 * 60)
        #expect(abs(timer.progress(at: start.addingTimeInterval(5060)) - 11.0 / 25) < 0.0001)
    }

    @Test("skipping a focus does not count it")
    func skipDoesNotCount() {
        var timer = PomodoroTimer()
        timer.start(at: start)
        timer.skip()
        #expect(timer.phase == .shortBreak && timer.cyclesDone == 0 && timer.isIdle)
    }

    @Test("with auto start the next phase runs from the moment the last one ended")
    func autoStart() {
        var preferences = FocusPreferences()
        preferences.autoStartsNext = true
        var timer = PomodoroTimer(preferences: preferences)
        timer.start(at: start)
        _ = timer.completeIfDue(at: start.addingTimeInterval(25 * 60 + 30))
        #expect(timer.clock == .running(endsAt: start.addingTimeInterval(30 * 60)))
    }

    @Test("preferences saved before a field existed keep their values")
    func preferencesDecodeOld() throws {
        let old = try JSONDecoder().decode(FocusPreferences.self, from: Data(#"{"focusMinutes":50}"#.utf8))
        #expect(old.focusMinutes == 50 && old.shortBreakMinutes == 5 && old.bellOn)
    }

    @Test("the log counts cycles and minutes per day and keeps a month")
    func log() {
        var log = FocusLog()
        let calendar = Calendar(identifier: .gregorian)
        let today = Day(start, in: calendar)
        log.record(minutes: 25, on: today)
        log.record(minutes: 25, on: today)
        #expect(log.cycles(on: today) == 2 && log.minutes(on: today) == 50)
        for offset in 1...40 { log.record(minutes: 25, on: today.adding(days: offset, in: calendar)) }
        #expect(log.cyclesByDay.count == FocusLog.keptDays)
        #expect(log.cycles(on: today) == 0)
    }
}

@Suite("Foco: respirar (21/12)")
struct BreathingTests {
    @Test("box breathing walks in, hold, out, rest, four seconds each")
    func box() {
        let technique = BreathingTechnique.box
        #expect(technique.cycleSeconds == 16)
        #expect(technique.moment(at: 1).step?.kind == .inhale)
        #expect(technique.moment(at: 5).step?.kind == .hold)
        #expect(technique.moment(at: 9).step?.kind == .exhale)
        #expect(technique.moment(at: 13).step?.kind == .rest)
        #expect(technique.moment(at: 17).step?.kind == .inhale)
    }

    @Test("the breath fills on the way in and empties on the way out, gently at the ends")
    func fullness() {
        let technique = BreathingTechnique.fourSevenEight
        #expect(technique.moment(at: 0).fullness == 0)
        #expect(abs(technique.moment(at: 2).fullness - 0.5) < 0.0001)
        #expect(technique.moment(at: 6).fullness == 1)
        #expect(abs(technique.moment(at: 15).fullness - 0.5) < 0.0001)
        #expect(technique.moment(at: 1).fullness < 0.25)
    }

    @Test("the physiological sigh tops the breath up with a second inhale")
    func sigh() {
        let moment = BreathingTechnique.sigh.moment(at: 2.5)
        #expect(moment.stepIndex == 1 && moment.step?.kind == .inhale)
        #expect(moment.fullness > 0.75 && moment.fullness < 1)
    }

    @Test("silence has no pattern")
    func silence() {
        #expect(BreathingTechnique.silence.pattern.isEmpty)
        #expect(BreathingTechnique.silence.moment(at: 30).step == nil)
    }
}
