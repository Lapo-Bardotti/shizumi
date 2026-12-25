import Foundation
import ShizumiLocalization

/// A change of status that evidence suggests for a task. It waits for the person, unless an active
/// rule of an autonomous project may apply it; even then it stays here as the record of what was done
/// and why. Shared in spirit with the assistant's proposals; this one is GitHub's.
public struct StatusProposal: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<StatusProposal>

    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// Not started to in progress.
        case start
        /// To the review stage of the task's workflow.
        case review
        /// Mark as blocked, with the reason.
        case block
        /// To a finished column. Never applied by automation in this release.
        case conclude
        /// Out of finished, back to in progress. Never applied by automation.
        case reopen

        /// Only these may be applied without the person (non-terminal transitions).
        public var isNonTerminal: Bool { self == .start || self == .review || self == .block }
    }

    public enum State: String, Codable, Sendable {
        case pending, applied, rejected, undone
        /// The evidence changed and no longer supports it.
        case superseded
        /// Access to the repository was revoked before it was decided.
        case canceled
    }

    public var id: ID
    public var workspaceId: Workspace.ID
    public var taskId: TaskItem.ID
    public var kind: Kind
    /// One sentence saying what was seen.
    public var reason: String
    /// What still stands between the evidence and the change. Shown as it is; never hidden.
    public var missing: [String]
    public var evidenceIds: [Evidence.ID]
    /// Version of the task the proposal was computed on.
    public var expectedTaskVersion: Int
    /// Automatic conclusion judged it passes every gate: applied in active mode, only marked in shadow mode.
    public var wouldAutoConclude = false
    public var state: State
    /// The same evidence in the same state never proposes twice.
    public var idempotencyKey: String
    /// Set when a rule applied it.
    public var ruleId: AutomationRule.ID?
    public var decidedBy: ActionLogEntry.Actor?
    public var decidedAt: Date?
    /// What undoing puts back.
    public var previousColumnId: WorkflowColumn.ID?
    public var previousBlockedReason: String?
    /// Version the task had right after the change. Undo refuses when it moved on.
    public var appliedTaskVersion: Int?
    public var createdAt: Date
    /// The policy that is responsible for it: the project's as it was when it was proposed, and the
    /// rule that applied it, if one did. Nil for proposals stored before it was recorded.
    public var policy: Policy?
    /// What the person says was true of the task when an automatic-conclusion verdict was made.
    /// Nil until labelled; separate from the decision, which can follow convenience rather than fact.
    public var label: Label?

    public enum Label: String, Codable, Sendable, CaseIterable {
        /// The task was delivered.
        case done
        /// The task was not delivered: concluding it would have been wrong.
        case notDone
    }

    public struct Policy: Equatable, Codable, Sendable {
        public struct Rule: Equatable, Codable, Sendable {
            public var id: AutomationRule.ID
            public var name: String
            public var trigger: AutomationRule.Trigger
            public var version: Int

            public init(_ rule: AutomationRule) {
                id = rule.id
                name = rule.name
                trigger = rule.trigger
                version = rule.version
            }
        }

        public var mode: ProjectGitHubPolicy.Mode
        public var autoConclusion: ProjectGitHubPolicy.AutoConclusion
        public var rule: Rule?

        public init(_ policy: ProjectGitHubPolicy, rule: AutomationRule? = nil) {
            mode = policy.mode
            autoConclusion = policy.autoConclusion
            self.rule = rule.map(Rule.init)
        }
    }

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, taskId: TaskItem.ID, kind: Kind, reason: String,
        missing: [String] = [], evidenceIds: [Evidence.ID], expectedTaskVersion: Int, state: State = .pending,
        idempotencyKey: String, createdAt: Date
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.taskId = taskId
        self.kind = kind
        self.reason = reason
        self.missing = missing
        self.evidenceIds = evidenceIds
        self.expectedTaskVersion = expectedTaskVersion
        self.state = state
        self.idempotencyKey = idempotencyKey
        self.createdAt = createdAt
    }
}

/// A rule the person wrote: when this happens in GitHub, under these filters, make this non-terminal
/// change. No arbitrary code, and no rule concludes or reopens a task.
public struct AutomationRule: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<AutomationRule>

    public enum Trigger: String, Codable, Sendable, CaseIterable {
        case commitReferenced, pullRequestOpened, checkFailed

        /// What a rule on this event may do.
        public var proposalKind: StatusProposal.Kind {
            switch self {
            case .commitReferenced: .start
            case .pullRequestOpened: .review
            case .checkFailed: .block
            }
        }
    }

    public var id: ID
    public var projectId: Project.ID
    public var name: String
    public var trigger: Trigger
    /// Nil accepts any repository bound to the project.
    public var repositoryId: ExternalRepository.ID?
    /// Branch the evidence must be on. Empty accepts any; a trailing `*` matches a prefix.
    public var branchPattern: String
    /// For a pull request: do nothing while a check fails or cannot be read.
    public var requiresHealthyChecks: Bool
    /// States the task must be in: pending, in progress, in review. Empty accepts any ("estado").
    public var taskStates: [SummaryBucket]
    /// Off pauses the rule without losing it.
    public var isEnabled: Bool
    public var version: Int
    public var createdAt: Date

    /// The task states a filter can name: the ones a non-terminal change starts from.
    public static let filterableStates: [SummaryBucket] = [.pending, .inProgress, .inReview]

    public init(
        id: ID = ID(), projectId: Project.ID, name: String = "", trigger: Trigger,
        repositoryId: ExternalRepository.ID? = nil, branchPattern: String = "", requiresHealthyChecks: Bool = false,
        taskStates: [SummaryBucket] = [], isEnabled: Bool = false, version: Int = 1, createdAt: Date
    ) {
        self.id = id
        self.projectId = projectId
        self.name = name
        self.trigger = trigger
        self.repositoryId = repositoryId
        self.branchPattern = branchPattern
        self.requiresHealthyChecks = requiresHealthyChecks
        self.taskStates = taskStates
        self.isEnabled = isEnabled
        self.version = version
        self.createdAt = createdAt
    }

    func matchesBranch(_ branch: String?) -> Bool {
        let pattern = branchPattern.trimmingCharacters(in: .whitespaces)
        guard !pattern.isEmpty else { return true }
        guard let branch else { return false }
        return pattern.hasSuffix("*") ? branch.hasPrefix(pattern.dropLast()) : branch == pattern
    }

    /// Whether the rule covers this draft. The project, the task state and the link were already checked
    /// when the draft was made; this adds the rule's own filters.
    public func covers(_ draft: ProposalDraft) -> Bool {
        guard draft.trigger == trigger, draft.kind == trigger.proposalKind else { return false }
        if let repositoryId, draft.evidence.repositoryId != repositoryId { return false }
        guard matchesBranch(draft.evidence.branch) else { return false }
        if !taskStates.isEmpty {
            guard let state = draft.taskState, taskStates.contains(state) else { return false }
        }
        if requiresHealthyChecks, trigger == .pullRequestOpened {
            return draft.evidence.checkSummary == .passing || draft.evidence.checkSummary == .absent
        }
        return true
    }
}

/// A task with everything the rules need to read about it.
public struct TaskEvidenceContext: Equatable, Sendable {
    public var task: TaskItem
    public var status: SemanticStatus
    public var isInReview: Bool
    public var unmetCriteria: Int
    /// All acceptance criteria, met or not. Without any, nothing proves the delivery.
    public var criteria: Int
    /// The last time the person moved the card. Evidence older than that never moves it again:
    /// a later manual decision wins.
    public var lastManualMoveAt: Date?
    /// When an applied conclusion proposal last finished the task: the task was closed by evidence.
    public var evidenceConclusionAt: Date?
    /// The last edit that changed what the acceptance criteria ask: one added or reworded, or a met one
    /// unmarked. Marking a criterion met is not such a change.
    public var criteriaChangedAt: Date?
    /// Evidence linked to the task, from repositories that are bound to its project and reachable.
    public var evidence: [Evidence]
    /// Target branches by repository, from the binding of the task's project.
    public var targetBranches: [ExternalRepository.ID: [String]]
    public var policy: ProjectGitHubPolicy

    public init(
        task: TaskItem, status: SemanticStatus, isInReview: Bool = false, unmetCriteria: Int = 0, criteria: Int = 0,
        lastManualMoveAt: Date? = nil, evidenceConclusionAt: Date? = nil, criteriaChangedAt: Date? = nil,
        evidence: [Evidence], targetBranches: [ExternalRepository.ID: [String]] = [:],
        policy: ProjectGitHubPolicy = ProjectGitHubPolicy()
    ) {
        self.task = task
        self.status = status
        self.isInReview = isInReview
        self.unmetCriteria = unmetCriteria
        self.criteria = criteria
        self.lastManualMoveAt = lastManualMoveAt
        self.evidenceConclusionAt = evidenceConclusionAt
        self.criteriaChangedAt = criteriaChangedAt
        self.evidence = evidence
        self.targetBranches = targetBranches
        self.policy = policy
    }
}

/// A proposal as the rules compute it, before it is stored.
public struct ProposalDraft: Equatable, Sendable {
    public var taskId: TaskItem.ID
    public var kind: StatusProposal.Kind
    public var reason: String
    public var missing: [String]
    /// The evidence that caused it. The others it rests on are in `supporting`.
    public var evidence: Evidence
    public var supporting: [Evidence.ID]
    /// The event an automation rule can be written for; nil for conclusion and reopening.
    public var trigger: AutomationRule.Trigger?
    /// What else, besides the evidence, the proposal answers to. A new criteria change proposes again.
    public var revision: String?
    /// Where the task stood when it was computed: pending, in progress or in review. Nil once it is closed.
    public var taskState: SummaryBucket?

    public var idempotencyKey: String {
        "\(taskId)|\(kind.rawValue)|\(evidence.kind.rawValue):\(evidence.externalId):\(evidence.state.rawValue)"
            + ":\(evidence.checkSummary?.rawValue ?? "")" + (revision.map { "|\($0)" } ?? "")
    }
}

/// The table of status rules as code. It only proposes; applying is the store's job, with its own gates.
public enum StatusRules {
    public static func proposals(for context: TaskEvidenceContext) -> [ProposalDraft] {
        guard context.policy.mode == .assisted || context.policy.mode == .autonomous else { return [] }
        guard context.status != .canceled else { return [] }
        let task = context.task
        // Evidence the person already answered by moving the card says nothing new.
        let fresh = context.evidence.filter { item in
            context.lastManualMoveAt.map { item.sourceUpdatedAt > $0 } ?? true
        }
        let pulls = fresh.filter { $0.kind == .pullRequest }.sorted { $0.sourceUpdatedAt > $1.sourceUpdatedAt }
        let state: SummaryBucket? =
            switch context.status {
            case .notStarted: .pending
            case .active: context.isInReview ? .inReview : .inProgress
            case .finished, .canceled: nil
            }
        func draft(
            _ kind: StatusProposal.Kind, _ reason: String, _ evidence: Evidence, missing: [String] = [],
            trigger: AutomationRule.Trigger? = nil
        ) -> ProposalDraft {
            ProposalDraft(
                taskId: task.id, kind: kind, reason: reason, missing: missing, evidence: evidence,
                supporting: context.evidence.filter { $0.number == evidence.number && $0.number != nil }.map(\.id),
                trigger: trigger, taskState: state)
        }
        var result: [ProposalDraft] = []

        if context.status == .finished {
            // Reopening is only ever proposed, and the history stays.
            let finishedAt = task.finishedAt ?? .distantPast
            let linkedShas = Set(context.evidence.compactMap(\.sha))
            if let revert = fresh.first(where: {
                $0.kind == .commit && $0.occurredAt > finishedAt
                    && ($0.revertsSha.map { sha in linkedShas.contains { $0.hasPrefix(sha) } } ?? false)
            }) {
                result.append(
                    draft(.reopen, L("O commit {1} reverte uma mudança desta tarefa.", revert.shortSha ?? ""), revert))
            } else if let failing = pulls.first(where: {
                $0.state == .merged && $0.checkSummary == .failing && $0.sourceUpdatedAt > finishedAt
            }) {
                result.append(
                    draft(.reopen, L("Um check falhou no PR #{1} depois da conclusão.", failing.number ?? 0), failing))
            } else if let concluded = context.evidenceConclusionAt,
                // Moved by hand since then, the task is no longer closed by evidence.
                (context.lastManualMoveAt ?? .distantPast) <= concluded,
                let changed = context.criteriaChangedAt, changed > concluded,
                let merged = context.evidence.filter({ $0.kind == .pullRequest && $0.state == .merged })
                    .max(by: { $0.sourceUpdatedAt < $1.sourceUpdatedAt })
            {
                var reopen = draft(
                    .reopen, L("Os critérios de aceite mudaram depois da conclusão pelo PR #{1}.", merged.number ?? 0),
                    merged)
                reopen.revision = "criteria:\(Int(changed.timeIntervalSince1970))"
                result.append(reopen)
            }
            return result
        }

        if let merged = pulls.first(where: { $0.state == .merged }) {
            let missing = conclusionGaps(for: merged, in: context)
            let reason =
                missing.isEmpty
                ? L("O PR #{1} foi integrado e os critérios estão atendidos.", merged.number ?? 0)
                : L("O PR #{1} foi integrado. Um merge sozinho não comprova a entrega.", merged.number ?? 0)
            result.append(draft(.conclude, reason, merged, missing: missing))
        } else if let open = pulls.first(where: { $0.state == .open }), !context.isInReview {
            result.append(
                draft(
                    .review, L("O PR #{1} está aberto para esta tarefa.", open.number ?? 0), open,
                    trigger: .pullRequestOpened))
        } else if context.status == .notStarted,
            let work = fresh.first(where: { $0.kind == .commit && $0.revertsSha == nil })
                ?? pulls.first(where: { $0.state == .draft })
        {
            let reason =
                work.kind == .commit
                ? L("O commit {1} cita esta tarefa.", work.shortSha ?? "")
                : L("O PR #{1} está em rascunho para esta tarefa.", work.number ?? 0)
            result.append(draft(.start, reason, work, trigger: work.kind == .commit ? .commitReferenced : nil))
        }

        if !task.isBlocked,
            let failing = pulls.first(where: {
                ($0.state == .open || $0.state == .draft) && $0.checkSummary == .failing
            })
        {
            result.append(
                draft(.block, L("Um check falhou no PR #{1}.", failing.number ?? 0), failing, trigger: .checkFailed))
        }
        return result
    }

    /// Whether an edit of the acceptance criteria changes what they ask ("critério alterado"): a
    /// criterion added or reworded, or one that was met and no longer is. Removing one, reordering or marking
    /// one met asks nothing new.
    public static func criteriaChanged(from old: [AcceptanceCriterion], to new: [AcceptanceCriterion]) -> Bool {
        func text(_ item: AcceptanceCriterion) -> String { item.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        let before = Dictionary(old.map { (text($0), $0.isMet) }, uniquingKeysWith: { $0 || $1 })
        return new.contains { item in
            guard !text(item).isEmpty else { return false }
            guard let wasMet = before[text(item)] else { return true }
            return wasMet && !item.isMet
        }
    }

    /// The gates that this merge does not meet. Empty means the evidence supports concluding;
    /// the person still decides.
    static func conclusionGaps(for merged: Evidence, in context: TaskEvidenceContext) -> [String] {
        var gaps: [String] = []
        let targets = context.targetBranches[merged.repositoryId] ?? []
        if let base = merged.baseBranch, !targets.contains(base) {
            gaps.append(L("O merge foi para {1}, que não é um branch de destino do projeto.", base))
        }
        // A partial merge: part of the work is in, part is still under review.
        if context.evidence.contains(where: { $0.kind == .pullRequest && ($0.state == .open || $0.state == .draft) }) {
            gaps.append(L("Outro PR desta tarefa ainda está aberto."))
        }
        if context.policy.requiresPassingChecks {
            switch merged.checkSummary {
            case .passing?: break
            case .failing?: gaps.append(L("Há check com falha."))
            case .pending?: gaps.append(L("Há check ainda em andamento."))
            case .unreadable?: gaps.append(L("Os checks não puderam ser lidos."))
            case .absent?, nil: gaps.append(L("Não há checks neste PR."))
            }
        }
        if context.policy.requiresApprovedReview {
            let reviews = context.evidence.filter { $0.kind == .review && $0.number == merged.number }
            if !reviews.contains(where: { $0.state == .approved }) { gaps.append(L("Falta uma revisão aprovada.")) }
            if reviews.contains(where: { $0.state == .changesRequested }) {
                gaps.append(L("Há revisão pedindo mudanças."))
            }
        }
        if context.unmetCriteria > 0 {
            gaps.append(
                context.unmetCriteria == 1
                    ? L("Falta 1 critério de aceite.") : L("Faltam {1} critérios de aceite.", context.unmetCriteria))
        }
        return gaps
    }

    /// The enabled rule that may apply this draft by itself, if any. Only in an autonomous project and
    /// only for non-terminal changes: nothing here concludes or reopens a task.
    public static func rule(for draft: ProposalDraft, among rules: [AutomationRule], policy: ProjectGitHubPolicy)
        -> AutomationRule?
    {
        guard policy.mode == .autonomous, draft.kind.isNonTerminal else { return nil }
        return rules.first { $0.isEnabled && $0.covers(draft) }
    }

    /// What stands between a conclusion and applying it without the person. Stricter than the
    /// gaps a proposal shows: checks must be read and passing whatever the project asks, the merge target
    /// must be known and the task must have acceptance criteria, all met. Empty means it may.
    public static func autoConclusionBlockers(for draft: ProposalDraft, in context: TaskEvidenceContext) -> [String] {
        guard draft.kind == .conclude else { return [L("Só a conclusão é automática.")] }
        var blockers = draft.missing
        func add(_ reason: String) { if !blockers.contains(reason) { blockers.append(reason) } }
        if draft.evidence.checkSummary != .passing { add(L("Os checks do PR não estão todos passando.")) }
        if draft.evidence.baseBranch == nil { add(L("O branch de destino do merge não é conhecido.")) }
        if context.criteria == 0 { add(L("A tarefa não tem critérios de aceite que comprovem a entrega.")) }
        return blockers
    }

    /// What a rule would do right now, without doing it (preview with no effect).
    public static func preview(_ rule: AutomationRule, over contexts: [TaskEvidenceContext]) -> [ProposalDraft] {
        contexts.flatMap { context in
            var open = context
            // The preview answers "what would this rule touch", whatever mode the project is in today.
            open.policy.mode = .autonomous
            return proposals(for: open).filter { $0.kind.isNonTerminal && rule.covers($0) }
        }
    }
}
