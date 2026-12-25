import EventKit
import Foundation
import OSLog
import Observation
import ShizumiCore
import ShizumiLocalization
import ShizumiStore

/// Whether the app may read a calendar.
public enum CalendarAccess: String, Sendable {
    case notDetermined, denied, granted
}

/// An outside calendar the schedule reads availability from, and writes to only what the person approved
///. Behind a protocol: tests use a fake and never touch the person's calendars.
public protocol ExternalCalendarSource: Sendable {
    /// Stored with each block it writes; never changes.
    var id: String { get }
    var name: String { get }
    func access() -> CalendarAccess
    func requestAccess() async -> Bool
    func busy(in window: DateInterval) async throws -> [BusyInterval]
    /// Calendars that accept new events. Empty without access.
    func writableCalendars() -> [WritableCalendar]
    /// Creates exactly the draft and returns the new event's identifier.
    func write(_ draft: CalendarEventDraft) async throws -> String
    /// Removes the event the app wrote. One already deleted elsewhere is not an error.
    func removeEvent(_ id: String) async throws
}

/// The chosen calendar is gone, or the calendar app did not return the new event's identifier.
public enum CalendarWriteError: Error {
    case calendarNotFound, noIdentifier
}

/// The calendars of this Mac through EventKit: iCloud, Google or Exchange accounts the person added in
/// Calendar. Events marked "free" do not take time and are skipped.
public struct EventKitCalendarSource: ExternalCalendarSource {
    public let id = "eventkit"
    public let name = L("Calendários do Mac")

    public init() {}

    public func access() -> CalendarAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .granted
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    public func requestAccess() async -> Bool {
        (try? await EKEventStore().requestFullAccessToEvents()) ?? false
    }

    public func busy(in window: DateInterval) async throws -> [BusyInterval] {
        let store = EKEventStore()
        let predicate = store.predicateForEvents(withStart: window.start, end: window.end, calendars: nil)
        return store.events(matching: predicate).compactMap { event in
            guard event.availability != .free, let start = event.startDate, let end = event.endDate else { return nil }
            let identifier = event.calendarItemExternalIdentifier ?? event.eventIdentifier ?? UUID().uuidString
            return BusyInterval(
                key: "\(identifier)|\(Int(start.timeIntervalSince1970))", calendarTitle: event.calendar?.title ?? "",
                start: start, end: end, isAllDay: event.isAllDay, eventID: event.eventIdentifier)
        }
    }

    public func writableCalendars() -> [WritableCalendar] {
        guard access() == .granted else { return [] }
        return EKEventStore().calendars(for: .event).filter(\.allowsContentModifications)
            .map { WritableCalendar(id: $0.calendarIdentifier, title: $0.title) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    public func write(_ draft: CalendarEventDraft) async throws -> String {
        let store = EKEventStore()
        guard let target = store.calendar(withIdentifier: draft.calendarID) else {
            throw CalendarWriteError.calendarNotFound
        }
        let event = EKEvent(eventStore: store)
        event.calendar = target
        event.title = draft.title
        event.notes = draft.notes.isEmpty ? nil : draft.notes
        event.isAllDay = draft.isAllDay
        event.startDate = draft.start
        event.endDate = draft.end
        try store.save(event, span: .thisEvent, commit: true)
        guard let id = event.eventIdentifier else { throw CalendarWriteError.noIdentifier }
        return id
    }

    public func removeEvent(_ id: String) async throws {
        let store = EKEventStore()
        guard let event = store.event(withIdentifier: id) else { return }
        try store.remove(event, span: .thisEvent, commit: true)
    }
}

/// The calendars the person connected, their access and the last sync. Reading starts only after the
/// person turns a calendar on; turning it off or losing access removes what it brought.
@MainActor
@Observable
public final class CalendarLinkModel {
    public struct SourceState: Identifiable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var isEnabled: Bool
        public var access: CalendarAccess
        public var lastSync: Date?
        public var eventCount = 0
    }

    public private(set) var states: [SourceState] = []
    public var errorMessage: String?
    @ObservationIgnored public weak var undoManager: UndoManager?

    /// Set once by the app. Empty in tests and snapshots unless a fake is given.
    @ObservationIgnored public var sources: [any ExternalCalendarSource] = [] {
        didSet { reload() }
    }

    private let database: AppDatabase
    private let workspaceID: Workspace.ID
    private let calendar: Calendar
    private let now: () -> Date
    private static let enabledKey = "calendar.enabledSources"
    private static let log = Logger(subsystem: "app.shizumi.mac", category: "calendar")

    public init(
        database: AppDatabase, workspaceID: Workspace.ID, calendar: Calendar = .current,
        now: @escaping () -> Date = Date.init
    ) {
        self.database = database
        self.workspaceID = workspaceID
        self.calendar = calendar
        self.now = now
    }

    /// From a week ago to two months ahead: what planning needs.
    public var window: DateInterval {
        let today = calendar.startOfDay(for: now())
        let start = calendar.date(byAdding: .day, value: -7, to: today) ?? today
        let end = calendar.date(byAdding: .day, value: 60, to: today) ?? today
        return DateInterval(start: start, end: end)
    }

    private var enabled: Set<String> {
        Set((try? database.setting(Self.enabledKey, as: [String].self, for: workspaceID)) ?? [])
    }

    private func reload() {
        let enabled = enabled
        states = sources.map { source in
            let previous = states.first { $0.id == source.id }
            return SourceState(
                id: source.id, name: source.name, isEnabled: enabled.contains(source.id), access: source.access(),
                lastSync: previous?.lastSync, eventCount: previous?.eventCount ?? 0)
        }
    }

    /// Turning on asks the system for access first; turning off removes every event the source brought.
    public func setEnabled(_ isOn: Bool, source id: String) async {
        guard let source = sources.first(where: { $0.id == id }) else { return }
        var enabled = enabled
        if isOn {
            let granted = source.access() == .granted ? true : await source.requestAccess()
            guard granted else {
                errorMessage =
                    L(
                        "Sem acesso aos calendários. Libere o Shizumi em Ajustes do Sistema > Privacidade e Segurança > Calendários."
                    )
                reload()
                return
            }
            enabled.insert(id)
        } else {
            enabled.remove(id)
            do {
                try database.removeExternalCalendar(source: id, in: workspaceID, context: context())
            } catch {
                report(error)
            }
        }
        do { try database.saveSetting(Array(enabled).sorted(), key: Self.enabledKey, for: workspaceID) } catch {
            report(error)
        }
        reload()
        if isOn { await sync(source) }
    }

    /// Reads every connected calendar again. Called at launch and on request; nothing runs in between.
    public func syncAll() async {
        let enabled = enabled
        for source in sources where enabled.contains(source.id) { await sync(source) }
    }

    private func sync(_ source: any ExternalCalendarSource) async {
        // Access revoked in System Settings: what the source brought is removed, not left stale.
        guard source.access() == .granted else {
            do { try database.removeExternalCalendar(source: source.id, in: workspaceID, context: context()) } catch {
                report(error)
            }
            reload()
            return
        }
        let window = window
        do {
            let fetched = try await source.busy(in: window)
            try database.syncExternalCalendar(
                source: source.id, fetched: fetched, window: window, in: workspaceID, calendar: calendar,
                context: context())
            reload()
            if let index = states.firstIndex(where: { $0.id == source.id }) {
                states[index].lastSync = now()
                states[index].eventCount = Set(fetched.map(\.key)).count
            }
        } catch {
            report(error)
        }
    }

    // MARK: Approved writes

    // Writes go to the first source, the Mac's calendars.
    private var writer: (any ExternalCalendarSource)? { sources.first }

    static let noWriteAccess =
        L(
            "Sem acesso aos calendários, então nada é escrito. Libere o Shizumi em Ajustes do Sistema > Privacidade e Segurança > Calendários."
        )

    /// The calendars a block can be written to. Asks for access the first time; without it, says why.
    public func calendarsForWriting() async -> [WritableCalendar] {
        guard let source = writer else { return [] }
        if source.access() == .notDetermined { _ = await source.requestAccess() }
        reload()
        guard source.access() == .granted else {
            errorMessage = Self.noWriteAccess
            return []
        }
        return source.writableCalendars()
    }

    /// Writes exactly the draft the person confirmed and remembers the event on the block, so a sync does
    /// not read it back as busy time and undo removes that event and nothing else.
    @discardableResult
    public func write(_ draft: CalendarEventDraft, for blockID: TimeBlock.ID) async -> Bool {
        // Checked again here: access may have been revoked while the preview was open.
        guard let source = writer, source.access() == .granted else {
            errorMessage = Self.noWriteAccess
            return false
        }
        do {
            let eventID = try await source.write(draft)
            do {
                try database.setCalendarEvent(eventID, for: blockID, context: context())
            } catch {
                // An event the app cannot point to could neither be undone nor skipped by the sync.
                try? await source.removeEvent(eventID)
                throw error
            }
            registerUndo { model in await model.removeWritten(eventID, from: blockID) }
            return true
        } catch {
            Self.log.error("calendar write failed: \(String(describing: type(of: error)), privacy: .public)")
            errorMessage = L("Não foi possível escrever no calendário. Nada foi gravado lá.")
            return false
        }
    }

    /// Undo of a write: removes the event the app wrote, then forgets it.
    private func removeWritten(_ eventID: String, from blockID: TimeBlock.ID) async {
        guard let source = writer, source.access() == .granted else {
            errorMessage = Self.noWriteAccess
            return
        }
        do {
            try await source.removeEvent(eventID)
            try database.setCalendarEvent(nil, for: blockID, context: context())
        } catch ScheduleError.blockNotFound {
            // The block was deleted here meanwhile; the event is gone, which is what undo asked for.
        } catch {
            Self.log.error("calendar unwrite failed: \(String(describing: type(of: error)), privacy: .public)")
            errorMessage = L("Não foi possível remover o evento do calendário. Apague-o no app Calendário.")
        }
    }

    private func registerUndo(_ inverse: @escaping @MainActor (CalendarLinkModel) async -> Void) {
        guard let undoManager else { return }
        undoManager.beginUndoGrouping()
        // The inverse is asynchronous, so it cannot register a redo: writing again goes through the preview.
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated { _ = Task { await inverse(model) } }
        }
        undoManager.setActionName(L("Escrever no calendário"))
        undoManager.endUndoGrouping()
    }

    private func context() -> ChangeContext { ChangeContext(now: now(), source: "calendar") }

    private func report(_ error: any Error) {
        Self.log.error("calendar failed: \(String(describing: type(of: error)), privacy: .public)")
        errorMessage = L("Não foi possível ler o calendário. Tente de novo em instantes.")
    }
}
