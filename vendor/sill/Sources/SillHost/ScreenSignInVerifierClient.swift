import Foundation
import ServiceManagement
import SignInVerifierCore

/// AppShare's screen sign-in, after Screen Sharing answered: the host's own direct proof first
/// (ScreenSignInService.after: launchd's job, the kernel's table, the running signature), and only when that cannot
/// decide, the approved sign-in verifier daemon (SignInVerifierContract) asked the same question about this connection's
/// own port. Either says no, or neither can say: unavailable. Blocking; call off the main actor.
enum ScreenSignInVerification {
    static func after(localPort: UInt16) -> Bool {
        if ScreenSignInService.after(localPort: localPort) { return true }
        guard localPort != 0 else { return false }
        switch SignInVerifierClient.verify(localPort: localPort) {
        case true?: return true
        case false?:
            print("Screen sign-in: the sign-in verifier could not match the connection to Apple's Screen Sharing.")
            return false
        case nil:
            return false
        }
    }
}

/// The host's side of the verifier's XPC contract. Asks only an enabled, approved daemon, only from the genuine
/// installation, and requires the daemon to be signed by this very host's signer under the helper's identifier.
/// Bounded by `SignInVerifierContract.requestBudget`; any error, interruption or silence is nil.
enum SignInVerifierClient {
    static var service: SMAppService { SMAppService.daemon(plistName: SignInVerifierContract.plistName) }

    /// Nil: not asked (not this copy, not signed by a team, the daemon not enabled) or no answer in time.
    static func verify(localPort: UInt16) -> Bool? {
        guard localPort != 0,
              Bundle.main.executableURL?.resolvingSymlinksInPath().path == SignInVerifierContract.hostExecutable,
              service.status == .enabled,
              let signer = SignInSigning.ownSigner(),
              let helperRequirement = SignInSigning.requirement(identifier: SignInVerifierContract.machService, signer: signer)
        else { return nil }

        let connection = NSXPCConnection(machServiceName: SignInVerifierContract.machService, options: .privileged)
        connection.setCodeSigningRequirement(helperRequirement)
        connection.remoteObjectInterface = NSXPCInterface(with: SignInVerifying.self)
        let answer = Answer()
        connection.interruptionHandler = { answer.set(nil) }
        connection.invalidationHandler = { answer.set(nil) }
        connection.resume()
        defer { connection.invalidate() }
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ _ in answer.set(nil) }) as? SignInVerifying else { return nil }
        proxy.verifyLoopback(localPort: localPort) { answer.set($0) }
        return answer.wait(SignInVerifierContract.requestBudget + 0.5)
    }

    /// The first of a reply, an error or the deadline.
    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private let done = DispatchSemaphore(value: 0)
        private var value: Bool?
        private var settled = false

        func set(_ v: Bool?) {
            lock.lock()
            defer { lock.unlock() }
            guard !settled else { return }
            settled = true
            value = v
            done.signal()
        }

        func wait(_ seconds: Double) -> Bool? {
            guard done.wait(timeout: .now() + seconds) == .success else { set(nil); return nil }
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }
}
