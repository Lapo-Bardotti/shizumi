import Foundation
import GRDB
import ShizumiCore
import ShizumiLocalization

/// What one scheduled run did for one schedule.
public struct ReportScheduleRun: Equatable, Sendable {
    public enum Result: Equatable, Sendable {
        /// Waits for the person to review it.
        case drafted(ClientReport.ID)
        /// Automatic delivery and every gate held.
        case published(ClientReport.ID)
        /// Automatic delivery, but a gate failed: it waits as a draft, with the reasons.
        case held(ClientReport.ID, [String])
        /// Nothing was published in the period, so no report was made.
        case empty
    }

    public var scheduleId: ReportSchedule.ID
    public var period: ClosedRange<Day>
    public var result: Result
}

extension AppDatabase {
    // MARK: Scheduled reports

    @discardableResult
    public func saveReportSchedule(_ schedule: ReportSchedule, context: ChangeContext) throws -> ReportSchedule {
        var trimmed = schedule
        trimmed.title = schedule.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.title.isEmpty else { throw WorkError.emptyTitle }
        let schedule = trimmed
        return try write("report.schedule.save") { db in
            let client = try Self.client(db, schedule.clientId)
            let linked = Set(
                try ClientProjectLink.filter(Column("clientId") == client.id).fetchAll(db).map(\.projectId))
            guard !schedule.projectIds.isEmpty, schedule.projectIds.isSubset(of: linked) else {
                throw ClientError.projectNotLinked
            }
            try schedule.save(db)
            try Self.log(
                db, context, client.workspaceId, "client", client.id.description, "report.schedule.save",
                diff: try Self.json(["delivery": [nil, schedule.delivery.rawValue]]))
            return schedule
        }
    }

    public func deleteReportSchedule(_ id: ReportSchedule.ID, context: ChangeContext) throws {
        try write("report.schedule.delete") { db in
            guard let schedule = try ReportSchedule.fetchOne(db, id: id) else { return }
            let client = try Self.client(db, schedule.clientId)
            try schedule.delete(db)
            try Self.log(db, context, client.workspaceId, "client", client.id.description, "report.schedule.delete")
        }
    }

    /// Cuts every report that is due. Each schedule runs in its own transaction, so one failure does not
    /// stop the others, and a period is marked handled in the same write that stores its report: a crash
    /// never makes two.
    public func runReportSchedules(
        for workspaceID: Workspace.ID, calendar: Calendar, context: ChangeContext
    ) throws -> [ReportScheduleRun] {
        let today = Day(context.now, in: calendar)
        let schedules = try read { db in try Self.clients(db, workspaceID).schedules }
        var runs: [ReportScheduleRun] = []
        for schedule in schedules {
            guard let period = schedule.duePeriod(today: today, calendar: calendar) else { continue }
            let result = try write("report.schedule.run") { db in
                try Self.run(db, schedule, period: period, calendar: calendar, context: context)
            }
            runs.append(ReportScheduleRun(scheduleId: schedule.id, period: period, result: result))
        }
        return runs
    }

    static func run(
        _ db: Database, _ schedule: ReportSchedule, period: ClosedRange<Day>, calendar: Calendar,
        context: ChangeContext
    ) throws -> ReportScheduleRun.Result {
        var schedule = schedule
        let client = try Self.client(db, schedule.clientId)
        let label = "\(period.lowerBound.iso) a \(period.upperBound.iso)"
        var result = ReportScheduleRun.Result.empty
        var report: ClientReport?
        do {
            report = try cutReport(
                db, for: client.id, title: "\(schedule.title) (\(label))", from: period.lowerBound,
                through: period.upperBound, projects: schedule.projectIds, context: context)
        } catch ClientError.nothingToPublish {
            report = nil
        }
        if var report, !report.document.days.isEmpty {
            try report.insert(db)
            try log(db, context, client.workspaceId, "client", client.id.description, "report.draft")
            result = .drafted(report.id)
            if schedule.delivery == .automatic {
                // Read now, inside the write that publishes: the audience is the current one, not the scheduled one.
                let members = try PortalMembership.filter(Column("clientId") == client.id).fetchAll(db)
                let policies = try PublicationPolicy.filter(Column("clientId") == client.id).fetchAll(db)
                let blockers = ReportAutoPublish.blockers(
                    report: report, schedule: schedule, client: client, members: members, policies: policies,
                    now: context.now)
                if blockers.isEmpty {
                    report.editorial = .approved
                    try publish(db, &report, context: context)
                    result = .published(report.id)
                } else {
                    result = .held(report.id, blockers)
                }
            }
        }
        schedule.lastPeriodEnd = period.upperBound
        schedule.lastOutcome =
            switch result {
            case .drafted: L("Relatório de {1} pronto para revisão.", label)
            case .published: L("Relatório de {1} publicado automaticamente.", label)
            case .held(_, let reasons):
                L("Relatório de {1} aguardando revisão: {2}", label, reasons.joined(separator: " "))
            case .empty: L("Nada publicado de {1}. Nenhum relatório criado.", label)
            }
        try schedule.update(db)
        return result
    }
}
