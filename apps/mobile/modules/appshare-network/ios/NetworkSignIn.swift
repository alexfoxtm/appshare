import Foundation
import UIKit

/// The embedded engine runs on its existing serial queue. Only this driver may
/// redeem a sign-in URL, and only on the main queue for the press that requested it.
final class NetworkSignIn {
    private final class Attempt {
        let id: String
        let deadline = DispatchTime.now() + .seconds(30)
        let reply: ([String: Any]) -> Void
        var handedOff = false

        init(_ id: String, _ reply: @escaping ([String: Any]) -> Void) {
            self.id = id
            self.reply = reply
        }
    }

    private let lock = NSLock()
    private var live: Attempt?
    private var retired: Set<String> = []
    private var closed = false
    private var resetting = false
    private var observers: [NSObjectProtocol] = []

    init() {
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification] {
            // Invalidate on delivery. This callback has no UIKit work and must not wait for a queue hop.
            let observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) {
                [weak self] _ in self?.leftForeground()
            }
            observers.append(observer)
        }
    }

    deinit {
        for token in observers { NotificationCenter.default.removeObserver(token) }
        cancelAll()
    }

    func restoreOnActivation() {
        let token = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.restoreWhileActive() }
        observers.append(token)
        DispatchQueue.main.async { [weak self] in self?.restoreWhileActive() }
    }

    private func restoreWhileActive() {
        guard UIApplication.shared.applicationState == .active else { return }
        let deviceName = UIDevice.current.name
        NetworkEngine.queue.async { [weak self] in
            guard let self, self.lock.withLock({ !self.closed && !self.resetting && self.live == nil }) else { return }
            NetworkEngine.restoreIfEnabled(displayName: deviceName)
        }
    }

    static func isValidRequestId(_ id: String) -> Bool {
        (1...64).contains(id.utf8.count) && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                || $0 == 45 || $0 == 95
        }
    }

    func begin(requestId: String, completion: @escaping ([String: Any]) -> Void) {
        guard Self.isValidRequestId(requestId) else { return completion(Self.failure("invalid-request")) }
        let attempt = Attempt(requestId, completion)
        let refused: [String: Any]? = lock.withLock {
            guard !closed, retired.insert(requestId).inserted else { return Self.phase("cancelled") }
            guard !resetting, live == nil else { return Self.failure("busy") }
            live = attempt
            return nil
        }
        if let refused { return completion(refused) }

        // The one deadline includes queue delays, start, login and the system handoff.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: attempt.deadline) { [weak self, weak attempt] in
            if let attempt { self?.settle(attempt, Self.phase("waiting")) }
        }
        DispatchQueue.main.async { [weak self, weak attempt] in
            guard let self, let attempt else { return }
            guard UIApplication.shared.applicationState == .active else {
                return self.settle(attempt, Self.phase("backgrounded"))
            }
            let deviceName = UIDevice.current.name
            NetworkEngine.queue.async { [weak self, weak attempt] in
                if let attempt { self?.start(attempt, deviceName: deviceName) }
            }
        }
    }

    /// The synchronous cancel can arrive before Expo dispatches its async begin.
    func cancel(requestId: String) {
        guard Self.isValidRequestId(requestId) else { return }
        let old: Attempt? = lock.withLock {
            retired.insert(requestId)
            guard live?.id == requestId, live?.handedOff == false else { return nil }
            return takeLocked()
        }
        old?.reply(Self.phase("cancelled"))
    }

    func cancelAll() {
        let old = lock.withLock {
            closed = true
            return takeLocked()
        }
        old?.reply(Self.phase("cancelled"))
    }

    private func leftForeground() {
        let old = lock.withLock { live?.handedOff == true ? nil : takeLocked() }
        old?.reply(Self.phase("backgrounded"))
    }

    /// Stop and sign-out retire older presses before joining the same engine queue.
    /// No completion, engine operation or UIKit call runs under the ownership lock.
    func performEngineReset(_ body: @escaping () -> String, reply: @escaping (String) -> Void) {
        let (admitted, old): (Bool, Attempt?) = lock.withLock {
            guard !closed, !resetting else { return (false, nil) }
            resetting = true
            return (true, takeLocked())
        }
        guard admitted else { return reply(AppShareNetworkPolicy.deny("busy")) }
        NetworkEngine.beginReset()
        old?.reply(Self.phase("cancelled"))
        NetworkEngine.queue.async {
            let answer = self.lock.withLock({ !self.closed }) ? body() : AppShareNetworkPolicy.deny("cancelled")
            NetworkEngine.endReset()
            self.lock.withLock { self.resetting = false }
            reply(answer)
        }
    }

    private func takeLocked() -> Attempt? {
        defer { live = nil }
        return live
    }

    private func settle(_ attempt: Attempt, _ reply: [String: Any]) {
        let old = lock.withLock { live === attempt ? takeLocked() : nil }
        old?.reply(reply)
    }

    private func current(_ attempt: Attempt) -> Bool {
        lock.withLock { live === attempt && !attempt.handedOff && DispatchTime.now() < attempt.deadline }
    }

    private func start(_ attempt: Attempt, deviceName: String) {
        guard current(attempt) else { return }
        let initial = NetworkEngine.statusForSignIn().status
        guard current(attempt) else { return }
        guard initial["ok"] as? Bool == true else { return settle(attempt, Self.failure("engine-error")) }
        if initial["state"] as? String == "running" { return settle(attempt, Self.phase("connected")) }
        if initial["state"] as? String == "needsApproval" { return settle(attempt, Self.phase("waiting")) }
        // A failed embedded node cannot be started again until that node has stopped.
        if initial["state"] as? String == "error" {
            guard current(attempt) else { return }
            guard NetworkEngine.manage(op: "stop")["ok"] as? Bool == true else {
                return settle(attempt, Self.failure("start-failed"))
            }
        }
        guard current(attempt) else { return }
        let displayName = NetworkEngine.isValidDisplayName(deviceName) ? deviceName : nil
        guard NetworkEngine.manage(op: "start", displayName: displayName)["ok"] as? Bool == true else {
            return settle(attempt, Self.failure("start-failed"))
        }
        observe(attempt, loginRequested: false, saved: Self.hasAccount(initial))
    }

    private static func hasAccount(_ status: [String: Any]) -> Bool {
        status["accountSaved"] as? Bool == true || (status["account"] as? String)?.isEmpty == false
    }

    private func observe(_ attempt: Attempt, loginRequested: Bool, saved: Bool) {
        guard current(attempt) else { return }
        let snapshot = NetworkEngine.statusForSignIn()
        guard current(attempt) else { return }
        guard snapshot.status["ok"] as? Bool == true else { return settle(attempt, Self.failure("engine-error")) }
        let known = saved || Self.hasAccount(snapshot.status)
        var requested = loginRequested
        switch snapshot.status["state"] as? String {
        case "running": return settle(attempt, Self.phase("connected"))
        case "needsApproval": return settle(attempt, Self.phase("waiting"))
        case "starting": break
        case "needsLogin":
            if known { return settle(attempt, Self.phase("waiting")) }
            if !requested {
                guard current(attempt) else { return }
                guard NetworkEngine.manage(op: "login")["ok"] as? Bool == true else {
                    return settle(attempt, Self.failure("login-failed"))
                }
                requested = true
            } else if let text = snapshot.authURL {
                return handOff(attempt, text)
            }
        default: return settle(attempt, Self.failure("engine-error"))
        }
        NetworkEngine.queue.asyncAfter(deadline: .now() + .seconds(1)) { [weak self, weak attempt, requested] in
            if let attempt { self?.observe(attempt, loginRequested: requested, saved: known) }
        }
    }

    private func handOff(_ attempt: Attempt, _ text: String) {
        DispatchQueue.main.async { [weak self, weak attempt] in
            guard let self, let attempt else { return }
            guard NetworkEngine.isLoginURL(text), let url = URL(string: text) else {
                return self.settle(attempt, Self.failure("invalid-login-url"))
            }
            guard UIApplication.shared.applicationState == .active else {
                return self.settle(attempt, Self.phase("backgrounded"))
            }
            let admitted = self.lock.withLock {
                guard self.live === attempt, !attempt.handedOff, DispatchTime.now() < attempt.deadline else { return false }
                attempt.handedOff = true
                return true
            }
            guard admitted else { return }
            UIApplication.shared.open(url, options: [:]) { [weak self, weak attempt] opened in
                guard let attempt else { return }
                self?.settle(attempt, opened ? Self.phase("opened") : Self.failure("browser-unavailable"))
            }
        }
    }

    private static func phase(_ phase: String) -> [String: Any] { ["ok": true, "phase": phase] }
    private static func failure(_ code: String) -> [String: Any] { ["ok": false, "error": code] }
}
