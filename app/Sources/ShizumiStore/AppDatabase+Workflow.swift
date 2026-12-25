import Foundation
import GRDB
import ShizumiCore

// Editing of workflows.

extension AppDatabase {
    /// Gives the project its own copy of the workflow it shares, so editing it affects nobody else.
    /// Returns the workflow unchanged when the project already has its own.
    public func customWorkflow(for projectID: Project.ID, context: ChangeContext) throws -> Workflow {
        try write("workflow.customise") { db in
            guard var project = try Project.fetchOne(db, id: projectID) else { throw WorkError.projectNotFound }
            guard let shared = try Workflow.fetchOne(db, id: project.workflowId) else {
                throw WorkError.columnNotFound
            }
            let users = try Project.filter(Column("workflowId") == shared.id).fetchCount(db)
            if !shared.isDefault, users == 1 { return shared }

            let own = Workflow(workspaceId: project.workspaceId, name: project.name, createdAt: context.now)
            try own.insert(db)
            for column in try Self.columns(db, of: shared.id) {
                var copy = column
                copy.id = WorkflowColumn.ID()
                copy.workflowId = own.id
                try copy.insert(db)
                // Same stage, same order: the cards keep their place and no status changes.
                try db.execute(
                    sql: "UPDATE task SET columnId = ? WHERE columnId = ? AND projectId = ?",
                    arguments: [copy.id, column.id, projectID])
            }
            project.workflowId = own.id
            project.version += 1
            project.updatedAt = context.now
            try project.update(db)
            try Self.log(db, context, project.workspaceId, "workflow", own.id.description, "workflow.customise")
            return own
        }
    }

    /// Replaces the columns of a workflow with the edited set, in the order given.
    /// - Parameter migrating: for every removed column that still holds cards, the column that receives them.
    public func saveColumns(
        _ columns: [WorkflowColumn], of workflowID: Workflow.ID,
        migrating: [WorkflowColumn.ID: WorkflowColumn.ID] = [:], context: ChangeContext
    ) throws {
        try Workflow.validate(columns)
        try write("workflow.save") { db in
            guard var workflow = try Workflow.fetchOne(db, id: workflowID) else { throw WorkError.columnNotFound }
            let existing = try Self.columns(db, of: workflowID)
            let kept = Set(columns.map(\.id))

            for (position, var column) in columns.enumerated() {
                column.workflowId = workflowID
                column.position = position
                column.name = column.name.trimmingCharacters(in: .whitespacesAndNewlines)
                column.isReviewStage = column.isReviewStage && column.semanticStatus == .active
                try column.save(db)
            }

            for removed in existing where !kept.contains(removed.id) {
                let cards = try TaskItem.filter(Column("columnId") == removed.id).order(Column("rank")).fetchAll(db)
                if !cards.isEmpty {
                    guard let targetID = migrating[removed.id], kept.contains(targetID),
                        let target = try WorkflowColumn.fetchOne(db, id: targetID)
                    else { throw WorkflowError.invalidMigrationTarget }
                    var rank = try Self.lastRank(db, in: target.id)
                    for var task in cards {
                        rank += BoardRules.rankStep
                        task.rank = rank
                        task.enter(target, from: removed.semanticStatus, at: context.now)
                        task.version += 1
                        task.updatedAt = context.now
                        try task.update(db)
                        try TaskStatusChange(
                            taskId: task.id, from: removed, to: target, cycle: task.cycle, occurredAt: context.now,
                            actor: context.actor
                        ).insert(db)
                    }
                }
                try removed.delete(db)
            }

            workflow.version += 1
            try workflow.update(db)
            try Self.log(db, context, workflow.workspaceId, "workflow", workflowID.description, "workflow.save")
        }
    }
}
