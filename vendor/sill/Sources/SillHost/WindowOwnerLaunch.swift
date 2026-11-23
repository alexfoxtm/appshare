import AppKit
import SignInVerifierCore

extension WindowOwnerLaunch {
    init?(app: NSRunningApplication) {
        guard app.processIdentifier > 0, !app.isTerminated else { return nil }
        if let date = app.launchDate {
            self = .launchServices(date)
        } else if let launch = Self.kernelLaunch(of: app) {
            self = launch
        } else {
            return nil
        }
    }

    func matches(_ app: NSRunningApplication) -> Bool {
        guard app.processIdentifier > 0, !app.isTerminated else { return false }
        switch self {
        case .launchServices(let date): return app.launchDate == date
        case .kernel: return Self.kernelLaunch(of: app) == self
        }
    }

    /// LaunchServices may omit the date for apps it did not start. Bind the kernel's start time to
    /// this AppKit instance by checking that it owns the PID on both sides of the kernel read.
    private static func kernelLaunch(of app: NSRunningApplication) -> Self? {
        let pid = app.processIdentifier
        guard NSRunningApplication(processIdentifier: pid)?.isEqual(app) == true,
              let process = ProcessRecord.identity(pid), process.startSeconds > 0, process.startMicros < 1_000_000,
              let current = NSRunningApplication(processIdentifier: pid), current.isEqual(app),
              !current.isTerminated else { return nil }
        return .kernel(seconds: process.startSeconds, microseconds: process.startMicros)
    }
}
