import Foundation
import GRDB
import ShizumiCore
import ShizumiLocalization

/// Persistence for the Projects destination: portfolio data, deliverables, the risk register and notes.
/// Changes to what belongs to a project are logged on the project, so its history reads in one place.
extension AppDatabase {
    // MARK: Read

    public func projects(for workspaceID: Workspace.ID) throws -> ProjectsSnapshot {
        try read { db in try Self.projects(db, workspaceID) }
    }

    @MainActor
    public func observeProjects(
        for workspaceID: Workspace.ID, onError: @escaping @MainActor (any Error) -> Void,
        onChange: @escaping @MainActor (ProjectsSnapshot) -> Void
    ) -> ObservationToken {
        let observation = ValueObservation.tracking { db in try Self.projects(db, workspaceID) }.removeDuplicates()
        return ObservationToken(
            observation.start(in: writer, scheduling: .immediate, onError: onError, onChange: onChange))
    }

    static func projects(_ db: Database, _ workspaceID: Workspace.ID) throws -> ProjectsSnapshot {
        let workspace = Column("workspaceId") == workspaceID
        func owned<Record: FetchableRecord>(_ table: String, order: String) throws -> [Record] {
            try Record.fetchAll(
                db,
                sql: """
                    SELECT x.* FROM \(table) x JOIN project p ON p.id = x.projectId
                    WHERE p.workspaceId = ? ORDER BY \(order)
                    """, arguments: [workspaceID])
        }
        var snapshot = ProjectsSnapshot()
        snapshot.projects = try Project.filter(workspace)
            .order(Column("name").collating(.localizedCaseInsensitiveCompare)).fetchAll(db)
        snapshot.workflows = try Workflow.filter(workspace).order(Column("createdAt")).fetchAll(db)
        snapshot.deliverables = try owned("deliverable", order: "x.position, x.createdAt")
        snapshot.milestones = try Milestone.filter(workspace).order(Column("day")).fetchAll(db)
        snapshot.risks = try owned("risk", order: "x.createdAt")
        snapshot.notes = try owned("projectNote", order: "x.title COLLATE NOCASE")
        snapshot.files = try owned("projectFile", order: "x.name COLLATE NOCASE")
        snapshot.links = try owned("projectLink", order: "x.addedAt, x.id")
        snapshot.folderLinks = try owned("projectFolderLink", order: "x.name COLLATE NOCASE")
        snapshot.tasks = try ScheduledTask.fetchAll(
            db,
            sql: """
                SELECT t.*, c.semanticStatus FROM task t JOIN workflowColumn c ON c.id = t.columnId
                WHERE t.workspaceId = ? AND t.projectId IS NOT NULL ORDER BY t.number
                """, arguments: [workspaceID])
        snapshot.dependencies = try TaskDependency.fetchAll(
            db,
            sql: """
                SELECT d.* FROM taskDependency d JOIN task t ON t.id = d.successorId WHERE t.workspaceId = ?
                """, arguments: [workspaceID])
        snapshot.blocks = try TimeBlock.filter(workspace).fetchAll(db)
        snapshot.scopeLog = try ActionLogEntry.fetchAll(
            db,
            sql: """
                SELECT * FROM actionLog
                WHERE workspaceId = ? AND entityType = 'project' AND action = 'project.update' AND diff LIKE '%"scope%'
                ORDER BY occurredAt, rowid
                """, arguments: [workspaceID])
        let stored = try String.fetchOne(
            db, sql: "SELECT value FROM setting WHERE workspaceId = ? AND key = ?",
            arguments: [workspaceID, availabilityKey])
        snapshot.availability =
            stored.flatMap { try? JSONDecoder().decode(Availability.self, from: Data($0.utf8)) } ?? Availability()
        return snapshot
    }

    /// The latest changes to the project and to what belongs to it, and the latest moves of its tasks.
    public func projectTimeline(_ projectID: Project.ID, limit: Int = 50) throws -> [ProjectEvent] {
        try read { db in
            let log =
                try ActionLogEntry
                .filter(Column("entityType") == "project" && Column("entityId") == projectID.description)
                .order(Column("occurredAt").desc, Column.rowID.desc).limit(limit).fetchAll(db)
            let moves = try Row.fetchAll(
                db,
                sql: """
                    SELECT c.*, t.number AS taskNumber, t.title AS taskTitle FROM taskStatusChange c
                    JOIN task t ON t.id = c.taskId WHERE t.projectId = ?
                    ORDER BY c.occurredAt DESC, c.rowid DESC LIMIT ?
                    """, arguments: [projectID, limit])
            let events =
                log.map(ProjectEvent.log)
                + (try moves.map { row in
                    ProjectEvent.status(
                        try TaskStatusChange(row: row), taskNumber: row["taskNumber"], taskTitle: row["taskTitle"])
                })
            return Array(events.sorted { ($1.occurredAt, $1.id) < ($0.occurredAt, $0.id) }.prefix(limit))
        }
    }

    /// Everything of one project that an export reads.
    public func exportInput(for projectID: Project.ID) throws -> ProjectExportInput {
        try read { db in
            guard let project = try Project.fetchOne(db, id: projectID) else { throw WorkError.projectNotFound }
            let owned = Column("projectId") == projectID
            let tasks = try ScheduledTask.fetchAll(
                db,
                sql: """
                    SELECT t.*, c.semanticStatus FROM task t JOIN workflowColumn c ON c.id = t.columnId
                    WHERE t.projectId = ? ORDER BY t.number
                    """, arguments: [projectID])
            let columns = try Row.fetchAll(
                db, sql: "SELECT id, name FROM workflowColumn WHERE workflowId = ?", arguments: [project.workflowId])
            return ProjectExportInput(
                project: project,
                deliverables: try Deliverable.filter(owned).order(Column("position"), Column("createdAt")).fetchAll(db),
                milestones: try Milestone.filter(owned).order(Column("day")).fetchAll(db), tasks: tasks,
                columnNames: Dictionary(uniqueKeysWithValues: columns.map { ($0["id"], $0["name"]) }),
                dependencies: try TaskDependency.fetchAll(
                    db,
                    sql: """
                        SELECT d.* FROM taskDependency d JOIN task t ON t.id = d.successorId WHERE t.projectId = ?
                        """, arguments: [projectID]),
                risks: try RiskItem.filter(owned).order(Column("createdAt")).fetchAll(db),
                notes: try ProjectNote.filter(owned).order(Column("title")).fetchAll(db),
                files: try ProjectFile.filter(owned).order(Column("name")).fetchAll(db),
                links: try ProjectLink.filter(owned).order(Column("addedAt")).fetchAll(db))
        }
    }

    // MARK: Projects

    /// Creates the project and what its template proposes. Everything proposed can be edited or removed.
    public func createProject(_ draft: ProjectDraft, in workspaceID: Workspace.ID, context: ChangeContext) throws
        -> Project
    {
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw WorkError.emptyTitle }
        return try write("project.create") { db in
            let workflow = try Self.defaultWorkflow(db, workspaceID: workspaceID, now: context.now)
            let project = Project(
                workspaceId: workspaceID, name: name, objective: Self.filled(draft.objective),
                targetDate: draft.targetDate, status: draft.status, workflowId: workflow.id, createdAt: context.now)
            try project.insert(db)
            for (position, title) in draft.template.deliverableTitles.enumerated() {
                try Deliverable(projectId: project.id, title: title, position: position, createdAt: context.now)
                    .insert(db)
            }
            if let outline = draft.template.noteOutline {
                let note = ProjectNote(
                    projectId: project.id, title: L("Visão do projeto"), body: outline, createdAt: context.now)
                try note.insert(db)
                try Self.index(db, note: note)
            }
            let diff = try Self.json(["template": [nil, draft.template.rawValue]])
            try Self.log(db, context, workspaceID, "project", project.id.description, "project.create", diff: diff)
            return project
        }
    }

    /// Edits the fields of a project. Identity and workflow are owned by the store.
    @discardableResult
    public func updateProject(
        _ id: Project.ID, expectedVersion: Int? = nil, context: ChangeContext,
        _ mutate: @Sendable (inout Project) -> Void
    ) throws -> Project {
        try write("project.update") { db in
            try Self.updateProject(db, id, expectedVersion: expectedVersion, context: context, mutate)
        }
    }

    static func updateProject(
        _ db: Database, _ id: Project.ID, expectedVersion: Int? = nil, context: ChangeContext,
        _ mutate: (inout Project) -> Void
    ) throws -> Project {
        guard let old = try Project.fetchOne(db, id: id) else { throw WorkError.projectNotFound }
        if let expectedVersion, old.version != expectedVersion { throw WorkError.versionConflict }
        var new = old
        mutate(&new)
        new.id = old.id
        new.workspaceId = old.workspaceId
        new.workflowId = old.workflowId
        new.createdAt = old.createdAt
        new.name = new.name.trimmingCharacters(in: .whitespacesAndNewlines)
        new.objective = Self.filled(new.objective)
        new.details = Self.filled(new.details)
        new.scopeIncluded = Self.filled(new.scopeIncluded)
        new.scopeExcluded = Self.filled(new.scopeExcluded)
        new.successCriterion = Self.filled(new.successCriterion)
        new.tags = Self.normalized(new.tags)
        new.weeklyCapacityMinutes = new.weeklyCapacityMinutes.flatMap { $0 > 0 ? $0 : nil }
        guard !new.name.isEmpty else { throw WorkError.emptyTitle }
        guard new != old else { return old }
        new.version = old.version + 1
        new.updatedAt = context.now
        try new.update(db)
        let diff = try Self.json(new.changes(from: old))
        try Self.log(db, context, old.workspaceId, "project", id.description, "project.update", diff: diff)
        return new
    }

    // MARK: Deliverables

    /// Creates the deliverable or replaces the stored one with the same id.
    @discardableResult
    public func saveDeliverable(_ deliverable: Deliverable, context: ChangeContext) throws -> Deliverable {
        var deliverable = deliverable
        deliverable.title = deliverable.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !deliverable.title.isEmpty else { throw WorkError.emptyTitle }
        return try write("project.deliverable.save") { [deliverable] db in
            var deliverable = deliverable
            let project = try Self.project(db, deliverable.projectId)
            let old = try Deliverable.fetchOne(db, id: deliverable.id)
            // Acceptance is dated by the store, once, when the state becomes accepted.
            if deliverable.state == .accepted {
                deliverable.acceptedAt = old?.state == .accepted ? old?.acceptedAt : context.now
            } else {
                deliverable.acceptedAt = nil
            }
            if old == nil {
                let last = try Int.fetchOne(
                    db, sql: "SELECT MAX(position) FROM deliverable WHERE projectId = ?",
                    arguments: [deliverable.projectId])
                deliverable.position = (last ?? -1) + 1
            }
            deliverable.createdAt = old?.createdAt ?? deliverable.createdAt
            deliverable.version = old?.version ?? 0
            guard deliverable != old else { return deliverable }
            deliverable.version += 1
            try deliverable.save(db)
            let action =
                old == nil
                ? "deliverable.create"
                : old?.state != deliverable.state ? "deliverable.\(deliverable.state)" : "deliverable.update"
            try Self.logOwned(db, context, project, action, deliverable.id.description, deliverable.title)
            return deliverable
        }
    }

    /// Returns what was removed, so the caller can offer to put it back. Its tasks stay in the project.
    @discardableResult
    public func deleteDeliverable(_ id: Deliverable.ID, context: ChangeContext) throws -> Deliverable {
        try write("project.deliverable.delete") { db in
            guard let deliverable = try Deliverable.fetchOne(db, id: id) else { throw ProjectError.deliverableNotFound }
            let project = try Self.project(db, deliverable.projectId)
            try deliverable.delete(db)
            try Self.logOwned(db, context, project, "deliverable.delete", id.description, deliverable.title)
            return deliverable
        }
    }

    // MARK: Risks

    @discardableResult
    public func saveRisk(_ risk: RiskItem, context: ChangeContext) throws -> RiskItem {
        var risk = risk
        risk.title = risk.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !risk.title.isEmpty else { throw WorkError.emptyTitle }
        guard risk.hasValidAssessment else { throw ProjectError.invalidAssessment }
        // Something that already happened has no probability.
        if risk.kind == .issue {
            risk.probability = nil
            risk.residualProbability = nil
        }
        return try write("project.risk.save") { [risk] db in
            var risk = risk
            let project = try Self.project(db, risk.projectId)
            let old = try RiskItem.fetchOne(db, id: risk.id)
            risk.createdAt = old?.createdAt ?? risk.createdAt
            risk.updatedAt = old?.updatedAt ?? risk.createdAt
            risk.version = old?.version ?? 0
            guard risk != old else { return risk }
            risk.version += 1
            risk.updatedAt = context.now
            try risk.save(db)
            try Self.logOwned(
                db, context, project, old == nil ? "risk.create" : "risk.update", risk.id.description, risk.title)
            return risk
        }
    }

    @discardableResult
    public func deleteRisk(_ id: RiskItem.ID, context: ChangeContext) throws -> RiskItem {
        try write("project.risk.delete") { db in
            guard let risk = try RiskItem.fetchOne(db, id: id) else { throw ProjectError.riskNotFound }
            let project = try Self.project(db, risk.projectId)
            try risk.delete(db)
            try Self.logOwned(db, context, project, "risk.delete", id.description, risk.title)
            return risk
        }
    }

    /// The words behind each step of the scales, for one project. The standard ones until edited.
    public func riskScale(for projectID: Project.ID, in workspaceID: Workspace.ID) throws -> RiskScale {
        try setting(Self.riskScaleKey(projectID), for: workspaceID) ?? .standard
    }

    public func saveRiskScale(_ scale: RiskScale, for projectID: Project.ID, in workspaceID: Workspace.ID) throws {
        try saveSetting(scale, key: Self.riskScaleKey(projectID), for: workspaceID)
    }

    static func riskScaleKey(_ projectID: Project.ID) -> String { "risk.scale.\(projectID)" }

    // MARK: Notes

    /// Saves the note and reads it again into the search index, in the same transaction.
    @discardableResult
    public func saveNote(_ note: ProjectNote, context: ChangeContext) throws -> ProjectNote {
        var note = note
        note.title = note.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.title.isEmpty else { throw WorkError.emptyTitle }
        return try write("project.note.save") { [note] db in
            var note = note
            let project = try Self.project(db, note.projectId)
            let old = try ProjectNote.fetchOne(db, id: note.id)
            note.createdAt = old?.createdAt ?? note.createdAt
            note.updatedAt = old?.updatedAt ?? note.createdAt
            note.version = old?.version ?? 0
            guard note != old else { return note }
            note.version += 1
            note.updatedAt = context.now
            try note.save(db)
            try Self.index(db, note: note)
            try Self.logOwned(
                db, context, project, old == nil ? "note.create" : "note.update", note.id.description, note.title)
            return note
        }
    }

    @discardableResult
    public func deleteNote(_ id: ProjectNote.ID, context: ChangeContext) throws -> ProjectNote {
        try write("project.note.delete") { db in
            guard let note = try ProjectNote.fetchOne(db, id: id) else { throw ProjectError.noteNotFound }
            let project = try Self.project(db, note.projectId)
            // Derived text goes with its source.
            try db.execute(sql: "DELETE FROM documentChunk WHERE noteId = ?", arguments: [id])
            try note.delete(db)
            try Self.logOwned(db, context, project, "note.delete", id.description, note.title)
            return note
        }
    }

    // MARK: Shared

    static func project(_ db: Database, _ id: Project.ID) throws -> Project {
        guard let project = try Project.fetchOne(db, id: id) else { throw WorkError.projectNotFound }
        return project
    }

    /// Logs a change to something a project owns on the project itself, naming the item.
    static func logOwned(
        _ db: Database, _ context: ChangeContext, _ project: Project, _ action: String, _ itemID: String,
        _ title: String
    ) throws {
        let diff = try json(["item": [itemID], "title": [title]])
        try log(db, context, project.workspaceId, "project", project.id.description, action, diff: diff)
    }

    /// Nil for text that is empty once trimmed: an optional field is either filled or absent.
    static func filled(_ text: String?) -> String? {
        text.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
    }
}
