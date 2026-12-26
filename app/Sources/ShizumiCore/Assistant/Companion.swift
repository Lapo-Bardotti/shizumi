import Foundation
import ShizumiLocalization

/// How the companion may speak up. Accountability the person configures, not surveillance.
public struct FollowPreferences: Equatable, Codable, Sendable {
    public enum Frequency: String, Codable, Sendable, CaseIterable {
        case daily, weekly
    }

    public enum Intensity: String, Codable, Sendable, CaseIterable {
        /// The briefing and what is urgent, nothing else.
        case discreet
        case regular
        /// Also reminds of time reserved today for work that has not started.
        case active
    }

    public var isEnabled: Bool
    public var frequency: Frequency
    public var intensity: Intensity
    /// Minutes from midnight. Quiet hours may cross midnight.
    public var quietStart: Int
    public var quietEnd: Int
    /// Proactive notices a day that are not urgent.
    public var dailyCap: Int
    /// Weekday of the weekly briefing, 1 for Sunday.
    public var weeklyDay: Int
    public var pausedProjects: Set<Project.ID>
    public var pausedUntil: Date?

    public init(
        isEnabled: Bool = true, frequency: Frequency = .daily, intensity: Intensity = .regular,
        quietStart: Int = 20 * 60,
        quietEnd: Int = 8 * 60, dailyCap: Int = 2, weeklyDay: Int = 2, pausedProjects: Set<Project.ID> = [],
        pausedUntil: Date? = nil
    ) {
        self.isEnabled = isEnabled
        self.frequency = frequency
        self.intensity = intensity
        self.quietStart = quietStart
        self.quietEnd = quietEnd
        self.dailyCap = dailyCap
        self.weeklyDay = weeklyDay
        self.pausedProjects = pausedProjects
        self.pausedUntil = pausedUntil
    }

    public func isQuiet(minute: Int) -> Bool {
        quietStart <= quietEnd ? (quietStart..<quietEnd).contains(minute) : minute >= quietStart || minute < quietEnd
    }
}

/// One thing worth saying, built from the records. The text states a fact and offers a choice; it
/// never scores the person or reads silence as idleness.
public struct Nudge: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case briefing, overdue, deadline, blocked, reserved
    }

    /// Stable name of the subject: "deadline:<task>". Dismissing or muting applies to it.
    public var topic: String
    public var kind: Kind
    public var taskId: TaskItem.ID?
    public var projectId: Project.ID?
    /// Urgent notices are not counted in the daily cap. Urgency is the person's own mark: priority P1.
    public var isUrgent: Bool
    public var message: String
    /// The state of the fact the notice is about. A dismissed notice returns only when this changes.
    public var fact: String

    public init(
        topic: String, kind: Kind, taskId: TaskItem.ID?, projectId: Project.ID?, isUrgent: Bool, message: String,
        fact: String
    ) {
        self.topic = topic
        self.kind = kind
        self.taskId = taskId
        self.projectId = projectId
        self.isUrgent = isUrgent
        self.message = message
        self.fact = fact
    }

    public var id: String { topic }
}

/// What the person did with a notice, and that it was shown.
public struct NudgeRecord: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<NudgeRecord>

    public enum State: String, Codable, Sendable {
        case shown, dismissed, snoozed
        /// "Do not remind me of this subject."
        case muted
    }

    public var id: ID
    public var workspaceId: Workspace.ID
    public var topic: String
    public var fact: String
    public var state: State
    public var isUrgent: Bool
    /// The day it was first shown.
    public var day: Day
    /// For a snooze: when it may come back.
    public var until: Date?
    public var updatedAt: Date

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, topic: String, fact: String, state: State = .shown,
        isUrgent: Bool = false, day: Day, until: Date? = nil, updatedAt: Date
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.topic = topic
        self.fact = fact
        self.state = state
        self.isUrgent = isUrgent
        self.day = day
        self.until = until
        self.updatedAt = updatedAt
    }
}

public enum CompanionEngine {
    public struct Delivery: Equatable, Sendable {
        /// What to show now: the ones already shown today plus the new ones that fit.
        public var nudges: [Nudge]
        /// Topics in `nudges` that were not shown before and have to be recorded.
        public var new: [Nudge]
        /// Notices kept for the next review because the daily cap was reached. They are grouped, not repeated.
        public var held: Int
    }

    /// Everything the records would justify saying today, before any preference is applied.
    public static func candidates(
        tasks: [ScheduledTask], blocks: [TimeBlock], pendingProposals: Int, today: Day, in calendar: Calendar
    ) -> [Nudge] {
        let open = tasks.filter(\.isOpen)
        var result: [Nudge] = []
        func name(_ task: TaskItem) -> String { "#\(task.number) \(task.title)" }
        func short(_ day: Day) -> String {
            // In the language of the sentence around it, and without the abbreviation's full stop.
            let locale = Locale(identifier: AppLanguage.current.rawValue)
            return day.date(in: calendar).formatted(.dateTime.day().month(.abbreviated).locale(locale))
                .replacingOccurrences(of: ".", with: "")
        }

        for item in open {
            let task = item.task
            let urgent = task.priority == .p1
            if let due = task.dueDate, due < today {
                result.append(
                    Nudge(
                        topic: "overdue:\(task.id)", kind: .overdue, taskId: task.id, projectId: task.projectId,
                        isUrgent: urgent,
                        message:
                            L(
                                "{1} passou do prazo de {2}. Quer manter o plano, replanejar ou rever o prazo?",
                                name(task), short(due)),
                        fact: due.iso))
            } else if let due = task.dueDate, due <= today.adding(days: 1, in: calendar) {
                result.append(
                    Nudge(
                        topic: "deadline:\(task.id)", kind: .deadline, taskId: task.id, projectId: task.projectId,
                        isUrgent: urgent,
                        message: L("{1} vence {2}.", name(task), due == today ? L("hoje") : L("amanhã")),
                        fact: due.iso))
            }
            if let reason = task.blockedReason, item.status == .active {
                result.append(
                    Nudge(
                        topic: "blocked:\(task.id)", kind: .blocked, taskId: task.id, projectId: task.projectId,
                        isUrgent: false,
                        message:
                            L(
                                "{1} está em andamento e bloqueada: {2}. Sugiro tratar o bloqueio antes de seguir.",
                                name(task), reason),
                        fact: reason))
            }
        }
        for block in blocks where block.kind == .execution {
            guard let minutes = block.minutes(on: today, in: calendar),
                let item = open.first(where: { $0.id == block.taskId }), item.status == .notStarted
            else { continue }
            result.append(
                Nudge(
                    topic: "reserved:\(block.id)", kind: .reserved, taskId: item.id, projectId: item.task.projectId,
                    isUrgent: false,
                    message:
                        L(
                            "Você reservou {1} min hoje para {2}. Quer manter o plano ou reagendar?", minutes.count,
                            name(item.task)),
                    fact: "\(today.iso)-\(minutes.lowerBound)"))
        }

        // The briefing: counts only, and only the ones that are not zero.
        let dueToday = open.filter { $0.task.dueDate == today }.count
        let late = open.filter { ($0.task.dueDate).map { $0 < today } ?? false }.count
        let active = open.filter { $0.status == .active }.count
        var parts: [String] = []
        if dueToday > 0 {
            parts.append(dueToday == 1 ? L("1 tarefa vence hoje") : L("{1} tarefas vencem hoje", dueToday))
        }
        if late > 0 { parts.append(late == 1 ? L("1 passou do prazo") : L("{1} passaram do prazo", late)) }
        if active > 0 { parts.append(active == 1 ? L("1 em andamento") : L("{1} em andamento", active)) }
        if pendingProposals > 0 {
            parts.append(
                pendingProposals == 1
                    ? L("1 proposta aguarda sua decisão") : L("{1} propostas aguardam sua decisão", pendingProposals))
        }
        if !parts.isEmpty {
            result.insert(
                Nudge(
                    topic: "briefing", kind: .briefing, taskId: nil, projectId: nil, isUrgent: false,
                    message: L("Resumo de hoje: {1}.", parts.joined(separator: ", ")), fact: today.iso), at: 0)
        }
        return result
    }

    /// Applies quiet hours, pauses, frequency, intensity, what was dismissed, snoozed or muted, and the cap.
    public static func deliver(
        _ candidates: [Nudge], history: [NudgeRecord], preferences: FollowPreferences, now: Date, in calendar: Calendar
    ) -> Delivery {
        let nothing = Delivery(nudges: [], new: [], held: 0)
        guard preferences.isEnabled else { return nothing }
        if let until = preferences.pausedUntil, until > now { return nothing }
        let today = Day(now, in: calendar)
        let clock = calendar.dateComponents([.hour, .minute, .weekday], from: now)
        guard !preferences.isQuiet(minute: (clock.hour ?? 0) * 60 + (clock.minute ?? 0)) else { return nothing }
        let isBriefingDay = preferences.frequency == .daily || clock.weekday == preferences.weeklyDay

        // Latest record per topic.
        var last: [String: NudgeRecord] = [:]
        for record in history.sorted(by: { $0.updatedAt < $1.updatedAt }) { last[record.topic] = record }
        let shownToday = Set(
            history.filter { $0.day == today && $0.state == .shown && !$0.isUrgent && $0.topic != "briefing" }.map(
                \.topic))

        var nudges: [Nudge] = []
        var new: [Nudge] = []
        var held = 0
        var room = max(preferences.dailyCap - shownToday.count, 0)
        for nudge in candidates {
            if let project = nudge.projectId, preferences.pausedProjects.contains(project) { continue }
            if nudge.kind == .reserved, preferences.intensity != .active { continue }
            if nudge.kind == .briefing, !isBriefingDay { continue }
            // Weekly frequency and the discreet intensity leave only the briefing and what is urgent.
            if nudge.kind != .briefing, !nudge.isUrgent,
                preferences.frequency == .weekly || preferences.intensity == .discreet
            {
                continue
            }
            if let record = last[nudge.topic] {
                switch record.state {
                case .muted: continue
                // Dismissed stays dismissed until the fact itself changes.
                case .dismissed where record.fact == nudge.fact: continue
                case .snoozed where (record.until ?? .distantPast) > now: continue
                case .shown where record.fact == nudge.fact:
                    // Shown today: it stays on the list. Shown before and left unanswered: it is not
                    // repeated; it waits, grouped, for the next review.
                    if record.day == today { nudges.append(nudge) } else if nudge.kind != .briefing { held += 1 }
                    continue
                default: break
                }
            }
            if nudge.kind == .briefing || nudge.isUrgent {
                nudges.append(nudge)
                new.append(nudge)
            } else if room > 0 {
                room -= 1
                nudges.append(nudge)
                new.append(nudge)
            } else {
                held += 1
            }
        }
        return Delivery(nudges: nudges, new: new, held: held)
    }
}
