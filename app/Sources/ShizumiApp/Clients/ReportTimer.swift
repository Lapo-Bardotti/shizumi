import Foundation

/// Wakes the app now and then to cut the client reports that came due while it stays open.
/// Behind a protocol: tests fire a fake by hand, with their own clock, and never touch the system scheduler.
@MainActor
public protocol ReportTimer: AnyObject {
    /// Calls `fire` from time to time until `stop`. Starting again replaces the previous work.
    func start(_ fire: @escaping @MainActor @Sendable () async -> Void)
    func stop()
}

/// The system's `NSBackgroundActivityScheduler`: about once an hour, at a moment macOS picks for energy, while
/// the app runs. With the app closed nothing fires; the catch-up at launch cuts what waited, once.
@MainActor
public final class SystemReportTimer: ReportTimer {
    private let interval: TimeInterval
    /// A fresh one per start: an invalidated scheduler is not scheduled again.
    private var scheduler: NSBackgroundActivityScheduler?

    public init(interval: TimeInterval = 3600) { self.interval = interval }

    public func start(_ fire: @escaping @MainActor @Sendable () async -> Void) {
        stop()
        let scheduler = NSBackgroundActivityScheduler(identifier: "app.shizumi.mac.client-reports")
        scheduler.repeats = true
        scheduler.interval = interval
        scheduler.tolerance = interval / 4
        scheduler.qualityOfService = .utility
        scheduler.schedule { done in
            Task { @MainActor in
                await fire()
                done(.finished)
            }
        }
        self.scheduler = scheduler
    }

    public func stop() {
        scheduler?.invalidate()
        scheduler = nil
    }
}
