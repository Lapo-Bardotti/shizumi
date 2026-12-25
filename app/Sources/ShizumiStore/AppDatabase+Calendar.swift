import Foundation
import GRDB
import ShizumiCore

/// What one calendar sync changed, in counts only.
public struct CalendarSyncOutcome: Equatable, Sendable {
    public var inserted = 0
    public var updated = 0
    public var deleted = 0
}

/// Outside calendars. Synced events are stored as blocks of the `external` kind, so they take
/// capacity and show on the calendar like any commitment. The log names the source, never an event.
extension AppDatabase {
    /// Replaces what `source` has stored inside `window` by `fetched`. Blocks outside the window are
    /// left alone; a block entered by hand is never touched.
    @discardableResult
    public func syncExternalCalendar(
        source: String, fetched: [BusyInterval], window: DateInterval, in workspaceID: Workspace.ID,
        calendar: Calendar, context: ChangeContext
    ) throws -> CalendarSyncOutcome {
        try write("calendar.sync") { db in
            // Events the app wrote are already blocks of their own; read back, they would count twice.
            let written = try Set(
                String.fetchAll(
                    db,
                    sql: "SELECT calendarEventId FROM timeBlock WHERE workspaceId = ? AND calendarEventId IS NOT NULL",
                    arguments: [workspaceID]))
            let fetched = fetched.filter { $0.eventID.map { !written.contains($0) } ?? true }
            let stored = try TimeBlock.filter(
                Column("workspaceId") == workspaceID && Column("externalSource") == source
            ).fetchAll(db)
                .filter { block in
                    // Only what the window covers can be judged gone; older events stay as they were.
                    if let start = block.startsAt, let end = block.endsAt {
                        return end > window.start && start < window.end
                    }
                    guard let first = block.startDay, let last = block.endDay else { return false }
                    return last.date(in: calendar) >= window.start && first.date(in: calendar) < window.end
                }
            let plan = ExternalCalendarSync.plan(
                source: source, fetched: fetched, stored: stored, workspace: workspaceID, calendar: calendar,
                now: context.now)
            for block in plan.insert { try block.insert(db) }
            for block in plan.update { try block.update(db) }
            for id in plan.delete { _ = try TimeBlock.deleteOne(db, id: id) }
            let outcome = CalendarSyncOutcome(
                inserted: plan.insert.count, updated: plan.update.count, deleted: plan.delete.count)
            if !plan.isEmpty {
                let counts = try Self.json([
                    "inserted": [String(outcome.inserted)], "updated": [String(outcome.updated)],
                    "deleted": [String(outcome.deleted)],
                ])
                try Self.log(db, context, workspaceID, "calendar", source, "calendar.sync", diff: counts)
            }
            return outcome
        }
    }

    /// Access was turned off or the person disconnected: everything the source wrote goes away.
    @discardableResult
    public func removeExternalCalendar(source: String, in workspaceID: Workspace.ID, context: ChangeContext) throws
        -> Int
    {
        try write("calendar.remove") { db in
            let count = try TimeBlock.filter(
                Column("workspaceId") == workspaceID && Column("externalSource") == source
            ).deleteAll(db)
            if count > 0 { try Self.log(db, context, workspaceID, "calendar", source, "calendar.remove") }
            return count
        }
    }

    /// Records the outside event a block was written to, or clears it after the event was removed.
    @discardableResult
    public func setCalendarEvent(_ eventID: String?, for blockID: TimeBlock.ID, context: ChangeContext) throws
        -> TimeBlock
    {
        try write("calendar.write") { db in
            guard var block = try TimeBlock.fetchOne(db, id: blockID) else { throw ScheduleError.blockNotFound }
            block.calendarEventId = eventID
            try block.update(db)
            try Self.log(
                db, context, block.workspaceId, "timeBlock", blockID.description,
                eventID == nil ? "calendar.unwrite" : "calendar.write")
            return block
        }
    }
}
