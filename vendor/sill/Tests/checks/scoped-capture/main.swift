import Foundation

final class FakeStream: ScopedCaptureStream, @unchecked Sendable {
    private typealias Completion = @Sendable (Error?) -> Void
    private let lock = NSLock()
    private let startRelease = DispatchSemaphore(value: 0)
    private let delayed: Bool
    private var start: Completion?
    private var stop: Completion?
    private var retirements = 0

    init(delayed: Bool = false) { self.delayed = delayed }

    var retirementCount: Int { lock.withLock { retirements } }
    var stopPending: Bool { lock.withLock { stop != nil } }

    func startCapture(completionHandler: (@Sendable (Error?) -> Void)?) {
        guard delayed else {
            completionHandler?(nil)
            completionHandler?(nil)
            return
        }
        lock.withLock { start = completionHandler }
        startRelease.wait()
    }

    func stopCapture(completionHandler: (@Sendable (Error?) -> Void)?) {
        guard let completionHandler else {
            lock.withLock { retirements += 1 }
            return
        }
        if delayed { lock.withLock { stop = completionHandler } }
        else { completionHandler(nil) }
    }

    func finishStart() {
        let completion = lock.withLock { start }
        precondition(completion != nil)
        completion?(nil)
        completion?(nil)
        startRelease.signal()
    }

    func finishStop() {
        let completion = lock.withLock { stop }
        precondition(completion != nil)
        completion?(nil)
        completion?(nil)
    }
}

let clock = ContinuousClock()
let active = FakeStream()
try await active.startScopedCapture(until: clock.now + .seconds(1))
await active.stopScopedCapture(until: clock.now + .seconds(1))
precondition(active.retirementCount == 0)

// Start itself is blocked and the stop completion never comes while the caller waits.
// Both waits return by their monotonic deadline. Late results refer only to the old stream.
let old = FakeStream(delayed: true)
let began = clock.now
do {
    try await old.startScopedCapture(until: clock.now + .milliseconds(120))
    preconditionFailure("A hung start succeeded")
} catch {}
precondition(began.duration(to: clock.now) < .seconds(1))
let stopBegan = clock.now
await old.stopScopedCapture(until: clock.now + .milliseconds(120))
precondition(stopBegan.duration(to: clock.now) < .seconds(1) && old.stopPending)

let successor = FakeStream()
try await successor.startScopedCapture(until: clock.now + .seconds(1))
old.finishStart()
old.finishStop()
let retirementDeadline = clock.now + .seconds(1)
while old.retirementCount < 2 && clock.now < retirementDeadline {
    try await Task.sleep(for: .milliseconds(5))
}
precondition(old.retirementCount == 2 && successor.retirementCount == 0)
print("Scoped capture: normal return, hung start and stop, and fenced late completions passed.")
