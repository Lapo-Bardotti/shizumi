import Foundation
import ShizumiLocalization

/// An entry of the risk register. A risk is uncertain; an issue already happened;
/// an opportunity is an uncertain condition with a positive effect, kept apart from the threats.
public struct RiskItem: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<RiskItem>

    public enum Kind: String, Codable, Sendable, CaseIterable {
        case risk, opportunity, issue
    }

    public enum Response: String, Codable, Sendable, CaseIterable {
        case mitigate, avoid, transfer, accept
    }

    public enum Status: String, Codable, Sendable, CaseIterable {
        case open, closed
    }

    public var id: ID
    public var projectId: Project.ID
    public var kind: Kind
    public var title: String
    public var cause: String
    public var event: String
    public var consequence: String
    public var category: String
    /// 1 to 5, or nil when not assessed. Ordinal: good for sorting, not for arithmetic on outcomes.
    public var probability: Int?
    public var impact: Int?
    /// When the condition stops mattering or is expected to resolve.
    public var horizon: Day?
    public var response: Response?
    public var responsePlan: String
    public var contingency: String
    public var owner: String
    /// What would show that the risk is about to happen.
    public var trigger: String
    public var reviewAt: Day?
    public var evidence: String
    /// What is expected to remain after the response.
    public var residualProbability: Int?
    public var residualImpact: Int?
    public var status: Status
    public var version: Int
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: ID = ID(), projectId: Project.ID, kind: Kind = .risk, title: String, cause: String = "",
        event: String = "", consequence: String = "", category: String = "", probability: Int? = nil,
        impact: Int? = nil, horizon: Day? = nil, response: Response? = nil, responsePlan: String = "",
        contingency: String = "", owner: String = "", trigger: String = "", reviewAt: Day? = nil,
        evidence: String = "", residualProbability: Int? = nil, residualImpact: Int? = nil, status: Status = .open,
        version: Int = 1, createdAt: Date, updatedAt: Date? = nil
    ) {
        self.id = id
        self.projectId = projectId
        self.kind = kind
        self.title = title
        self.cause = cause
        self.event = event
        self.consequence = consequence
        self.category = category
        self.probability = probability
        self.impact = impact
        self.horizon = horizon
        self.response = response
        self.responsePlan = responsePlan
        self.contingency = contingency
        self.owner = owner
        self.trigger = trigger
        self.reviewAt = reviewAt
        self.evidence = evidence
        self.residualProbability = residualProbability
        self.residualImpact = residualImpact
        self.status = status
        self.version = version
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    /// Probability times impact, for triage only. Nil while either is unknown, and always nil for an
    /// issue: something that happened has no probability.
    public var score: Int? {
        guard kind != .issue, let probability, let impact else { return nil }
        return probability * impact
    }

    public var level: RiskLevel? { score.map(RiskLevel.init(score:)) }

    public var residualScore: Int? {
        guard kind != .issue, let residualProbability, let residualImpact else { return nil }
        return residualProbability * residualImpact
    }

    /// The highest impact deserves a review whatever the score says.
    public var needsReviewForImpact: Bool { status == .open && impact == RiskScale.range.upperBound }

    public var hasValidAssessment: Bool {
        [probability, impact, residualProbability, residualImpact].allSatisfy { value in
            value.map(RiskScale.range.contains) ?? true
        }
    }
}

/// Bands of the initial matrix. Not mandated by any standard.
public enum RiskLevel: Int, Comparable, Sendable, CaseIterable {
    case low, moderate, high, critical

    public init(score: Int) {
        switch score {
        case ..<5: self = .low
        case 5..<10: self = .moderate
        case 10..<16: self = .high
        default: self = .critical
        }
    }

    public static func < (lhs: RiskLevel, rhs: RiskLevel) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// What each step of the two scales means in words, editable per project.
public struct RiskScale: Equatable, Codable, Sendable {
    public static let range = 1...5

    /// Five definitions each, from 1 to 5.
    public var probability: [String]
    public var impact: [String]

    public init(probability: [String], impact: [String]) {
        // Always five entries, so a step never lacks a definition.
        self.probability = Self.fit(probability, to: Self.standard.probability)
        self.impact = Self.fit(impact, to: Self.standard.impact)
    }

    public static let standard = RiskScale(
        uncheckedProbability: [L("Rara"), L("Improvável"), L("Possível"), L("Provável"), L("Quase certa")],
        impact: [L("Mínimo"), L("Baixo"), L("Moderado"), L("Alto"), L("Severo")])

    private init(uncheckedProbability: [String], impact: [String]) {
        probability = uncheckedProbability
        self.impact = impact
    }

    private static func fit(_ labels: [String], to fallback: [String]) -> [String] {
        fallback.indices.map { index in
            let label = index < labels.count ? labels[index].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            return label.isEmpty ? fallback[index] : label
        }
    }
}

public enum RiskRules {
    /// Open entries first, then the ones the person should look at first: highest score, with entries
    /// of maximum impact ahead of their band, and what was never assessed last but still listed.
    public static func ordered(_ risks: [RiskItem]) -> [RiskItem] {
        func key(_ risk: RiskItem) -> (Int, Int, Int, String) {
            (
                risk.status == .open ? 0 : 1, risk.needsReviewForImpact ? 0 : 1, -(risk.score ?? -1),
                risk.title.lowercased()
            )
        }
        return risks.sorted { key($0) < key($1) }
    }

    /// The open, assessed risks by cell of the matrix: `cells[probability - 1][impact - 1]`.
    /// Issues and opportunities are not threats to plot, and unassessed risks have no cell.
    public static func matrix(_ risks: [RiskItem]) -> [[[RiskItem.ID]]] {
        let side = RiskScale.range.count
        var cells = Array(repeating: Array(repeating: [RiskItem.ID](), count: side), count: side)
        for risk in ordered(risks) where risk.kind == .risk && risk.status == .open {
            guard let probability = risk.probability, let impact = risk.impact, risk.hasValidAssessment else {
                continue
            }
            cells[probability - 1][impact - 1].append(risk.id)
        }
        return cells
    }
}
