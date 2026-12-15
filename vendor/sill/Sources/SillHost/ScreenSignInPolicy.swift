import Foundation
import StreamProtocol

/// AppShare's screen sign-in (ScreenSignIn, ScreenSignInRFB, ScreenSignInRelay): who is offered it, the offer's
/// token and its life, one channel's state and flow control, and what ends it. Pure; checked with
/// Tests/checks/screen-sign-in.
///
/// - Offered (`offers`) only to a paired, encrypted, unrevoked, ready session whose hello said `screenSignIn` 1, on a
///   host that is not stopping, while the gate is established and reads `.screenLocked` (this user's own session on
///   the console with its screen locked: never off console, another user, the login window or before the first
///   reading) and no raw unlock or console change has been heard since that reading (`ScreenSignInFence`).
/// - A token (`Offers`) names one connection and one stamp (gate revision and raw fence epoch). It is opened once; it
///   stays on that connection's lists while its attempt lasts, and the next list carries a fresh one once that attempt
///   is over, after `coolDown`, at most `attemptsPerLock` times per lock revision. A list built at another revision carries none, and a token of another connection or revision is
///   refused.
/// - A channel (`Channel`): `open` → `ready` (Screen Sharing answered and was proved Apple's) → the handshake's
///   `data` both ways, one unacknowledged `data` per direction → the result: refused (`denied`), or authenticated and
///   then waiting for macOS's own unlock for `unlockWait` (an unlock: `close`; none: `error locked`). Every other end
///   is one of `Reason`. It never replays: once ended, nothing of it is sent again and its acks are ignored.
/// - Interactive (`Channel.interactive`: an `open` with body [1] from a session whose hello said `screenSignInAccount`
///   1 and `screenSignInDisplay` 1): after the accepted account the channel is `interactive` instead of waiting. The
///   host sends `picture`s of Apple's own lock screen, sharing the one-outstanding `ack` with `data`, at most one per
///   `pictureInterval`, and takes the device's `interaction`s (checked again here) for the same authenticated RFB
///   socket alone. An unlock closes it (`close`); none within `interactiveLimit`: `error locked`; no picture within
///   `screenTimeout`: `error timeout`. Screen Sharing's socket going: the plain `unlockWait` after it.
/// - Handoff (`Handoff`; an `open` with body [2] from a session whose hello also said `screenSignInHandoff` 1, offered
///   beside the display offer): at this user's own verified raw unlock, after the account was accepted and the device
///   acknowledged a picture of Apple's lock screen, the channel stops at once (`handingOff`: no picture, no input, no
///   data) and, once a look verifies the unlock, ends with `handoff`; the same authenticated socket is then only held,
///   never read or written, under a lease the device renews, until release (Handoff.Lease, Handoff.holds).
enum ScreenSignInPolicy {
    static let coolDown: Double = 2
    static let attemptsPerLock = 5
    /// From `open` to `ready` (the service check and Screen Sharing's version).
    static let openTimeout: Double = 8
    /// The whole handshake, a person typing their account and password on the device included.
    static let handshakeTimeout: Double = 120
    /// A peer that holds the one outstanding `data` unacknowledged this long ends it.
    static let ackTimeout: Double = 15
    /// After Screen Sharing accepted the account: how long the host waits for macOS's own unlock.
    static let unlockWait: Double = 10
    /// Interactive: the hard limit from the accepted account to an unlock.
    static let interactiveLimit: Double = 120
    /// Interactive: from the accepted account to the first picture (ServerInit, the first update and its JPEG).
    static let screenTimeout: Double = 20
    /// Interactive: pictures and update requests at most this often.
    static let pictureInterval: Double = 0.2
    /// Interactive: the most device interactions taken per second (a drag at 60 Hz with keys is far below it).
    static let maxInteractionsPerSecond = 120
    /// RFB bytes from Screen Sharing waiting for the device (the handshake is a few hundred bytes; past this, `denied`).
    static let maxQueued = 16 * 1024

    /// What a token and a channel belong to: the gate's revision (every reading change) and the raw fence's epoch
    /// (every raw lock, unlock or console note, and every look that no longer reads this user's locked screen).
    struct Stamp: Equatable, Sendable {
        var revision: UInt64
        var fence: UInt64
    }

    // MARK: Who is offered it

    struct Facts: Equatable, Sendable {
        var hello = false
        var paired = false
        var encrypted = false
        var ready = false
        var revoked = false
        var shuttingDown = false
        var established = false
        var reading: LockPolicy.Reading = .offConsole
        /// No raw unlock, off-console note or console change since the gate's reading (ScreenSignInFence).
        var rawStillLocked = false
    }

    static func offers(_ f: Facts) -> Bool {
        f.hello && f.paired && f.encrypted && f.ready && !f.revoked && !f.shuttingDown && f.established
            && f.reading == .screenLocked && f.rawStillLocked
    }

    // MARK: The offer's token

    struct Offers: Equatable {
        struct Offer: Equatable {
            var token: String
            var stamp: Stamp
        }
        private(set) var current: [ObjectIdentifier: Offer] = [:]
        /// Attempts made at `attemptRevision` (all sessions together: one console, one lock).
        private(set) var attempts = 0
        private(set) var attemptRevision: UInt64?   // attempts count per gate revision (one lock)
        private(set) var nextAllowedAt: Double = 0
        /// The token of the attempt under way: no fresh one while it lasts.
        private(set) var inFlight: String?

        /// The dedicated status belongs only to a session eligible for an offer at this stamp.
        mutating func publication(for id: ObjectIdentifier, eligible: Bool, feedback: Bool, stamp: Stamp,
                                  now: Double) -> (token: String?, status: String?) {
            let token = token(for: id, eligible: eligible, stamp: stamp, now: now)
            guard eligible, feedback else { return (token, nil) }
            if let inFlight, token != inFlight { return (nil, "busy") }
            guard token == nil else { return (token, nil) }
            if attempts >= ScreenSignInPolicy.attemptsPerLock { return (nil, "limit") }
            if now < nextAllowedAt { return (nil, "cooldown") }
            return (nil, nil)
        }

        /// The token for `id`'s next list: the one it has at this revision, a fresh one if it may have one, or nil.
        mutating func token(for id: ObjectIdentifier, eligible: Bool, stamp: Stamp, now: Double,
                            make: () -> String = { UUID().uuidString.lowercased() }) -> String? {
            guard eligible else { current[id] = nil; return nil }
            if attemptRevision != stamp.revision { attemptRevision = stamp.revision; attempts = 0; nextAllowedAt = 0 }
            if let o = current[id], o.stamp == stamp { return o.token }
            current[id] = nil
            guard inFlight == nil, attempts < ScreenSignInPolicy.attemptsPerLock, now >= nextAllowedAt else { return nil }
            let t = make()
            current[id] = Offer(token: t, stamp: stamp)
            return t
        }

        /// An `open`: the token must be `id`'s current one at `stamp`, not opened before, and no attempt under way. It
        /// stays on `id`'s lists while its attempt lasts (a device closes a sign-in whose token a list drops) and is
        /// never opened again; `ended` retires it.
        mutating func consume(_ token: String, for id: ObjectIdentifier, stamp: Stamp, now: Double) -> ScreenSignIn.Reason? {
            guard let o = current[id], o.token == token, o.stamp == stamp, inFlight != token else { return .closed }
            guard inFlight == nil else { current[id] = nil; return .busy }
            guard attemptRevision == stamp.revision, attempts < ScreenSignInPolicy.attemptsPerLock,
                  now >= nextAllowedAt else { current[id] = nil; return .busy }
            attempts += 1
            inFlight = token
            return nil
        }

        /// The attempt is over, however it ended: the next token may come after the cool-down.
        mutating func ended(_ token: String, now: Double) {
            current = current.filter { $0.value.token != token }
            guard inFlight == token else { return }
            current.removeAll()
            inFlight = nil
            nextAllowedAt = now + ScreenSignInPolicy.coolDown
        }

        mutating func forget(_ id: ObjectIdentifier) { current[id] = nil }
        mutating func revokeAll() { current = [:] }
        mutating func revokeStale(stamp: Stamp) { current = current.filter { $0.value.stamp == stamp } }
    }

    // MARK: One channel

    struct Channel: Equatable {
        enum State: Equatable {
            case opening, relaying, waitingForUnlock, interactive
            /// Handoff: a raw fence moved after an acknowledged picture; nothing more goes either way until a look
            /// verifies this user's unlock (`handOff`) or the verification window passes (`error closed`).
            case handingOff
            case ended(ScreenSignIn.Reason?)
        }

        let token: String
        /// The device asked for Apple's lock screen after the account (an `open` with body [1], negotiated).
        let interactive: Bool
        /// The device asked for the foreground one-window handoff (an `open` with body [2], negotiated); interactive.
        let handoff: Bool
        /// When the channel stopped for the handoff.
        private(set) var quiescedAt: Double?
        /// The channel ended by handing its authenticated socket off (`handOff`).
        private(set) var handedOff = false
        let connection: ObjectIdentifier
        let stamp: Stamp
        let openedAt: Double
        private(set) var state: State = .opening
        /// A `data` of ours the device has not acknowledged.
        private(set) var awaitingDeviceAck = false
        private(set) var sentAt: Double?
        /// A device `data` we have not acknowledged yet (it is being written to Screen Sharing).
        private(set) var deviceDataPending = false
        private(set) var queue = [UInt8]()
        private(set) var authenticatedAt: Double?
        private(set) var lastPictureAt: Double?
        /// A picture is the one outstanding `ack`'s (not `data`).
        private var pictureOutstanding = false
        /// The device acknowledged a picture of this attempt: only then is its input routed (never blind).
        private(set) var pictureAcked = false
        private var interactionsSecond: Double = 0
        private var interactionsInSecond = 0

        init(token: String, connection: ObjectIdentifier, stamp: Stamp, openedAt: Double, interactive: Bool = false,
             handoff: Bool = false) {
            self.token = token; self.connection = connection; self.stamp = stamp; self.openedAt = openedAt
            self.interactive = interactive
            self.handoff = handoff && interactive
        }

        /// Whether a raw fence move may stop for the handoff: [2], the account accepted and interactive, and the device
        /// acknowledged a picture of Apple's lock screen of this attempt.
        var mayHandOff: Bool { handoff && state == .interactive && pictureAcked }

        /// Handoff: stops at once for the verification. False (nothing changed) unless `mayHandOff`.
        mutating func quiesce(now: Double) -> Bool {
            guard mayHandOff else { return false }
            state = .handingOff
            quiescedAt = now
            clearFlow()
            return true
        }

        /// Handoff: the look verified this user's unlock and the socket is held elsewhere: the one `handoff`, its end.
        mutating func handOff() -> [ScreenSignIn.Frame] {
            guard state == .handingOff else { return [] }
            state = .ended(nil)
            handedOff = true
            clearFlow()
            return [ScreenSignIn.Frame(op: .handoff, token: token)]
        }

        private mutating func clearFlow() {
            queue = []
            awaitingDeviceAck = false
            pictureOutstanding = false
            pictureAcked = false
            deviceDataPending = false
            sentAt = nil
            lastPictureAt = nil
        }

        var ended: Bool { if case .ended = state { return true }; return false }
        /// Screen Sharing accepted the account (waiting or interactive).
        var accepted: Bool { state == .waitingForUnlock || state == .interactive }

        /// Interactive: whether a picture may go now (nothing outstanding toward the device, nothing queued, the
        /// interval passed).
        func mayPicture(now: Double) -> Bool {
            state == .interactive && !awaitingDeviceAck && queue.isEmpty
                && (lastPictureAt.map { now - $0 >= ScreenSignInPolicy.pictureInterval } ?? true)
        }

        /// Interactive: one JPEG of the lock screen, outstanding until the device's `ack`.
        mutating func picture(_ jpeg: Data, now: Double) -> [ScreenSignIn.Frame] {
            guard mayPicture(now: now) else { return [] }
            let frame = ScreenSignIn.Frame(op: .picture, token: token, body: jpeg)
            guard frame.bodyIsValid else { return [] }
            awaitingDeviceAck = true
            pictureOutstanding = true
            sentAt = now
            lastPictureAt = now
            return [frame]
        }

        /// Interactive: Screen Sharing's socket went (or its screen could not be read): no more pictures; the plain
        /// wait for macOS's own unlock from now.
        mutating func screenGone(now: Double) {
            guard state == .interactive else { return }
            state = .waitingForUnlock
            authenticatedAt = now
        }

        /// Screen Sharing answered and was proved Apple's. A nil body means the requested account was unavailable.
        mutating func ready(body: Data? = Data()) -> [ScreenSignIn.Frame] {
            guard state == .opening else { return [] }
            guard let body else { return end(.unavailable) }
            let frame = ScreenSignIn.Frame(op: .ready, token: token, body: body)
            guard frame.bodyIsValid else { return end(.unavailable) }
            state = .relaying
            return [frame]
        }

        /// Bytes from the relay for the device: queued, and the next `data` if none is outstanding.
        mutating func toDevice(_ bytes: Data, now: Double) -> [ScreenSignIn.Frame] {
            guard state == .relaying || state == .waitingForUnlock, !bytes.isEmpty else { return [] }
            queue.append(contentsOf: bytes)
            if queue.count > ScreenSignInPolicy.maxQueued { return end(.denied) }
            return pump(now: now)
        }

        private mutating func pump(now: Double) -> [ScreenSignIn.Frame] {
            guard !ended, !awaitingDeviceAck, !queue.isEmpty else { return [] }
            let n = min(queue.count, ScreenSignIn.maxData)
            let body = Data(queue[0..<n])
            queue.removeFirst(n)
            awaitingDeviceAck = true
            sentAt = now
            return [ScreenSignIn.Frame(op: .data, token: token, body: body)]
        }

        enum DeviceAction: Equatable {
            /// Write these bytes to Screen Sharing, then call `deviceDataWritten`.
            case write(Data)
            /// Frames for the device (maybe none).
            case frames([ScreenSignIn.Frame])
            /// Interactive: the device's checked pointer or key, for Screen Sharing's authenticated socket.
            case input(ScreenSignInScreen.Interaction)
        }

        /// A frame from the device for this channel (its token already matched).
        mutating func fromDevice(_ f: ScreenSignIn.Frame, now: Double) -> DeviceAction {
            guard !ended else { return .frames([]) }
            if state == .handingOff {
                // Stopped: only the device's own end is heard; an ack, a key or a pointer that crossed is dropped.
                return f.op == .close || f.op == .release ? .frames(end(nil, tell: false)) : .frames([])
            }
            switch f.op {
            case .data:
                guard !deviceDataPending else { return .frames(end(.denied)) }
                // After the result (the device's ClientInit): acknowledged and dropped, never written.
                if accepted { return .frames([ScreenSignIn.Frame(op: .ack, token: token)]) }
                guard state == .relaying else { return .frames(end(.denied)) }
                deviceDataPending = true
                return .write(f.body)
            case .ack:
                guard awaitingDeviceAck else { return .frames(end(.denied)) }
                awaitingDeviceAck = false
                if pictureOutstanding { pictureOutstanding = false; pictureAcked = true }
                sentAt = nil
                return .frames(pump(now: now))
            case .close:
                return .frames(end(nil, tell: false))
            case .interaction:
                guard state == .interactive, let i = ScreenSignInScreen.Interaction(f.body) else { return .frames(end(.denied)) }
                // Before the device acknowledged a picture of this attempt it has seen no screen: dropped, never routed.
                guard pictureAcked else { return .frames([]) }
                let second = now.rounded(.down)
                if second != interactionsSecond { interactionsSecond = second; interactionsInSecond = 0 }
                interactionsInSecond += 1
                guard interactionsInSecond <= ScreenSignInPolicy.maxInteractionsPerSecond else { return .frames(end(.denied)) }
                return .input(i)
            case .release:
                // Stop-only, and only on the negotiated handoff attempt; anywhere else it is not allowed.
                return .frames(handoff ? end(nil, tell: false) : end(.denied))
            case .renew:
                // Nothing to renew before the handoff exists: dropped on the negotiated attempt, refused elsewhere.
                return .frames(handoff ? [] : end(.denied))
            case .open, .ready, .error, .picture, .handoff:
                return .frames(end(.denied))
            }
        }

        /// The device's bytes reached Screen Sharing (or were dropped after the result): its `ack`.
        mutating func deviceDataWritten() -> [ScreenSignIn.Frame] {
            guard !ended, deviceDataPending else { return [] }
            deviceDataPending = false
            return [ScreenSignIn.Frame(op: .ack, token: token)]
        }

        /// Screen Sharing accepted the account. The relay closes its connection; the host waits for the unlock.
        mutating func authenticated(now: Double) {
            guard state == .relaying else { return }
            state = interactive ? .interactive : .waitingForUnlock
            authenticatedAt = now
        }

        /// macOS read the screen unlocked (the gate's confirmed reading) while waiting: a plain `close`.
        mutating func unlocked() -> [ScreenSignIn.Frame] {
            if state == .handingOff { return [] }   // the relay verifies and hands off itself
            guard accepted else { return end(.closed) }
            return end(nil)
        }

        /// The clock: an opening, handshake or acknowledgement that took too long, or the unlock that did not come.
        mutating func tick(now: Double) -> [ScreenSignIn.Frame] {
            switch state {
            case .opening where now - openedAt >= ScreenSignInPolicy.openTimeout: return end(.timeout)
            case .relaying where now - openedAt >= ScreenSignInPolicy.handshakeTimeout: return end(.timeout)
            case .waitingForUnlock where now - (authenticatedAt ?? now) >= ScreenSignInPolicy.unlockWait:
                // Only after the last `data` (the result) was acknowledged or timed out: the device reads it first.
                return end(.locked)
            case .interactive where now - (authenticatedAt ?? now) >= ScreenSignInPolicy.interactiveLimit:
                return end(.locked)
            case .interactive where lastPictureAt == nil && now - (authenticatedAt ?? now) >= ScreenSignInPolicy.screenTimeout:
                return end(.timeout)
            case .handingOff where now - (quiescedAt ?? now) >= Handoff.verifyWindow:
                return end(.closed)
            default: break
            }
            if let sentAt, now - sentAt >= ScreenSignInPolicy.ackTimeout { return end(.timeout) }
            return []
        }

        /// It ends: `error reason`, or `close` without one. Nothing of it is sent afterwards.
        mutating func end(_ reason: ScreenSignIn.Reason?, tell: Bool = true) -> [ScreenSignIn.Frame] {
            guard !ended else { return [] }
            state = .ended(reason)
            clearFlow()
            guard tell else { return [] }
            return [reason.map { ScreenSignIn.Frame.error($0, token: token) } ?? ScreenSignIn.Frame(op: .close, token: token)]
        }
    }

    // MARK: The handoff (ScreenSignIn op 9, 10, 11)

    enum Handoff {
        /// From the channel's stop at a raw fence move to a look that verifies this user's unlock; none: `closed`.
        static let verifyWindow: Double = 1.0
        /// The device's first `renew` after the handoff.
        static let firstRenew: Double = 10
        /// How often a foreground device renews (for reference; the host only judges absence).
        static let renewEvery: Double = 5
        /// No `renew` this long after the last: it ends.
        static let absence: Double = 15
        /// The most it is held before a one-window grant to the same connection.
        static let untilGrant: Double = 90
        /// From the verified raw unlock to the gate's settled, confirmed unlock of this user; none: released.
        static let settleWait: Double = 8

        /// The gate fails the held socket: it settled unlocked and then read anything else, or it never settled
        /// unlocked within `settleWait` of the hold.
        static func gateFails(unlockedSeen: Bool, unlockedNow: Bool, heldFor: Double) -> Bool {
            unlockedSeen ? !unlockedNow : heldFor >= settleWait
        }

        /// What a pending handoff does now, from the raw fence's unlock and the AppShare link.
        enum Verdict: Equatable { case transfer, wait, refuse }

        static func verdict(unlock: ScreenSignInFence.Unlock, linkReady: Bool) -> Verdict {
            guard linkReady else { return .refuse }
            switch unlock {
            case .own: return .transfer
            case .pending: return .wait
            case .no: return .refuse
            }
        }

        /// The held socket's lease: renewed by the same foreground device, granted at most once.
        struct Lease: Equatable {
            let token: String
            let connection: ObjectIdentifier
            let heldAt: Double
            private(set) var renewedAt: Double?
            private(set) var granted = false

            init(token: String, connection: ObjectIdentifier, heldAt: Double) {
                self.token = token; self.connection = connection; self.heldAt = heldAt
            }

            /// A `renew` judged against the deadline that ran before it: one that comes after the lease lapsed revives
            /// nothing (false) and the caller releases it.
            mutating func renew(now: Double) -> Bool {
                guard !expired(now: now) else { return false }
                renewedAt = now
                return true
            }
            /// A one-window grant to the same connection went live: the 90-second cap no longer applies.
            mutating func grant() { granted = true }

            func expired(now: Double) -> Bool {
                if let renewedAt {
                    if now - renewedAt >= Handoff.absence { return true }
                } else if now - heldAt >= Handoff.firstRenew {
                    return true
                }
                return !granted && now - heldAt >= Handoff.untilGrant
            }
        }

        /// Everything that keeps a held socket: every one must hold at every check, or it is released.
        struct HoldFacts: Equatable {
            var connectionCurrent = false     // the same NWConnection is still this id's connection
            var ready = false
            var paired = false
            var encrypted = false
            var revoked = false
            var shuttingDown = false
            var asleep = false
            /// The raw fence still reads this user's own verified unlock at the epoch the socket was held at.
            var ownUnlockSameEpoch = false
            /// `gateFails`: the gate read anything but unlocked after it had settled unlocked, or never settled
            /// unlocked within `settleWait`.
            var gateRelocked = false
            /// A one-window share or pick of another connection.
            var otherOwnerShare = false
            /// A share to this connection went live and has ended since.
            var grantedShareEnded = false
            /// A picker was offered to this connection after the unlock and has gone without a grant.
            var pickerEnded = false
            var leaseExpired = false
        }

        static func holds(_ f: HoldFacts) -> Bool {
            f.connectionCurrent && f.ready && f.paired && f.encrypted && !f.revoked && !f.shuttingDown && !f.asleep
                && f.ownUnlockSameEpoch && !f.gateRelocked && !f.otherOwnerShare && !f.grantedShareEnded
                && !f.pickerEnded && !f.leaseExpired
        }

        /// A device's `release` or `renew` outside the locked gate: only the exact holder's or pending attempt's
        /// token on the same connection, from a paired, encrypted, ready, unrevoked session. Never creates anything.
        enum Control: Equatable { case renewHolder, releaseHolder, releasePending, drop }

        struct ControlFacts: Equatable {
            var paired = false
            var encrypted = false
            var ready = false
            var revoked = false
            var sameConnection = false
            var holder: (token: String, connection: ObjectIdentifier)? = nil
            var pending: (token: String, connection: ObjectIdentifier)? = nil

            static func == (a: ControlFacts, b: ControlFacts) -> Bool {
                a.paired == b.paired && a.encrypted == b.encrypted && a.ready == b.ready && a.revoked == b.revoked
                    && a.sameConnection == b.sameConnection && a.holder?.token == b.holder?.token
                    && a.holder?.connection == b.holder?.connection && a.pending?.token == b.pending?.token
                    && a.pending?.connection == b.pending?.connection
            }
        }

        static func control(_ f: ScreenSignIn.Frame, from id: ObjectIdentifier, _ c: ControlFacts) -> Control {
            guard f.op == .release || f.op == .renew, f.body.isEmpty,
                  c.paired, c.encrypted, c.ready, !c.revoked, c.sameConnection else { return .drop }
            if let h = c.holder, h.token == f.token, h.connection == id {
                return f.op == .renew ? .renewHolder : .releaseHolder
            }
            if f.op == .release, let p = c.pending, p.token == f.token, p.connection == id { return .releasePending }
            return .drop
        }
    }
}
