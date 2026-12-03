import Foundation

/// A finite backoff for an interrupted scoped stream. The owner revalidates the exact grant,
/// window and capture permission around every pause and attempt.
struct ScopedCaptureRecovery {
    private var attempt = 0
    private var recoveredAt: TimeInterval?
    static let stableDuration: TimeInterval = 30
    private static let delays: [TimeInterval] = [0.25, 0.5, 1, 2, 4, 8]

    static func permits(errorDomain: String, code: Int) -> Bool {
        errorDomain == "com.apple.ScreenCaptureKit.SCStreamErrorDomain" &&
            [-3802, -3804, -3805, -3811, -3821].contains(code)
    }

    mutating func nextDelay(current: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TimeInterval? {
        guard current, now.isFinite else { return nil }
        if let recoveredAt, now - recoveredAt >= Self.stableDuration { attempt = 0 }
        recoveredAt = nil
        guard attempt < Self.delays.count else { return nil }
        defer { attempt += 1 }
        return Self.delays[attempt]
    }

    mutating func recovered(now: TimeInterval) { recoveredAt = now.isFinite ? now : nil }
}

/// The completion-handler calls shared by ordinary and scoped window capture.
protocol ScopedCaptureStream: AnyObject, Sendable {
    func startCapture(completionHandler: (@Sendable (Error?) -> Void)?)
    func stopCapture(completionHandler: (@Sendable (Error?) -> Void)?)
}

extension ScopedCaptureStream {
    func startBoundedCapture(until requestedDeadline: ContinuousClock.Instant? = nil) async throws {
        let deadline = requestedDeadline ?? ContinuousClock.now + .seconds(5)
        do {
            try await ScopedCaptureWait.run(until: deadline, begin: { completion in
                if ContinuousClock.now < deadline { self.startCapture(completionHandler: completion) }
            }, lateSuccess: { [weak self] in self?.retireCapture() })
        } catch let error as ScopedCaptureWait.TimedOut {
            // Even if the framework never reports the result, try to stop this stream. A start
            // that succeeds later gets another stop because the first can precede that success.
            retireCapture()
            throw error
        }
    }

    func stopBoundedCapture(until requestedDeadline: ContinuousClock.Instant? = nil) async {
        let deadline = requestedDeadline ?? ContinuousClock.now + .seconds(3)
        try? await ScopedCaptureWait.run(until: deadline, begin: { self.stopCapture(completionHandler: $0) })
    }

    private func retireCapture() {
        DispatchQueue.global().async { self.stopCapture(completionHandler: nil) }
    }
}

private final class ScopedCaptureWait: @unchecked Sendable {
    struct TimedOut: Error {}

    private typealias Continuation = CheckedContinuation<Void, Error>
    private enum State {
        case pending(Continuation)
        case expired
        case finished
    }

    private let lock = NSLock()
    private var state: State
    private let deadline: ContinuousClock.Instant

    private init(_ continuation: Continuation, deadline: ContinuousClock.Instant) {
        state = .pending(continuation)
        self.deadline = deadline
    }

    static func run(until deadline: ContinuousClock.Instant,
                    begin: @escaping @Sendable (@escaping @Sendable (Error?) -> Void) -> Void,
                    lateSuccess: @escaping @Sendable () -> Void = {}) async throws {
        try await withCheckedThrowingContinuation { continuation in
            let wait = ScopedCaptureWait(continuation, deadline: deadline)
            Task.detached {
                try? await Task.sleep(until: deadline, clock: .continuous)
                wait.expire()
            }
            // A slow framework entry point must also be unable to hold up the caller.
            DispatchQueue.global(qos: .userInitiated).async {
                begin { error in
                    if wait.complete(error) { lateSuccess() }
                }
            }
        }
    }

    private func expire() {
        let continuation = lock.withLock { () -> Continuation? in
            guard case .pending(let continuation) = state else { return nil }
            state = .expired
            return continuation
        }
        continuation?.resume(throwing: TimedOut())
    }

    private func complete(_ error: Error?) -> Bool {
        let (continuation, expired) = lock.withLock { () -> (Continuation?, Bool) in
            switch state {
            case .pending(let continuation):
                state = .finished
                return (continuation, ContinuousClock.now >= deadline)
            case .expired:
                state = .finished
                return (nil, true)
            case .finished:
                return (nil, false)
            }
        }
        if expired {
            continuation?.resume(throwing: TimedOut())
        } else if let error {
            continuation?.resume(throwing: error)
        } else {
            continuation?.resume()
        }
        return expired && error == nil
    }
}
