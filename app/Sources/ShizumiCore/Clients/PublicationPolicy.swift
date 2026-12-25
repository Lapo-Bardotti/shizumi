import Foundation

/// What a policy can let out. Anything not listed here has no way out at all, and anything listed
/// stays private until a policy names it: a new field of a record is private by construction.
public enum PublishableField: String, Codable, Sendable, CaseIterable {
    /// The project's objective, as its public description.
    case projectDescription
    case projectStatus
    /// Accepted deliverables over the total. Never a count of cards.
    case progress
    case deliverables
    /// Titles and simplified status of the tasks the policy selects.
    case tasks
    /// Planned days and deadlines of what is published. Without it nothing carries a date.
    case dates
    case nextSteps
    case milestones
    /// Activities that went through the editorial flow.
    case activities
    case activityDuration
    /// Meetings on the external schedule.
    case meetings
    /// Dependency lines on the external schedule, only between two published items.
    case dependencies
    case reports
    /// The owner's own explanation of a changed forecast, on the schedule item it is about.
    case forecastNotes
}

/// How much of the plan the external schedule shows. No level means no schedule.
public enum ScheduleDetail: String, Codable, Sendable, CaseIterable {
    case milestones
    case selectedTasks
    case allTasks
}

/// What one audience may see of one project of one client. The default is nothing.
public struct PublicationPolicy: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<PublicationPolicy>

    public var id: ID
    public var clientId: ClientOrganization.ID
    public var projectId: Project.ID
    /// Nil is the policy for everyone with access to the project; set, it replaces it for that person.
    public var membershipId: PortalMembership.ID?
    public var allowedFields: Set<PublishableField>
    public var scheduleDetail: ScheduleDetail?
    /// Tasks chosen one by one, for the task list and for the middle level of the schedule.
    public var selectedTaskIds: Set<TaskItem.ID>
    /// When true every task of the project is eligible, minus the exclusions.
    public var includesAllTasks: Bool
    /// Items left out whatever the rest says. An exclusion wins over a general rule.
    public var excludedItems: Set<String>
    public var version: Int
    public var updatedAt: Date

    public init(
        id: ID = ID(), clientId: ClientOrganization.ID, projectId: Project.ID,
        membershipId: PortalMembership.ID? = nil, allowedFields: Set<PublishableField> = [],
        scheduleDetail: ScheduleDetail? = nil, selectedTaskIds: Set<TaskItem.ID> = [],
        includesAllTasks: Bool = false, excludedItems: Set<String> = [], version: Int = 1, updatedAt: Date
    ) {
        self.id = id
        self.clientId = clientId
        self.projectId = projectId
        self.membershipId = membershipId
        self.allowedFields = allowedFields
        self.scheduleDetail = scheduleDetail
        self.selectedTaskIds = selectedTaskIds
        self.includesAllTasks = includesAllTasks
        self.excludedItems = excludedItems
        self.version = version
        self.updatedAt = updatedAt
    }

    public func allows(_ field: PublishableField) -> Bool { allowedFields.contains(field) }

    /// True when the policy lets nothing out.
    public var isPrivate: Bool { allowedFields.isEmpty && scheduleDetail == nil }

    public func excludes(_ key: String) -> Bool { excludedItems.contains(key) }

    /// What one person may see under this project-wide policy and their own: the narrower of the two in every
    /// respect. A person's policy can take things away from them, never add what the project does not let out.
    public func narrowed(by personal: PublicationPolicy?) -> PublicationPolicy {
        guard let personal else { return self }
        var result = self
        result.membershipId = personal.membershipId
        result.allowedFields.formIntersection(personal.allowedFields)
        if let own = scheduleDetail, let theirs = personal.scheduleDetail {
            result.scheduleDetail = min(own, theirs)
        } else {
            result.scheduleDetail = nil
        }
        result.includesAllTasks = includesAllTasks && personal.includesAllTasks
        result.selectedTaskIds =
            switch (includesAllTasks, personal.includesAllTasks) {
            case (true, true): selectedTaskIds.union(personal.selectedTaskIds)
            case (true, false): personal.selectedTaskIds
            case (false, true): selectedTaskIds
            case (false, false): selectedTaskIds.intersection(personal.selectedTaskIds)
            }
        result.excludedItems.formUnion(personal.excludedItems)
        return result
    }
}

extension ScheduleDetail: Comparable {
    public static func < (lhs: ScheduleDetail, rhs: ScheduleDetail) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}

/// What of one project can be chosen item by item on the sharing screen.
public struct PublicationItems: Equatable, Sendable {
    public var tasks: [TaskItem]
    public var milestones: [Milestone]
    /// Notes about a change of forecast, by `ItemKey`.
    public var notes: [String: String]

    public init(tasks: [TaskItem] = [], milestones: [Milestone] = [], notes: [String: String] = [:]) {
        self.tasks = tasks
        self.milestones = milestones
        self.notes = notes
    }
}

/// The owner's explanation of why the forecast of a task or milestone changed. Written by
/// the owner, never generated; it goes out only on a schedule item and only when the policy lets notes out.
public enum ForecastNote {
    public static let maxLength = 500

    /// The text to keep: trimmed, nil when empty. Longer than the portal takes is refused, not cut.
    public static func checked(_ text: String) throws -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= maxLength else { throw ClientError.noteTooLong }
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Keys that name an item in exclusions and in the table of public identifiers.
public enum ItemKey {
    public static func task(_ id: TaskItem.ID) -> String { "task:\(id)" }
    public static func milestone(_ id: Milestone.ID) -> String { "milestone:\(id)" }
    public static func deliverable(_ id: Deliverable.ID) -> String { "deliverable:\(id)" }
    public static func activity(_ id: WorkActivity.ID) -> String { "activity:\(id)" }
}
