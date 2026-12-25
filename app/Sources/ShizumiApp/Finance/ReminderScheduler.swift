import Foundation
import OSLog
import ShizumiCore
import UserNotifications

/// Hands reminders to the system so they arrive with the app closed. Behind a protocol: tests use a fake
/// and never touch the person's notification settings.
public protocol ReminderScheduling: Sendable {
    /// Replaces every pending reminder whose id starts with `prefix` by `reminders`. An empty list clears them.
    func replace(_ reminders: [ScheduledReminder], prefix: String) async
}

/// The system notification center. Permission is asked only the first time there is something to deliver,
/// which happens only after the person turned reminders on.
public struct SystemReminderScheduler: ReminderScheduling {
    private static let log = Logger(subsystem: "app.shizumi.mac", category: "reminders")

    /// A file in the app's resources to ring with; nil keeps the system sound.
    public var soundName: String?

    public init(soundName: String? = nil) {
        self.soundName = soundName
    }

    public func replace(_ reminders: [ScheduledReminder], prefix: String) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
        center.removePendingNotificationRequests(withIdentifiers: pending)
        guard !reminders.isEmpty else { return }
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else {
            Self.log.info("reminders not authorized")
            return
        }
        for reminder in reminders {
            let content = UNMutableNotificationContent()
            content.title = reminder.title
            content.body = reminder.body
            content.threadIdentifier = prefix
            content.sound = soundName.map { UNNotificationSound(named: UNNotificationSoundName($0)) } ?? .default
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: reminder.date)
            let request = UNNotificationRequest(
                identifier: reminder.id, content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false))
            do { try await center.add(request) } catch {
                // The log names the failure and never the text, which could say how many charges are late.
                Self.log.error("reminder not scheduled: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
    }
}
