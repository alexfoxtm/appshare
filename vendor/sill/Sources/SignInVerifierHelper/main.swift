// AppShare's sign-in verifier daemon (SignInVerifierContract). launchd starts it on demand for the Mach service
// dev.appshare.mac.signin-verifier, as root, from the genuine /Applications/AppShare.app once the user approved it in
// System Settings › General › Login Items & Extensions. It answers one question, yes or no, and exits when idle.
//
// What it never does: write anything, open a network connection, run anything but launchctl's fixed read-only
// `print system/com.apple.screensharing`, read a path or pid from the caller, or return or log a table, an identity or
// a credential. Anything it cannot prove is false.
import Darwin
import Foundation
import SignInVerifierCore

/// Fail closed at start: not the genuine installation, not root, or not signed by a team.
func refuse(_ why: String) -> Never {
    FileHandle.standardError.write(Data("AppShare sign-in verifier: \(why)\n".utf8))
    exit(78)   // EX_CONFIG
}

guard geteuid() == 0 else { refuse("not running as the system daemon") }
guard ProcessRecord.path(getpid()) == URL(fileURLWithPath: SignInVerifierContract.helperExecutable).resolvingSymlinksInPath().path else {
    refuse("not the installed copy")
}
/// The genuine host: this daemon's own verified signer, under the host's identifier.
let callerRequirement: String = {
    guard let signer = SignInSigning.ownSigner(),
          let r = SignInSigning.requirement(identifier: SignInVerifierContract.hostIdentifier, signer: signer) else {
        refuse("no stable signing identity")
    }
    return r
}()

let verifier = LoopbackVerifier(policy: .production(callerRequirement: callerRequirement))
/// One proof at a time, whoever asks.
let work = DispatchQueue(label: "dev.appshare.mac.signin-verifier.work")

/// Exits `SignInVerifierContract.idleExit` after the last request ended and no connection is open.
final class Idle: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.appshare.mac.signin-verifier.idle")
    private var connections = 0
    private var busy = 0
    private var generation = 0

    func opened() { queue.sync { connections += 1; generation += 1 } }
    func closed() { queue.sync { connections = max(0, connections - 1) }; arm() }
    func began() { queue.sync { busy += 1; generation += 1 } }
    func ended() { queue.sync { busy = max(0, busy - 1) }; arm() }
    var openConnections: Int { queue.sync { connections } }

    func arm() {
        queue.sync {
            generation += 1
            let mine = generation
            queue.asyncAfter(deadline: .now() + SignInVerifierContract.idleExit) { [self] in
                // An open connection the host forgot ends idle too: nothing is kept between requests.
                if generation == mine, busy == 0 { exit(0) }
            }
        }
    }
}
let idle = Idle()

final class Exported: NSObject, SignInVerifying {
    func verifyLoopback(localPort: UInt16, reply: @escaping (Bool) -> Void) {
        // The caller's pid from the live connection carrying this very request (its code-signing requirement was
        // enforced by XPC on the connection), never from the message.
        guard let connection = NSXPCConnection.current() else { reply(false); return }
        idle.began()
        defer { idle.ended() }
        let pid = connection.processIdentifier
        let ok = work.sync { verifier.verify(callerPID: pid, localPort: localPort) }
        // Still the same peer once the answer is ready.
        reply(ok && connection.processIdentifier == pid)
    }
}

final class Delegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard idle.openConnections < 4 else { return false }
        connection.setCodeSigningRequirement(callerRequirement)
        connection.exportedInterface = NSXPCInterface(with: SignInVerifying.self)
        connection.exportedObject = Exported()
        idle.opened()
        connection.invalidationHandler = { idle.closed() }
        connection.resume()
        return true
    }
}

let delegate = Delegate()
let listener = NSXPCListener(machServiceName: SignInVerifierContract.machService)
listener.delegate = delegate
listener.resume()
idle.arm()
dispatchMain()
