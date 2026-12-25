import Foundation
import Testing

@testable import ShizumiCore

@Suite("Home rules")
struct HomeRulesTests {
    let workspace = Workspace.ID()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let columns = Workflow.standardColumns(for: Workflow.ID())
    let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return calendar
    }()

    var today: Day { Day(now, in: calendar) }
    var buckets: [WorkflowColumn.ID: SummaryBucket] {
        Dictionary(uniqueKeysWithValues: columns.map { ($0.id, $0.bucket) })
    }

    func row(
        _ number: Int, column: Int = 0, due: Int? = nil, priority: TaskItem.Priority? = nil, blocked: String? = nil,
        waiting: Int = 0
    ) -> TaskRow {
        TaskRow(
            task: TaskItem(
                workspaceId: workspace, number: number, columnId: columns[column].id, title: "T\(number)",
                priority: priority, dueDate: due.map { today.adding(days: $0, in: calendar) }, rank: Double(number),
                blockedReason: blocked, createdAt: now),
            openPredecessors: waiting)
    }

    // MARK: Greeting

    @Test("the period follows the local hour")
    func periods() {
        #expect(
            [4, 5, 11, 12, 17, 18, 23].map(DayPeriod.init(hour:)) == [
                .evening, .morning, .morning, .afternoon, .afternoon, .evening, .evening,
            ])
        #expect(DayPeriod.morning.salutation(name: "Ana") == "Bom dia, Ana.")
        #expect(DayPeriod.evening.salutation(name: nil) == "Boa noite.")
    }

    @Test("English is the second language of the greeting; any other code stays in Portuguese")
    func greetingLanguages() {
        #expect(DayPeriod.morning.salutation(name: "Ana", in: .english) == "Good morning, Ana.")
        #expect(DayPeriod.evening.salutation(name: nil, in: .english) == "Good evening.")
        #expect(GreetingLanguage(code: "en") == .english)
        #expect(GreetingLanguage(code: "en-GB") == .english)
        #expect(GreetingLanguage(code: "pt-BR") == .portuguese)
        #expect(GreetingLanguage(code: "fr") == .portuguese)
        for line in GreetingLibrary.lines {
            #expect(!line.english.isEmpty && line.english != line.text)
            #expect(line.text(in: .portuguese) == line.text)
        }
    }

    @Test("coming back in the same period keeps the line")
    func greetingHolds() {
        var state = GreetingState()
        var generator = SystemRandomNumberGenerator()
        let first = GreetingRotation.line(state: &state, period: .morning, day: today, using: &generator)
        let again = GreetingRotation.line(state: &state, period: .morning, day: today, using: &generator)
        #expect(first == again)
        #expect(state.recent == [first.id])
    }

    @Test("a line does not come back within the last twelve")
    func greetingDoesNotRepeat() {
        var state = GreetingState()
        var generator = SystemRandomNumberGenerator()
        var shown: [String] = []
        for offset in 0..<40 {
            let period = DayPeriod.allCases[offset % 3]
            let day = today.adding(days: offset / 3, in: calendar)
            let line = GreetingRotation.line(state: &state, period: period, day: day, using: &generator)
            #expect(line.period == nil || line.period == period)
            #expect(!shown.suffix(GreetingRotation.memory).contains(line.id))
            shown.append(line.id)
        }
    }

    @Test("every period has more lines than the rotation remembers, and ids are unique")
    func library() {
        for period in DayPeriod.allCases {
            #expect(GreetingLibrary.lines(for: period).count > GreetingRotation.memory)
        }
        #expect(Set(GreetingLibrary.lines.map(\.id)).count == GreetingLibrary.lines.count)
    }

    // MARK: Scene and weather

    func snapshot(_ condition: WeatherCondition, expiresIn: TimeInterval = 3600) -> WeatherSnapshot {
        WeatherSnapshot(
            condition: condition, observedAt: now, timeZoneIdentifier: "Asia/Tokyo",
            sunrise: now.addingTimeInterval(-3 * 3600), sunset: now.addingTimeInterval(6 * 3600), source: "test",
            expiresAt: now.addingTimeInterval(expiresIn))
    }

    @Test("a chosen scenario ignores the weather and says so")
    func chosenScenario() {
        let scene = SceneResolver.scene(mode: .chosen(.rain), snapshot: snapshot(.snow), now: now, calendar: calendar)
        #expect(scene == SceneState(light: .day, weather: .rain, basis: .chosen))
        #expect(
            SceneResolver.scene(mode: .chosen(.night), snapshot: nil, now: now, calendar: calendar)?.light == .night)
        #expect(SceneResolver.scene(mode: .off, snapshot: nil, now: now, calendar: calendar) == nil)
    }

    // MARK: Moon

    static func utc(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    @Test("lit fraction and growth match published phase times of April 2024")
    func moonPhases() {
        // New Moon 8 Apr 18:21, first quarter 15 Apr 19:13, full 23 Apr 23:49, last quarter 1 May 11:27 (UTC).
        let new = MoonEngine.sky(at: Self.utc("2024-04-08T18:21:00Z"))
        let first = MoonEngine.sky(at: Self.utc("2024-04-15T19:13:00Z"))
        let full = MoonEngine.sky(at: Self.utc("2024-04-23T23:49:00Z"))
        let last = MoonEngine.sky(at: Self.utc("2024-05-01T11:27:00Z"))
        #expect(new.illumination < 0.01)
        #expect(full.illumination > 0.99)
        #expect(abs(first.illumination - 0.5) < 0.02 && first.isWaxing)
        #expect(abs(last.illumination - 0.5) < 0.02 && !last.isWaxing)
        #expect(!full.isPlaced && full.isSouthern == nil)
    }

    @Test("the lit side follows the phase and turns around in the southern hemisphere")
    func moonLitSide() {
        // First quarter 15 Apr 2024: lit on the right in Paris, on the left in Buenos Aires.
        let first = Self.utc("2024-04-15T19:13:00Z")
        #expect(MoonEngine.sky(at: first, latitude: 48.86, longitude: 2.35).isLitOnRight)
        #expect(!MoonEngine.sky(at: first, latitude: -34.6, longitude: -58.4).isLitOnRight)
        // Last quarter 1 May 2024: the other way round.
        let last = Self.utc("2024-05-01T11:27:00Z")
        #expect(!MoonEngine.sky(at: last, latitude: 48.86, longitude: 2.35).isLitOnRight)
        #expect(MoonEngine.sky(at: last, latitude: -34.6, longitude: -58.4).isLitOnRight)
        // Without a place the stylised Moon uses the northern view.
        #expect(MoonEngine.sky(at: first).isLitOnRight && !MoonEngine.sky(at: last).isLitOnRight)
    }

    @Test("a full Moon at local midnight stands south from the north and north from the south")
    func moonHemispheres() {
        let midnight = Self.utc("2024-04-23T23:49:00Z")
        let paris = MoonEngine.sky(at: midnight, latitude: 48.86, longitude: 2.35)
        let south = MoonEngine.sky(at: midnight, latitude: -34, longitude: 2.35)
        #expect((15...40).contains(paris.altitude ?? -1))
        #expect((160...200).contains(paris.azimuth ?? -1))
        #expect((50...90).contains(south.altitude ?? -1))
        #expect((south.azimuth ?? 180) < 25 || (south.azimuth ?? 180) > 335)
        #expect(south.isSouthern == true && paris.isSouthern == false)
        // Twelve hours later the same Moon is below the horizon.
        #expect(
            (MoonEngine.sky(at: midnight.addingTimeInterval(12 * 3600), latitude: 48.86, longitude: 2.35)
                .altitude ?? 1) < 0)
    }

    @Test("the scene shows the Moon only where it is, never just because it is night")
    func moonInScene() {
        let midnight = Self.utc("2024-04-23T23:49:00Z")
        func night(_ condition: WeatherCondition, latitude: Double?, cover: Double? = nil) -> WeatherSnapshot {
            WeatherSnapshot(
                condition: condition, cloudCover: cover, observedAt: midnight, timeZoneIdentifier: "Europe/Paris",
                sunrise: midnight.addingTimeInterval(4 * 3600), sunset: midnight.addingTimeInterval(-4 * 3600),
                source: "test", expiresAt: midnight.addingTimeInterval(3600), latitude: latitude,
                longitude: latitude == nil ? nil : 2.35)
        }
        func moon(_ snapshot: WeatherSnapshot) -> MoonSky? {
            SceneResolver.scene(mode: .automatic, snapshot: snapshot, now: midnight, calendar: calendar)?.moon
        }
        #expect(moon(night(.clear, latitude: 48.86))?.isPlaced == true)
        #expect(moon(night(.clear, latitude: nil)) == nil)
        #expect(moon(night(.rain, latitude: 48.86)) == nil)
        #expect(moon(night(.cloudy, latitude: 48.86, cover: 0.9)) == nil)
        let chosen = SceneResolver.scene(mode: .chosen(.night), snapshot: nil, now: midnight, calendar: calendar)
        #expect(chosen?.moon?.isPlaced == false)
        #expect(
            SceneResolver.scene(mode: .chosen(.storm), snapshot: nil, now: midnight, calendar: calendar)?.moon == nil)
    }

    @Test("automatic follows a valid snapshot and falls back to local time without one")
    func automaticScene() {
        let live = SceneResolver.scene(mode: .automatic, snapshot: snapshot(.fog), now: now, calendar: calendar)
        #expect(live == SceneState(light: .day, weather: .fog, basis: .weather))
        let expired = SceneResolver.scene(
            mode: .automatic, snapshot: snapshot(.fog, expiresIn: -1), now: now, calendar: calendar)
        #expect(expired?.basis == .localTime)
        #expect(expired?.weather == .clear)
        #expect(SceneResolver.scene(mode: .automatic, snapshot: nil, now: now, calendar: calendar)?.basis == .localTime)
    }

    @Test("dawn and dusk sit around sunrise and sunset; the clock is the fallback")
    func light() {
        let sunrise = now
        let sunset = now.addingTimeInterval(12 * 3600)
        func light(_ offset: TimeInterval) -> SkyLight {
            SceneResolver.light(
                at: now.addingTimeInterval(offset), sunrise: sunrise, sunset: sunset, calendar: calendar)
        }
        #expect(light(-3600) == .night)
        #expect(light(-600) == .dawn)
        #expect(light(3600) == .day)
        #expect(light(12 * 3600) == .dusk)
        #expect(light(13 * 3600) == .night)
        let six = calendar.date(bySettingHour: 6, minute: 0, second: 0, of: now)!
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now)!
        let late = calendar.date(bySettingHour: 23, minute: 0, second: 0, of: now)!
        #expect([six, noon, late].map { SceneResolver.light(at: $0, calendar: calendar) } == [.dawn, .day, .night])
    }

    @Test("the season follows the month and turns over south of the equator")
    func season() {
        #expect(
            [1, 4, 7, 10, 12].map { Season(month: $0, isSouthern: false) } == [
                .winter, .spring, .summer, .autumn, .winter,
            ])
        #expect(
            [1, 4, 7, 10, 12].map { Season(month: $0, isSouthern: true) } == [
                .summer, .autumn, .winter, .spring, .summer,
            ])
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        let july = calendar.date(from: DateComponents(year: 2026, month: 7, day: 15))!
        // Without a city the time zone tells the hemisphere; a known latitude wins over it.
        #expect(Season(at: july, calendar: calendar, latitude: nil) == .winter)
        #expect(Season(at: july, calendar: calendar, latitude: 48.8) == .summer)
        calendar.timeZone = TimeZone(identifier: "Europe/Lisbon")!
        #expect(Season(at: july, calendar: calendar, latitude: nil) == .summer)
    }

    @Test("refresh waits for expiry or the visible interval, and backs off after failures")
    func refresh() {
        #expect(WeatherRefresh.isDue(snapshot: nil, now: now))
        #expect(!WeatherRefresh.isDue(snapshot: snapshot(.clear), now: now.addingTimeInterval(600)))
        #expect(WeatherRefresh.isDue(snapshot: snapshot(.clear), now: now.addingTimeInterval(46 * 60)))
        #expect(WeatherRefresh.isDue(snapshot: snapshot(.clear, expiresIn: 60), now: now.addingTimeInterval(61)))
        #expect([0, 1, 2, 3, 10].map(WeatherRefresh.backoff(failures:)) == [0, 300, 600, 1200, 3600])
        #expect(!WeatherRefresh.isDue(snapshot: nil, lastFailureAt: now, failures: 2, now: now.addingTimeInterval(500)))
        #expect(WeatherRefresh.isDue(snapshot: nil, lastFailureAt: now, failures: 2, now: now.addingTimeInterval(601)))
    }

    @Test("the scene only animates while visible and nothing asks for stillness")
    func animationPolicy() {
        #expect(SceneAnimation.isRunning(isVisible: true, reduceMotion: false, lowPower: false, isFrozen: false))
        #expect(!SceneAnimation.isRunning(isVisible: false, reduceMotion: false, lowPower: false, isFrozen: false))
        #expect(!SceneAnimation.isRunning(isVisible: true, reduceMotion: true, lowPower: false, isFrozen: false))
        #expect(!SceneAnimation.isRunning(isVisible: true, reduceMotion: false, lowPower: true, isFrozen: false))
        #expect(!SceneAnimation.isRunning(isVisible: true, reduceMotion: false, lowPower: false, isFrozen: true))
    }

    @Test("preferences survive encoding, including a chosen scenario")
    func preferencesRoundTrip() throws {
        var preferences = HomePreferences()
        preferences.sceneMode = .chosen(.dusk)
        preferences.isCompact = true
        let decoded = try JSONDecoder().decode(HomePreferences.self, from: JSONEncoder().encode(preferences))
        #expect(decoded == preferences)
    }

    // MARK: Today

    @Test("suggestions go by real deadline, then work under way, then priority, each with its reason")
    func suggestionOrder() {
        let rows = [
            row(1, priority: .p1), row(2, column: 2), row(3, due: 0), row(4, due: -2), row(5, due: 2), row(6),
        ]
        let all = TodayEngine.priorities(
            rows: rows, buckets: buckets, today: today, selection: TodaySelection(), calendar: calendar)
        #expect(all.map(\.row.task.number) == [4, 3, 2])
        #expect(all.map(\.reason) == [.overdue(days: 2), .dueToday, .inProgress])
    }

    @Test("no reason, no suggestion: the list is not filled to reach three")
    func noFiller() {
        let list = TodayEngine.priorities(
            rows: [row(1), row(2, priority: .p3), row(3, due: 30)], buckets: buckets, today: today,
            selection: TodaySelection(), calendar: calendar)
        #expect(list.isEmpty)
    }

    @Test("finished, blocked and waiting tasks are never suggested")
    func exclusions() {
        let rows = [row(1, column: 4, due: -1), row(2, due: -1, blocked: "Aguardando"), row(3, due: -1, waiting: 1)]
        #expect(
            TodayEngine.priorities(
                rows: rows, buckets: buckets, today: today, selection: TodaySelection(), calendar: calendar
            ).isEmpty)
        #expect(TodayEngine.blocked(rows: rows, buckets: buckets).map(\.task.number) == [2, 3])
    }

    @Test("the person's choices come first, dismissed ones leave, and both reset on a new day")
    func editing() {
        let rows = [row(1, due: -1), row(2, due: 0), row(3, column: 2), row(4)]
        var selection = TodaySelection()
        selection.day = today
        selection.chosen = [rows[3].id]
        selection.dismissed = [rows[0].id]
        let list = TodayEngine.priorities(
            rows: rows, buckets: buckets, today: today, selection: selection, calendar: calendar)
        #expect(list.map(\.row.task.number) == [4, 2, 3])
        #expect(list[0].reason == .chosen)

        let tomorrow = today.adding(days: 1, in: calendar)
        let next = TodayEngine.priorities(
            rows: rows, buckets: buckets, today: tomorrow, selection: selection, calendar: calendar)
        #expect(next.map(\.row.task.number) == [1, 2, 3])
    }

    @Test("the Cronograma's plan, the project target and today's slack shape the suggestions")
    func scheduleContext() {
        let project = Project.ID()
        var rows = [row(1), row(2), row(3, priority: .p1), row(4, priority: .p1), row(5, due: 2)]
        rows[0].task.plannedDate = today
        rows[1].task.projectId = project
        for (index, minutes) in [300, 120, 240, 60, 600].enumerated() { rows[index].task.estimateMinutes = minutes }

        let plain = TodayEngine.priorities(
            rows: rows, buckets: buckets, today: today, selection: TodaySelection(), calendar: calendar)
        #expect(plain.map(\.row.task.number) == [1, 5, 3])
        #expect(plain.first?.reason == .plannedToday)

        // 200 free minutes: the plan for today stays, the 10-hour task due soon does not fit, the target and
        // the priority task that two others wait on do.
        let context = TodayContext(
            facts: RankingFacts(
                dependents: [rows[3].id: 2], projectTargets: [project: today.adding(days: 5, in: calendar)]),
            slackMinutes: 200)
        let fitted = TodayEngine.priorities(
            rows: rows, buckets: buckets, today: today, selection: TodaySelection(), context: context,
            calendar: calendar)
        #expect(fitted.map(\.row.task.number) == [1, 2, 4])
        #expect(fitted.map(\.reason) == [.plannedToday, .projectTarget(days: 5), .highPriority(.p1)])

        // A full day still shows what is late or due.
        let full = TodayEngine.priorities(
            rows: rows + [row(6, due: 0)], buckets: buckets, today: today, selection: TodaySelection(),
            context: TodayContext(slackMinutes: 0), calendar: calendar)
        #expect(full.map(\.row.task.number) == [6, 1])
    }

    @Test("the next commitment is the timed block not yet over, the one under way first")
    func nextCommitment() {
        func block(_ title: String, _ from: Int, _ to: Int) -> TimeBlock {
            .timed(
                workspaceId: workspace, kind: .commitment, title: title,
                from: now.addingTimeInterval(Double(from * 60)),
                to: now.addingTimeInterval(Double(to * 60)), timeZoneIdentifier: "America/Sao_Paulo", createdAt: now)
        }
        let allDay = TimeBlock.allDay(
            workspaceId: workspace, kind: .commitment, title: "Folga", from: today, through: today,
            timeZoneIdentifier: "America/Sao_Paulo", createdAt: now)
        let blocks = [block("Depois", 60, 120), block("Passou", -120, -60), allDay, block("Agora", -30, 30)]
        #expect(TodayEngine.nextCommitment(blocks: blocks, now: now)?.title == "Agora")
        #expect(TodayEngine.nextCommitment(blocks: blocks, now: now.addingTimeInterval(3600))?.title == "Depois")
        #expect(TodayEngine.nextCommitment(blocks: [allDay], now: now) == nil)
    }

    @Test("the briefing counts open work only")
    func briefing() {
        let rows = [
            row(1, due: -1), row(2, column: 2, due: 0), row(3, blocked: "x"), row(4, column: 4, due: -5),
            row(5, column: 3),
        ]
        var expected = TodayBriefing()
        expected.open = 4
        expected.inProgress = 2
        expected.overdue = 1
        expected.dueToday = 1
        expected.blocked = 1
        #expect(TodayEngine.briefing(rows: rows, buckets: buckets, today: today) == expected)
    }

    // MARK: Inbox

    @Test("a lone web address is a link, anything else is text")
    func captureKind() {
        #expect(InboxItem.kind(of: " https://example.org/a?b=1 ") == .url)
        #expect(InboxItem.kind(of: "ver https://example.org") == .text)
        #expect(InboxItem.kind(of: "ftp://example.org") == .text)
        #expect(InboxItem.kind(of: "ligar para o contador") == .text)
    }

    @Test("the suggested title is the first line, and long captures keep the full text as details")
    func suggestions() {
        let note = InboxItem(
            workspaceId: workspace, kind: .text, text: "Ideia de artigo\nsobre hábitos", createdAt: now)
        #expect(note.suggestedTitle == "Ideia de artigo")
        #expect(note.suggestedDetails == "Ideia de artigo\nsobre hábitos")
        let short = InboxItem(workspaceId: workspace, kind: .text, text: "Ligar para o contador", createdAt: now)
        #expect(short.suggestedDetails.isEmpty)
        let file = InboxItem(workspaceId: workspace, kind: .file, text: "contrato.pdf", createdAt: now)
        #expect(file.suggestedTitle == "contrato")
        #expect(file.suggestedDetails == "Arquivo: contrato.pdf")
    }
}
