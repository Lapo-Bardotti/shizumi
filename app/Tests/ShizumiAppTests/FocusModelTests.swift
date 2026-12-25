import Foundation
import ShizumiCore
import ShizumiStore
import Testing

@testable import ShizumiApp

/// A clock the test moves by hand.
@MainActor
final class TestClock {
    var date = Date(timeIntervalSince1970: 1_800_000_000)
    func advance(minutes: Double) { date += minutes * 60 }
}

@MainActor
@Suite("Foco: the model (21/12)")
struct FocusModelTests {
    let database: AppDatabase
    let workspace: Workspace
    let clock = TestClock()

    init() throws {
        database = try AppDatabase.inMemory()
        workspace = try database.loadOrCreateWorkspace(now: clock.date)
    }

    private func model() -> FocusModel {
        let clock = clock
        return FocusModel(
            database: database, workspaceID: workspace.id, calendar: Calendar(identifier: .gregorian),
            resources: nil
        ) { clock.date }
    }

    @Test("a finished focus cycle counts today and logs its minutes on the chosen task")
    func logsOnTask() throws {
        let task = try database.createTask(
            TaskDraft(title: "Escrever proposta"), in: workspace.id, context: .init(now: clock.date, source: "test"))
        let focus = model()
        #expect(focus.candidates.map(\.id) == [task.id])
        focus.task = focus.candidates.first
        var logged: [(TaskItem.ID, Int)] = []
        focus.logTime = { logged.append(($0, $1)) }

        focus.start()
        #expect(focus.shortStatus == "25:00")
        clock.advance(minutes: 10)
        focus.checkClock()
        #expect(logged.isEmpty)
        clock.advance(minutes: 15)
        focus.checkClock()

        #expect(logged.count == 1 && logged.first?.0 == task.id && logged.first?.1 == 25)
        #expect(focus.cyclesToday == 1 && focus.minutesToday == 25)
        #expect(focus.timer.phase == .shortBreak)
        #expect(focus.suggestsBreathing)
    }

    @Test("a break is not logged, and focusing without a task logs nothing")
    func breaksAndNoTask() {
        let focus = model()
        var logged = 0
        focus.logTime = { _, _ in logged += 1 }
        focus.start()
        clock.advance(minutes: 25)
        focus.checkClock()
        focus.start()
        clock.advance(minutes: 5)
        focus.checkClock()
        #expect(logged == 0)
        #expect(focus.cyclesToday == 1)
        #expect(focus.timer.phase == .focus)
    }

    @Test("preferences, the log and the chosen task survive a new model")
    func persistence() throws {
        let task = try database.createTask(
            TaskDraft(title: "Revisar"), in: workspace.id, context: .init(now: clock.date, source: "test"))
        let focus = model()
        focus.preferences.focusMinutes = 50
        focus.task = focus.candidates.first
        focus.start()
        clock.advance(minutes: 50)
        focus.checkClock()

        let reopened = model()
        #expect(reopened.preferences.focusMinutes == 50)
        #expect(reopened.cyclesToday == 1)
        #expect(reopened.task?.id == task.id)
    }

    @Test("a breathing session ends by itself after its minutes")
    func breathing() {
        let focus = model()
        focus.chosenTechnique = .coherent
        #expect(focus.breathingMinutes == BreathingTechnique.coherent.defaultMinutes)
        focus.startBreathing()
        #expect(focus.breathing?.technique == .coherent)
        #expect(focus.statusTitle == "Respirar")
        clock.advance(minutes: Double(focus.breathingMinutes))
        focus.checkClock()
        #expect(focus.breathing == nil && focus.finishedBreathing == .coherent)
    }

    @Test("asking to focus on a task from the inspector picks it and opens the pomodoro")
    func focusOnTask() throws {
        let task = try database.createTask(
            TaskDraft(title: "Ligar"), in: workspace.id, context: .init(now: clock.date, source: "test"))
        let focus = model()
        focus.tab = .breathe
        focus.focus(on: TaskLink(id: task.id, number: task.number, title: task.title, status: .notStarted))
        #expect(focus.task?.id == task.id && focus.tab == .pomodoro)
    }
}
