import Foundation
import ShizumiLocalization

/// Time taken in an outside calendar. Only availability is read: when, and from which calendar. The
/// event's title, notes, place and guests are never read or stored.
public struct BusyInterval: Equatable, Sendable {
    /// Stable per occurrence: the event's identifier and its start, so a repeating event keeps one key per day.
    public var key: String
    /// The name of the calendar it came from, shown instead of the event's title.
    public var calendarTitle: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    /// The calendar's own identifier for the event, so an event the app wrote is not read back as busy.
    public var eventID: String?

    public init(
        key: String, calendarTitle: String, start: Date, end: Date, isAllDay: Bool, eventID: String? = nil
    ) {
        self.key = key
        self.calendarTitle = calendarTitle
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.eventID = eventID
    }
}

/// An outside calendar the person may write to, as the calendar app names it.
public struct WritableCalendar: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

/// Everything an approved write sends to an outside calendar, as the preview shows it. Nothing else of
/// the block, its task, project or client goes out.
public struct CalendarEventDraft: Equatable, Sendable {
    public var calendarID: String
    public var title: String
    public var notes: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool

    /// The block's time as it is stored; an all-day block runs from its first to its last day.
    public init(block: TimeBlock, calendarID: String, title: String, notes: String, calendar: Calendar) {
        self.calendarID = calendarID
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let first = block.startDay.map { $0.date(in: calendar) }
        start = block.startsAt ?? first ?? block.createdAt
        end = block.endsAt ?? block.endDay.map { $0.date(in: calendar) } ?? start
        isAllDay = block.isAllDay
    }
}

/// What a sync changes in the stored outside events of one source, inside a window.
public struct ExternalSyncPlan: Equatable, Sendable {
    public var insert: [TimeBlock] = []
    public var update: [TimeBlock] = []
    public var delete: [TimeBlock.ID] = []

    public var isEmpty: Bool { insert.isEmpty && update.isEmpty && delete.isEmpty }
}

public enum ExternalCalendarSync {
    /// Brings the stored blocks of `source` in line with what the calendar returned. Each occurrence is
    /// stored once, by key; an event that moved is updated in place; one that is gone is removed.
    public static func plan(
        source: String, fetched: [BusyInterval], stored: [TimeBlock], workspace: Workspace.ID, calendar: Calendar,
        now: Date
    ) -> ExternalSyncPlan {
        var plan = ExternalSyncPlan()
        let current = Dictionary(
            stored.filter { $0.externalSource == source }.compactMap { block in block.externalKey.map { ($0, block) } },
            uniquingKeysWith: { first, _ in first })
        var seen: Set<String> = []
        for interval in fetched where interval.end > interval.start || interval.isAllDay {
            guard seen.insert(interval.key).inserted else { continue }
            var block = makeBlock(interval, source: source, workspace: workspace, calendar: calendar, now: now)
            if let existing = current[interval.key] {
                block.id = existing.id
                block.version = existing.version
                block.createdAt = existing.createdAt
                if !sameTime(block, existing) || block.title != existing.title {
                    block.version += 1
                    plan.update.append(block)
                }
            } else {
                plan.insert.append(block)
            }
        }
        plan.delete = current.filter { !seen.contains($0.key) }.map(\.value.id).sorted {
            $0.description < $1.description
        }
        return plan
    }

    static func makeBlock(
        _ interval: BusyInterval, source: String, workspace: Workspace.ID, calendar: Calendar, now: Date
    ) -> TimeBlock {
        let title = interval.calendarTitle.isEmpty ? L("Ocupado") : L("Ocupado · {1}", interval.calendarTitle)
        var block: TimeBlock
        if interval.isAllDay {
            // An all-day event ends at the next midnight; its last day is the one before.
            let last = calendar.date(byAdding: .second, value: -1, to: interval.end) ?? interval.start
            block = .allDay(
                workspaceId: workspace, kind: .external, title: title, from: Day(interval.start, in: calendar),
                through: Day(max(last, interval.start), in: calendar),
                timeZoneIdentifier: calendar.timeZone.identifier, createdAt: now)
        } else {
            block = .timed(
                workspaceId: workspace, kind: .external, title: title, from: interval.start, to: interval.end,
                timeZoneIdentifier: calendar.timeZone.identifier, createdAt: now)
        }
        block.externalSource = source
        block.externalKey = interval.key
        return block
    }

    private static func sameTime(_ a: TimeBlock, _ b: TimeBlock) -> Bool {
        a.startsAt == b.startsAt && a.endsAt == b.endsAt && a.startDay == b.startDay && a.endDay == b.endDay
    }
}
