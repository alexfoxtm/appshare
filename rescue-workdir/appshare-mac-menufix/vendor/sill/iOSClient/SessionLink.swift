import Foundation
import Network
#if canImport(StreamProtocol)
import StreamProtocol
#endif

/// The session's connection to the Mac as StreamClient uses it: the connection it reads, and the
/// one door every message to the Mac goes out of (pings and the hello aside: each connection sends
/// its own, the hello first of all, straight to it).
/// Thread-safe: the network queue reads and sends, the main thread connects, hands over and
/// disconnects, and every send takes the lock, so messages leave in the order of the calls.
///
/// It also hands a session from one connection to another (a move: from peer-to-peer Wi-Fi to the
/// network, from Wi-Fi to the cable, StreamClient.finishMove) without reordering what the device
/// sends. The Mac reads each connection in arrival order and never orders one against another, and
/// the old connection can be the slow one (over AWDL the round trip was ~75 ms typical and up to
/// 2.4 s on 2026-09-24, against ~10 ms on the network), so a message sent on the new connection
/// could overtake one still in flight on the old: a click's release before its press (the button
/// then stays down and every later move is a drag), keystrokes swapped, an older pick landing after
/// a newer one. So the new connection is read at once, but nothing goes out to the Mac until a fence
/// ping, sent on the old connection after everything else sent there, comes back: the Mac echoes a
/// ping only once it has read all that came before it on that connection. Meanwhile messages wait
/// here, in order, and then go out on the session's connection ahead of anything later. The wait is
/// one round trip of the old connection, once per move. A hand-over while an earlier one's fence is
/// still up (two moves in a row: from AWDL to Wi-Fi, then at once to the cable) adds its fence to
/// that one: what waits goes out only once every fence is down, and each old connection is read
/// until its own pong, so nothing overtakes what the first old connection still carries. An old
/// connection whose fence is down is handed back for closing only once what waited has gone out
/// (`Released.close`): the viewport goes first, and the Mac must not be left without a connection
/// that sent one, or the stream's rate falls back to the default.
///
/// A session whose connection has lost its path (the cable pulled: StreamClient.followBestPath), or
/// has gone, moves without a fence of its own, since nothing sent on that connection comes back:
/// from the moment the move starts, what the device sends waits here (`hold`), in order, instead of
/// going into a connection that cannot deliver it, and goes out first on the new connection once it
/// takes the session (`adopt`), or back on the old one should the move not complete (`unhold`). A
/// hold and the fences stand apart, and what waits goes out only when neither does: a hold taken
/// while a hand-over's fence is up outlasts that fence, and a fence still up at `adopt` or `unhold`
/// keeps what waits until its pong, its connection closing or its timeout.
///
/// It also counts the input messages (kind 8) meant for the session's connection
/// (`inputsOnSession`), which the Mac's pointer reports are judged by (docs/pointer-visibility-plan.md
/// §3.3): each report (kind 26) says how many the Mac had read on the connection, and one built before
/// it read this device's latest input is dropped.
///
/// Foundation and Network only: it is checked on its own with swiftc against a local stand-in for
/// the Mac whose old connection is slow (docs/direct-wireless-plan.md, the review fixes).
final class SessionLink {
    typealias Authorization = (() -> Void) -> Bool
    /// What a fence or a hold let go of when it ended: how many messages went out, how many still
    /// wait (for another fence, or the hold), whether nothing stands any more (`clear`: what waited,
    /// if anything, has gone out), how long it stood, and, once clear, the old connections of the
    /// hand-overs whose fences are down, for the caller to close (the viewport has gone out ahead).
    struct Released {
        let held: Int
        let waiting: Int
        let clear: Bool
        let seconds: Double
        let close: [NWConnection]
    }

    private struct Fence {
        let old: NWConnection
        /// The fence ping's payload, echoed unchanged in its pong: random, so no other ping's pong
        /// can pass for it.
        let nonce: Data
        let since = ProcessInfo.processInfo.systemUptime
    }

    private struct Hold {
        let connection: NWConnection
        let since = ProcessInfo.processInfo.systemUptime
    }

    private let lock = NSLock()
    private var current: NWConnection?
    private var authorize: Authorization?
    /// Terminal for the current socket, under the same lock as handover and replay.
    private var ownerRemoved = false
    private var revokeOwner: (() -> Void)?
    private var awaitingHello: NWConnection?
    private var latestWindowList: ViewerWindowListReceipt?
    /// Hand-overs whose fence is still up, oldest first.
    private var fences: [Fence] = []
    /// The session's connection has lost its path, and a move to another is under way.
    private var holding: Hold?
    /// What waits for the fences and the hold, in the order sent.
    private var waiting: [Data] = []
    /// The old connections of hand-overs whose fence is down, until what waited has gone out.
    private var fencedOff: [NWConnection] = []
    /// Input messages counted for the session's connection: those handed to it since it became the
    /// session's, and those waiting to go out on it (see `inputsOnSession`).
    private var inputs = 0
    /// The microphone's packets messages handed to a connection and not yet taken by it (`.contentProcessed`).
    private var micUnsent = 0

    /// The number of input messages (kind 8) counted for the session's connection: those `send` handed
    /// to it since it became the session's, and those waiting to go out on it once the fences and the
    /// hold are down, which is how many the Mac will have read on it once it has read everything this
    /// device sent (TCP keeps the order). It restarts whenever the session's connection changes (the
    /// setter, `handOver`, `adopt`) at the number still waiting, since those go out on the new one;
    /// `unhold`, `fenceReturned` and `release` leave it, as what waited was counted for the connection
    /// it goes out on; `dropHandOver` takes back what it drops, which never goes out.
    var inputsOnSession: Int {
        lock.lock(); defer { lock.unlock() }
        return inputs
    }

    /// A serialized message's first byte is its kind; 8 is `.input` and 45 `.pen`, an Apple Pencil's
    /// message, which the Mac counts as input too (StreamMessageKind, which this file does not import).
    private static func isInput(_ data: Data) -> Bool { data.first == 8 || data.first == 45 }

    /// The input messages among those waiting. Under the lock.
    private var waitingInputs: Int { waiting.reduce(0) { $0 + (Self.isInput($1) ? 1 : 0) } }

    /// The session's connection: the one read, and the one sent on outside a hand-over or a hold.
    /// Setting it leaves the fences and the hold alone; `dropHandOver` ends them.
    var connection: NWConnection? {
        get { lock.lock(); defer { lock.unlock() }; return current }
        set { setConnection(newValue, authorize: nil) }
    }

    @discardableResult
    func setConnection(_ connection: NWConnection?, authorize: Authorization?,
                       revokeOwner: (() -> Void)? = nil) -> (() -> Void)? {
        lock.withLock {
            if current === connection, ownerRemoved { return nil }
            let removed: (() -> Void)? = ownerRemoved ? self.revokeOwner ?? {} : nil
            if current !== connection { ownerRemoved = false; latestWindowList = nil }
            current = connection
            if awaitingHello !== connection { awaitingHello = nil }
            self.authorize = authorize
            self.revokeOwner = revokeOwner
            inputs = waitingInputs
            return removed
        }
    }

    /// Called synchronously by the authenticated socket's reader. Revocation on main can be
    /// delayed, but no send or replacement may cross this receipt.
    func recordRemoval(on owner: NWConnection) -> Bool {
        lock.withLock {
            guard current === owner, awaitingHello !== owner, let authorize else { return false }
            if ownerRemoved { return true }
            return authorize {
                ownerRemoved = true
                discardWaiting()
            }
        }
    }

    func removalRecorded(on owner: NWConnection) -> Bool {
        lock.withLock { current === owner && ownerRemoved }
    }

    /// Short socket actions only. The action must not reenter the link or pairing authority.
    func withCurrentAuthority(on owner: NWConnection, _ action: () -> Void) -> Bool {
        lock.withLock {
            guard current === owner else { return false }
            return withAuthority(action)
        }
    }

    func deferHello(on owner: NWConnection) {
        lock.withLock { awaitingHello = owner }
    }

    func sendDeferredHello(_ data: Data, on owner: NWConnection) -> Bool {
        lock.withLock {
            guard current === owner, awaitingHello === owner, owner.state == .ready else { return false }
            guard withAuthority({ owner.send(content: data, completion: .contentProcessed { _ in }) }) else { return false }
            awaitingHello = nil
            return true
        }
    }

    // Under the link lock. A failed authorization retires queued writes immediately, even if
    // the scene has not yet received the pairing-change notification.
    private func withAuthority(_ action: () -> Void) -> Bool {
        guard !ownerRemoved else { return false }
        guard let authorize else { action(); return true }
        if authorize(action) { return true }
        discardWaiting()
        return false
    }

    private func discardWaiting() {
        inputs -= waitingInputs
        waiting.removeAll()
    }

    /// Pings and credit belong to the current socket. They bypass input holds and still require
    /// the current pairing.
    func sendControl(_ data: Data, on owner: NWConnection) {
        lock.withLock {
            guard current === owner, awaitingHello !== owner else { return }
            _ = withAuthority { owner.send(content: data, completion: .contentProcessed { _ in }) }
        }
    }

    /// One message to the Mac: on the session's connection, or kept, in order, while a fence or a
    /// hold stands.
    func send(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        guard awaitingHello == nil || current !== awaitingHello else { return }
        _ = withAuthority {
            if !fences.isEmpty || holding != nil {
                waiting.append(data)
                if Self.isInput(data) { inputs += 1 }
                return
            }
            current?.send(content: data, completion: .contentProcessed { _ in })
            if current != nil, Self.isInput(data) { inputs += 1 }
        }
    }

    /// A scoped message belongs to the connection that granted its scope. Never hold it for a move.
    /// A source choice can also require the exact catalog main accepted. Reject it if the
    /// reader has already recorded a newer catalog for this socket.
    func sendOnCurrent(_ data: Data, connection expected: NWConnection,
                       list: ViewerWindowListReceipt? = nil,
                       beforeSend: (() -> Bool)? = nil,
                       processed: @escaping @Sendable (NWError?) -> Void = { _ in }) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard fences.isEmpty, holding == nil, current === expected, awaitingHello !== expected, expected.state == .ready else { return false }
        if let list, latestWindowList != list { return false }
        var handed = false
        _ = withAuthority {
            // A caller may stamp this handoff or reject an expired intent without reentering either lock.
            guard beforeSend?() != false else { return }
            expected.send(content: data, completion: .contentProcessed(processed))
            handed = true
        }
        return handed
    }

    func noteWindowList(_ receipt: ViewerWindowListReceipt, on owner: NWConnection) {
        lock.withLock {
            guard current === owner else { return }
            latestWindowList = receipt
        }
    }

    /// A confirmed choice's input stays on that exact owner and catalog. No portion of the
    /// batch is sent while a hold or fence stands, or when a newer list awaits main.
    func sendManualInput(_ packets: [Data], on owner: NWConnection, list: ViewerWindowListReceipt) -> Bool {
        lock.withLock {
            guard current === owner, latestWindowList == list, fences.isEmpty, holding == nil,
                  awaitingHello !== owner, owner.state == .ready else { return false }
            return withAuthority {
                for data in packets {
                    owner.send(content: data, completion: .contentProcessed { _ in })
                    if Self.isInput(data) { inputs += 1 }
                }
            }
        }
    }

    /// What became of a microphone's packets message (`sendMicrophone`).
    enum MicrophoneSend: Equatable { case sent, fenced, behind, noConnection }

    /// A microphone's packets message (kind 48 type 2; docs/microphone-plan.md §3.3, rule 7): on the session's
    /// connection while at most `unsentAtMost` of them are handed and not yet taken there; skipped, never
    /// queued, past that (`behind`) and while a fence or a hold stands (`fenced`): stale sound is worth nothing,
    /// and the Mac starts its decoder afresh at the seq's gap. Its offers and ends go by `send`, in order.
    func sendMicrophone(_ data: Data, unsentAtMost: Int) -> MicrophoneSend {
        lock.lock(); defer { lock.unlock() }
        guard fences.isEmpty, holding == nil else { return .fenced }
        guard let c = current else { return .noConnection }
        guard awaitingHello !== c else { return .fenced }
        guard micUnsent < unsentAtMost else { return .behind }
        return withAuthority {
            micUnsent += 1
            c.send(content: data, completion: .contentProcessed { [weak self] _ in self?.microphoneTaken() })
        } ? .sent : .noConnection
    }

    private func microphoneTaken() {
        lock.lock(); micUnsent = max(0, micUnsent - 1); lock.unlock()
    }

    /// Whether `c` is still read: the session's connection, or the old one of a hand-over until its
    /// fence has come back (its pong sits behind whatever the Mac had queued on it).
    func reads(_ c: NWConnection) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return current === c || fences.contains { $0.old === c }
    }

    /// Makes `new` the session's connection, read from now on, and fences what goes to the Mac:
    /// `fencePing`, a ping whose payload is `nonce`, goes on `old` after everything sent there, and
    /// what is sent from now on waits until its pong is back (`fenceReturned`) or the fence is
    /// released, and until every earlier fence still up is down too.
    @discardableResult
    func handOver(from old: NWConnection, to new: NWConnection, fencePing: Data, nonce: Data) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard current === old else { return false }
        return withAuthority {
            current = new
            latestWindowList = nil
            inputs = waitingInputs
            fences.append(Fence(old: old, nonce: nonce))
            old.send(content: fencePing, completion: .contentProcessed { _ in })
        }
    }

    /// A pong read on `old`. When it is the pong of `old`'s fence, the Mac has read everything sent
    /// on `old`, and the fence is down: what waits goes out on the session's connection unless
    /// another fence or the hold still stands. Nil when it ended no fence.
    func fenceReturned(_ payload: Data, on old: NWConnection) -> Released? {
        lock.lock(); defer { lock.unlock() }
        guard let i = fences.firstIndex(where: { $0.old === old && $0.nonce == payload }) else { return nil }
        return fenceEndedLocked(at: i)
    }

    /// Ends `old`'s fence without its pong: `old` closed (what it had not delivered never will be),
    /// or the pong is taking too long. What waits goes out as in `fenceReturned`. Nil when `old` had
    /// no fence. It never ends a hold: a held connection closing leaves what waits for `adopt`.
    func release(_ old: NWConnection) -> Released? {
        lock.lock(); defer { lock.unlock() }
        guard let i = fences.firstIndex(where: { $0.old === old }) else { return nil }
        return fenceEndedLocked(at: i)
    }

    private func fenceEndedLocked(at i: Int) -> Released {
        let f = fences.remove(at: i)
        fencedOff.append(f.old)
        return endedLocked(since: f.since)
    }

    /// The session's connection, `c`, has lost its path, or has gone, and a move to another begins:
    /// what goes to the Mac waits here, in order, until `adopt` or `unhold`, also once a fence still
    /// up from an earlier hand-over is down. True when what is sent from now on waits (a hold that
    /// already stands keeps it too); false only when `c` is not the session's connection, which
    /// then carries none of it anyway.
    @discardableResult
    func hold(_ c: NWConnection) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard current === c, !ownerRemoved else { return false }
        if holding == nil { holding = Hold(connection: c) }
        return true
    }

    /// Makes `new` the session's connection with no fence of its own: the old one's path is gone,
    /// or the old one is, so a fence ping could never come back. What waits goes out on `new`
    /// first, in order, unless a fence from an earlier hand-over is still up: `adopt` leaves that
    /// fence up (its old connection may still be delivering), and what waits goes out on `new` once
    /// it is down. Nil when nothing was held.
    func adopt(_ new: NWConnection, from expected: NWConnection? = nil) -> Released? {
        lock.lock(); defer { lock.unlock() }
        if let expected, current !== expected { return nil }
        guard withAuthority({ current = new; latestWindowList = nil; inputs = waitingInputs }) else { return nil }
        guard let h = holding else { return nil }
        holding = nil
        return endedLocked(since: h.since)
    }

    /// Ends the hold on `c` without a move: what waited goes out on it after all, in order (its
    /// path came back, or the move did not complete), once no fence stands. Nil when `c` had no hold.
    func unhold(_ c: NWConnection) -> Released? {
        lock.lock(); defer { lock.unlock() }
        guard let h = holding, h.connection === c, (authorize == nil || current === c) else { return nil }
        holding = nil
        return endedLocked(since: h.since)
    }

    /// A fence or the hold has just ended: when nothing else stands, what waits goes out on the
    /// session's connection, in order, and the old connections whose fences are down go back to the
    /// caller for closing.
    private func endedLocked(since: Double) -> Released {
        let seconds = ProcessInfo.processInfo.systemUptime - since
        let clear = fences.isEmpty && holding == nil
        var sent = 0
        _ = withAuthority {
            guard clear else { return }
            if let current {
                for data in waiting { current.send(content: data, completion: .contentProcessed { _ in }) }
                sent = waiting.count
            }
            waiting = []
        }
        guard clear else {
            return Released(held: 0, waiting: waiting.count, clear: false, seconds: seconds, close: [])
        }
        let close = fencedOff
        fencedOff = []
        return Released(held: sent, waiting: 0, clear: true, seconds: seconds, close: close)
    }

    /// The session ended during a hand-over or a hold: what waited goes nowhere. Returns the
    /// connections the fences and the hold were on, and the old ones whose fences are down, for the
    /// caller to close.
    func dropHandOver() -> [NWConnection] {
        lock.lock(); defer { lock.unlock() }
        let connections = fences.map(\.old) + (holding.map { [$0.connection] } ?? []) + fencedOff
        fences = []
        holding = nil
        discardWaiting()
        fencedOff = []
        return connections
    }
}

/// Main-thread staging for input admitted after a whole-Mac manual choice. Keyboard input can
/// follow the confirmed source. Coordinates and old window grants cannot follow a different image.
struct ManualSourceInputBuffer {
    private enum Press: Hashable {
        case key(UInt16)
        case leftButton, rightButton, scroll, momentum
    }
    private enum Edge { case down(Press), up(Press) }

    struct Packet {
        let kind: StreamMessageKind
        let payload: Data
        var keyboard: InputEvent? = nil
    }

    private(set) var waitingForSource = false
    private(set) var packets: [Packet] = []
    private var bytes = 0
    private var overflowed = false
    private var forwarded = Set<Press>()
    private var deferred = Set<Press>()
    private var suppressed = Set<Press>()

    mutating func beginChoice() {
        discard()
        waitingForSource = true
    }

    mutating func discard(keepWaiting: Bool = false) {
        suppressed.formUnion(deferred)
        deferred.removeAll()
        packets.removeAll()
        bytes = 0
        overflowed = false
        waitingForSource = keepWaiting
    }

    mutating func delivered() {
        forwarded.formUnion(deferred)
        deferred.removeAll()
        discard()
    }

    /// True when input may use the ordinary transport. Cleanup for presses admitted before
    /// the choice stays on that path. No press held only here can release on that path.
    mutating func forwards(_ event: InputEvent, mayDefer: Bool) -> Bool {
        let edge = Self.edge(event)
        if case .up(let press)? = edge {
            if forwarded.remove(press) != nil { return true }
            if suppressed.remove(press) != nil { return false }
        }
        guard waitingForSource else {
            if case .down(let press)? = edge {
                suppressed.remove(press)
                forwarded.insert(press)
            }
            return true
        }

        switch event {
        case .key, .text:
            if case .down(let press)? = edge, forwarded.contains(press) || suppressed.contains(press) { return false }
            if case .up(let press)? = edge, !deferred.contains(press) { return false }
            if mayDefer, !overflowed, append(Packet(kind: .input, payload: Wire.encode(event), keyboard: event)) {
                switch edge {
                case .down(let press)?: deferred.insert(press)
                case .up(let press)?: deferred.remove(press)
                case nil: break
                }
                return false
            }
        default:
            break
        }
        if case .down(let press)? = edge, !forwarded.contains(press) { suppressed.insert(press) }
        return false
    }

    mutating func deferGesture(_ payload: Data) -> Bool {
        waitingForSource && !overflowed && append(Packet(kind: .gesture, payload: payload))
    }

    func packetsForRelease(gesturesAllowed: Bool) -> [Packet] {
        gesturesAllowed ? packets : packets.filter { $0.kind != .gesture }
    }

    private mutating func append(_ packet: Packet) -> Bool {
        guard packets.count < 64, packet.payload.count <= 32_768 - bytes else {
            discard(keepWaiting: true)
            overflowed = true
            return false
        }
        packets.append(packet)
        bytes += packet.payload.count
        return true
    }

    private static func edge(_ event: InputEvent) -> Edge? {
        switch event {
        case .key(let usage, let down, _): return down ? .down(.key(usage)) : .up(.key(usage))
        case .pointer(.leftDown, _, _, _): return .down(.leftButton)
        case .pointer(.leftUp, _, _, _): return .up(.leftButton)
        case .pointer(.rightDown, _, _, _): return .down(.rightButton)
        case .pointer(.rightUp, _, _, _): return .up(.rightButton)
        case .scrollGesture(.began, _, _): return .down(.scroll)
        case .scrollGesture(.ended, _, _): return .up(.scroll)
        case .scrollGesture(.momentumBegan, _, _): return .down(.momentum)
        case .scrollGesture(.momentumEnded, _, _): return .up(.momentum)
        default: return nil
        }
    }
}
