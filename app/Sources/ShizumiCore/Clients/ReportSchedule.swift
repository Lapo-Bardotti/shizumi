import Foundation
import ShizumiLocalization

/// A report cut by itself at the end of each week or month. It never invents content: the
/// report holds only what was already published, and a period with nothing published makes no report.
public struct ReportSchedule: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<ReportSchedule>

    public enum Cadence: String, Codable, Sendable, CaseIterable {
        /// The week that ended, following the calendar's first weekday.
        case weekly
        /// The calendar month that ended.
        case monthly
    }

    public enum Delivery: String, Codable, Sendable, CaseIterable {
        /// The report waits as a draft for the person to review and publish.
        case review
        /// Opt-in: published by itself, only while every gate holds. Otherwise it waits like a draft.
        case automatic
    }

    public var id: ID
    public var clientId: ClientOrganization.ID
    public var title: String
    public var projectIds: Set<Project.ID>
    public var cadence: Cadence
    public var delivery: Delivery
    /// Off pauses the schedule without losing it.
    public var isEnabled: Bool
    /// End of the last period already handled. A period is handled once, whatever came of it.
    public var lastPeriodEnd: Day?
    /// What the last run did, in words, for the screen.
    public var lastOutcome: String?
    public var createdAt: Date

    public init(
        id: ID = ID(), clientId: ClientOrganization.ID, title: String, projectIds: Set<Project.ID>,
        cadence: Cadence = .weekly, delivery: Delivery = .review, isEnabled: Bool = true, lastPeriodEnd: Day? = nil,
        lastOutcome: String? = nil, createdAt: Date
    ) {
        self.id = id
        self.clientId = clientId
        self.title = title
        self.projectIds = projectIds
        self.cadence = cadence
        self.delivery = delivery
        self.isEnabled = isEnabled
        self.lastPeriodEnd = lastPeriodEnd
        self.lastOutcome = lastOutcome
        self.createdAt = createdAt
    }

    /// The last period that ended before `today`, if it was not handled yet.
    public func duePeriod(today: Day, calendar: Calendar) -> ClosedRange<Day>? {
        guard isEnabled, let period = cadence.lastClosedPeriod(before: today, calendar: calendar) else { return nil }
        if let lastPeriodEnd, lastPeriodEnd >= period.upperBound { return nil }
        // A schedule only reports periods that ended after it was written.
        guard period.upperBound >= Day(createdAt, in: calendar).adding(days: -1, in: calendar) else { return nil }
        return period
    }
}

extension ReportSchedule.Cadence {
    public func lastClosedPeriod(before today: Day, calendar: Calendar) -> ClosedRange<Day>? {
        let component: Calendar.Component = self == .weekly ? .weekOfYear : .month
        guard let current = calendar.dateInterval(of: component, for: today.date(in: calendar)),
            let previous = calendar.dateInterval(of: component, for: current.start.addingTimeInterval(-1))
        else { return nil }
        return Day(previous.start, in: calendar)...Day(previous.end.addingTimeInterval(-1), in: calendar)
    }
}

/// The gates an automatic publication must pass. Anything held goes to review with the reasons.
public enum ReportAutoPublish {
    /// - Parameter policies: every policy of the client, the project-wide ones and each person's own.
    public static func blockers(
        report: ClientReport, schedule: ReportSchedule, client: ClientOrganization, members: [PortalMembership],
        policies: [PublicationPolicy], now: Date
    ) -> [String] {
        var reasons: [String] = []
        if client.status != .active { reasons.append(L("O cliente não está ativo.")) }
        let dropped = schedule.projectIds.subtracting(report.projectIds)
        if !dropped.isEmpty {
            reasons.append(L("Um projeto da programação não permite mais relatórios. Revise o escopo."))
        }
        let audience = members.filter { reads(report, $0, client: client, policies: policies, now: now) }
        if audience.isEmpty { reasons.append(L("Ninguém com acesso ativo veria este relatório.")) }
        return reasons
    }

    /// Whether this person would read the report on the portal right now. Asked again before every send, from
    /// the current accesses and policies, so someone removed or narrowed since the schedule was written is out.
    /// Same rule as the portal: every project of the report must open reports and activities (its lines) for
    /// them, each through the project's policy narrowed by the person's own (intersection).
    public static func reads(
        _ report: ClientReport, _ member: PortalMembership, client: ClientOrganization,
        policies: [PublicationPolicy], now: Date
    ) -> Bool {
        guard member.clientId == client.id, member.state == .invited, member.expiresAt.map({ $0 > now }) ?? true,
            !report.projectIds.isEmpty, report.projectIds.isSubset(of: member.projectIds)
        else { return false }
        return report.projectIds.allSatisfy { project in
            let shared = policies.first { $0.projectId == project && $0.membershipId == nil }
            let own = policies.first { $0.projectId == project && $0.membershipId == member.id }
            guard let effective = shared?.narrowed(by: own) else { return false }
            return effective.allows(.reports) && effective.allows(.activities)
        }
    }
}
