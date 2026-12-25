import Foundation
import OSLog
import Observation
import ShizumiCore
import ShizumiLocalization
import ShizumiStore

/// State of the Home: greeting, scene, today's priorities and the inbox.
@MainActor
@Observable
public final class HomeModel {
    /// Kept current by the app model, so a new name or city shows without relaunch.
    public var workspace: Workspace {
        didSet {
            guard workspace.city != oldValue.city else { return }
            // Weather of another city says nothing about this one.
            weather = nil
            weatherIssue = nil
            failures = 0
            lastFailureAt = nil
            save(WeatherSnapshot?.none, key: Key.weather)
        }
    }
    public var preferences: HomePreferences {
        didSet { if preferences != oldValue { save(preferences, key: Key.preferences) } }
    }
    public private(set) var period: DayPeriod
    public private(set) var weather: WeatherSnapshot?
    /// Why there is no weather, when a refresh was tried and failed.
    public private(set) var weatherIssue: WeatherError?
    public private(set) var priorities: [TodayPriority] = []
    public private(set) var blocked: [TaskRow] = []
    public private(set) var briefing = TodayBriefing()
    /// Open tasks the person can put on today's list.
    public private(set) var addable: [TaskRow] = []
    public private(set) var changes: ChangeSummary?
    /// The next timed block in the Schedule that has not ended. Follows changes to blocks and tasks and the
    /// clock while the Home is open.
    public private(set) var nextCommitment: TimeBlock?
    /// Today's net capacity minus the work planned on it. Nil when today has no capacity set.
    public var slackMinutes: Int? { dayLoad?.slackMinutes }
    private(set) var dayLoad: DayLoad?
    public private(set) var inbox: [InboxItem] = []
    public private(set) var projects: [Project] = []
    public var errorMessage: String?
    /// The knowledge radar shown on the Home and set up in Settings.
    public let radar: RadarModel
    @ObservationIgnored public weak var undoManager: UndoManager?

    private var greetingLine: GreetingLine?
    private var selection: TodaySelection
    private var rows: [TaskRow] = []
    private var buckets: [WorkflowColumn.ID: SummaryBucket] = [:]
    private var schedule = ScheduleSnapshot()
    private var observedDay: Day?
    private var failures = 0
    private var lastFailureAt: Date?
    @ObservationIgnored private var inboxToken: ObservationToken?
    @ObservationIgnored private var tasksToken: ObservationToken?
    @ObservationIgnored private var scheduleToken: ObservationToken?

    private let database: AppDatabase
    let calendar: Calendar
    private let provider: any WeatherProvider
    /// Where the landscape videos are. Nil, or a folder without them, leaves the scene drawn in code.
    private let resources: URL?
    let now: () -> Date
    private static let log = Logger(subsystem: "app.shizumi.mac", category: "home")

    private enum Key {
        static let preferences = "home.preferences"
        static let greeting = "home.greeting"
        static let today = "home.today"
        static let lastVisit = "home.lastVisit"
        static let weather = "home.weather"
    }

    /// How many tasks the "add a priority" menu offers.
    private static let addableLimit = 12

    public init(
        database: AppDatabase, workspace: Workspace, calendar: Calendar,
        weatherProvider: any WeatherProvider = NoWeatherProvider(), radarCollector: RadarCollector = .live,
        resources: URL? = Bundle.main.resourceURL, now: @escaping () -> Date = Date.init
    ) {
        radar = RadarModel(database: database, workspaceID: workspace.id, collector: radarCollector, now: now)
        self.database = database
        self.workspace = workspace
        self.calendar = calendar
        provider = weatherProvider
        self.resources = resources
        self.now = now
        let id = workspace.id
        preferences = (try? database.setting(Key.preferences, for: id)) ?? HomePreferences()
        selection = (try? database.setting(Key.today, for: id)) ?? TodaySelection()
        weather = try? database.setting(Key.weather, for: id)
        period = DayPeriod(hour: calendar.component(.hour, from: now()))
        inboxToken = database.observeInbox(
            for: id, onError: { [weak self] in self?.report($0) }, onChange: { [weak self] in self?.inbox = $0 })
        // A commitment, an outside event or time reserved for a task changed anywhere: the Home follows.
        scheduleToken = database.observeTodaySchedule(
            for: id, onError: { [weak self] in self?.report($0) },
            onChange: { [weak self] in
                self?.schedule = $0
                self?.recompute()
            })
        visit()
    }

    // MARK: Greeting

    /// The greeting speaks the interface language, which follows the macOS language.
    public var language: GreetingLanguage { GreetingLanguage(code: AppLanguage.current.rawValue) }

    public var salutation: String {
        period.salutation(name: preferences.isGreetingPersonalised ? workspace.treatmentName : nil, in: language)
    }

    /// The rotating line. Nil when personalisation is off.
    public var line: String? {
        preferences.isGreetingPersonalised ? greetingLine?.text(in: language) : nil
    }

    public var today: Day { Day(now(), in: calendar) }

    /// Call every minute while the Home is open: a new period or a new day settles the greeting and the
    /// day's lists again, so they do not wait for the next visit. Otherwise only the next
    /// commitment moves on, once the current one has ended.
    public func tick() {
        guard DayPeriod(hour: calendar.component(.hour, from: now())) != period || observedDay != today else {
            let next = TodayEngine.nextCommitment(blocks: schedule.blocks, now: now())
            if next != nextCommitment { nextCommitment = next }
            return
        }
        visit()
    }

    /// Call when the Home comes on screen: settles the greeting for the period, the day of the task
    /// lists and what changed since the last visit.
    public func visit() {
        period = DayPeriod(hour: calendar.component(.hour, from: now()))
        var state: GreetingState = (try? database.setting(Key.greeting, for: workspace.id)) ?? GreetingState()
        let before = state
        var generator = SystemRandomNumberGenerator()
        greetingLine = GreetingRotation.line(state: &state, period: period, day: today, using: &generator)
        if state != before { save(state, key: Key.greeting) }

        if observedDay != today { observeTasks() }
        reload()
        if let last: Date = try? database.setting(Key.lastVisit, for: workspace.id) {
            changes = try? database.changeSummary(since: last, in: workspace.id)
        }
    }

    /// Call when the Home leaves the screen, so the next visit reports what happened in between.
    public func leave() {
        save(now(), key: Key.lastVisit)
    }

    // MARK: Scene and weather

    public func scene(at date: Date) -> SceneState? {
        SceneResolver.scene(mode: preferences.sceneMode, snapshot: weather, now: date, calendar: calendar)
    }

    /// The video that shows the scene: the installed one closest to its light and weather.
    public func video(for scene: SceneState, at date: Date) -> URL? {
        guard let resources else { return nil }
        return SceneClip.candidates(light: scene.light, weather: scene.weather).lazy
            .map { resources.appending(path: $0.fileName) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// One of the landscape videos, when it is installed.
    func url(of clip: SceneClip) -> URL? {
        guard let url = resources?.appending(path: clip.fileName), FileManager.default.fileExists(atPath: url.path)
        else { return nil }
        return url
    }

    /// Asks the provider only when the cache is due, and waits longer after each failure.
    public func refreshWeather() async {
        guard preferences.sceneMode == .automatic, let city = workspace.city else { return }
        guard WeatherRefresh.isDue(snapshot: weather, lastFailureAt: lastFailureAt, failures: failures, now: now())
        else { return }
        do {
            let snapshot = try await provider.snapshot(forCity: city)
            weather = snapshot
            weatherIssue = nil
            failures = 0
            lastFailureAt = nil
            save(snapshot, key: Key.weather)
        } catch {
            failures += 1
            lastFailureAt = now()
            weatherIssue = (error as? WeatherError) ?? .unavailable
        }
    }

    public var weatherAttribution: String { provider.attribution }

    // MARK: Today

    public var hasEditedToday: Bool {
        let current = selection.current(on: today)
        return !current.chosen.isEmpty || !current.dismissed.isEmpty
    }

    /// Puts a task on today's list, ahead of the suggestions.
    public func choose(_ id: TaskItem.ID) {
        editSelection {
            $0.dismissed.remove(id)
            if !$0.chosen.contains(id) { $0.chosen.append(id) }
        }
    }

    /// Takes a task off today's list. A suggestion stays away for the day.
    public func dismiss(_ id: TaskItem.ID) {
        editSelection {
            if let index = $0.chosen.firstIndex(of: id) { $0.chosen.remove(at: index) } else { $0.dismissed.insert(id) }
        }
    }

    public func resetToday() {
        editSelection { $0 = TodaySelection() }
    }

    private func editSelection(_ change: (inout TodaySelection) -> Void) {
        var next = selection.current(on: today)
        change(&next)
        next.day = today
        selection = next
        save(next, key: Key.today)
        recompute()
    }

    // MARK: Inbox

    /// False when there was nothing to capture.
    @discardableResult
    public func capture(_ text: String) -> Bool {
        defer { reload() }
        return attempt { try database.capture(text: text, in: workspace.id, context: context()) } != nil
    }

    public func capture(files: [URL]) {
        for url in files {
            attempt { try database.capture(fileAt: url, in: workspace.id, context: context()) }
        }
        reload()
    }

    /// Open tasks that already have this title, to warn before creating another one.
    public func duplicates(of title: String) -> [TaskLink] {
        (try? database.openTasks(titled: title, in: workspace.id)) ?? []
    }

    @discardableResult
    public func convert(
        _ item: InboxItem, title: String, projectID: Project.ID?, kind: TaskItem.Kind? = nil,
        estimateMinutes: Int? = nil, nextStep: String = ""
    ) -> TaskItem? {
        var draft = TaskDraft(title: title)
        draft.details = item.suggestedDetails
        draft.projectId = projectID
        draft.kind = kind
        draft.estimateMinutes = estimateMinutes
        draft.checklist = [nextStep]
        defer { reload() }
        return attempt { try database.convert(item.id, draft: draft, context: context()) }
    }

    /// Turns several items into tasks with their suggested titles. An item whose title is already an
    /// open task stays in the inbox, so a batch never makes a duplicate; returns those left behind.
    @discardableResult
    public func convert(_ items: [InboxItem], projectID: Project.ID?) -> [InboxItem] {
        var skipped: [InboxItem] = []
        for item in items {
            if !duplicates(of: item.suggestedTitle).isEmpty {
                skipped.append(item)
                continue
            }
            var draft = TaskDraft(title: item.suggestedTitle)
            draft.details = item.suggestedDetails
            draft.projectId = projectID
            guard attempt({ try database.convert(item.id, draft: draft, context: context()) }) != nil else { break }
        }
        reload()
        return skipped
    }

    public func discard(_ item: InboxItem) {
        setDiscarded(true, item.id)
    }

    /// Discards several items as one undo step.
    public func discard(_ items: [InboxItem]) {
        undoManager?.beginUndoGrouping()
        for item in items { setDiscarded(true, item.id) }
        undoManager?.endUndoGrouping()
    }

    public func fileURL(of item: InboxItem) -> URL? {
        database.fileURL(of: item)
    }

    private func setDiscarded(_ isDiscarded: Bool, _ id: InboxItem.ID) {
        guard attempt({ try database.setDiscarded(isDiscarded, item: id, context: context()) }) != nil else { return }
        reload()
        undoManager?.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated { model.setDiscarded(!isDiscarded, id) }
        }
        undoManager?.setActionName(L("Descartar item"))
    }

    // MARK: Plumbing

    /// Later changes arrive through the observations; they are asynchronous, so the model also
    /// reads right after its own writes and on every visit.
    private func observeTasks() {
        observedDay = today
        tasksToken = database.observeActivities(
            query, onError: { [weak self] in self?.report($0) }, onChange: { [weak self] in self?.receive($0) })
    }

    private func reload() {
        if let schedule = attempt({ try database.todaySchedule(for: workspace.id) }) { self.schedule = schedule }
        if let snapshot = attempt({ try database.activities(query) }) { receive(snapshot) }
        if let items = attempt({ try database.inbox(for: workspace.id) }) { inbox = items }
    }

    private var query: ActivitiesQuery {
        ActivitiesQuery(
            workspaceID: workspace.id, filter: TaskFilter(), sort: TaskSort(), today: today,
            endOfWeek: today.endOfWeek(in: calendar))
    }

    private func receive(_ snapshot: ActivitiesSnapshot) {
        rows = snapshot.rows
        buckets = Dictionary(uniqueKeysWithValues: snapshot.columns.map { ($0.id, $0.bucket) })
        projects = snapshot.projects
        recompute()
    }

    /// Today's timed blocks in start order, for the day column. All-day blocks have no hour to place.
    public var todayBlocks: [TimeBlock] {
        schedule.blocks
            .compactMap { block in block.startsAt.map { (block, $0) } }
            .filter { Day($0.1, in: calendar) == today }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }

    public var activeProjectCount: Int { projects.count { $0.status == .active } }

    /// The block's own title, or its task's for time reserved for a task.
    public func title(of block: TimeBlock) -> String {
        block.taskId.flatMap { id in rows.first { $0.id == id }?.task.title } ?? block.title
    }

    private func recompute() {
        let open = rows.filter {
            guard let bucket = buckets[$0.task.columnId] else { return false }
            return bucket != .done && bucket != .canceled
        }.map(\.task)
        let load = CapacityEngine.loads(
            for: [today], availability: schedule.availability, blocks: schedule.blocks, tasks: open, in: calendar
        ).first
        dayLoad = load.flatMap { $0.netMinutes > 0 ? $0 : nil }
        nextCommitment = TodayEngine.nextCommitment(blocks: schedule.blocks, now: now())
        let facts = RankingFacts(
            open: Set(open.map(\.id)), dependencies: schedule.dependencies, risks: schedule.risks, projects: projects)
        priorities = TodayEngine.priorities(
            rows: rows, buckets: buckets, today: today, selection: selection,
            context: TodayContext(facts: facts, slackMinutes: slackMinutes), calendar: calendar)
        blocked = TodayEngine.blocked(rows: rows, buckets: buckets)
        briefing = TodayEngine.briefing(rows: rows, buckets: buckets, today: today)
        let listed = Set(priorities.map(\.id))
        addable = Array(
            rows.filter {
                guard let bucket = buckets[$0.task.columnId] else { return false }
                return bucket != .done && bucket != .canceled && !listed.contains($0.id)
            }
            // Work already under way first, then the order of the board.
            .sorted { addableKey($0) < addableKey($1) }
            .prefix(Self.addableLimit))
    }

    private func addableKey(_ row: TaskRow) -> (Int, Double) {
        (buckets[row.task.columnId] == .pending ? 1 : 0, row.task.rank)
    }

    private func context() -> ChangeContext {
        ChangeContext(now: now(), source: "home")
    }

    private func save(_ value: some Encodable, key: String) {
        attempt { try database.saveSetting(value, key: key, for: workspace.id) }
    }

    @discardableResult
    private func attempt<T>(_ work: () throws -> T) -> T? {
        do {
            return try work()
        } catch {
            report(error)
            return nil
        }
    }

    private func report(_ error: any Error) {
        Self.log.error("home failed: \(String(describing: error), privacy: .public)")
        errorMessage = describe(error)
    }
}
