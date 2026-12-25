import Foundation
import ShizumiCore
import Testing

@testable import ShizumiApp
@testable import ShizumiStore

/// A calendar that answers what the test says. It never reads the person's calendars.
final class FakeCalendarSource: ExternalCalendarSource, @unchecked Sendable {
    let id = "fake"
    let name = "Calendário de teste"
    var granted: CalendarAccess = .notDetermined
    var grantsOnRequest = true
    var events: [BusyInterval] = []

    func access() -> CalendarAccess { granted }

    func requestAccess() async -> Bool {
        if grantsOnRequest { granted = .granted }
        return grantsOnRequest
    }

    func busy(in window: DateInterval) async throws -> [BusyInterval] {
        events.filter { $0.end > window.start && $0.start < window.end }
    }

    var calendars = [WritableCalendar(id: "work", title: "Trabalho")]
    var written: [String: CalendarEventDraft] = [:]
    var removed: [String] = []

    func writableCalendars() -> [WritableCalendar] { granted == .granted ? calendars : [] }

    func write(_ draft: CalendarEventDraft) async throws -> String {
        let id = "written-\(written.count + 1)"
        written[id] = draft
        return id
    }

    func removeEvent(_ id: String) async throws {
        written[id] = nil
        removed.append(id)
    }
}

@MainActor
@Suite("Outside calendars")
struct ExternalCalendarTests {
    let database: AppDatabase
    let workspace: Workspace
    let calendar: Calendar
    let now: Date
    let model: CalendarLinkModel
    let source = FakeCalendarSource()

    init() throws {
        database = try AppDatabase.inMemory()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        self.calendar = calendar
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 9))!
        self.now = now
        workspace = try database.loadOrCreateWorkspace(now: now)
        model = CalendarLinkModel(database: database, workspaceID: workspace.id, calendar: calendar, now: { now })
        model.sources = [source]
    }

    func at(_ day: Int, _ hour: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    func external() throws -> [TimeBlock] {
        try database.read { db in try TimeBlock.filter(sql: "externalSource IS NOT NULL").fetchAll(db) }
    }

    @Test("nothing is read until the person turns a calendar on; then busy time becomes outside events")
    func optIn() async throws {
        source.events = [
            BusyInterval(key: "a|1", calendarTitle: "Trabalho", start: at(8, 10), end: at(8, 11), isAllDay: false)
        ]
        await model.syncAll()
        #expect(try external().isEmpty)
        await model.setEnabled(true, source: "fake")
        let blocks = try external()
        #expect(blocks.count == 1)
        #expect(blocks[0].kind == .external && blocks[0].title == "Ocupado · Trabalho")
        #expect(model.states.first?.eventCount == 1)
    }

    @Test("a second sync keeps one block per occurrence, follows a move and drops what was removed")
    func dedup() async throws {
        source.events = [
            BusyInterval(key: "a|1", calendarTitle: "", start: at(8, 10), end: at(8, 11), isAllDay: false),
            BusyInterval(key: "a|1", calendarTitle: "", start: at(8, 10), end: at(8, 11), isAllDay: false),
            BusyInterval(key: "b|2", calendarTitle: "", start: at(9, 0), end: at(10, 0), isAllDay: true),
        ]
        await model.setEnabled(true, source: "fake")
        #expect(try external().count == 2)
        let allDay = try #require(try external().first { $0.isAllDay })
        #expect(allDay.startDay == Day(iso: "2026-12-09") && allDay.endDay == Day(iso: "2026-12-09"))

        source.events = [BusyInterval(key: "a|1", calendarTitle: "", start: at(8, 14), end: at(8, 15), isAllDay: false)]
        await model.syncAll()
        let blocks = try external()
        #expect(blocks.count == 1 && blocks[0].startsAt == at(8, 14) && blocks[0].version == 2)
    }

    @Test("a hand-entered commitment is never touched by a sync")
    func manualKept() async throws {
        let manual = TimeBlock.timed(
            workspaceId: workspace.id, kind: .commitment, title: "Dentista", from: at(8, 10), to: at(8, 11),
            timeZoneIdentifier: "America/Sao_Paulo", createdAt: now)
        try database.saveBlock(manual, context: ChangeContext(now: now, source: "test"))
        await model.setEnabled(true, source: "fake")
        #expect(try database.read { db in try TimeBlock.fetchCount(db) } == 1)
    }

    @Test("turning off, or losing access, removes everything the calendar brought")
    func revocation() async throws {
        source.events = [BusyInterval(key: "a|1", calendarTitle: "", start: at(8, 10), end: at(8, 11), isAllDay: false)]
        await model.setEnabled(true, source: "fake")
        #expect(try external().count == 1)
        source.granted = .denied
        await model.syncAll()
        #expect(try external().isEmpty)

        source.granted = .granted
        await model.syncAll()
        #expect(try external().count == 1)
        await model.setEnabled(false, source: "fake")
        #expect(try external().isEmpty)
        #expect(model.states.first?.isEnabled == false)
    }

    @Test("a refused permission leaves the calendar off and says where to change it")
    func refused() async throws {
        source.grantsOnRequest = false
        await model.setEnabled(true, source: "fake")
        #expect(model.states.first?.isEnabled == false)
        #expect(model.errorMessage?.contains("Ajustes do Sistema") == true)
    }

    @Test("outside events take capacity like commitments")
    func capacity() async throws {
        source.events = [BusyInterval(key: "a|1", calendarTitle: "", start: at(8, 9), end: at(8, 11), isAllDay: false)]
        await model.setEnabled(true, source: "fake")
        let blocks = try external()
        let day = Day(iso: "2026-12-08")!
        #expect(blocks[0].minutes(on: day, in: calendar) == 540..<660)
    }

    // MARK: Approved writes

    func commitment() throws -> TimeBlock {
        try database.saveBlock(
            .timed(
                workspaceId: workspace.id, kind: .commitment, title: "Reunião", from: at(8, 10), to: at(8, 11),
                timeZoneIdentifier: "America/Sao_Paulo", createdAt: now),
            context: ChangeContext(now: now, source: "test"))
    }

    func stored(_ id: TimeBlock.ID) throws -> TimeBlock? {
        try database.read { db in try TimeBlock.fetchOne(db, id: id) }
    }

    @Test("a write sends exactly the confirmed preview, and the event is not read back as busy")
    func approvedWrite() async throws {
        let block = try commitment()
        source.granted = .granted
        #expect(await model.calendarsForWriting() == [WritableCalendar(id: "work", title: "Trabalho")])
        #expect(source.written.isEmpty)

        let draft = CalendarEventDraft(
            block: block, calendarID: "work", title: " Reunião ", notes: "", calendar: calendar)
        #expect(await model.write(draft, for: block.id))
        let sent = try #require(source.written["written-1"])
        #expect(sent.title == "Reunião" && sent.notes.isEmpty && sent.start == at(8, 10) && sent.end == at(8, 11))
        #expect(try stored(block.id)?.calendarEventId == "written-1")

        // A form opened before the write and saved after it keeps the event.
        var stale = block
        stale.title = "Reunião com a equipe"
        _ = try database.saveBlock(stale, context: ChangeContext(now: now, source: "test"))
        #expect(try stored(block.id)?.calendarEventId == "written-1")

        source.events = [
            BusyInterval(
                key: "w|1", calendarTitle: "Trabalho", start: at(8, 10), end: at(8, 11), isAllDay: false,
                eventID: "written-1"),
            BusyInterval(key: "o|1", calendarTitle: "Trabalho", start: at(9, 10), end: at(9, 11), isAllDay: false),
        ]
        await model.setEnabled(true, source: "fake")
        #expect(try external().map(\.externalKey) == ["o|1"])
    }

    @Test("undo removes exactly the event that was written")
    func undoWrite() async throws {
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        model.undoManager = undoManager
        let block = try commitment()
        source.granted = .granted
        source.written["someone-else"] = CalendarEventDraft(
            block: block, calendarID: "work", title: "Outro", notes: "", calendar: calendar)
        let draft = CalendarEventDraft(
            block: block, calendarID: "work", title: "Reunião", notes: "", calendar: calendar)
        #expect(await model.write(draft, for: block.id))
        let eventID = try #require(try stored(block.id)?.calendarEventId)

        undoManager.undo()
        // The undo runs asynchronously; it ends by clearing the stored event.
        for _ in 0..<200 where try stored(block.id)?.calendarEventId != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(source.removed == [eventID])
        #expect(source.written.keys.sorted() == ["someone-else"])
        #expect(try stored(block.id)?.calendarEventId == nil)
    }

    @Test("without access nothing is written, and the person is told where to allow it")
    func writeRevoked() async throws {
        let block = try commitment()
        source.granted = .denied
        #expect(await model.calendarsForWriting().isEmpty)
        #expect(model.errorMessage?.contains("Ajustes do Sistema") == true)

        model.errorMessage = nil
        let draft = CalendarEventDraft(
            block: block, calendarID: "work", title: "Reunião", notes: "", calendar: calendar)
        #expect(await model.write(draft, for: block.id) == false)
        #expect(source.written.isEmpty)
        #expect(model.errorMessage?.contains("nada é escrito") == true)
        #expect(try stored(block.id)?.calendarEventId == nil)
    }
}
