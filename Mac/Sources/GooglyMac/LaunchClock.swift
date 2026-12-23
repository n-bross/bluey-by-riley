import AppKit
import OSLog

/// How long the app takes to start, for the log:
/// `log show --last 5m --info --predicate 'subsystem == "co.visionairy.googly.mac" AND category == "launch"'`
enum LaunchClock {
    private static let log = Logger(subsystem: "co.visionairy.googly.mac", category: "launch")

    /// When macOS started this process.
    private static let started: Date = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0 else { return Date() }
        let time = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000)
    }()

    static func mark(_ step: String) {
        let milliseconds = Int(Date().timeIntervalSince(started) * 1000)
        log.notice("\(milliseconds, privacy: .public) ms \(step, privacy: .public)")
        if CommandLine.arguments.contains("--launch-times") { print("\(milliseconds) ms \(step)"); fflush(stdout) }
    }

    /// Runs once what is on screen now has been drawn, so slow extras never hold up the window.
    @MainActor
    static func afterFirstFrame(_ work: @escaping @MainActor () -> Void) {
        CATransaction.flush()
        DispatchQueue.main.async { MainActor.assumeIsolated(work) }
    }

    /// True when macOS opened the app at login; then it stays in the menu bar.
    @MainActor
    static var atLogin: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}
