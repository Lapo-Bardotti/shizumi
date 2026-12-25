import Foundation
import OSLog
import UserNotifications

/// The end of a pomodoro phase, as the notification center shows it.
public struct FocusNotice: Equatable, Sendable {
    public var id: String
    public var date: Date
    public var title: String
    public var body: String

    /// One notice at a time: a new phase replaces the last one.
    public static let identifier = "focus.phase-end"
}

/// Behind a protocol so tests never touch the person's notification settings.
public protocol FocusNotifying: Sendable {
    /// Replaces the pending notice by this one; nil only clears it.
    func replace(with notice: FocusNotice?) async
}

/// The system notification center. Permission is asked the first time a phase runs.
public struct SystemFocusNotifier: FocusNotifying {
    private static let log = Logger(subsystem: "app.shizumi.mac", category: "focus")

    /// A file in the app's resources to ring with; nil keeps the system sound.
    public var soundName: String?

    public init(soundName: String? = nil) {
        self.soundName = soundName
    }

    public func replace(with notice: FocusNotice?) async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [FocusNotice.identifier])
        guard let notice else { return }
        let wait = notice.date.timeIntervalSinceNow
        guard wait > 1 else { return }
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else {
            Self.log.info("focus notices not authorized")
            return
        }
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.threadIdentifier = "focus"
        content.sound = soundName.map { UNNotificationSound(named: UNNotificationSoundName($0)) } ?? .default
        let request = UNNotificationRequest(
            identifier: notice.id, content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false))
        do { try await center.add(request) } catch {
            Self.log.error("focus notice not scheduled: \(String(describing: type(of: error)), privacy: .public)")
        }
    }
}
