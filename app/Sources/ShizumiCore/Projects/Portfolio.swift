import Foundation

/// Everything the Projects destination reads, in one transaction so the parts agree.
/// Tasks are the same records Activities and the schedule show.
public struct ProjectsSnapshot: Equatable, Sendable {
    public var projects: [Project] = []
    public var workflows: [Workflow] = []
    public var deliverables: [Deliverable] = []
    public var milestones: [Milestone] = []
    public var risks: [RiskItem] = []
    public var notes: [ProjectNote] = []
    public var files: [ProjectFile] = []
    public var links: [ProjectLink] = []
    public var folderLinks: [ProjectFolderLink] = []
    /// Every task that belongs to a project, with the meaning of the column it sits in.
    public var tasks: [ScheduledTask] = []
    public var dependencies: [TaskDependency] = []
    public var availability = Availability()
    public var blocks: [TimeBlock] = []
    /// Project changes that touched the scope, for the scope change trigger. Oldest first.
    public var scopeLog: [ActionLogEntry] = []

    public init() {}
}

/// How far a project is, counted on accepted deliverables. The method travels with the number so the
/// screen can always say what the percentage means.
public struct ProjectProgress: Equatable, Sendable {
    public enum Method: Equatable, Sendable {
        /// Accepted deliverables over all deliverables. It says nothing about effort.
        case acceptedDeliverables
    }

    public var accepted: Int
    public var total: Int
    public var method: Method = .acceptedDeliverables

    public init(accepted: Int, total: Int) {
        self.accepted = accepted
        self.total = total
    }

    /// Nil when the project has no deliverables: there is nothing to measure, and finished cards are
    /// not used as a stand-in.
    public var fraction: Double? { total > 0 ? Double(accepted) / Double(total) : nil }
}

/// One project as the portfolio shows it.
public struct PortfolioEntry: Identifiable, Equatable, Sendable {
    public var project: Project
    public var progress: ProjectProgress
    /// Counts of cards, shown as counts. Never presented as a percentage of effort.
    public var openTasks: Int
    public var finishedTasks: Int
    /// The task to pick up next, with the rule in `PortfolioBuilder.nextAction`. Nil when nothing is ready.
    public var nextAction: TaskItem?
    public var nextMilestone: Milestone?
    public var openRisks: Int
    /// The open risk that most deserves attention, when any was registered.
    public var topRisk: RiskItem?
    /// Conditions found in the data, not yet in the register.
    public var signals: [RiskSignal]

    public var id: Project.ID { project.id }
}

public enum PortfolioBuilder {
    /// The next thing to do in a set of tasks: something open that nothing holds back. In progress before
    /// not started, then the earliest deadline, then the highest priority, then the oldest number.
    public static func nextAction(among tasks: [ScheduledTask], dependencies: [TaskDependency]) -> TaskItem? {
        let open = Set(tasks.filter(\.isOpen).map(\.id))
        let waiting = Set(dependencies.filter { open.contains($0.predecessorId) }.map(\.successorId))
        func key(_ item: ScheduledTask) -> (Int, String, Int, Int) {
            (
                item.status == .active ? 0 : 1, item.task.dueDate?.iso ?? "9", item.task.priority?.rawValue ?? 9,
                item.task.number
            )
        }
        return tasks.filter { $0.isOpen && !$0.task.isBlocked && !waiting.contains($0.id) }
            .min { key($0) < key($1) }?.task
    }

    /// The first milestone from today on; when all are behind, none.
    public static func nextMilestone(of project: Project.ID, in milestones: [Milestone], today: Day) -> Milestone? {
        milestones.filter { $0.projectId == project && $0.day >= today }
            .min { ($0.day, $0.title) < ($1.day, $1.title) }
    }

    public static func progress(of project: Project.ID, in deliverables: [Deliverable]) -> ProjectProgress {
        let own = deliverables.filter { $0.projectId == project }
        return ProjectProgress(accepted: own.filter { $0.state == .accepted }.count, total: own.count)
    }

    /// One entry per project, in the order given. Signals are computed once over every task, because
    /// capacity and the history of finished work belong to the person, not to one project.
    public static func entries(_ snapshot: ProjectsSnapshot, now: Date, in calendar: Calendar) -> [PortfolioEntry] {
        let today = Day(now, in: calendar)
        let signals = RiskTriggers.signals(
            tasks: snapshot.tasks, dependencies: snapshot.dependencies, availability: snapshot.availability,
            blocks: snapshot.blocks, now: now, in: calendar, projectLog: snapshot.scopeLog)
        let tasks = Dictionary(grouping: snapshot.tasks, by: \.task.projectId)
        return snapshot.projects.map { project in
            let own = tasks[project.id] ?? []
            let risks = RiskRules.ordered(
                snapshot.risks.filter { $0.projectId == project.id && $0.status == .open && $0.kind != .opportunity })
            return PortfolioEntry(
                project: project,
                progress: progress(of: project.id, in: snapshot.deliverables),
                openTasks: own.filter(\.isOpen).count, finishedTasks: own.filter { $0.status == .finished }.count,
                nextAction: nextAction(among: own, dependencies: snapshot.dependencies),
                nextMilestone: nextMilestone(of: project.id, in: snapshot.milestones, today: today),
                openRisks: risks.count, topRisk: risks.first,
                signals: signals.filter { $0.projectId == project.id })
        }
    }
}

/// One line of a project's history: a change to the project and what belongs to it, or a task moving.
public enum ProjectEvent: Identifiable, Equatable, Sendable {
    case log(ActionLogEntry)
    case status(TaskStatusChange, taskNumber: Int, taskTitle: String)

    public var occurredAt: Date {
        switch self {
        case .log(let entry): entry.occurredAt
        case .status(let change, _, _): change.occurredAt
        }
    }

    public var id: String {
        switch self {
        case .log(let entry): "log-\(entry.id)"
        case .status(let change, _, _): "status-\(change.id)"
        }
    }
}
