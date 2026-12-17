import Foundation
import Network

/// AppShare's screen sign-in handoff (ScreenSignInPolicy.Handoff): Apple's already authenticated, already proved
/// Screen Sharing socket, taken over from its relay at this user's own verified unlock and only held. Nothing is read
/// from it or written to it again: no framebuffer, no update request, no key, no pointer; the relay's pending read is
/// discarded there. Its one operation is `release`, which cancels it; it never gives the socket back. `gone` is told
/// once if Screen Sharing drops it first (macOS then locks, and the lock ends the handoff anyway). Thread-safe.
final class ScreenSignInHandoffHolder: @unchecked Sendable {
    /// What it holds, without the socket: the attempt's token and stamp, the AppShare connection it belongs to, the
    /// raw fence epoch of the verified unlock, the held socket's local port (identity only), and when.
    struct Identity: Equatable, Sendable {
        let token: String
        let connectionID: ObjectIdentifier
        let stamp: ScreenSignInPolicy.Stamp
        let fenceEpoch: UInt64
        let localPort: UInt16
        let heldAt: Double
    }

    let identity: Identity
    private let lock = NSLock()
    private var socket: NWConnection?
    private var onGone: (@Sendable () -> Void)?

    /// Takes `socket` (already started on `queue`, its relay's): its state handler from now on only reports its end.
    init(taking socket: NWConnection, identity: Identity, gone: @escaping @Sendable () -> Void) {
        self.identity = identity
        self.socket = socket
        self.onGone = gone
        socket.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.dropped()
            default: break
            }
        }
        socket.viabilityUpdateHandler = nil
        socket.betterPathUpdateHandler = nil
    }

    var held: Bool { lock.lock(); defer { lock.unlock() }; return socket != nil }

    /// Cancels the held socket (Screen Sharing ends that session; macOS then locks unless already unlocked for good).
    /// Idempotent; `gone` is not told for a release.
    func release() {
        lock.lock()
        let s = socket
        socket = nil
        onGone = nil
        lock.unlock()
        guard let s else { return }
        s.stateUpdateHandler = nil
        s.cancel()
        print("Screen sign-in: released the held Screen Sharing session.")
    }

    /// The relay's last read, armed before the hold and never looked at, reported the peer's end (EOF or error).
    func peerEnded() { dropped() }

    private func dropped() {
        lock.lock()
        let s = socket
        socket = nil
        let gone = onGone
        onGone = nil
        lock.unlock()
        guard let s else { return }
        s.stateUpdateHandler = nil
        s.cancel()
        print("Screen sign-in: Screen Sharing ended the held session.")
        gone?()
    }

    deinit { release() }
}
