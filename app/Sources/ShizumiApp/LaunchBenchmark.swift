import Darwin
import Foundation

/// Cold launch timing for `scripts/checks/bench-launch.sh`. With `-benchLaunch YES` the app prints, once, the
/// milliseconds from the start of its process to the turn after the first window content appeared.
@MainActor
enum LaunchBenchmark {
    private static var isDone = false

    static func markInteractive() {
        guard !isDone, UserDefaults.standard.bool(forKey: "benchLaunch") else { return }
        isDone = true
        // The next turn of the main loop, so the first layout and drawing are done.
        DispatchQueue.main.async {
            guard let started = processStart() else { return }
            print("interactive_ms=\(Int((Date().timeIntervalSince1970 - started) * 1000))")
            fflush(stdout)
        }
    }

    /// When the kernel started this process, in seconds since 1970.
    static func processStart() -> TimeInterval? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000
    }
}
