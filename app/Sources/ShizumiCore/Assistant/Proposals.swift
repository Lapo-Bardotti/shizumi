import Foundation
import ShizumiLocalization

/// A change the assistant suggests. Nothing here is written to the records until the person applies it,
/// except the one kind an assisted project lets through.
public enum ProposalPayload: Equatable, Codable, Sendable {
    case task(NewTask)
    case statusChange(StatusChange)
    case tags(Tags)
    case plan(Plan)
    case risk(Risk)
    case triage(Triage)
    case replan(Replan)
    case memory(Memory)
    case payment(ReceivedPayment)
    case agreementChange(AgreementChange)

    public struct NewTask: Equatable, Codable, Sendable {
        public var title: String
        public var details: String
        public var projectId: Project.ID?
        public var priority: TaskItem.Priority?
        public var dueDate: Day?
        public var estimateMinutes: Int?
        /// Category and first step proposed in triage. Optional, so proposals stored before decode.
        public var kind: TaskItem.Kind?
        public var nextStep: String?

        public init(
            title: String, details: String = "", projectId: Project.ID? = nil, priority: TaskItem.Priority? = nil,
            dueDate: Day? = nil, estimateMinutes: Int? = nil, kind: TaskItem.Kind? = nil, nextStep: String? = nil
        ) {
            self.title = title
            self.details = details
            self.projectId = projectId
            self.priority = priority
            self.dueDate = dueDate
            self.estimateMinutes = estimateMinutes
            self.kind = kind
            self.nextStep = nextStep
        }
    }

    public struct StatusChange: Equatable, Codable, Sendable {
        public enum Verdict: String, Codable, Sendable {
            case verified, unknown, failed
        }

        public var taskId: TaskItem.ID
        public var expectedVersion: Int
        public var status: SemanticStatus
        /// What the model says about each acceptance criterion. Informative: the executor decides.
        public var criteria: [String: Verdict]

        public init(
            taskId: TaskItem.ID, expectedVersion: Int, status: SemanticStatus, criteria: [String: Verdict] = [:]
        ) {
            self.taskId = taskId
            self.expectedVersion = expectedVersion
            self.status = status
            self.criteria = criteria
        }
    }

    public struct Tags: Equatable, Codable, Sendable {
        public var taskId: TaskItem.ID
        public var expectedVersion: Int
        public var tags: [String]

        public init(taskId: TaskItem.ID, expectedVersion: Int, tags: [String]) {
            self.taskId = taskId
            self.expectedVersion = expectedVersion
            self.tags = tags
        }
    }

    /// A goal broken into deliverables and tasks. Dates are never part of it: the planning engine
    /// computes them from capacity when the proposal is shown and again when it is applied.
    public struct Plan: Equatable, Codable, Sendable {
        public struct Step: Equatable, Codable, Sendable {
            public var title: String
            /// Title of the deliverable this task belongs to, or empty.
            public var deliverable: String
            public var estimateMinutes: Int?
            /// Lower and upper bounds of the same hypothesis.
            public var estimateLowMinutes: Int?
            public var estimateHighMinutes: Int?
            /// Positions in `steps` of the tasks that must end first.
            public var dependsOn: [Int]
            /// Acceptance criteria of the task. Optional so proposals stored before them still decode.
            public var criteria: [String]?

            public init(
                title: String, deliverable: String = "", estimateMinutes: Int? = nil, estimateLowMinutes: Int? = nil,
                estimateHighMinutes: Int? = nil, dependsOn: [Int] = [], criteria: [String] = []
            ) {
                self.title = title
                self.deliverable = deliverable
                self.estimateMinutes = estimateMinutes
                self.estimateLowMinutes = estimateLowMinutes
                self.estimateHighMinutes = estimateHighMinutes
                self.dependsOn = dependsOn
                self.criteria = criteria
            }

            /// Low, likely and high in order, each when given.
            public var hasOrderedRange: Bool {
                let values = [estimateLowMinutes, estimateMinutes, estimateHighMinutes].compactMap { $0 }
                return values.allSatisfy { $0 > 0 } && values == values.sorted()
            }
        }

        public var projectId: Project.ID?
        public var goal: String
        /// What the model does not know and the person should answer before trusting the plan.
        public var questions: [String]
        /// What the plan takes for granted. Optional so proposals stored before it still decode.
        public var assumptions: [String]?
        public var steps: [Step]

        public init(
            projectId: Project.ID? = nil, goal: String, questions: [String] = [], assumptions: [String] = [],
            steps: [Step]
        ) {
            self.projectId = projectId
            self.goal = goal
            self.questions = questions
            self.assumptions = assumptions
            self.steps = steps
        }
    }

    public struct Risk: Equatable, Codable, Sendable {
        public var projectId: Project.ID
        public var title: String
        public var cause: String
        public var event: String
        public var consequence: String
        public var probability: Int?
        public var impact: Int?
        public var responsePlan: String

        public init(
            projectId: Project.ID, title: String, cause: String = "", event: String = "", consequence: String = "",
            probability: Int? = nil, impact: Int? = nil, responsePlan: String = ""
        ) {
            self.projectId = projectId
            self.title = title
            self.cause = cause
            self.event = event
            self.consequence = consequence
            self.probability = probability
            self.impact = impact
            self.responsePlan = responsePlan
        }
    }

    /// What to do with a captured item: turn it into a task or discard it.
    public struct Triage: Equatable, Codable, Sendable {
        public var inboxItemId: InboxItem.ID
        public var discards: Bool
        public var task: NewTask

        public init(inboxItemId: InboxItem.ID, discards: Bool = false, task: NewTask) {
            self.inboxItemId = inboxItemId
            self.discards = discards
            self.task = task
        }
    }

    public struct Replan: Equatable, Codable, Sendable {
        public struct Move: Equatable, Codable, Sendable {
            public var taskId: TaskItem.ID
            public var expectedVersion: Int
            public var start: Day
            public var end: Day

            public init(taskId: TaskItem.ID, expectedVersion: Int, start: Day, end: Day) {
                self.taskId = taskId
                self.expectedVersion = expectedVersion
                self.start = start
                self.end = end
            }
        }

        public var moves: [Move]

        public init(moves: [Move]) {
            self.moves = moves
        }
    }

    public struct Memory: Equatable, Codable, Sendable {
        public var kind: MemoryItem.Kind
        public var text: String

        public init(kind: MemoryItem.Kind = .preference, text: String) {
            self.kind = kind
            self.text = text
        }
    }

    /// Money that arrived for one charge, as the person would register it.
    public struct ReceivedPayment: Equatable, Codable, Sendable {
        public var receivableId: Receivable.ID
        public var amountMinor: Int
        public var receivedDay: Day
        public var method: Payment.Method?
        public var note: String

        public init(
            receivableId: Receivable.ID, amountMinor: Int, receivedDay: Day, method: Payment.Method? = nil,
            note: String = ""
        ) {
            self.receivableId = receivableId
            self.amountMinor = amountMinor
            self.receivedDay = receivedDay
            self.method = method
            self.note = note
        }
    }

    /// A new total for a contract and how its open balance is charged again. Charges that already have a
    /// payment are never part of it: the store keeps them and lays the plan over what is left.
    public struct AgreementChange: Equatable, Codable, Sendable {
        public var agreementId: FinancialAgreement.ID
        public var expectedVersion: Int
        public var newTotalMinor: Int
        public var plan: PaymentPlan

        public init(agreementId: FinancialAgreement.ID, expectedVersion: Int, newTotalMinor: Int, plan: PaymentPlan) {
            self.agreementId = agreementId
            self.expectedVersion = expectedVersion
            self.newTotalMinor = newTotalMinor
            self.plan = plan
        }
    }

    /// Money proposals: they live in the finance scope only and are never applied without the person.
    public var isFinancial: Bool {
        switch self {
        case .payment, .agreementChange: true
        default: false
        }
    }

    /// Tasks whose state this proposal would change.
    public var taskIDs: [TaskItem.ID] {
        switch self {
        case .statusChange(let change): [change.taskId]
        case .tags(let tags): [tags.taskId]
        case .replan(let replan): replan.moves.map(\.taskId)
        case .task, .plan, .risk, .triage, .memory, .payment, .agreementChange: []
        }
    }

    /// The project the change lands in, when it names one.
    public var projectID: Project.ID? {
        switch self {
        case .task(let task): task.projectId
        case .plan(let plan): plan.projectId
        case .risk(let risk): risk.projectId
        case .triage(let triage): triage.task.projectId
        case .statusChange, .tags, .replan, .memory, .payment, .agreementChange: nil
        }
    }

    /// Whether the proposal is about the project: it lands there or changes one of its tasks.
    /// Money proposals never are; they stay in the finance scope.
    public func concerns(_ project: Project.ID, projectOfTask: (TaskItem.ID) -> Project.ID?) -> Bool {
        projectID == project || taskIDs.contains { projectOfTask($0) == project }
    }
}

/// A proposal as it is stored: what, why, who made it and what became of it.
public struct AgentProposal: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<AgentProposal>

    public enum Status: String, Codable, Sendable {
        case pending, applied, rejected
        /// Applied by an assisted policy, then taken back by the person.
        case undone
    }

    public var id: ID
    public var workspaceId: Workspace.ID
    public var conversationId: Conversation.ID?
    public var agent: AgentRole
    public var payload: ProposalPayload
    /// The model's short explanation. Never its internal reasoning.
    public var reason: String
    /// What the executor noticed and the person should weigh before applying.
    public var warnings: [String]
    public var status: Status
    /// True when the executor applied it under an assisted policy, without a confirmation.
    public var wasAutomatic: Bool
    /// Model that wrote it.
    public var providerName: String
    /// For a change applied without a confirmation: the proposal that takes it back.
    public var undo: ProposalPayload?
    /// The policy in force when the executor judged it. 0 for proposals made before it was recorded.
    public var policyVersion: Int
    public var createdAt: Date
    public var decidedAt: Date?

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, conversationId: Conversation.ID? = nil, agent: AgentRole = .assistant,
        payload: ProposalPayload, reason: String, warnings: [String] = [], status: Status = .pending,
        wasAutomatic: Bool = false, providerName: String = "", undo: ProposalPayload? = nil, policyVersion: Int = 0,
        createdAt: Date, decidedAt: Date? = nil
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.conversationId = conversationId
        self.agent = agent
        self.payload = payload
        self.reason = reason
        self.warnings = warnings
        self.status = status
        self.wasAutomatic = wasAutomatic
        self.providerName = providerName
        self.undo = undo
        self.policyVersion = policyVersion
        self.createdAt = createdAt
        self.decidedAt = decidedAt
    }
}

/// What the executor is allowed to know when it judges a proposal: the current state of the records
/// the proposal names, and the limits in force. Built from the database, never from model text.
public struct PolicyFacts: Equatable, Sendable {
    public struct TaskFact: Equatable, Sendable {
        public var number: Int
        public var version: Int
        public var projectId: Project.ID?
        public var status: SemanticStatus
        public var isPlanFixed: Bool
        public var criteria: Set<String>

        public init(
            number: Int, version: Int, projectId: Project.ID?, status: SemanticStatus, isPlanFixed: Bool = false,
            criteria: Set<String> = []
        ) {
            self.number = number
            self.version = version
            self.projectId = projectId
            self.status = status
            self.isPlanFixed = isPlanFixed
            self.criteria = criteria
        }
    }

    /// An open charge as the records have it now.
    public struct ChargeFact: Equatable, Sendable {
        public var balanceMinor: Int
        public var isCanceled: Bool

        public init(balanceMinor: Int, isCanceled: Bool = false) {
            self.balanceMinor = balanceMinor
            self.isCanceled = isCanceled
        }
    }

    /// A contract with its charges and what each already received, so a new total is judged by the same
    /// rule the finance screen uses.
    public struct AgreementFact: Equatable, Sendable {
        public var version: Int
        public var isActive: Bool
        public var charges: [Receivable]
        public var received: [Receivable.ID: Int]

        public init(version: Int, isActive: Bool = true, charges: [Receivable], received: [Receivable.ID: Int] = [:]) {
            self.version = version
            self.isActive = isActive
            self.charges = charges
            self.received = received
        }
    }

    public var scope: ChatScope
    /// The projects linked to the client of a client scope. Empty for any other scope.
    public var clientProjects: Set<Project.ID> = []
    public var tasks: [TaskItem.ID: TaskFact]
    public var charges: [Receivable.ID: ChargeFact] = [:]
    public var agreements: [FinancialAgreement.ID: AgreementFact] = [:]
    public var projects: Set<Project.ID>
    public var pendingInbox: Set<InboxItem.ID>
    public var autonomy: [Project.ID: AutonomyLevel]
    public var isPaused: Bool
    /// Counts the person's changes to the policy (autonomy, assisted actions), so each proposal says
    /// which rules judged it.
    public var policyVersion = 1
    /// Per assisted project, what may be applied without asking. Missing means `AssistedAction.defaults`.
    public var assistedActions: [Project.ID: Set<AssistedAction>] = [:]

    public init(
        scope: ChatScope, tasks: [TaskItem.ID: TaskFact] = [:], projects: Set<Project.ID> = [],
        pendingInbox: Set<InboxItem.ID> = [], autonomy: [Project.ID: AutonomyLevel] = [:], isPaused: Bool = false
    ) {
        self.scope = scope
        self.tasks = tasks
        self.projects = projects
        self.pendingInbox = pendingInbox
        self.autonomy = autonomy
        self.isPaused = isPaused
    }

    public func level(for project: Project.ID?) -> AutonomyLevel {
        project.flatMap { autonomy[$0] } ?? .consultive
    }

    /// True when the project is assisted and the person let this action through.
    public func allows(_ action: AssistedAction, for project: Project.ID?) -> Bool {
        guard let project, level(for: project) == .assisted else { return false }
        return (assistedActions[project] ?? AssistedAction.defaults).contains(action)
    }
}

public enum PolicyViolation: Error, Equatable, Sendable {
    case paused
    case unknownTask
    case unknownProject
    case unknownInboxItem
    /// The record changed since the model read it. Nothing is applied over a newer version.
    case versionConflict(task: Int, expected: Int, actual: Int)
    /// The proposal reaches outside what the conversation may touch.
    case outOfScope
    /// The project is under manual management.
    case autonomyOff
    case emptyTitle
    case invalidValue(String)
    case cyclicPlan
    /// Fixed planned dates are only moved by the person.
    case fixedDates(task: Int)
    case unknownCharge
    case unknownAgreement
    /// The charge is canceled or has nothing left to receive.
    case chargeClosed
    /// More than the charge's open balance. Unallocated credit is a choice made in the finance screen.
    case exceedsBalance
    /// The contract changed since the model read it.
    case agreementChanged
    /// The new total is below what was already received or charged and paid: that is an explicit
    /// adjustment or refund, made by the person.
    case belowReceived
}

public enum PolicyDecision: Equatable, Sendable {
    case reject([PolicyViolation])
    /// Stored for the person to decide, with what they should weigh.
    case propose(warnings: [String])
    /// Small action the project's assisted policy lets through. Logged and undoable.
    case applyNow
}

/// Judges a proposal against the facts and the policy. Pure and deterministic: the model's text has
/// no say in the outcome. Used when a proposal arrives and again right before it is applied.
public enum PolicyExecutor {
    public static func decide(_ payload: ProposalPayload, facts: PolicyFacts) -> PolicyDecision {
        guard !facts.isPaused else { return .reject([.paused]) }
        var violations: [PolicyViolation] = []
        var warnings: [String] = []

        // Every record the proposal names must exist, be at the version the model read, and be in scope.
        var projects = Set([payload.projectID].compactMap { $0 })
        for id in payload.taskIDs {
            guard let task = facts.tasks[id] else {
                violations.append(.unknownTask)
                continue
            }
            if let project = task.projectId { projects.insert(project) }
            if !isInScope(task: id, project: task.projectId, scope: facts.scope, clientProjects: facts.clientProjects) {
                violations.append(.outOfScope)
            }
        }
        for project in projects {
            if !facts.projects.contains(project) {
                violations.append(.unknownProject)
            } else if facts.level(for: project) == .off {
                violations.append(.autonomyOff)
            }
            if case .project(let scoped) = facts.scope, scoped != project { violations.append(.outOfScope) }
            if case .client = facts.scope, !facts.clientProjects.contains(project) { violations.append(.outOfScope) }
        }
        // Money has its own scope and no work proposals; a task scope only reaches that task.
        if facts.scope == .finance, !isMemory(payload), !payload.isFinancial { violations.append(.outOfScope) }
        if facts.scope != .finance, payload.isFinancial { violations.append(.outOfScope) }
        if case .task = facts.scope, payload.taskIDs.isEmpty, !isMemory(payload) { violations.append(.outOfScope) }
        if case .project(let scoped) = facts.scope, payload.projectID == nil, payload.taskIDs.isEmpty,
            !isMemory(payload), facts.projects.contains(scoped)
        {
            // A new record made in a project conversation has to say it belongs to that project.
            violations.append(.outOfScope)
        }
        if case .client = facts.scope, payload.projectID == nil, payload.taskIDs.isEmpty, !isMemory(payload) {
            // Same for a client: a record with no project would land outside the client's projects.
            violations.append(.outOfScope)
        }

        func check(version expected: Int, of id: TaskItem.ID) {
            if let task = facts.tasks[id], task.version != expected {
                violations.append(.versionConflict(task: task.number, expected: expected, actual: task.version))
            }
        }

        var appliesNow = false
        switch payload {
        case .task(let task):
            if task.title.trimmingCharacters(in: .whitespaces).isEmpty { violations.append(.emptyTitle) }
            if let minutes = task.estimateMinutes, minutes <= 0 { violations.append(.invalidValue("estimateMinutes")) }
        case .statusChange(let change):
            check(version: change.expectedVersion, of: change.taskId)
            if let task = facts.tasks[change.taskId], change.status == .finished {
                // Finishing is never automatic here: a criterion the model could not verify, or one it
                // did not mention, is said to the person, who decides.
                let verified = Set(change.criteria.filter { $0.value == .verified }.keys)
                let open = task.criteria.subtracting(verified).count
                if open > 0 {
                    warnings.append(
                        open == 1
                            ? L("1 critério de aceite não foi verificado.")
                            : L("{1} critérios de aceite não foram verificados.", open))
                }
            }
            // Starting a task or putting it back ends nothing, so an assisted project may let it through.
            let movable: Set<SemanticStatus> = [.notStarted, .active]
            if let task = facts.tasks[change.taskId], movable.contains(task.status), movable.contains(change.status),
                task.status != change.status
            {
                appliesNow = facts.allows(.progress, for: task.projectId)
            }
        case .tags(let tags):
            check(version: tags.expectedVersion, of: tags.taskId)
            if tags.tags.contains(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                violations.append(.invalidValue("tags"))
            }
            appliesNow = facts.allows(.tags, for: facts.tasks[tags.taskId]?.projectId)
        case .plan(let plan):
            if plan.steps.isEmpty { violations.append(.invalidValue("steps")) }
            if plan.steps.contains(where: { $0.title.trimmingCharacters(in: .whitespaces).isEmpty }) {
                violations.append(.emptyTitle)
            }
            if plan.steps.contains(where: { ($0.estimateMinutes ?? 1) <= 0 }) {
                violations.append(.invalidValue("estimateMinutes"))
            } else if !plan.steps.allSatisfy(\.hasOrderedRange) {
                violations.append(.invalidValue("estimateRange"))
            }
            let indices = plan.steps.indices
            if plan.steps.enumerated().contains(where: { index, step in
                step.dependsOn.contains { !indices.contains($0) || $0 == index }
            }) {
                violations.append(.invalidValue("dependsOn"))
            } else if hasCycle(plan.steps.map(\.dependsOn)) {
                violations.append(.cyclicPlan)
            }
            if !plan.questions.isEmpty {
                warnings.append(
                    L(
                        "O plano depende de {1} sem resposta.",
                        plan.questions.count == 1 ? L("1 pergunta") : L("{1} perguntas", plan.questions.count))
                )
            }
        case .risk(let risk):
            if risk.title.trimmingCharacters(in: .whitespaces).isEmpty { violations.append(.emptyTitle) }
            for value in [risk.probability, risk.impact].compactMap({ $0 }) where !RiskScale.range.contains(value) {
                violations.append(.invalidValue("probability/impact"))
            }
        case .triage(let triage):
            if !facts.pendingInbox.contains(triage.inboxItemId) { violations.append(.unknownInboxItem) }
            if !triage.discards, triage.task.title.trimmingCharacters(in: .whitespaces).isEmpty {
                violations.append(.emptyTitle)
            }
        case .replan(let replan):
            if replan.moves.isEmpty { violations.append(.invalidValue("moves")) }
            for move in replan.moves {
                check(version: move.expectedVersion, of: move.taskId)
                if move.end < move.start { violations.append(.invalidValue("end")) }
                if let task = facts.tasks[move.taskId], task.isPlanFixed {
                    violations.append(.fixedDates(task: task.number))
                }
            }
        case .memory(let memory):
            if memory.text.trimmingCharacters(in: .whitespaces).isEmpty { violations.append(.emptyTitle) }
        case .payment(let payment):
            // Registering is never automatic: a date passing, a document or a message confirms nothing.
            if payment.amountMinor <= 0 { violations.append(.invalidValue("amountMinor")) }
            if let charge = facts.charges[payment.receivableId] {
                if charge.isCanceled || charge.balanceMinor <= 0 {
                    violations.append(.chargeClosed)
                } else if payment.amountMinor > charge.balanceMinor {
                    violations.append(.exceedsBalance)
                } else if payment.amountMinor > 0, payment.amountMinor < charge.balanceMinor {
                    warnings.append(L("Pagamento parcial: a cobrança continua com saldo em aberto."))
                }
            } else {
                violations.append(.unknownCharge)
            }
        case .agreementChange(let change):
            guard let agreement = facts.agreements[change.agreementId], agreement.isActive else {
                violations.append(.unknownAgreement)
                break
            }
            if agreement.version != change.expectedVersion { violations.append(.agreementChanged) }
            do throws(FinanceError) {
                let split = try Renegotiation.propose(
                    charges: agreement.charges, received: agreement.received, newTotalMinor: change.newTotalMinor)
                if split.openMinor > 0 { _ = try change.plan.lines(totalMinor: split.openMinor) }
                if !split.replaceable.isEmpty {
                    warnings.append(
                        split.replaceable.count == 1
                            ? L(
                                "1 cobrança em aberto será cancelada e substituída; as que têm pagamento ficam como estão."
                            )
                            : L(
                                "{1} cobranças em aberto serão canceladas e substituídas; as que têm pagamento ficam como estão.",
                                split.replaceable.count)
                    )
                }
            } catch .totalBelowReceived, .totalBelowPaidCharges {
                violations.append(.belowReceived)
            } catch {
                violations.append(.invalidValue(L("plano")))
            }
        }

        if !violations.isEmpty { return .reject(violations.uniqued()) }
        return appliesNow && warnings.isEmpty ? .applyNow : .propose(warnings: warnings)
    }

    static func isMemory(_ payload: ProposalPayload) -> Bool {
        if case .memory = payload { true } else { false }
    }

    /// - Parameter clientProjects: the projects of the client, for a client scope.
    public static func isInScope(
        task: TaskItem.ID, project: Project.ID?, scope: ChatScope, clientProjects: Set<Project.ID> = []
    ) -> Bool {
        switch scope {
        case .global: true
        case .project(let scoped): project == scoped
        case .task(let scoped): task == scoped
        case .client: project.map(clientProjects.contains) ?? false
        case .finance: false
        }
    }

    /// Depth-first search over "depends on" edges given by position.
    static func hasCycle(_ edges: [[Int]]) -> Bool {
        var state = Array(repeating: 0, count: edges.count)  // 0 unseen, 1 on the path, 2 done
        func visit(_ node: Int) -> Bool {
            if state[node] == 1 { return true }
            if state[node] == 2 { return false }
            state[node] = 1
            for next in edges[node] where visit(next) { return true }
            state[node] = 2
            return false
        }
        return edges.indices.contains(where: visit)
    }
}

extension Array where Element: Equatable {
    fileprivate func uniqued() -> [Element] {
        reduce(into: []) { result, element in
            if !result.contains(element) { result.append(element) }
        }
    }
}
