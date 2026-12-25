import Foundation

/// A body of work with a goal. Fields beyond the name are optional and never invented.
public struct Project: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<Project>

    public enum Status: String, Codable, Sendable, CaseIterable {
        case idea, active, paused, done, archived
    }

    public var id: ID
    public var workspaceId: Workspace.ID
    public var name: String
    public var objective: String?
    public var details: String?
    public var scopeIncluded: String?
    public var scopeExcluded: String?
    public var successCriterion: String?
    public var targetDate: Day?
    public var status: Status
    public var tags: [String]
    public var weeklyCapacityMinutes: Int?
    public var workflowId: Workflow.ID
    public var version: Int
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, name: String, objective: String? = nil, details: String? = nil,
        scopeIncluded: String? = nil, scopeExcluded: String? = nil, successCriterion: String? = nil,
        targetDate: Day? = nil, status: Status = .active, tags: [String] = [], weeklyCapacityMinutes: Int? = nil,
        workflowId: Workflow.ID, version: Int = 1, createdAt: Date, updatedAt: Date? = nil
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.name = name
        self.objective = objective
        self.details = details
        self.scopeIncluded = scopeIncluded
        self.scopeExcluded = scopeExcluded
        self.successCriterion = successCriterion
        self.targetDate = targetDate
        self.status = status
        self.tags = tags
        self.weeklyCapacityMinutes = weeklyCapacityMinutes
        self.workflowId = workflowId
        self.version = version
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }
}
