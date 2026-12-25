import Foundation
import ShizumiLocalization

/// Stable meaning of a column, used by metrics and automation. Renaming a column never changes it.
public enum SemanticStatus: String, Codable, Sendable, CaseIterable {
    case notStarted, active, finished, canceled
}

/// The groups shown by the Activities indicators and by the global board.
public enum SummaryBucket: String, Codable, Sendable, CaseIterable {
    case pending, inProgress, inReview, done, canceled
}

/// A versioned set of columns. A project uses the workspace default until it gets its own copy.
public struct Workflow: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<Workflow>

    public var id: ID
    public var workspaceId: Workspace.ID
    public var name: String
    /// The workflow every task without a project lives in, and the starting point of new projects.
    public var isDefault: Bool
    /// Grows on every change to its columns, so metrics can tell which definition a task moved through.
    public var version: Int
    public var createdAt: Date

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, name: String, isDefault: Bool = false, version: Int = 1,
        createdAt: Date
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.name = name
        self.isDefault = isDefault
        self.version = version
        self.createdAt = createdAt
    }
}

public struct WorkflowColumn: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<WorkflowColumn>

    public var id: ID
    public var workflowId: Workflow.ID
    public var name: String
    public var position: Int
    public var semanticStatus: SemanticStatus
    /// Marks "in review". Only meaningful for an `active` column.
    public var isReviewStage: Bool
    /// Nil means no limit. The limit warns, it does not forbid.
    public var wipLimit: Int?
    public var tint: ColumnTint?
    public var systemImage: String?
    /// What a card should have to come in, and to leave. Like the WIP limit, they warn and never forbid.
    public var entryRules: [ColumnRequirement]
    public var exitRules: [ColumnRequirement]

    public init(
        id: ID = ID(), workflowId: Workflow.ID, name: String, position: Int, semanticStatus: SemanticStatus,
        isReviewStage: Bool = false, wipLimit: Int? = nil, tint: ColumnTint? = nil, systemImage: String? = nil,
        entryRules: [ColumnRequirement] = [], exitRules: [ColumnRequirement] = []
    ) {
        self.id = id
        self.workflowId = workflowId
        self.name = name
        self.position = position
        self.semanticStatus = semanticStatus
        self.isReviewStage = isReviewStage && semanticStatus == .active
        self.wipLimit = wipLimit
        self.tint = tint
        self.systemImage = systemImage
        self.entryRules = entryRules
        self.exitRules = exitRules
    }

    public var bucket: SummaryBucket {
        switch semanticStatus {
        case .notStarted: .pending
        case .active: isReviewStage ? .inReview : .inProgress
        case .finished: .done
        case .canceled: .canceled
        }
    }
}

/// A condition a card can be asked to meet when it enters or leaves a column.
public enum ColumnRequirement: String, Codable, Sendable, CaseIterable {
    /// Has an effort estimate.
    case estimate
    /// Not blocked, and nothing it depends on is still open.
    case unblocked
    case checklistDone
    case criteriaMet
    /// Evidence is verifiable or accepted.
    case evidence

    /// - Parameters: counts of the task's open parts, as `BoardRules.warnings` receives them.
    public func isMet(by task: TaskItem, unmetCriteria: Int, openPredecessors: Int, openChecklist: Int) -> Bool {
        switch self {
        case .estimate: task.estimateMinutes != nil
        case .unblocked: !task.isBlocked && openPredecessors == 0
        case .checklistDone: openChecklist == 0
        case .criteriaMet: unmetCriteria == 0
        case .evidence: task.evidenceState == .verifiable || task.evidenceState == .accepted
        }
    }
}

/// A named colour for a column. The design layer decides the actual colour in light and dark.
public enum ColumnTint: String, Codable, Sendable, CaseIterable {
    case gray, blue, teal, green, yellow, orange, red, purple
}

public enum WorkflowError: Error, Equatable, Sendable {
    case emptyName
    /// A workflow needs somewhere to start and somewhere to finish.
    case missingStatus(SemanticStatus)
    case cannotDeleteLastColumn
    /// Cards of a deleted column must go to another column of the same workflow.
    case invalidMigrationTarget
}

extension Workflow {
    /// Backlog → Ready → In progress → Review → Done, with a WIP of 2 for one person.
    public static func standardColumns(for workflowID: Workflow.ID) -> [WorkflowColumn] {
        let definitions: [(String, SemanticStatus, Bool, Int?)] = [
            (L("Backlog"), .notStarted, false, nil),
            (L("Pronto"), .notStarted, false, nil),
            (L("Em andamento"), .active, false, 2),
            (L("Revisão"), .active, true, nil),
            (L("Concluído"), .finished, false, nil),
        ]
        return definitions.enumerated().map { position, definition in
            WorkflowColumn(
                workflowId: workflowID, name: definition.0, position: position, semanticStatus: definition.1,
                isReviewStage: definition.2, wipLimit: definition.3
            )
        }
    }

    /// Checks the column set a workflow would have after an edit.
    public static func validate(_ columns: [WorkflowColumn]) throws(WorkflowError) {
        guard !columns.isEmpty else { throw .cannotDeleteLastColumn }
        if columns.contains(where: { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            throw .emptyName
        }
        for required in [SemanticStatus.notStarted, .finished]
        where !columns.contains(where: { $0.semanticStatus == required }) {
            throw .missingStatus(required)
        }
    }
}
