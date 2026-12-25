import Foundation
import ShizumiCore
import ShizumiStore
import Testing

@testable import ShizumiApp

/// A provider whose answer the test controls.
private final class StubWeather: WeatherProvider, @unchecked Sendable {
    let attribution = "Fonte de teste"
    var result: Result<WeatherSnapshot, WeatherError>
    var calls = 0

    init(_ result: Result<WeatherSnapshot, WeatherError>) {
        self.result = result
    }

    func snapshot(forCity city: String) async throws -> WeatherSnapshot {
        calls += 1
        return try result.get()
    }
}

/// A clock the test can move.
private final class Clock {
    var now: Date
    init(_ now: Date) { self.now = now }
}

@MainActor
@Suite("Home model")
struct HomeModelTests {
    let database: AppDatabase
    let workspace: Workspace
    private let clock: Clock
    let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return calendar
    }()

    init() throws {
        database = try AppDatabase.inMemory()
        // 09:00 in São Paulo.
        let start = calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 9))!
        clock = Clock(start)
        var created = try database.loadOrCreateWorkspace(now: start)
        created.treatmentName = "Ana"
        created.city = "Florianópolis"
        try database.save(created)
        workspace = created
    }

    private func makeModel(_ provider: any WeatherProvider = NoWeatherProvider()) -> HomeModel {
        HomeModel(
            database: database, workspace: workspace, calendar: calendar, weatherProvider: provider,
            now: { [clock] in clock.now })
    }

    var context: ChangeContext { ChangeContext(now: clock.now, source: "test") }

    @discardableResult
    func add(_ title: String, due: Int? = nil) throws -> TaskItem {
        var draft = TaskDraft(title: title)
        draft.dueDate = due.map { Day(clock.now, in: calendar).adding(days: $0, in: calendar) }
        return try database.createTask(draft, in: workspace.id, context: context)
    }

    func snapshot(expiresIn: TimeInterval = 3600) -> WeatherSnapshot {
        WeatherSnapshot(
            condition: .rain, temperatureCelsius: 24, observedAt: clock.now, timeZoneIdentifier: "America/Sao_Paulo",
            source: "test", expiresAt: clock.now.addingTimeInterval(expiresIn))
    }

    // MARK: Greeting

    @Test("the greeting uses the name and holds for the period, even across relaunch")
    func greetingHolds() {
        let model = makeModel()
        #expect(model.salutation == "Bom dia, Ana.")
        let line = model.line
        #expect(line != nil)
        #expect(makeModel().line == line)

        clock.now.addTimeInterval(5 * 3600)
        model.visit()
        #expect(model.salutation == "Boa tarde, Ana.")
        #expect(model.line != line)
    }

    @Test("with the Home open, the greeting turns with the period without a new visit")
    func greetingFollowsTheClock() {
        clock.now = calendar.date(bySettingHour: 11, minute: 59, second: 0, of: clock.now)!
        let model = makeModel()
        #expect(model.salutation == "Bom dia, Ana.")
        let morning = model.line
        model.tick()
        #expect(model.line == morning)

        clock.now.addTimeInterval(60)
        model.tick()
        #expect(model.salutation == "Boa tarde, Ana.")
        #expect(model.line != morning)
    }

    @Test("the greeting speaks the interface language, whatever the workspace once chose")
    func greetingFollowsTheInterface() throws {
        var english = workspace
        english.languageCode = "en"
        let model = makeModel()
        model.workspace = english
        #expect(model.salutation == "Bom dia, Ana.")
        let line = try #require(model.line)
        #expect(GreetingLibrary.lines.contains { $0.text == line })
    }

    @Test("without personalisation there is no name and no rotating line")
    func impersonal() {
        let model = makeModel()
        model.preferences.isGreetingPersonalised = false
        #expect(model.salutation == "Bom dia.")
        #expect(model.line == nil)
        #expect(makeModel().preferences.isGreetingPersonalised == false)
    }

    // MARK: Scene and weather

    @Test("with no provider the Home still works and the scene follows local time")
    func offlineScene() async {
        let model = makeModel()
        await model.refreshWeather()
        #expect(model.weather == nil)
        #expect(model.weatherIssue == .notConfigured)
        #expect(model.scene(at: clock.now) == SceneState(light: .day, weather: .clear, basis: .localTime))
    }

    @Test("a snapshot is cached, reused until due, and survives relaunch")
    func weatherCache() async {
        let provider = StubWeather(.success(snapshot()))
        let model = makeModel(provider)
        await model.refreshWeather()
        await model.refreshWeather()
        #expect(provider.calls == 1)
        #expect(model.scene(at: clock.now) == SceneState(light: .day, weather: .rain, basis: .weather))
        #expect(makeModel().weather == model.weather)

        clock.now.addTimeInterval(46 * 60)
        await model.refreshWeather()
        #expect(provider.calls == 2)
    }

    @Test("failures back off instead of calling the provider on every refresh")
    func weatherBackoff() async {
        let provider = StubWeather(.failure(.unavailable))
        let model = makeModel(provider)
        await model.refreshWeather()
        await model.refreshWeather()
        #expect(provider.calls == 1)
        #expect(model.weatherIssue == .unavailable)
        clock.now.addTimeInterval(301)
        await model.refreshWeather()
        #expect(provider.calls == 2)
    }

    @Test("a chosen scenario or the scene turned off never asks the provider")
    func manualModes() async {
        let provider = StubWeather(.success(snapshot()))
        let model = makeModel(provider)
        model.preferences.sceneMode = .chosen(.snow)
        await model.refreshWeather()
        #expect(provider.calls == 0)
        #expect(model.scene(at: clock.now)?.basis == .chosen)
        model.preferences.sceneMode = .off
        #expect(model.scene(at: clock.now) == nil)
    }

    @Test("every hour has its own painted clip for a clear, cloudy and rainy sky")
    func sceneClipsShipped() {
        let scenes = URL(filePath: #filePath).appending(path: "../../../Resources/Scenes").standardizedFileURL
        #expect(SceneClip.shipped.count == 12)
        for clip in SceneClip.shipped {
            #expect(FileManager.default.fileExists(atPath: scenes.appending(path: clip.fileName).path), "\(clip)")
        }
    }

    @Test("the scene shows the installed clip of its light and weather, or the closest one")
    func sceneVideo() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func install(_ light: SkyLight, _ weather: WeatherCondition) throws -> String {
            let name = SceneClip(light: light, weather: weather).fileName
            try Data().write(to: folder.appending(path: name))
            return name
        }
        let model = HomeModel(
            database: database, workspace: workspace, calendar: calendar, resources: folder,
            now: { [clock] in clock.now })
        func video(_ light: SkyLight, _ weather: WeatherCondition) -> String? {
            model.video(for: SceneState(light: light, weather: weather, basis: .chosen), at: clock.now)?
                .lastPathComponent
        }
        #expect(video(.day, .clear) == nil)
        let clear = try install(.day, .clear)
        let rain = try install(.day, .rain)
        let dusk = try install(.dusk, .cloudy)
        #expect(video(.day, .clear) == clear)
        #expect(video(.dusk, .storm) == rain)
        #expect(video(.day, .snow) == clear)
        #expect(video(.dawn, .cloudy) == dusk)
        #expect(video(.night, .rain) == nil)
    }

    @Test("changing the city drops the weather of the old one")
    func cityChange() async {
        let model = makeModel(StubWeather(.success(snapshot())))
        await model.refreshWeather()
        var moved = workspace
        moved.city = "Lisboa"
        model.workspace = moved
        #expect(model.weather == nil)
        #expect(makeModel().weather == nil)
    }

    // MARK: Today

    @Test("today follows the tasks: suggestions with reasons, edits kept across relaunch")
    func todayList() throws {
        let model = makeModel()
        #expect(model.priorities.isEmpty)
        let late = try add("Enviar proposta", due: -1)
        let todayTask = try add("Revisar contrato", due: 0)
        let plain = try add("Organizar pasta")
        model.visit()
        #expect(model.priorities.map(\.row.task.title) == ["Enviar proposta", "Revisar contrato"])
        #expect(model.briefing.overdue == 1)
        #expect(model.addable.map(\.task.title) == ["Organizar pasta"])

        model.choose(plain.id)
        model.dismiss(late.id)
        #expect(model.priorities.map(\.id) == [plain.id, todayTask.id])
        #expect(model.hasEditedToday)
        #expect(makeModel().priorities.map(\.id) == [plain.id, todayTask.id])

        model.resetToday()
        #expect(model.priorities.map(\.id) == [late.id, todayTask.id])
    }

    @Test("the next commitment and today's slack come from the Cronograma and shape the suggestions")
    func fromSchedule() throws {
        let today = Day(clock.now, in: calendar)
        func at(_ hour: Int, days: Int = 0) -> Date {
            calendar.date(byAdding: .hour, value: hour, to: today.adding(days: days, in: calendar).date(in: calendar))!
        }
        // Four hours on Thursdays, one of them taken by a meeting, two by work planned for today: one hour free.
        try database.saveAvailability(
            Availability(minutesByWeekday: Array(repeating: 240, count: 7)), for: workspace.id)
        var draft = TaskDraft(title: "Planejada")
        draft.plannedDate = today
        draft.estimateMinutes = 120
        let planned = try database.createTask(draft, in: workspace.id, context: context)
        let unplanned = try [("Grande", 90), ("Pequena", 30)].map { title, minutes in
            var draft = TaskDraft(title: title)
            draft.priority = .p1
            draft.estimateMinutes = minutes
            return try database.createTask(draft, in: workspace.id, context: context)
        }
        for (title, from, days) in [("Ontem", 14, -1), ("Reunião", 14, 0)] {
            try database.saveBlock(
                .timed(
                    workspaceId: workspace.id, kind: .commitment, title: title, from: at(from, days: days),
                    to: at(from + 1, days: days), timeZoneIdentifier: "America/Sao_Paulo", createdAt: clock.now),
                context: context)
        }
        try database.saveBlock(
            .timed(
                workspaceId: workspace.id, kind: .execution, taskId: unplanned[0].id, title: "", from: at(10, days: 1),
                to: at(11, days: 1), timeZoneIdentifier: "America/Sao_Paulo", createdAt: clock.now),
            context: context)

        let model = makeModel()
        #expect(model.slackMinutes == 60)
        #expect(model.priorities.map(\.row.task.title) == ["Planejada", "Pequena"])
        #expect(model.priorities.first?.reason == .plannedToday)
        #expect(model.nextCommitment.map { model.title(of: $0) } == "Reunião")
        // The day column lists only today's timed blocks, in start order.
        let dayBlocks = model.todayBlocks
        #expect(dayBlocks.map { model.title(of: $0) }.contains("Reunião"))
        #expect(!dayBlocks.map { model.title(of: $0) }.contains("Ontem"))
        #expect(!dayBlocks.map { model.title(of: $0) }.contains("Grande"))
        #expect(dayBlocks.compactMap(\.startsAt) == dayBlocks.compactMap(\.startsAt).sorted())
        #expect(model.nextCommitment.map(model.commitmentLine)?.hasPrefix("Próximo no Cronograma: Reunião, às") == true)

        // Under way is still next; once it ends, the time reserved tomorrow is named by its task.
        clock.now = at(14) + 1800
        model.visit()
        #expect(model.nextCommitment.map(model.commitmentLine)?.hasPrefix("Agora: Reunião, até") == true)
        clock.now = at(15) + 60
        model.visit()
        #expect(
            model.nextCommitment.map(model.commitmentLine)?.hasPrefix("Próximo no Cronograma: Grande, amanhã") == true)
    }

    /// Waits for an observation to reach the model; changes from the database arrive asynchronously.
    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test("the next commitment follows blocks, outside events, tasks and the clock while the Home stays open")
    func nextCommitmentFollows() async throws {
        let nine = clock.now
        func block(_ title: String, _ from: Int, _ to: Int, task: TaskItem.ID? = nil) -> TimeBlock {
            .timed(
                workspaceId: workspace.id, kind: task == nil ? .commitment : .execution, taskId: task, title: title,
                from: nine + Double(from * 60), to: nine + Double(to * 60), timeZoneIdentifier: "America/Sao_Paulo",
                createdAt: nine)
        }
        _ = try database.saveBlock(block("Daily", 30, 60), context: context)
        let model = makeModel()
        let next = { model.nextCommitment.map(model.title(of:)) }
        #expect(next() == "Daily")

        // Saved from another screen, with no new visit.
        _ = try database.saveBlock(block("Café", 10, 20), context: context)
        try await eventually { next() == "Café" }
        #expect(next() == "Café")

        // An outside event read through the test calendar, never a real one.
        let source = FakeCalendarSource()
        source.events = [
            BusyInterval(key: "e|1", calendarTitle: "Trabalho", start: nine + 300, end: nine + 480, isAllDay: false)
        ]
        let links = CalendarLinkModel(
            database: database, workspaceID: workspace.id, calendar: calendar, now: { [clock] in clock.now })
        links.sources = [source]
        await links.setEnabled(true, source: "fake")
        try await eventually { next() == "Ocupado · Trabalho" }
        #expect(next() == "Ocupado · Trabalho")

        // The clock passes it, then passes the coffee: each tick moves on, still in the morning.
        clock.now = nine + 9 * 60
        model.tick()
        #expect(next() == "Café")
        clock.now = nine + 15 * 60
        model.tick()
        #expect(model.nextCommitment.map(model.commitmentLine)?.hasPrefix("Agora: Café, até") == true)
        clock.now = nine + 21 * 60
        model.tick()
        #expect(next() == "Daily")

        // Time reserved for a task is named by the task, and follows its new title.
        let task = try add("Rascunho")
        _ = try database.saveBlock(block("", 22, 25, task: task.id), context: context)
        try await eventually { next() == "Rascunho" }
        #expect(next() == "Rascunho")
        _ = try database.updateTask(task.id, context: context) { $0.title = "Rascunho final" }
        try await eventually { next() == "Rascunho final" }
        #expect(next() == "Rascunho final")
    }

    @Test("a visit reports what changed since the previous one")
    func changesSinceLastVisit() throws {
        let model = makeModel()
        #expect(model.changes == nil)
        model.leave()
        clock.now.addTimeInterval(600)
        try add("Nova tarefa")
        model.visit()
        #expect(model.changes?.created == 1)
        #expect(model.changes?.finished == 0)
    }

    // MARK: Inbox

    @Test("capture, convert once and discard with undo")
    func inboxFlow() throws {
        let model = makeModel()
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        model.undoManager = undoManager

        #expect(!model.capture("   "))
        #expect(model.errorMessage != nil)
        #expect(model.capture("Ligar para o contador"))
        #expect(model.capture("https://example.org"))
        #expect(model.inbox.map(\.kind) == [.url, .text])

        let note = model.inbox[1]
        let task = try #require(model.convert(note, title: note.suggestedTitle, projectID: nil))
        #expect(model.convert(note, title: "De novo", projectID: nil)?.id == task.id)
        #expect(model.inbox.count == 1)
        #expect(model.duplicates(of: "ligar para o contador").map(\.id) == [task.id])

        let link = model.inbox[0]
        undoManager.beginUndoGrouping()
        model.discard(link)
        undoManager.endUndoGrouping()
        #expect(model.inbox.isEmpty)
        undoManager.undo()
        #expect(model.inbox.map(\.id) == [link.id])
    }

    @Test("batch triage converts the chosen items, leaves duplicates in the inbox, and discards as one undo")
    func batchTriage() throws {
        let model = makeModel()
        let undoManager = UndoManager()
        model.undoManager = undoManager
        for text in ["Ligar para o contador", "Pagar o IPTU", "ligar para o contador", "Ideia solta", "Outra ideia"] {
            #expect(model.capture(text))
        }
        let calls = model.inbox.filter { $0.text.lowercased().hasPrefix("ligar") || $0.text.hasPrefix("Pagar") }
        let skipped = model.convert(calls, projectID: nil)
        #expect(skipped.count == 1)
        #expect(model.duplicates(of: "Pagar o IPTU").count == 1)
        #expect(model.inbox.count == 3)

        let ideas = model.inbox.filter { $0.text.contains("deia") }
        undoManager.groupsByEvent = false
        undoManager.beginUndoGrouping()
        model.discard(ideas)
        undoManager.endUndoGrouping()
        #expect(model.inbox.count == 1)
        undoManager.undo()
        #expect(model.inbox.count == 3)
    }
}
