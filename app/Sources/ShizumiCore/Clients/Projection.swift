import CryptoKit
import Foundation

/// A task with the group its column belongs to, which is all the outside learns about its status.
public struct PublishableTask: Equatable, Sendable {
    public var task: TaskItem
    public var bucket: SummaryBucket

    public init(task: TaskItem, bucket: SummaryBucket) {
        self.task = task
        self.bucket = bucket
    }
}

/// Everything of one project a projection may draw from. The builder decides what leaves.
public struct ProjectionSource: Equatable, Sendable {
    public var link: ClientProjectLink
    public var project: Project
    public var tasks: [PublishableTask]
    public var deliverables: [Deliverable]
    public var milestones: [Milestone]
    public var dependencies: [TaskDependency]
    /// Every activity that names the project, in any editorial state.
    public var activities: [WorkActivity]
    /// Opaque identifiers by `ItemKey`. An item without one is left out.
    public var publicIds: [String: String]
    /// Public ids of the client's published projects whose policy lets activities out. An activity names
    /// only these as its projects, so it never appears under a project that keeps activities private.
    public var activityProjects: [Project.ID: String]
    /// The owner's notes about a change of forecast, by `ItemKey`.
    public var forecastNotes: [String: String]

    public init(
        link: ClientProjectLink, project: Project, tasks: [PublishableTask] = [], deliverables: [Deliverable] = [],
        milestones: [Milestone] = [], dependencies: [TaskDependency] = [], activities: [WorkActivity] = [],
        publicIds: [String: String] = [:], activityProjects: [Project.ID: String]? = nil,
        forecastNotes: [String: String] = [:]
    ) {
        self.link = link
        self.project = project
        self.tasks = tasks
        self.deliverables = deliverables
        self.milestones = milestones
        self.dependencies = dependencies
        self.activities = activities
        self.publicIds = publicIds
        self.activityProjects = activityProjects ?? [project.id: link.publicId]
        self.forecastNotes = forecastNotes
    }
}

/// One published item with its public id.
public struct Identified<Payload: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    public var id: String
    public var payload: Payload

    public init(id: String, payload: Payload) {
        self.id = id
        self.payload = payload
    }
}

/// Everything one project shows on the portal, as the very payloads that are sent.
public struct ProjectDocument: Codable, Equatable, Sendable {
    /// The public id of the project.
    public var projectId: String
    public var project: ProjectPayload
    public var tasks: [Identified<TaskPayload>]
    public var activities: [Identified<ActivityPayload>]
    public var schedule: [Identified<ScheduleItemPayload>]
    public var dependencies: [Identified<DependencyPayload>]

    public init(
        projectId: String, project: ProjectPayload, tasks: [Identified<TaskPayload>] = [],
        activities: [Identified<ActivityPayload>] = [], schedule: [Identified<ScheduleItemPayload>] = [],
        dependencies: [Identified<DependencyPayload>] = []
    ) {
        self.projectId = projectId
        self.project = project
        self.tasks = tasks
        self.activities = activities
        self.schedule = schedule
        self.dependencies = dependencies
    }

    /// The payloads in the order they are sent: the project first, so everything after it has it to point to,
    /// and dependencies last, after both of their ends.
    public var items: [(id: String, payload: WirePayload)] {
        [(projectId, .project(project))] + tasks.map { ($0.id, .task($0.payload)) }
            + activities.map { ($0.id, .activity($0.payload)) } + schedule.map { ($0.id, .scheduleItem($0.payload)) }
            + dependencies.map { ($0.id, .dependency($0.payload)) }
    }
}

/// Builds what the portal holds of one project. The preview and the payload are this same value:
/// there is no second path that could show more or less.
///
/// Never published, whatever the policy: task descriptions, estimates, blocked reasons, priorities,
/// tags, checklists, risks, private summaries, notes, files, capacity, personal commitments, money.
/// None of them has a field in `PortalWire`, so none of them can be allowed by mistake.
public enum ProjectionBuilder {
    /// How many open tasks "next steps" lists at most.
    public static let nextStepLimit = 5
    public static let progressMethod = "entregáveis aceitos"

    public static func document(_ source: ProjectionSource, policy: PublicationPolicy) -> ProjectDocument {
        let eligible = eligibleTasks(source, policy: policy, all: policy.includesAllTasks)
        let listed = policy.allows(.tasks) ? eligible : []
        let listedIDs = Set(listed.map(\.task.id))
        let marks = policy.scheduleDetail.map { schedule(source, policy: policy, detail: $0) } ?? []
        return ProjectDocument(
            projectId: source.link.publicId,
            project: project(source, policy: policy, eligible: eligible),
            tasks: listed.compactMap { task(of: $0, source: source, withDates: policy.allows(.dates)) },
            activities: policy.allows(.activities) ? activities(source, policy: policy, listedTasks: listedIDs) : [],
            schedule: marks,
            dependencies: policy.allows(.dependencies) ? dependencies(source, schedule: marks) : [])
    }

    // MARK: Parts

    static func project(_ source: ProjectionSource, policy: PublicationPolicy, eligible: [PublishableTask])
        -> ProjectPayload
    {
        let own = source.deliverables.filter { $0.projectId == source.project.id }
        // No deliverables, no percentage: a count of cards would suggest effort it does not measure.
        let progress: ProgressPayload? =
            policy.allows(.progress) && !own.isEmpty
            ? ProgressPayload(
                done: own.filter { $0.state == .accepted }.count, total: own.count, method: progressMethod)
            : nil
        let steps = policy.allows(.nextSteps) ? nextSteps(eligible) : []
        return ProjectPayload(
            name: PortalWire.line(source.project.name, max: 160) ?? source.link.publicId,
            description: policy.allows(.projectDescription)
                ? PortalWire.line(source.project.objective, max: 2000) : nil,
            // The portal always shows where a project stands; it is the least it can say.
            status: status(of: source.project.status), nextSteps: steps.isEmpty ? nil : steps, progress: progress,
            archived: source.project.status == .archived ? true : nil)
    }

    /// The outside sees the five external states, not the internal ones.
    static func status(of status: Project.Status) -> String {
        switch status {
        case .idea: "todo"
        case .active: "doing"
        case .paused: "waiting"
        case .done, .archived: "done"
        }
    }

    static func status(of bucket: SummaryBucket) -> String {
        switch bucket {
        case .pending: "todo"
        case .inProgress: "doing"
        case .inReview: "review"
        case .done, .canceled: "done"
        }
    }

    /// Tasks the policy names, minus exclusions and canceled ones, by number.
    static func eligibleTasks(_ source: ProjectionSource, policy: PublicationPolicy, all: Bool) -> [PublishableTask] {
        source.tasks
            .filter { item in
                item.task.projectId == source.project.id && item.bucket != .canceled
                    && (all || policy.selectedTaskIds.contains(item.task.id))
                    && !policy.excludes(ItemKey.task(item.task.id))
                    && source.publicIds[ItemKey.task(item.task.id)] != nil
            }
            .sorted { $0.task.number < $1.task.number }
    }

    static func task(of item: PublishableTask, source: ProjectionSource, withDates: Bool)
        -> Identified<TaskPayload>?
    {
        let task = item.task
        guard let publicId = source.publicIds[ItemKey.task(task.id)],
            let title = PortalWire.line(task.title, max: 200)
        else { return nil }
        return Identified(
            id: publicId,
            payload: TaskPayload(
                projectId: source.link.publicId, title: title, status: status(of: item.bucket),
                // The planned end, or the planned day: a forecast. A deadline is a promise and travels on the schedule.
                estimatedDate: withDates ? (task.plannedEndDate ?? task.plannedDate)?.iso : nil))
    }

    /// The activities the outside may see, each in the version that is out, newest first.
    static func visibleActivities(_ source: ProjectionSource, policy: PublicationPolicy) -> [WorkActivity] {
        source.activities
            .filter { !policy.excludes(ItemKey.activity($0.id)) }
            .compactMap(\.external)
            .filter { $0.projectId == source.project.id || $0.additionalProjectIds.contains(source.project.id) }
            .sorted { ($1.occurredAt, $0.publicId) < ($0.occurredAt, $1.publicId) }
    }

    static func activities(
        _ source: ProjectionSource, policy: PublicationPolicy, listedTasks: Set<TaskItem.ID>
    ) -> [Identified<ActivityPayload>] {
        visibleActivities(source, policy: policy).compactMap { activity in
            guard let title = PortalWire.line(activity.title, max: 200) else { return nil }
            // Its own project when that one shows activities; this one otherwise. Same answer in every document.
            let named = ([activity.projectId].compactMap { $0 } + activity.additionalProjectIds)
                .compactMap { source.activityProjects[$0] }
            let main = named.first ?? source.link.publicId
            var others: [String] = []
            for id in named where id != main && !others.contains(id) { others.append(id) }
            let duration = activity.durationMinutes.flatMap { (1...1440).contains($0) ? $0 : nil }
            return Identified(
                id: activity.publicId,
                payload: ActivityPayload(
                    projectId: main, additionalProjectIds: others.isEmpty ? nil : Array(others.prefix(10)),
                    taskId: activity.taskIds.first(where: listedTasks.contains).flatMap {
                        source.publicIds[ItemKey.task($0)]
                    },
                    title: title, type: activity.kind.rawValue,
                    description: PortalWire.line(activity.publicDescription, max: 4000),
                    state: activity.state.rawValue, outcome: activity.outcome.map(outcome),
                    occurredOn: activity.day.iso,
                    durationMinutes: policy.allows(.activityDuration) ? duration : nil,
                    corrected: activity.editorial == .corrected ? true : nil))
        }
    }

    static func outcome(_ outcome: WorkActivity.Outcome) -> String {
        outcome == .meetingHeld ? "meeting_held" : outcome.rawValue
    }

    /// Open tasks, the ones with a date first. Titles only: a date here would read as a promise.
    static func nextSteps(_ eligible: [PublishableTask]) -> [String] {
        eligible
            .filter { $0.bucket != .done }
            .sorted {
                (($0.task.dueDate ?? $0.task.plannedDate)?.iso ?? "9", $0.task.number)
                    < (($1.task.dueDate ?? $1.task.plannedDate)?.iso ?? "9", $1.task.number)
            }
            .prefix(nextStepLimit)
            .compactMap { PortalWire.line($0.task.title, max: 300) }
    }

    /// The external schedule at one of its three levels. Choosing a level is what
    /// authorizes the dates of what it shows. Capacity, personal commitments and anything of another
    /// project have no way in: they are not in the source.
    static func schedule(_ source: ProjectionSource, policy: PublicationPolicy, detail: ScheduleDetail)
        -> [Identified<ScheduleItemPayload>]
    {
        let project = source.link.publicId
        var items: [Identified<ScheduleItemPayload>] = []
        func note(_ key: String) -> String? {
            policy.allows(.forecastNotes)
                ? PortalWire.line(source.forecastNotes[key], max: ForecastNote.maxLength) : nil
        }
        for milestone in source.milestones
        where milestone.projectId == source.project.id && !policy.excludes(ItemKey.milestone(milestone.id)) {
            guard let publicId = source.publicIds[ItemKey.milestone(milestone.id)],
                let title = PortalWire.line(milestone.title, max: 200)
            else { continue }
            items.append(
                Identified(
                    id: publicId,
                    payload: ScheduleItemPayload(
                        projectId: project, kind: "milestone", title: title, start: milestone.day.iso,
                        dateKind: milestone.isFixed ? "fixed" : "estimate", done: false, detail: "milestones",
                        note: note(ItemKey.milestone(milestone.id)))))
        }
        if detail != .milestones {
            for item in eligibleTasks(source, policy: policy, all: detail == .allTasks) {
                let task = item.task
                guard let publicId = source.publicIds[ItemKey.task(task.id)],
                    let title = PortalWire.line(task.title, max: 200),
                    let start = task.plannedDate ?? task.dueDate
                else { continue }
                // Planned days make a bar; a single planned day or a bare deadline is a point.
                let end = task.plannedDate == nil ? nil : task.plannedEndDate.map { max($0, start) }
                items.append(
                    Identified(
                        id: publicId,
                        payload: ScheduleItemPayload(
                            projectId: project, kind: end == nil ? "delivery" : "interval", title: title,
                            start: start.iso, end: end?.iso,
                            // Planned days marked fixed, or a deadline with no plan: both were promised.
                            dateKind: task.plannedDate == nil || task.isPlanFixed ? "fixed" : "estimate",
                            done: item.bucket == .done,
                            detail: policy.selectedTaskIds.contains(task.id) ? "selected" : "all",
                            note: note(ItemKey.task(task.id)))))
            }
        }
        if policy.allows(.meetings) {
            for activity in visibleActivities(source, policy: policy)
            where activity.kind == .meeting && activity.state != .canceled {
                guard let title = PortalWire.line(activity.title, max: 200) else { continue }
                items.append(
                    Identified(
                        id: activity.publicId,
                        payload: ScheduleItemPayload(
                            projectId: project, kind: "meeting", title: title, start: activity.day.iso,
                            dateKind: "fixed", done: activity.state == .done, detail: "milestones")))
            }
        }
        return items.sorted {
            ($0.payload.start, $0.payload.kind, $0.payload.title, $0.id)
                < ($1.payload.start, $1.payload.kind, $1.payload.title, $1.id)
        }
    }

    /// A line exists only when both ends are task items of this schedule and the relation itself was allowed.
    static func dependencies(_ source: ProjectionSource, schedule: [Identified<ScheduleItemPayload>])
        -> [Identified<DependencyPayload>]
    {
        let onSchedule = Set(
            schedule.filter { $0.payload.kind != "milestone" && $0.payload.kind != "meeting" }.map(\.id))
        return source.dependencies.compactMap { edge -> Identified<DependencyPayload>? in
            guard let from = source.publicIds[ItemKey.task(edge.predecessorId)],
                let to = source.publicIds[ItemKey.task(edge.successorId)], onSchedule.contains(from),
                onSchedule.contains(to), from != to
            else { return nil }
            return Identified(
                id: dependencyID(from: from, to: to),
                payload: DependencyPayload(projectId: source.link.publicId, fromId: from, toId: to))
        }.sorted { ($0.payload.fromId, $0.payload.toId) < ($1.payload.fromId, $1.payload.toId) }
    }

    /// Stable id of the line between two items: the same pair always gets the same id.
    public static func dependencyID(from: String, to: String) -> String {
        let digest = SHA256.hash(data: Data("\(from)>\(to)".utf8))
        return "dep-" + digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Reports

public struct ReportLine: Codable, Equatable, Sendable {
    public var activityPublicId: String
    public var title: String
    public var description: String
    public var kind: String
    public var outcome: String?
    public var durationMinutes: Int?
    /// The assistant's rewording, kept only while the owner reviews the draft. Facts stay above.
    public var wording: String?

    public init(
        activityPublicId: String, title: String, description: String, kind: String, outcome: String? = nil,
        durationMinutes: Int? = nil, wording: String? = nil
    ) {
        self.activityPublicId = activityPublicId
        self.title = title
        self.description = description
        self.kind = kind
        self.outcome = outcome
        self.durationMinutes = durationMinutes
        self.wording = wording
    }
}

public struct ReportProject: Codable, Equatable, Sendable {
    public var projectPublicId: String
    public var name: String
    public var lines: [ReportLine]

    public init(projectPublicId: String, name: String, lines: [ReportLine]) {
        self.projectPublicId = projectPublicId
        self.name = name
        self.lines = lines
    }
}

public struct ReportDay: Codable, Equatable, Sendable {
    public var day: String
    public var projects: [ReportProject]

    public init(day: String, projects: [ReportProject]) {
        self.day = day
        self.projects = projects
    }
}

/// A report as kept on the Mac, one version of it.
public struct ReportDocument: Codable, Equatable, Sendable {
    public var title: String
    public var periodStart: String
    public var periodEnd: String
    public var version: Int
    public var cutoffAt: Date
    public var days: [ReportDay]
    /// The provider that worded the lines, when an assistant did. Nil for the plain cut.
    public var wordedBy: String?

    public init(title: String, periodStart: String, periodEnd: String, version: Int, cutoffAt: Date, days: [ReportDay])
    {
        self.title = title
        self.periodStart = periodStart
        self.periodEnd = periodEnd
        self.version = version
        self.cutoffAt = cutoffAt
        self.days = days
    }

    /// What the portal receives: one section per day, one line per activity, and the activities as sources,
    /// so withdrawing one of them withdraws the report there too.
    public func payload(projectIds: [String]) -> ReportPayload {
        let sections = days.map { day in
            ReportSection(
                heading: Self.heading(day.day),
                items: day.projects.flatMap { project in
                    project.lines.compactMap { line in PortalWire.line("\(project.name): \(line.clientText)", max: 1000)
                    }
                }.prefix(100).map { $0 })
        }
        let sources = days.flatMap { $0.projects.flatMap { $0.lines.map(\.activityPublicId) } }
        return ReportPayload(
            projectIds: Array(projectIds.prefix(50)), title: PortalWire.line(title, max: 200) ?? "Relatório",
            cadence: "custom", period: ReportPeriod(from: periodStart, to: periodEnd), version: version,
            cutoffAt: cutoffAt,
            // An empty period still says so; the portal needs one section.
            sections: sections.isEmpty
                ? [ReportSection(heading: "Nenhuma atividade publicada no período", items: [])]
                : Array(sections.prefix(30)),
            sources: sources.isEmpty ? nil : Array(sources.prefix(500)).map { ReportSource(kind: "activity", id: $0) })
    }

    static let months = [
        "janeiro", "fevereiro", "março", "abril", "maio", "junho", "julho", "agosto", "setembro", "outubro",
        "novembro", "dezembro",
    ]

    /// "3 de dezembro de 2026", the same on every Mac whatever its language.
    public static func heading(_ iso: String) -> String {
        let parts = iso.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]) else { return iso }
        return "\(parts[2]) de \(months[parts[1] - 1]) de \(parts[0])"
    }
}

/// The deterministic summary: what was published as done, by day and by project, with no wording added.
/// With no AI, this is the report. It reads projections, so it cannot say more than they do.
public enum ReportBuilder {
    /// - Parameter projects: the document of each project in scope.
    public static func document(
        title: String, from start: Day, through end: Day, version: Int, cutoffAt: Date, projects: [ProjectDocument]
    ) -> ReportDocument {
        var byDay: [String: [ReportProject]] = [:]
        for document in projects.sorted(by: { ($0.project.name, $0.projectId) < ($1.project.name, $1.projectId) }) {
            let done = document.activities.filter {
                $0.payload.state == "done" && $0.payload.occurredOn >= start.iso && $0.payload.occurredOn <= end.iso
            }
            for (day, activities) in Dictionary(grouping: done, by: \.payload.occurredOn) {
                let lines = activities.sorted { ($0.payload.title, $0.id) < ($1.payload.title, $1.id) }.map {
                    ReportLine(
                        activityPublicId: $0.id, title: $0.payload.title, description: $0.payload.description ?? "",
                        kind: $0.payload.type, outcome: $0.payload.outcome, durationMinutes: $0.payload.durationMinutes)
                }
                byDay[day, default: []].append(
                    ReportProject(projectPublicId: document.projectId, name: document.project.name, lines: lines))
            }
        }
        // A day or a project with nothing published is simply absent. Absence is not "no work".
        return ReportDocument(
            title: title, periodStart: start.iso, periodEnd: end.iso, version: version, cutoffAt: cutoffAt,
            days: byDay.keys.sorted().map { ReportDay(day: $0, projects: byDay[$0] ?? []) })
    }
}

// MARK: - Access

extension PortalMembership {
    /// The person's scope on the portal: the published projects they may open and, for each, what its policy
    /// lets out. The joined view only decides which pages the person sees; the portal filters every item by
    /// the entry of its own projects, so a wider policy on one project never opens another.
    /// - Parameter projects: public id and policy of each of the person's projects that is published.
    public func scope(projects: [(publicId: String, policy: PublicationPolicy)]) -> MemberScope {
        let joined = Self.view(of: projects.map(\.policy))
        return MemberScope(
            projects: projects.map(\.publicId).sorted(), sections: joined.sections,
            scheduleDetail: joined.scheduleDetail, show: joined.show,
            byProject: projects.sorted { $0.publicId < $1.publicId }.map {
                let own = Self.view(of: [$0.policy])
                return ProjectScope(
                    project: $0.publicId, sections: own.sections, scheduleDetail: own.scheduleDetail, show: own.show)
            })
    }

    private static func view(of policies: [PublicationPolicy]) -> (
        sections: ScopeSections, scheduleDetail: String, show: ScopeShow
    ) {
        func any(_ field: PublishableField) -> Bool { policies.contains { $0.allows(field) } }
        let levels = policies.compactMap(\.scheduleDetail)
        let detail: String =
            levels.contains(.allTasks) ? "all" : levels.contains(.selectedTasks) ? "selected" : "milestones"
        return (
            ScopeSections(activities: any(.activities), schedule: !levels.isEmpty, reports: any(.reports)), detail,
            ScopeShow(
                durations: any(.activityDuration), estimatedDates: any(.dates), dependencies: any(.dependencies),
                meetings: any(.meetings), progress: any(.progress), forecastNotes: any(.forecastNotes))
        )
    }

    /// `enabled`, `suspended` or `revoked`, as the portal names them.
    public var access: String {
        switch state {
        case .suspended: "suspended"
        case .revoked: "revoked"
        case .draft, .invited: "enabled"
        }
    }
}

extension ClientOrganization {
    /// The client as the portal knows it. The address segment follows the portal's rule: 3 to 40 lowercase
    /// letters, digits and hyphens, starting and ending with a letter or a digit.
    public var payload: ClientPayload {
        var slug = String(Self.slug(from: slug.isEmpty ? name : slug).prefix(40))
        while slug.hasSuffix("-") { slug.removeLast() }
        if slug.count < 3 { slug = (slug.isEmpty ? "" : slug + "-") + publicId.prefix(8) }
        return ClientPayload(
            slug: slug, name: PortalWire.line(displayBrand, max: 120) ?? PortalWire.line(name, max: 120) ?? slug,
            timezone: timeZoneIdentifier,
            logo: logo.flatMap { data in
                (try? ClientLogo.checked(data)).flatMap { ClientLogo.contentType(of: $0) }.map {
                    LogoPayload(contentType: $0, data: data.base64EncodedString())
                }
            })
    }
}
