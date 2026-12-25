import Foundation

/// What the development panel shows. Every filter is optional; nil keeps all.
public struct DevDashboardFilter: Equatable, Sendable {
    /// Account or organisation that owns the repository, as in `owner/name`.
    public var owner: String?
    public var client: ClientOrganization.ID?
    public var project: Project.ID?
    public var repository: ExternalRepository.ID?
    public var branch: String?
    public var author: String?
    /// The period ends today and goes back this many days.
    public var days: Int

    public static let periods = [7, 30, 90]

    public init(
        owner: String? = nil, client: ClientOrganization.ID? = nil, project: Project.ID? = nil,
        repository: ExternalRepository.ID? = nil, branch: String? = nil, author: String? = nil, days: Int = 30
    ) {
        self.owner = owner
        self.client = client
        self.project = project
        self.repository = repository
        self.branch = branch
        self.author = author
        self.days = days
    }
}

/// The development panel inside Activities: a timeline of commits, pull requests and reviews, the tasks they
/// touch and the checks that failed, over evidence already read. It counts events and never ranks people,
/// turns events into hours or scores productivity.
public struct DevDashboard: Equatable, Sendable {
    public struct DayGroup: Equatable, Sendable, Identifiable {
        public var day: Date
        public var items: [Evidence]
        public var id: Date { day }
    }

    public var timeline: [DayGroup]
    public var affectedTasks: [GitHubTaskRef]
    /// Pull requests with a failing check and failed check runs, newest first.
    public var failures: [Evidence]
    /// Events per day of the period, oldest first, zero included. For the optional heatmap.
    public var activity: [(day: Date, count: Int)]

    public static func == (lhs: DevDashboard, rhs: DevDashboard) -> Bool {
        lhs.timeline == rhs.timeline && lhs.affectedTasks == rhs.affectedTasks && lhs.failures == rhs.failures
            && lhs.activity.map(\.day) == rhs.activity.map(\.day)
            && lhs.activity.map(\.count) == rhs.activity.map(\.count)
    }

    static let timelineKinds: Set<Evidence.Kind> = [.commit, .pullRequest, .review]

    public static func owner(of repository: ExternalRepository) -> String {
        String(repository.fullName.split(separator: "/").first ?? Substring(repository.fullName))
    }

    /// The evidence the filter keeps, newest first.
    public static func evidence(in snapshot: GitHubSnapshot, filter: DevDashboardFilter, now: Date, calendar: Calendar)
        -> [Evidence]
    {
        let start =
            calendar.date(
                byAdding: .day, value: -(filter.days - 1), to: calendar.startOfDay(for: now)) ?? .distantPast
        var projects: Set<Project.ID>?
        if let project = filter.project { projects = [project] }
        if let client = filter.client {
            let ofClient = Set(snapshot.projectClients.filter { $0.value == client }.map(\.key))
            projects = projects.map { $0.intersection(ofClient) } ?? ofClient
        }
        let allowed = projects.map { projects in
            Set(projects.flatMap { snapshot.evidence(in: $0).map(\.id) })
        }
        return snapshot.evidence.filter { item in
            guard item.occurredAt >= start, item.occurredAt <= now else { return false }
            if let allowed, !allowed.contains(item.id) { return false }
            if let repository = filter.repository, item.repositoryId != repository { return false }
            if let owner = filter.owner {
                guard let repository = snapshot.repository(item.repositoryId), Self.owner(of: repository) == owner
                else { return false }
            }
            if let branch = filter.branch, item.branch != branch, item.baseBranch != branch { return false }
            if let author = filter.author, item.authorLogin != author { return false }
            return true
        }
        .sorted { ($0.occurredAt, $0.id.description) > ($1.occurredAt, $1.id.description) }
    }

    public static func build(snapshot: GitHubSnapshot, filter: DevDashboardFilter, now: Date, calendar: Calendar)
        -> DevDashboard
    {
        let kept = evidence(in: snapshot, filter: filter, now: now, calendar: calendar)
        let shown = kept.filter { timelineKinds.contains($0.kind) }
        let byDay = Dictionary(grouping: shown) { calendar.startOfDay(for: $0.occurredAt) }
        let timeline = byDay.keys.sorted(by: >).map { DayGroup(day: $0, items: byDay[$0] ?? []) }
        let ids = Set(kept.map(\.id))
        let taskIDs = Set(snapshot.links.filter { ids.contains($0.evidenceId) }.map(\.taskId))
        let tasks = taskIDs.compactMap { snapshot.tasks[$0] }.sorted { $0.number < $1.number }
        let failures = kept.filter {
            ($0.kind == .pullRequest && $0.checkSummary == .failing) || ($0.kind == .checkRun && $0.state == .failure)
        }
        let today = calendar.startOfDay(for: now)
        let activity = (0..<filter.days).reversed().compactMap { back -> (day: Date, count: Int)? in
            guard let day = calendar.date(byAdding: .day, value: -back, to: today) else { return nil }
            return (day, byDay[day]?.count ?? 0)
        }
        return DevDashboard(timeline: timeline, affectedTasks: tasks, failures: failures, activity: activity)
    }
}
