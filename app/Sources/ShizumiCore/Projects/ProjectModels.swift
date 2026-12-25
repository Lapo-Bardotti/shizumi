import Foundation
import ShizumiLocalization

public enum ProjectError: Error, Equatable, Sendable {
    case deliverableNotFound
    case riskNotFound
    case noteNotFound
    case fileNotFound
    /// Probability and impact are whole numbers from 1 to 5, or unknown.
    case invalidAssessment
    /// The file behind a library entry cannot be read: moved, deleted, or access was revoked.
    case fileUnavailable
    /// Only http and https addresses with a host are kept as links.
    case invalidLink
    case linkNotFound
    case folderNotFound
}

/// Something the project hands over. Progress of a project is counted on these, not on cards.
public struct Deliverable: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<Deliverable>

    /// Accepting is an explicit act of the person. Delivered work that nobody accepted yet does not count.
    public enum State: String, Codable, Sendable, CaseIterable {
        case planned, delivered, accepted
    }

    public var id: ID
    public var projectId: Project.ID
    public var title: String
    public var details: String
    public var state: State
    /// Set by the store when the state becomes `accepted`, cleared when it leaves it.
    public var acceptedAt: Date?
    public var position: Int
    public var version: Int
    public var createdAt: Date

    public init(
        id: ID = ID(), projectId: Project.ID, title: String, details: String = "", state: State = .planned,
        acceptedAt: Date? = nil, position: Int = 0, version: Int = 1, createdAt: Date
    ) {
        self.id = id
        self.projectId = projectId
        self.title = title
        self.details = details
        self.state = state
        self.acceptedAt = acceptedAt
        self.position = position
        self.version = version
        self.createdAt = createdAt
    }
}

/// A Markdown note that belongs to a project.
public struct ProjectNote: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<ProjectNote>

    public var id: ID
    public var projectId: Project.ID
    public var title: String
    public var body: String
    public var version: Int
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: ID = ID(), projectId: Project.ID, title: String, body: String = "", version: Int = 1, createdAt: Date,
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.projectId = projectId
        self.title = title
        self.body = body
        self.version = version
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }
}

/// A starting structure for a new project. It only proposes deliverables and a note outline;
/// everything it creates can be renamed or removed, and no template asks for commits.
public enum ProjectTemplate: String, Codable, Sendable, CaseIterable {
    case blank, software, study, personal, research

    public var deliverableTitles: [String] {
        switch self {
        case .blank, .personal: []
        case .software: [L("Protótipo"), L("Versão inicial"), L("Publicação")]
        case .study: [L("Plano de estudo"), L("Resumo do conteúdo"), L("Revisão final")]
        case .research: [L("Pergunta e método"), L("Coleta"), L("Análise"), L("Relatório")]
        }
    }

    /// Headings that mirror the fields a project has, so the note asks nothing new.
    public var noteOutline: String? {
        self == .blank ? nil : L("# Objetivo\n\n# Escopo incluído\n\n# Escopo excluído\n\n# Critério de sucesso\n")
    }
}

/// What is needed to create a project. Only the name is required.
public struct ProjectDraft: Equatable, Sendable {
    public var name: String
    public var objective: String?
    public var targetDate: Day?
    public var status: Project.Status
    public var template: ProjectTemplate

    public init(
        name: String = "", objective: String? = nil, targetDate: Day? = nil, status: Project.Status = .active,
        template: ProjectTemplate = .blank
    ) {
        self.name = name
        self.objective = objective
        self.targetDate = targetDate
        self.status = status
        self.template = template
    }
}

extension Project {
    /// Field-level difference for the audit log: field name to old and new value as text.
    public func changes(from old: Project) -> [String: [String?]] {
        var result: [String: [String?]] = [:]
        func note<T: Equatable>(_ name: String, _ keyPath: KeyPath<Project, T>, _ text: (T) -> String?) {
            if old[keyPath: keyPath] != self[keyPath: keyPath] {
                result[name] = [text(old[keyPath: keyPath]), text(self[keyPath: keyPath])]
            }
        }
        note("name", \.name) { $0 }
        // Long text is logged as changed, not copied, so the log stays small.
        note("objective", \.objective) { $0 == nil ? nil : "…" }
        note("details", \.details) { $0 == nil ? nil : "…" }
        note("scopeIncluded", \.scopeIncluded) { $0 == nil ? nil : "…" }
        note("scopeExcluded", \.scopeExcluded) { $0 == nil ? nil : "…" }
        note("successCriterion", \.successCriterion) { $0 == nil ? nil : "…" }
        note("targetDate", \.targetDate) { $0?.iso }
        note("status", \.status) { $0.rawValue }
        note("tags", \.tags) { $0.joined(separator: ",") }
        note("weeklyCapacityMinutes", \.weeklyCapacityMinutes) { $0.map(String.init) }
        return result
    }
}
