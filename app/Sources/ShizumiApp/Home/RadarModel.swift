import Foundation
import OSLog
import Observation
import ShizumiCore
import ShizumiLocalization
import ShizumiStore

/// State of the knowledge radar on the Home and in Settings. Collection runs on a schedule the
/// person sets; the radar shows what it found, or says plainly that there is nothing new.
@MainActor
@Observable
public final class RadarModel {
    public enum Status: Equatable {
        case needsSetup
        case paused
        case noNews
        case ready
    }

    public private(set) var snapshot = RadarSnapshot()
    public private(set) var isCollecting = false
    public var errorMessage: String?

    private let database: AppDatabase
    private let workspaceID: Workspace.ID
    private let collector: RadarCollector
    private let now: () -> Date
    private static let log = Logger(subsystem: "app.shizumi.mac", category: "radar")
    /// Most items on the Home at once. The radar is small on purpose.
    public static let shown = 5

    public init(
        database: AppDatabase, workspaceID: Workspace.ID, collector: RadarCollector = .live,
        now: @escaping () -> Date = Date.init
    ) {
        self.database = database
        self.workspaceID = workspaceID
        self.collector = collector
        self.now = now
        reload()
    }

    public var preferences: RadarPreferences {
        get { snapshot.preferences }
        set {
            guard newValue != snapshot.preferences else { return }
            attempt { try database.saveRadarPreferences(newValue, for: workspaceID) }
        }
    }

    public var sources: [FeedSource] { snapshot.sources }

    public var noteProjects: [Project] { snapshot.noteProjects }

    /// New items, best first, at most `perTheme` per theme and `shown` in all.
    public var fresh: [RadarItem] {
        let new = snapshot.items.filter { $0.state == .new }
        return Array(RadarRanker.capped(new, perTheme: preferences.perTheme) { $0.themes }.prefix(Self.shown))
    }

    public var saved: [RadarItem] { snapshot.items.filter { $0.state == .saved } }

    /// Sources whose last collection failed, with the reason.
    public var unavailable: [FeedSource] { sources.filter { !$0.isPaused && $0.lastError != nil } }

    public var status: Status {
        if preferences.isPaused { return .paused }
        if preferences.themes.isEmpty || sources.isEmpty { return .needsSetup }
        return fresh.isEmpty ? .noNews : .ready
    }

    public var lastCollection: Date? { sources.compactMap(\.lastFetchedAt).max() }

    public func source(of item: RadarItem) -> FeedSource? { sources.first { $0.id == item.sourceId } }

    // MARK: Collection

    /// Collects when the configured interval has passed since the last collection.
    public func collectIfDue() async {
        let interval = TimeInterval(max(preferences.frequencyHours, 1)) * 3600
        guard !preferences.isPaused, !preferences.themes.isEmpty, !sources.isEmpty else { return }
        if let last = lastCollection, now().timeIntervalSince(last) < interval { return }
        await collect()
    }

    public func collect() async {
        guard !isCollecting, !preferences.isPaused else { return }
        isCollecting = true
        defer { isCollecting = false }
        let outcome = await collector.collect(into: database, workspaceID: workspaceID, now: now())
        Self.log.info("radar collected \(outcome.stored) items, \(outcome.failures.count) sources failed")
        reload()
    }

    // MARK: Items

    public func setState(_ state: RadarItem.State, of item: RadarItem) {
        attempt { try database.setRadarItemState(state, item: item.id) }
    }

    /// A task to read or act on the item, created only because the person asked.
    @discardableResult
    public func createTask(from item: RadarItem) -> TaskItem? {
        var draft = TaskDraft(title: item.title)
        draft.details = L("{1}\nFonte: {2}", item.url, source(of: item)?.title ?? L("radar"))
        var task: TaskItem?
        attempt {
            task = try database.createTask(draft, in: workspaceID, context: ChangeContext(now: now(), source: "radar"))
        }
        if task != nil { setState(.read, of: item) }
        return task
    }

    /// A project note with the excerpt and the link to the original, created only because the person asked
    ///. The excerpt is the feed's text, kept as data.
    @discardableResult
    public func createNote(from item: RadarItem, in project: Project) -> ProjectNote? {
        var body = item.summary.isEmpty ? "" : item.summary + "\n\n"
        body += L("Original: {1}\nFonte: {2}", item.url, source(of: item)?.title ?? L("radar"))
        var note: ProjectNote?
        attempt {
            note = try database.saveNote(
                ProjectNote(projectId: project.id, title: item.title, body: body, createdAt: now()), context: context)
        }
        if note != nil { setState(.read, of: item) }
        return note
    }

    public func clearHistory() {
        attempt { try database.clearRadarHistory(in: workspaceID, context: context) }
    }

    // MARK: Sources

    @discardableResult
    public func addSource(title: String, url: String) -> Bool {
        attempt {
            try database.saveFeedSource(
                FeedSource(workspaceId: workspaceID, title: title, url: url, createdAt: now()), context: context)
        }
    }

    public func update(_ source: FeedSource) {
        attempt { try database.saveFeedSource(source, context: context) }
    }

    public func remove(_ source: FeedSource) {
        attempt { try database.deleteFeedSource(source.id, context: context) }
    }

    // MARK: Plumbing

    private var context: ChangeContext { ChangeContext(now: now(), source: "radar") }

    public func reload() {
        do { snapshot = try database.radar(in: workspaceID) } catch { report(error) }
    }

    @discardableResult
    private func attempt(_ operation: () throws -> Void) -> Bool {
        do {
            try operation()
            reload()
            return true
        } catch {
            report(error)
            return false
        }
    }

    private func report(_ error: any Error) {
        Self.log.error("radar failed: \(String(describing: error), privacy: .public)")
        errorMessage =
            switch error {
            case RadarError.invalidURL: L("Use um endereço http ou https de um feed RSS ou Atom.")
            case RadarError.duplicateSource: L("Essa fonte já está no radar.")
            default: L("Não foi possível salvar. Tente de novo.")
            }
    }
}
