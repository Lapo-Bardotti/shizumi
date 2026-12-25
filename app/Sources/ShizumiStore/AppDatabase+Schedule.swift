import Foundation
import GRDB
import ShizumiCore

/// Persistence for the schedule: availability, blocks, milestones, logged time and plan versions.
extension AppDatabase {
    static let availabilityKey = "schedule.availability"

    // MARK: Read

    public func schedule(_ query: ActivitiesQuery) throws -> ScheduleSnapshot {
        try read { db in try Self.schedule(db, query) }
    }

    @MainActor
    public func observeSchedule(
        _ query: ActivitiesQuery, onError: @escaping @MainActor (any Error) -> Void,
        onChange: @escaping @MainActor (ScheduleSnapshot) -> Void
    ) -> ObservationToken {
        let observation = ValueObservation.tracking { db in try Self.schedule(db, query) }.removeDuplicates()
        return ObservationToken(
            observation.start(in: writer, scheduling: .immediate, onError: onError, onChange: onChange))
    }

    static func schedule(_ db: Database, _ query: ActivitiesQuery) throws -> ScheduleSnapshot {
        let workspace = query.workspaceID
        var snapshot = ScheduleSnapshot()
        snapshot.activities = try activities(db, query, rowDetails: false)
        snapshot.milestones = try Milestone.filter(Column("workspaceId") == workspace).order(Column("day")).fetchAll(db)
        snapshot.deliverables = try Deliverable.fetchAll(
            db,
            sql: """
                SELECT d.* FROM deliverable d JOIN project p ON p.id = d.projectId
                WHERE p.workspaceId = ? ORDER BY d.position, d.createdAt
                """, arguments: [workspace])
        snapshot.blocks = try TimeBlock.filter(Column("workspaceId") == workspace).fetchAll(db)
        snapshot.dependencies = try TaskDependency.fetchAll(
            db,
            sql: """
                SELECT d.* FROM taskDependency d JOIN task t ON t.id = d.successorId WHERE t.workspaceId = ?
                """, arguments: [workspace])
        let versions = PlanVersion.filter(Column("workspaceId") == workspace)
        snapshot.baseline = try versions.filter(Column("isBaseline") == true).fetchOne(db)
        snapshot.lastPlanNumber = try Int.fetchOne(db, versions.select(max(Column("number")))) ?? 0
        snapshot.plannedOpenTasks = try TaskItem.fetchAll(
            db,
            sql: """
                SELECT t.* FROM task t JOIN workflowColumn c ON c.id = t.columnId
                WHERE t.workspaceId = ? AND t.plannedDate IS NOT NULL AND c.semanticStatus IN ('notStarted', 'active')
                """, arguments: [workspace])
        let logged = try Row.fetchAll(
            db,
            sql: """
                SELECT e.taskId, SUM(e.minutes) AS minutes FROM timeEntry e JOIN task t ON t.id = e.taskId
                WHERE t.workspaceId = ? GROUP BY e.taskId
                """, arguments: [workspace])
        snapshot.loggedMinutes = Dictionary(uniqueKeysWithValues: logged.map { ($0["taskId"], $0["minutes"]) })
        snapshot.risks = try RiskItem.fetchAll(
            db,
            sql: """
                SELECT r.* FROM risk r JOIN project p ON p.id = r.projectId
                WHERE p.workspaceId = ? AND r.status = 'open'
                """, arguments: [workspace])
        snapshot.availability = try availability(db, workspace)
        return snapshot
    }

    static func availability(_ db: Database, _ workspace: Workspace.ID) throws -> Availability {
        let stored = try String.fetchOne(
            db, sql: "SELECT value FROM setting WHERE workspaceId = ? AND key = ?",
            arguments: [workspace, availabilityKey])
        return stored.flatMap { try? JSONDecoder().decode(Availability.self, from: Data($0.utf8)) } ?? Availability()
    }

    // MARK: Availability

    public func saveAvailability(_ availability: Availability, for workspaceID: Workspace.ID) throws {
        try saveSetting(availability, key: Self.availabilityKey, for: workspaceID)
    }

    // MARK: Blocks and milestones

    /// Creates the block or replaces the stored one with the same id.
    @discardableResult
    /// Timed blocks that end at or after `date`, for drafts of the work log.
    public func timeBlocks(in workspaceID: Workspace.ID, endingAfter date: Date) throws -> [TimeBlock] {
        try read { db in
            try TimeBlock.filter(Column("workspaceId") == workspaceID && Column("endsAt") >= date)
                .order(Column("endsAt").desc).fetchAll(db)
        }
    }

    public func saveBlock(_ block: TimeBlock, context: ChangeContext) throws -> TimeBlock {
        var block = block
        block.title = block.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard block.isValid else { throw ScheduleError.invalidInterval }
        // A block for a task is named by the task; any other block needs its own title.
        guard block.taskId != nil || !block.title.isEmpty else { throw ScheduleError.emptyTitle }
        return try write("schedule.block.save") { [block] db in
            var block = block
            let old = try TimeBlock.fetchOne(db, id: block.id)
            // Only `setCalendarEvent` changes the written event; a form opened before the write keeps it.
            if let old { block.calendarEventId = old.calendarEventId }
            guard block != old else { return block }
            block.version = (old?.version ?? 0) + 1
            block.createdAt = old?.createdAt ?? block.createdAt
            try block.save(db)
            try Self.log(
                db, context, block.workspaceId, "timeBlock", block.id.description,
                old == nil ? "timeBlock.create" : "timeBlock.update")
            return block
        }
    }

    /// Returns what was removed, so the caller can offer to put it back.
    @discardableResult
    public func deleteBlock(_ id: TimeBlock.ID, context: ChangeContext) throws -> TimeBlock {
        try write("schedule.block.delete") { db in
            guard let block = try TimeBlock.fetchOne(db, id: id) else { throw ScheduleError.blockNotFound }
            try block.delete(db)
            try Self.log(db, context, block.workspaceId, "timeBlock", id.description, "timeBlock.delete")
            return block
        }
    }

    @discardableResult
    public func saveMilestone(_ milestone: Milestone, context: ChangeContext) throws -> Milestone {
        var milestone = milestone
        milestone.title = milestone.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !milestone.title.isEmpty else { throw ScheduleError.emptyTitle }
        return try write("schedule.milestone.save") { [milestone] db in
            var milestone = milestone
            let old = try Milestone.fetchOne(db, id: milestone.id)
            guard milestone != old else { return milestone }
            milestone.version = (old?.version ?? 0) + 1
            milestone.createdAt = old?.createdAt ?? milestone.createdAt
            try milestone.save(db)
            try Self.log(
                db, context, milestone.workspaceId, "milestone", milestone.id.description,
                old == nil ? "milestone.create" : "milestone.update")
            return milestone
        }
    }

    @discardableResult
    public func deleteMilestone(_ id: Milestone.ID, context: ChangeContext) throws -> Milestone {
        try write("schedule.milestone.delete") { db in
            guard let milestone = try Milestone.fetchOne(db, id: id) else { throw ScheduleError.milestoneNotFound }
            try milestone.delete(db)
            try Self.log(db, context, milestone.workspaceId, "milestone", id.description, "milestone.delete")
            return milestone
        }
    }

    // MARK: Logged time

    public func logTime(_ entry: TimeEntry, context: ChangeContext) throws {
        guard entry.minutes > 0 else { throw ScheduleError.invalidMinutes }
        try write("schedule.time.log") { db in
            guard let task = try TaskItem.fetchOne(db, id: entry.taskId) else { throw WorkError.taskNotFound }
            try entry.insert(db)
            try Self.log(db, context, task.workspaceId, "task", task.id.description, "task.time.log")
        }
    }

    public func deleteTimeEntry(_ id: TimeEntry.ID, context: ChangeContext) throws {
        try write("schedule.time.delete") { db in
            guard let entry = try TimeEntry.fetchOne(db, id: id),
                let task = try TaskItem.fetchOne(db, id: entry.taskId)
            else { return }
            try entry.delete(db)
            try Self.log(db, context, task.workspaceId, "task", task.id.description, "task.time.delete")
        }
    }

    public func timeEntries(for taskID: TaskItem.ID) throws -> [TimeEntry] {
        try read { db in
            try TimeEntry.filter(Column("taskId") == taskID).order(Column("day").desc, Column("createdAt").desc)
                .fetchAll(db)
        }
    }

    // MARK: Plan versions

    /// Writes the new dates of every change in one transaction and records the resulting plan as a version.
    /// Deadlines are not part of a change, so they cannot move here. A task that changed since the
    /// proposal was computed stops the whole application.
    @discardableResult
    public func applyPlan(
        _ changes: [PlanChange], reason: String, expecting versions: [TaskItem.ID: Int], in workspaceID: Workspace.ID,
        context: ChangeContext
    ) throws -> PlanVersion {
        try write("schedule.plan.apply") { db in
            for change in changes {
                guard var task = try TaskItem.fetchOne(db, id: change.taskId) else { throw WorkError.taskNotFound }
                if let expected = versions[task.id], expected != task.version { throw WorkError.versionConflict }
                let old = task
                task.plannedDate = change.after.start
                task.plannedEndDate = change.after.end
                task.version += 1
                task.updatedAt = context.now
                try task.update(db)
                let diff = try Self.json(task.changes(from: old))
                try Self.log(db, context, workspaceID, "task", task.id.description, "task.replan", diff: diff)
            }
            return try Self.recordPlan(db, reason: reason, isBaseline: false, in: workspaceID, context: context)
        }
    }

    /// Records the plan as it is now. With `isBaseline`, it becomes the version the timeline compares against.
    @discardableResult
    public func recordPlanVersion(
        reason: String, isBaseline: Bool, in workspaceID: Workspace.ID, context: ChangeContext
    ) throws -> PlanVersion {
        try write("schedule.plan.record") { db in
            try Self.recordPlan(db, reason: reason, isBaseline: isBaseline, in: workspaceID, context: context)
        }
    }

    public func clearBaseline(in workspaceID: Workspace.ID) throws {
        try write("schedule.plan.clearBaseline") { db in
            try db.execute(sql: "UPDATE planVersion SET isBaseline = 0 WHERE workspaceId = ?", arguments: [workspaceID])
        }
    }

    public func planVersions(for workspaceID: Workspace.ID) throws -> [PlanVersion] {
        try read { db in
            try PlanVersion.filter(Column("workspaceId") == workspaceID).order(Column("number").desc).fetchAll(db)
        }
    }

    static func recordPlan(
        _ db: Database, reason: String, isBaseline: Bool, in workspaceID: Workspace.ID, context: ChangeContext
    ) throws -> PlanVersion {
        let planned = try TaskItem.filter(Column("workspaceId") == workspaceID && Column("plannedDate") != nil)
            .order(Column("number")).fetchAll(db)
        let last = try Int.fetchOne(
            db, sql: "SELECT MAX(number) FROM planVersion WHERE workspaceId = ?", arguments: [workspaceID])
        if isBaseline {
            try db.execute(sql: "UPDATE planVersion SET isBaseline = 0 WHERE workspaceId = ?", arguments: [workspaceID])
        }
        let version = PlanVersion(
            workspaceId: workspaceID, number: (last ?? 0) + 1, reason: reason, isBaseline: isBaseline,
            entries: planned.map(PlanVersion.Entry.init(task:)), createdAt: context.now)
        try version.insert(db)
        try Self.log(db, context, workspaceID, "planVersion", version.id.description, "plan.version")
        return version
    }
}
