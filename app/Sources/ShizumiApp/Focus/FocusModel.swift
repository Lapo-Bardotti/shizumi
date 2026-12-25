import AVFoundation
import Foundation
import Observation
import ShizumiCore
import ShizumiLocalization
import ShizumiStore
import os

/// The Focus destination: the pomodoro, the breathing sessions and the task being focused on.
/// The clock lives here, not in the page, so a cycle keeps running and ends on time whatever is on screen.
@MainActor
@Observable
public final class FocusModel {
    public enum Tab: String, CaseIterable, Sendable {
        case pomodoro, breathe

        public var title: String {
            switch self {
            case .pomodoro: L("Pomodoro")
            case .breathe: L("Respirar")
            }
        }
    }

    /// A breathing session in progress.
    public struct Breathing: Equatable, Sendable {
        public var technique: BreathingTechnique
        public var minutes: Int
        public var startedAt: Date
        public var endsAt: Date { startedAt.addingTimeInterval(TimeInterval(minutes * 60)) }
    }

    public var tab: Tab = .pomodoro
    public private(set) var timer: PomodoroTimer
    public var preferences: FocusPreferences {
        get { timer.preferences }
        set {
            guard newValue != timer.preferences else { return }
            // A new length applies to a phase that has not started; a running or paused one keeps its time.
            timer.preferences = newValue
            save(newValue, key: Self.preferencesKey)
        }
    }
    public private(set) var log: FocusLog
    /// The task each focus cycle is logged on. Nil focuses without a task.
    public var task: TaskLink? {
        didSet { if task?.id != oldValue?.id { save(task?.id, key: Self.taskKey) } }
    }
    /// Open tasks to pick from, refreshed when the page opens.
    public private(set) var candidates: [TaskLink] = []
    public private(set) var breathing: Breathing?
    /// The technique of the session that just reached its end, for a quiet word on the page.
    public private(set) var finishedBreathing: BreathingTechnique?
    /// The technique Breathe shows before a session starts, and its length.
    public var chosenTechnique: BreathingTechnique = .box {
        didSet { if chosenTechnique != oldValue { breathingMinutes = chosenTechnique.defaultMinutes } }
    }
    public var breathingMinutes = BreathingTechnique.box.defaultMinutes
    /// Moves forward once a second while something runs, so the menu bar and the sidebar follow the clock.
    public private(set) var tick = Date()
    /// The last cycle that ended, so the page can say so softly. Cleared when the next one starts.
    public private(set) var lastCompletion: PomodoroTimer.Completion?

    /// Hands a finished focus cycle to the task: minutes, on today's date.
    @ObservationIgnored public var logTime: (@MainActor (TaskItem.ID, Int) -> Void)?
    /// Posts the end of a phase to the notification center, so it arrives with the window closed.
    @ObservationIgnored public var notifier: (any FocusNotifying)?

    @ObservationIgnored private var alarm: Task<Void, Never>?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var bellPlayer: AVAudioPlayer?

    private let database: AppDatabase
    private let workspaceID: Workspace.ID
    private let calendar: Calendar
    private let resources: URL?
    private let now: () -> Date

    static let preferencesKey = "focus.preferences"
    static let logKey = "focus.log"
    static let taskKey = "focus.task"
    static let bellFile = "focus-bell.caf"
    private static let logger = Logger(subsystem: "app.shizumi.mac", category: "focus")

    public init(
        database: AppDatabase, workspaceID: Workspace.ID, calendar: Calendar,
        resources: URL? = Bundle.main.resourceURL, now: @escaping () -> Date = Date.init
    ) {
        self.database = database
        self.workspaceID = workspaceID
        self.calendar = calendar
        self.resources = resources
        self.now = now
        let preferences =
            (try? database.setting(Self.preferencesKey, as: FocusPreferences.self, for: workspaceID))
            ?? FocusPreferences()
        timer = PomodoroTimer(preferences: preferences)
        log = (try? database.setting(Self.logKey, as: FocusLog.self, for: workspaceID)) ?? FocusLog()
        refreshCandidates()
        if let saved = try? database.setting(Self.taskKey, as: TaskItem.ID.self, for: workspaceID) {
            task = candidates.first { $0.id == saved }
        }
    }

    // MARK: Reading

    public var today: Day { Day(now(), in: calendar) }
    public var cyclesToday: Int { log.cycles(on: today) }
    public var minutesToday: Int { log.minutes(on: today) }

    public func remaining(at date: Date) -> TimeInterval { timer.remaining(at: date) }
    public func progress(at date: Date) -> Double { timer.progress(at: date) }

    /// "18:42": the time left in the phase.
    public static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.up))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    /// What the menu bar and the sidebar show while a phase runs or waits paused; nil when nothing is going on.
    public var shortStatus: String? {
        if let breathing {
            return Self.clock(max(0, breathing.endsAt.timeIntervalSince(tick)))
        }
        guard !timer.isIdle else { return nil }
        return Self.clock(timer.remaining(at: tick))
    }

    /// What is going on, in a word: the phase, or Breathe during a session.
    public var statusTitle: String { breathing == nil ? timer.phase.title : L("Respirar") }

    /// In a break, a minute of breathing is offered, never started.
    public var suggestsBreathing: Bool {
        preferences.suggestsBreathing && timer.phase.isBreak && breathing == nil
    }

    // MARK: Pomodoro

    public func start() {
        lastCompletion = nil
        timer.start(at: now())
        schedule()
    }

    public func pause() {
        timer.pause(at: now())
        schedule()
    }

    public func toggle() {
        if timer.isRunning { pause() } else { start() }
    }

    public func skip() {
        timer.skip()
        lastCompletion = nil
        schedule()
    }

    public func restartPhase() {
        timer.restartPhase()
        schedule()
    }

    public func resetRound() {
        timer.reset()
        lastCompletion = nil
        schedule()
    }

    /// Focus on this task from elsewhere (the task inspector): the page opens on the pomodoro with it chosen.
    public func focus(on link: TaskLink) {
        refreshCandidates()
        task = candidates.first { $0.id == link.id } ?? link
        tab = .pomodoro
    }

    /// Checks the clock: a phase that reached its end rings, counts and, for focus, logs time on the task.
    /// The alarm calls it on time; the page calls it too when it comes back on screen.
    public func checkClock() {
        tick = now()
        var changed = false
        if let breathing, breathing.endsAt <= tick {
            self.breathing = nil
            finishedBreathing = breathing.technique
            changed = true
        }
        if let done = timer.completeIfDue(at: tick) {
            lastCompletion = done
            changed = true
            if done.phase == .focus {
                log.record(minutes: done.minutes, on: Day(done.endedAt, in: calendar))
                save(log, key: Self.logKey)
                if let task { logTime?(task.id, done.minutes) }
            }
        }
        guard changed else { return }
        ring()
        schedule()
    }

    public func refreshCandidates() {
        do {
            candidates = try database.focusCandidates(in: workspaceID)
            // A task finished elsewhere leaves the pomodoro.
            if let task, !candidates.contains(where: { $0.id == task.id }) { self.task = nil }
        } catch {
            Self.logger.error("focus candidates not read: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Breathing

    public func startBreathing(_ technique: BreathingTechnique? = nil, minutes: Int? = nil) {
        let technique = technique ?? chosenTechnique
        if technique != chosenTechnique { chosenTechnique = technique }
        if let minutes { breathingMinutes = minutes }
        tab = .breathe
        finishedBreathing = nil
        breathing = Breathing(technique: technique, minutes: max(1, breathingMinutes), startedAt: now())
        // Silence opens with the bell; the others start on the first breath.
        if technique == .silence { ring() }
        schedule()
    }

    public func stopBreathing() {
        breathing = nil
        finishedBreathing = nil
        schedule()
    }

    // MARK: Clock

    /// One alarm at the nearest end, and a once-a-second tick while anything runs.
    private func schedule() {
        alarm?.cancel()
        ticker?.cancel()
        tick = now()
        let ends = [breathing?.endsAt, timerEnd].compactMap { $0 }
        if let next = ends.min() {
            let wait = max(0, next.timeIntervalSince(now()))
            alarm = Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                self?.checkClock()
            }
            ticker = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled, let self else { return }
                    self.tick = self.now()
                }
            }
        }
        let notifier = notifier
        let reminder = timerEnd.map { end in
            FocusNotice(
                id: FocusNotice.identifier, date: end,
                title: timer.phase.isBreak ? L("Fim da pausa") : L("Ciclo concluído"),
                body: timer.phase.isBreak
                    ? L("Hora de voltar ao foco.") : L("Hora de uma pausa. Respire um pouco."))
        }
        Task { await notifier?.replace(with: reminder) }
    }

    private var timerEnd: Date? {
        if case .running(let end) = timer.clock { end } else { nil }
    }

    private func ring() {
        guard preferences.bellOn, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        if bellPlayer == nil, let url = resources?.appending(path: Self.bellFile),
            FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
        {
            bellPlayer = try? AVAudioPlayer(contentsOf: url)
            bellPlayer?.prepareToPlay()
        }
        guard let bellPlayer else { return }
        bellPlayer.volume = Float(preferences.bellVolume)
        bellPlayer.currentTime = 0
        bellPlayer.play()
    }

    private func save(_ value: some Encodable, key: String) {
        do {
            try database.saveSetting(value, key: key, for: workspaceID)
        } catch {
            Self.logger.error("focus setting not saved: \(error.localizedDescription, privacy: .public)")
        }
    }
}
