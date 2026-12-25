import Foundation

/// Writes the schedule as an iCalendar file (RFC 5545) that other calendars can import.
public enum ICSExporter {
    public struct Event: Equatable, Sendable {
        public enum When: Equatable, Sendable {
            case allDay(Day, through: Day)
            case timed(Date, until: Date)
        }

        /// Stable across exports, so importing twice updates the event instead of duplicating it.
        public var uid: String
        public var summary: String
        public var when: When

        public init(uid: String, summary: String, when: When) {
            self.uid = uid
            self.summary = summary
            self.when = when
        }
    }

    /// Everything dated, once each: blocks as intervals, deadlines, milestones and planned days as all-day events.
    public static func events(
        tasks: [TaskItem], milestones: [Milestone], blocks: [TimeBlock]
    ) -> [Event] {
        var result: [Event] = []
        let titles = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0.title) })
        for block in blocks {
            let summary = block.taskId.flatMap { titles[$0] } ?? block.title
            if let start = block.startDay, let end = block.endDay {
                result.append(Event(uid: "block-\(block.id)", summary: summary, when: .allDay(start, through: end)))
            } else if let start = block.startsAt, let end = block.endsAt {
                result.append(Event(uid: "block-\(block.id)", summary: summary, when: .timed(start, until: end)))
            }
        }
        let blocked = Set(blocks.compactMap(\.taskId))
        for task in tasks {
            if let due = task.dueDate {
                result.append(
                    Event(uid: "due-\(task.id)", summary: "Prazo: \(task.title)", when: .allDay(due, through: due)))
            }
            // A task with reserved blocks is already on the calendar through them.
            if let span = task.plannedDays, !blocked.contains(task.id) {
                result.append(
                    Event(uid: "plan-\(task.id)", summary: task.title, when: .allDay(span.start, through: span.end)))
            }
        }
        for milestone in milestones {
            result.append(
                Event(
                    uid: "milestone-\(milestone.id)", summary: "Marco: \(milestone.title)",
                    when: .allDay(milestone.day, through: milestone.day)))
        }
        return result
    }

    public static func calendar(_ events: [Event], now: Date) -> String {
        var lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Shizumi//Schedule//PT", "CALSCALE:GREGORIAN"]
        let utc = Calendar.gregorianUTC
        for event in events {
            lines += ["BEGIN:VEVENT", "UID:\(event.uid)@shizumi.app", "DTSTAMP:\(stamp(now))"]
            switch event.when {
            case .allDay(let start, let end):
                // DTEND is exclusive for all-day events.
                lines.append("DTSTART;VALUE=DATE:\(compact(start))")
                lines.append("DTEND;VALUE=DATE:\(compact(end.adding(days: 1, in: utc)))")
            case .timed(let start, let end):
                lines.append("DTSTART:\(stamp(start))")
                lines.append("DTEND:\(stamp(end))")
            }
            lines += ["SUMMARY:\(escape(event.summary))", "END:VEVENT"]
        }
        lines.append("END:VCALENDAR")
        return lines.map(fold).joined(separator: "\r\n") + "\r\n"
    }

    static func compact(_ day: Day) -> String { day.iso.replacingOccurrences(of: "-", with: "") }

    static func stamp(_ date: Date) -> String {
        let parts = Calendar.gregorianUTC.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d%02d%02dT%02d%02d%02dZ", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0,
            parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\r\n", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    /// Lines longer than 75 octets continue on the next line after a space, without splitting a character.
    static func fold(_ line: String) -> String {
        var pieces: [String] = []
        var current = ""
        var size = 0
        for character in line {
            let bytes = String(character).utf8.count
            // Continuation lines start with a space, which counts toward their 75 octets.
            if size + bytes > 75 {
                pieces.append(current)
                current = " "
                size = 1
            }
            current.append(character)
            size += bytes
        }
        pieces.append(current)
        return pieces.joined(separator: "\r\n")
    }
}

extension Calendar {
    static var gregorianUTC: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }
}
