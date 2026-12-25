import Foundation
import ShizumiLocalization

/// Where an audited change came from, for the filters of the activity timeline.
public enum TimelineCategory: String, Codable, Sendable, CaseIterable {
    case manual, assistant, automation, github, risk, integration, finance, worklog, publication
}

/// How an action log entry is classified. The same rules run in Swift and, through `sqlCase`, in SQL,
/// so filtering in the database and labelling on screen never disagree.
public enum TimelineRules {
    public enum Matcher: Sendable {
        case actionPrefix(String)
        case entityType(String)
        case actor(ActionLogEntry.Actor)
        case source(String)
    }

    /// First match wins; anything unmatched is manual.
    public static let rules: [(TimelineCategory, Matcher)] =
        [
            (.github, .actionPrefix("github.")), (.github, .source("github")),
            (.assistant, .actor(.agent)), (.assistant, .entityType("proposal")), (.assistant, .entityType("assistant")),
            (.assistant, .actionPrefix("proposal.")), (.assistant, .actionPrefix("assistant.")),
            (.assistant, .actionPrefix("memory.")),
            (.automation, .actor(.automation)),
            (.finance, .actionPrefix("finance.")),
        ]
        + [
            "payment", "receivable", "financialAgreement", "recurrenceRule", "netWorthSnapshot", "netWorthItem",
            "financialSource", "revenueCategory",
        ].map { (TimelineCategory.finance, Matcher.entityType($0)) }
        + [
            (.risk, .actionPrefix("risk.")),
            (.worklog, .entityType("workActivity")), (.worklog, .actionPrefix("activity.")),
            (.publication, .actionPrefix("report.")), (.publication, .actionPrefix("portal.")),
            (.publication, .actionPrefix("membership.")), (.publication, .actionPrefix("client.publish")),
            (.integration, .actionPrefix("calendar.")), (.integration, .actionPrefix("radar.")),
        ]

    public static func category(of entry: ActionLogEntry) -> TimelineCategory {
        for (category, matcher) in rules {
            let matches =
                switch matcher {
                case .actionPrefix(let prefix): entry.action.hasPrefix(prefix)
                case .entityType(let type): entry.entityType == type
                case .actor(let actor): entry.actor == actor
                case .source(let source): entry.source == source
                }
            if matches { return category }
        }
        return .manual
    }

    /// A SQL expression over the `actionLog` columns that gives the category's raw value.
    /// The values come from the rules above, never from input, and are quoted for SQL.
    public static var sqlCase: String {
        func quoted(_ text: String) -> String { "'\(text.replacingOccurrences(of: "'", with: "''"))'" }
        let whens = rules.map { category, matcher in
            let test =
                switch matcher {
                case .actionPrefix(let prefix): "substr(actionLog.action, 1, \(prefix.count)) = \(quoted(prefix))"
                case .entityType(let type): "actionLog.entityType = \(quoted(type))"
                case .actor(let actor): "actionLog.actor = \(quoted(actor.rawValue))"
                case .source(let source): "actionLog.source = \(quoted(source))"
                }
            return "WHEN \(test) THEN \(quoted(category.rawValue))"
        }
        return "CASE \(whens.joined(separator: " ")) ELSE \(quoted(TimelineCategory.manual.rawValue)) END"
    }
}

/// What the timeline asks for. Paging is by count: "show more" asks for a larger `limit`.
public struct TimelineQuery: Equatable, Sendable {
    public var workspaceID: Workspace.ID
    /// Matches the action, the source, the reason, the changed fields and the name of the task or project.
    public var text = ""
    /// Empty means every category.
    public var categories: Set<TimelineCategory> = []
    /// Financial entries are only listed while Finance is on ("quando autorizado").
    public var includesFinance = true
    public var limit = 100

    public init(workspaceID: Workspace.ID) {
        self.workspaceID = workspaceID
    }
}

/// One line of the timeline: the audited change, where it came from and what it was about.
public struct TimelineEntry: Identifiable, Equatable, Sendable {
    public var entry: ActionLogEntry
    public var category: TimelineCategory
    /// "#12 Title" for a task, the name for a project. Nil when the record is gone or has no name.
    public var subject: String?

    public init(entry: ActionLogEntry, category: TimelineCategory, subject: String? = nil) {
        self.entry = entry
        self.category = category
        self.subject = subject
    }

    public var id: ActionLogEntry.ID { entry.id }
}

extension AgentProposal {
    /// Whether it may be applied together with others without looking at it alone: pending, with no warning
    /// from the executor, and not a change that closes a task or moves dates of a plan ("em lote quando
    /// seguro"). Rejecting changes nothing, so any pending proposal can be rejected in a batch.
    public var isBatchSafe: Bool {
        guard status == .pending, warnings.isEmpty else { return false }
        switch payload {
        case .statusChange(let change): return change.status == .active || change.status == .notStarted
        case .plan, .replan: return false
        // Money is always looked at alone: a payment or an agreement change is never batch-safe.
        case .payment, .agreementChange: return false
        case .task, .tags, .risk, .triage, .memory: return true
        }
    }
}
