import CoreGraphics
import Foundation
import Network
import StreamProtocol

/// Exercises the installed app's own permissions and the real Apple service. Stops before account credentials.
package final class ScreenSignInCheck: @unchecked Sendable {
    private let token = UUID().uuidString.lowercased()
    private var relay: ScreenSignInRelay?
    private var step = 0
    private var includesAccount = false
    private var receivedReady = false

    package init() {}

    package func run() -> Never {
        let connection = ObjectIdentifier(self)
        let includesAccount = SessionLock.consoleReading() == .screenLocked
        self.includesAccount = includesAccount
        let probe = ScreenSignInRelay(token: token, connectionID: connection, stamp: .init(revision: 0, fence: 0),
                                     includesAccount: includesAccount,
                                     writeBlockedBy: { !includesAccount || SessionLock.consoleReading() == .screenLocked ? nil : .rawLockFence },
                                     deliver: { [self] frame, _ in receive(frame) },
                                     ended: { [self] _, _ in exit(step == 3 ? 0 : 1) })
        self.relay = probe
        probe.start()
        DispatchQueue.global().asyncAfter(deadline: .now() + 15) {
            print("Screen Sharing did not finish the sign-in service check.")
            exit(1)
        }
        dispatchMain()
    }

    private func receive(_ frame: ScreenSignIn.Frame) {
        if frame.op == .error { print("Apple Screen Sharing sign-in is unavailable."); return }
        if frame.op == .ready {
            guard !receivedReady, includesAccount ? frame.accountName != nil : frame.body.isEmpty else { exit(1) }
            receivedReady = true
            if includesAccount { print("Verified the locked console account.") }
            return
        }
        guard frame.op == .data, let relay else { return }
        guard receivedReady else { exit(1) }
        relay.device(.init(op: .ack, token: token))
        switch step {
        case 0 where frame.body == Data("RFB 003.008\n".utf8):
            step = 1
            relay.device(.init(op: .data, token: token, body: frame.body))
        case 1 where frame.body == Data([1, 30]):
            step = 2
            relay.device(.init(op: .data, token: token, body: Data([30])))
        case 2 where frame.body.count >= 4:
            let keyLength = Int(frame.body[2]) * 256 + Int(frame.body[3])
            guard ScreenSignInRFB.keyLengths.contains(keyLength), frame.body.count == 4 + 2 * keyLength else { exit(1) }
            step = 3
            print("Verified Apple's sign-in challenge. No credentials were submitted.")
            relay.device(.init(op: .close, token: token))
        default:
            exit(1)
        }
    }
}

/// AppShare's screen sign-in, one attempt (ScreenSignInPolicy.Channel): Apple's Screen Sharing on 127.0.0.1:5900,
/// proved before and after connecting (ScreenSignInService), the handshake filtered both ways (ScreenSignInRFB), the
/// device's frames in and ours out with one `data` outstanding per direction. After Screen Sharing accepted the account
/// the host sends the one shared ClientInit itself, discards the ServerInit, keeps the socket open and waits for macOS's
/// own unlock (`unlocked`); none within `unlockWait`: `error locked`. Everything runs on `queue`; `deliver` hands frames
/// to the server (which fences them again by the lock), `ended` reports the end once.
///
/// Interactive (`interactive`): after the accepted account the same socket stays Apple's normal shared session. The
/// host keeps the ServerInit's size, asks for Raw updates in its fixed pixel format (ScreenSignInScreen), assembles the
/// framebuffer, and sends the device a downsampled JPEG (ScreenSignInPicture) at most every `pictureInterval`, one
/// outstanding until its `ack`. The device's checked pointer and keys go to this socket alone, only while `writeBlockedBy`
/// permits this user's own locked console at the attempt's stamp; nothing is posted on this Mac. Any end (unlock,
/// revoke, close, stop, the hard limit) cancels the socket and drops the framebuffer first, and a picture still being
/// encoded is dropped too (`screenEpoch`).
///
/// Handoff (`handoff`, an `open` with body [2], negotiated; ScreenSignInPolicy.Handoff): a raw fence move (any of
/// `rawChanged`, `revoke` from the fence, or `writeBlockedBy` seen first by a pump, a tick, a write or an encoded
/// picture) after the device acknowledged a picture stops the channel at once instead of cancelling the socket:
/// nothing is sent or forwarded any more, the framebuffer and the filter are wiped, the pending read is discarded, no
/// update request or key follows. `handoffVerdict` then decides: this user's own verified unlock hands the same socket
/// to a `ScreenSignInHandoffHolder` (`handedOff`) and the device gets one `handoff`; anything else, or nothing within
/// `Handoff.verifyWindow`, cancels the socket as any other end does.
final class ScreenSignInRelay: @unchecked Sendable {
    enum CloseSource: String, Sendable {
        case displayGeometry = "display-geometry"
        case rawLockFence = "raw-lock-fence"
        case sessionGone = "session-gone"
        case viewerClose = "viewer-close"
        case confirmedUnlock = "confirmed-unlock"
        case handoff
        case unknown
    }

    let token: String
    let connectionID: ObjectIdentifier
    let stamp: ScreenSignInPolicy.Stamp
    private let queue = DispatchQueue(label: "appshare.screen-sign-in", qos: .userInitiated)
    private var channel: ScreenSignInPolicy.Channel
    private var rfb = ScreenSignInRFB()
    private var socket: NWConnection?
    private var timer: DispatchSourceTimer?
    private var heldServerBytes = Data()
    private var proving = false
    private let includesAccount: Bool
    /// The device asked for Apple's lock screen after the account (negotiated; ScreenSignInPolicy.Channel.interactive).
    let interactive: Bool
    /// The device asked for the foreground one-window handoff (negotiated; ScreenSignInPolicy.Handoff).
    let handoff: Bool
    /// Bumped when the socket stops being read here (the handoff's stop): a read completion of an earlier generation
    /// is discarded unseen and never re-armed.
    private var readGeneration = 0
    /// The holder a stale read's end is told to (the read armed before the stop outlives this relay).
    private final class ReadTail: @unchecked Sendable { weak var holder: ScreenSignInHandoffHolder? }
    private let readTail = ReadTail()
    /// Interactive: the framebuffer, once Screen Sharing's ServerInit came; nil before and after.
    private var screen: ScreenSignInScreen?
    /// Interactive: bumped at every end, so a picture encoded for an earlier state is never sent.
    private var screenEpoch = 0
    private var encoding = false
    private var updateRequested = false
    private var lastRequestAt: Double = 0
    /// Interactive: RFB input writes not yet completed (bounded: past `maxPendingInput` the attempt ends).
    private var pendingInput = 0
    static let maxPendingInput = 64
    /// Whether this attempt is still live, readable from any queue: the server sends nothing but `close` or `error`
    /// of a relay that is not (StreamServer.sendScreenSignIn), so a picture or `data` queued before an end never
    /// follows it, even to the same socket under the same lock stamp.
    private let liveLock = NSLock()
    private var liveFlag = true
    private var displayRevision: UInt64?
    var live: Bool {
        liveLock.lock()
        let active = liveFlag, expected = displayRevision
        liveLock.unlock()
        return active && (expected == nil || expected == displayRevisionNow())
    }
    /// Whether the attempt is stopped for the handoff or handed off (readable from any queue).
    var handingOff: Bool { liveLock.lock(); defer { liveLock.unlock() }; return handoffFlag }
    private var handoffFlag = false
    /// TEST ONLY seams: the display revision and the main display's region in Screen Sharing's framebuffer, the
    /// console account's name, and Screen Sharing's port (the fixture's own fake server on an ephemeral port).
    var displayRevisionNow: @Sendable () -> UInt64? = { ScreenSignInDisplays.revision }
    var mainRegion: @Sendable (Int, Int) -> ScreenSignInScreen.Region? = { w, h in
        ScreenSignInDisplays.Layout.current()?.mainRegion(width: w, height: h)
    }
    var consoleAccount: @Sendable () -> String? = { ScreenSignInService.consoleAccountName() }
    var serverPort: UInt16 = ScreenSignInService.port
    /// The pending handoff's verdict now, with the raw fence epoch it read (the holder's identity).
    private let handoffVerdict: @Sendable () -> (verdict: ScreenSignInPolicy.Handoff.Verdict, fenceEpoch: UInt64)
    private let handedOff: @Sendable (ScreenSignInHandoffHolder) -> Void
    private let handoffGone: @Sendable () -> Void
    /// TEST ONLY seam: the JPEG encoder (off the relay's queue).
    var encodePicture: @Sendable (CGImage) -> Data? = { ScreenSignInPicture.jpeg($0) }
    /// A frame for the device, with this attempt's liveness for the server to read again at egress.
    private let deliver: @Sendable (ScreenSignIn.Frame, @escaping @Sendable () -> Bool) -> Void
    private let writeBlockedBy: @Sendable () -> CloseSource?
    private let ended: @Sendable (ScreenSignIn.Reason?, CloseSource) -> Void
    /// Accepted interactive input only, after the fence allowed the write. Opening the relay does not call it.
    /// Runs the send under the caller's attempt lock. The closure performs the socket send and reports whether it was issued.
    private let onInteractiveWrite: @Sendable (ObjectIdentifier, String, UInt64, @escaping () -> Bool) -> Bool
    /// TEST ONLY seam: the service proofs (the checks never reach launchd, Security or the port).
    var proveBefore: @Sendable () -> Bool = { ScreenSignInService.before() }
    var proveAfter: @Sendable (UInt16) -> Bool = { ScreenSignInVerification.after(localPort: $0) }

    private static func clock() -> Double { ProcessInfo.processInfo.systemUptime }

    init(token: String, connectionID: ObjectIdentifier, stamp: ScreenSignInPolicy.Stamp,
         includesAccount: Bool = false, interactive: Bool = false, handoff: Bool = false,
         writeBlockedBy: @escaping @Sendable () -> CloseSource?,
         onInteractiveWrite: @escaping @Sendable (ObjectIdentifier, String, UInt64, @escaping () -> Bool) -> Bool = { _, _, _, send in send() },
         handoffVerdict: @escaping @Sendable () -> (verdict: ScreenSignInPolicy.Handoff.Verdict, fenceEpoch: UInt64) = { (.refuse, 0) },
         handedOff: @escaping @Sendable (ScreenSignInHandoffHolder) -> Void = { $0.release() },
         handoffGone: @escaping @Sendable () -> Void = {},
         deliver: @escaping @Sendable (ScreenSignIn.Frame, @escaping @Sendable () -> Bool) -> Void, ended: @escaping @Sendable (ScreenSignIn.Reason?, CloseSource) -> Void) {
        self.token = token; self.connectionID = connectionID; self.stamp = stamp
        self.deliver = deliver; self.ended = ended
        self.includesAccount = includesAccount
        self.writeBlockedBy = writeBlockedBy
        self.onInteractiveWrite = onInteractiveWrite
        self.interactive = interactive && includesAccount
        self.handoff = handoff && interactive && includesAccount
        self.handoffVerdict = handoffVerdict
        self.handedOff = handedOff
        self.handoffGone = handoffGone
        channel = ScreenSignInPolicy.Channel(token: token, connection: connectionID, stamp: stamp, openedAt: Self.clock(),
                                             interactive: interactive && includesAccount,
                                             handoff: handoff && interactive && includesAccount)
        rfb = ScreenSignInRFB(interactive: interactive && includesAccount)
    }

    func start() {
        queue.async { [self] in
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 0.1, repeating: 0.1)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
            let prove = proveBefore
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let ok = prove()
                self?.queue.async { self?.proved(before: ok) }
            }
        }
    }

    /// A device frame of this token (the coordinator matched token, connection and stamp).
    func device(_ frame: ScreenSignIn.Frame) {
        queue.async { [self] in
            let hadPicture = channel.pictureAcked
            switch channel.fromDevice(frame, now: Self.clock()) {
            case .frames(let frames): send(frames, endingFrom: frame.op == .close || frame.op == .release ? .viewerClose : .unknown)
            case .write(let bytes):
                let out = rfb.fromDevice(bytes)
                if let fail = out.fail { send(channel.end(fail)); return }
                write(out.toPeer) { [weak self] in self?.send(self?.channel.deviceDataWritten() ?? []) }
            case .input(let interaction):
                forward(interaction)
            }
            if frame.op == .ack {
                if !hadPicture && channel.pictureAcked {
                    print("Screen sign-in: the device acknowledged the first temporary screen image.")
                }
                pumpScreen()
            }
        }
    }

    /// macOS confirmed the unlock (the gate's settled reading). A handoff attempt stops (if it may) and is verified.
    func unlocked() {
        queue.async { [self] in
            if channel.state == .handingOff || channel.mayHandOff { fenceMoved(.confirmedUnlock, reason: nil); return }
            send(channel.unlocked(), endingFrom: .confirmedUnlock)
        }
    }

    /// The lock, the session or the offer changed: it ends with `reason`. A move of the lock fence itself goes the
    /// handoff's way when it may (`fenceMoved`); every other source ends it.
    func revoke(_ reason: ScreenSignIn.Reason, source: CloseSource = .unknown) {
        queue.async { [self] in
            if source == .rawLockFence || source == .confirmedUnlock { fenceMoved(source, reason: reason); return }
            send(channel.end(reason), endingFrom: source)
        }
    }

    /// A raw witness stopped reading this user's locked screen (ScreenSignInFence), or a stopped handoff's fence moved
    /// again: it ends at once, or stops for (and is judged for) the handoff. Waiting after an accepted account, with a
    /// plain `close` (the list says the rest once macOS confirms); otherwise `closed`.
    func rawChanged() {
        queue.async { [self] in fenceMoved(.rawLockFence, reason: channel.accepted ? nil : .closed) }
    }

    // MARK: The handoff, on `queue`

    /// Every fence move comes here, whoever saw it first. Stopped already: judged again. May hand off: stops now and is
    /// judged. Otherwise: the end it always was.
    private func fenceMoved(_ source: CloseSource, reason: ScreenSignIn.Reason?) {
        if channel.state == .handingOff { judgeHandoff(); return }
        if channel.quiesce(now: Self.clock()) { stopForHandoff(); judgeHandoff(); return }
        send(channel.end(reason), endingFrom: source)
    }

    /// Nothing of the desktop either way from here: egress off (the server drops anything queued: `live`), every
    /// picture being encoded stale, the framebuffer and the filter wiped, the pending read discarded and never re-armed.
    private func stopForHandoff() {
        liveLock.lock(); liveFlag = false; handoffFlag = true; liveLock.unlock()
        screenEpoch &+= 1
        encoding = false
        screen?.discard()
        screen = nil
        rfb.close()
        heldServerBytes = Data()
        readGeneration &+= 1
        updateRequested = true
        print("Screen sign-in: stopped the lock screen view at a raw unlock; verifying it.")
    }

    private func judgeHandoff() {
        guard channel.state == .handingOff else { return }
        let judged = handoffVerdict()
        switch judged.verdict {
        case .wait: return
        case .refuse: send(channel.end(.closed), endingFrom: .rawLockFence)
        case .transfer: transfer(fenceEpoch: judged.fenceEpoch)
        }
    }

    /// The same, already verified socket to its holder; this relay never touches it again.
    private func transfer(fenceEpoch: UInt64) {
        guard let s = socket, s.state == .ready else { send(channel.end(.closed), endingFrom: .sessionGone); return }
        var localPort: UInt16 = 0
        if case .hostPort(_, let port)? = s.currentPath?.localEndpoint { localPort = port.rawValue }
        socket = nil
        let identity = ScreenSignInHandoffHolder.Identity(token: token, connectionID: connectionID, stamp: stamp,
                                                          fenceEpoch: fenceEpoch, localPort: localPort, heldAt: Self.clock())
        let holder = ScreenSignInHandoffHolder(taking: s, identity: identity, gone: handoffGone)
        readTail.holder = holder
        print("Screen sign-in: verified this user's unlock; holding the authenticated Screen Sharing session.")
        handedOff(holder)
        send(channel.handOff(), endingFrom: .handoff)
    }

    // MARK: On `queue`

    private func proved(before ok: Bool) {
        guard !channel.ended else { return }
        guard ok else { send(channel.end(.unavailable)); return }
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        params.preferNoProxies = true
        let c = NWConnection(host: NWEndpoint.Host(ScreenSignInService.host),
                             port: NWEndpoint.Port(rawValue: serverPort)!, using: params)
        socket = c
        c.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready: self.receive()
            case .failed, .cancelled: self.queue.async { self.socketGone() }
            default: break
            }
        }
        c.start(queue: queue)
    }

    private func receive() {
        // Interactive reads take Raw rectangles in larger pieces; the handshake's stay small.
        let most = interactive && rfb.attached ? 1 << 20 : ScreenSignIn.maxData
        let generation = readGeneration
        let tail = readTail
        socket?.receive(minimumIncompleteLength: 1, maximumLength: most) { [weak self] data, _, done, error in
            let ended = done || error != nil
            guard let self else { if ended { tail.holder?.peerEnded() }; return }
            // Stopped for the handoff since this read was armed: whatever it brought is dropped unseen, never re-armed.
            // Only its end is heard: a socket Screen Sharing ended while stopped is never handed off; one already held
            // tells its holder.
            guard generation == self.readGeneration, self.channel.state != .handingOff, !self.channel.handedOff else {
                guard ended else { return }
                if self.channel.state == .handingOff {
                    self.send(self.channel.end(.closed), endingFrom: .sessionGone)
                } else {
                    tail.holder?.peerEnded()
                }
                return
            }
            // The lock fence first, before any byte of this read is looked at and before anything is re-armed: moved,
            // the read is dropped unopened. A live socket may stop for the handoff (and be judged); one that ended
            // with this read (EOF or error) cannot be held and ends with the attempt.
            if let source = self.writeBlockedBy() {
                let reason: ScreenSignIn.Reason? = self.channel.accepted ? nil : .closed
                if done || error != nil { self.send(self.channel.end(reason), endingFrom: source) }
                else { self.fenceMoved(source, reason: reason) }
                return
            }
            if let data, !data.isEmpty { self.fromServer(data) }
            if done || error != nil { self.socketGone(); return }
            // Never re-armed once stopped for the handoff or handed off (the generation moved too).
            if !self.channel.ended, self.channel.state != .handingOff, generation == self.readGeneration { self.receive() }
        }
    }

    private func fromServer(_ data: Data) {
        guard !channel.ended else { return }
        // Nothing reaches the device before the process that answered is proved Apple's: its first bytes are held.
        if channel.state == .opening {
            heldServerBytes.append(data)
            guard heldServerBytes.count >= 12, !proving else {
                if heldServerBytes.count > 4096 { send(channel.end(.unavailable)) }
                return
            }
            proving = true
            let prove = proveAfter
            let includesAccount = includesAccount
            let writeBlockedBy = writeBlockedBy
            let account = consoleAccount
            // This connection's own source port: the kernel's table must show Screen Sharing at its far end.
            var localPort: UInt16 = 0
            if case .hostPort(_, let port)? = socket?.currentPath?.localEndpoint {
                localPort = port.rawValue
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let ok = prove(localPort)
                let accountBody: Data?
                if includesAccount, ok, writeBlockedBy() == nil {
                    accountBody = account().map { Data($0.utf8) }
                } else {
                    accountBody = includesAccount ? nil : Data()
                }
                self?.queue.async { self?.proved(after: ok, accountBody: accountBody) }
            }
            return
        }
        filterServer(data)
    }

    private func proved(after ok: Bool, accountBody: Data?) {
        guard !channel.ended else { return }
        guard ok else { send(channel.end(.unavailable)); return }
        if let source = writeBlockedBy() { send(channel.end(.closed), endingFrom: source); return }
        send(channel.ready(body: accountBody))
        let held = heldServerBytes
        heldServerBytes = Data()
        filterServer(held)
    }

    private func filterServer(_ data: Data) {
        let wasAuthenticated = rfb.authenticated
        let out = rfb.fromServer(data)
        if let fail = out.fail {
            // After the account was accepted a malformed ServerInit only drops Screen Sharing's socket; the wait goes on.
            if channel.accepted { dropScreen(); return }
            send(channel.toDevice(out.toPeer, now: Self.clock()))   // a refusal's result and reason reach the device
            send(channel.end(fail))
            return
        }
        send(channel.toDevice(out.toPeer, now: Self.clock()))
        if !wasAuthenticated, rfb.authenticated {
            print("Screen sign-in: Apple Screen Sharing accepted the account.")
            channel.authenticated(now: Self.clock())
            if interactive {
                guard let revision = displayRevisionNow() else { send(channel.end(.unavailable)); return }
                liveLock.lock()
                displayRevision = revision
                liveLock.unlock()
            }
            // Apple's normal session setup: the one shared ClientInit, from the host, never the device's.
            if let initByte = rfb.hostClientInit() { write(initByte) {} }
        }
        guard interactive, channel.state == .interactive else { return }
        if screen == nil, let size = rfb.serverSize {
            guard live, let region = mainRegion(size.width, size.height), live,
                  let s = ScreenSignInScreen(width: size.width, height: size.height, region: region) else {
                print("Screen sign-in: could not identify the main display in the Screen Sharing image.")
                send(channel.end(.unavailable))
                return
            }
            screen = s
            updateRequested = true
            lastRequestAt = Self.clock()
            write(s.setup()) {}
        }
        if !out.screen.isEmpty {
            guard let screen, screen.feed(out.screen) else { dropScreen(); return }
            if screen.updates != seenUpdates { seenUpdates = screen.updates; updateRequested = false }
            pumpScreen()
        }
    }

    // MARK: Interactive, on `queue`

    private var seenUpdates = 0

    /// The next picture if one may go, and the next update request if none is outstanding. Checks the end, the lock
    /// and the stamp before it reads the framebuffer or queues anything.
    private func pumpScreen() {
        guard interactive, !channel.ended, channel.state == .interactive, let screen, !screen.failed else { return }
        if let source = writeBlockedBy() { fenceMoved(source, reason: .closed); return }
        if let source = displayCloseSource() { send(channel.end(.closed), endingFrom: source); return }
        let now = Self.clock()
        // Only between Screen Sharing's messages, so a picture never shows half a rectangle.
        if !encoding, screen.dirty, screen.betweenMessages, channel.mayPicture(now: now),
           let image = ScreenSignInPicture.scaled(screen) {
            screen.taken()
            encoding = true
            let epoch = screenEpoch
            let encode = encodePicture
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let jpeg = encode(image)
                self?.queue.async { self?.encoded(jpeg, epoch: epoch) }
            }
        }
        if !updateRequested, now - lastRequestAt >= ScreenSignInPolicy.pictureInterval {
            updateRequested = true
            lastRequestAt = now
            write(screen.request(incremental: true)) {}
        }
    }

    private func encoded(_ jpeg: Data?, epoch: Int) {
        encoding = false
        // Stale: the attempt ended, the screen went, or the lock moved while it was encoded. Never sent.
        guard epoch == screenEpoch, !channel.ended, channel.state == .interactive, screen != nil else { return }
        if let source = writeBlockedBy() { fenceMoved(source, reason: .closed); return }
        if let source = displayCloseSource() { send(channel.end(.closed), endingFrom: source); return }
        guard let jpeg else { dropScreen(); return }
        send(channel.picture(jpeg, now: Self.clock()))
    }

    /// The device's checked pointer or key, onto this socket alone, in order, bounded.
    private func forward(_ interaction: ScreenSignInScreen.Interaction) {
        guard channel.state == .interactive, let screen, !screen.failed, socket != nil else { return }   // no screen yet or any more: dropped
        _ = onInteractiveWrite(connectionID, token, stamp.fence) { [self] in
            guard pendingInput < Self.maxPendingInput else { send(channel.end(.denied)); return false }
            pendingInput += 1
            return write(screen.input(interaction)) { [weak self] in self?.pendingInput -= 1 }
        }
    }

    /// The stored witness attributes this attempt's settled unlock only when it is still this connection, token and epoch.
    func acceptedInteractiveUnlock(_ witness: DarkenFacts.SignInWitness?) -> Bool {
        DarkenFacts.signInAttributesUnlock(witness: witness, connection: connectionID, attempt: token, epoch: stamp.fence)
    }

    /// Screen Sharing's screen can no longer be read: the socket goes, the framebuffer is dropped, and the channel
    /// falls back to the plain wait for macOS's own unlock.
    private func dropScreen() {
        screenEpoch &+= 1
        screen?.discard()
        screen = nil
        socket?.cancel()
        socket = nil
        channel.screenGone(now: Self.clock())
    }

    @discardableResult
    private func write(_ bytes: Data, then: @escaping () -> Void) -> Bool {
        guard !bytes.isEmpty, let socket else { then(); return false }
        // Nothing is written once stopped for the handoff (no update request, no key, no pointer).
        guard channel.state != .handingOff, !channel.ended else { return false }
        if let source = writeBlockedBy() { fenceMoved(source, reason: .closed); return false }
        if let source = displayCloseSource() { send(channel.end(.closed), endingFrom: source); return false }
        socket.send(content: bytes, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.queue.async {
                if error != nil { self.send(self.channel.end(.unavailable)); return }
                then()
            }
        })
        return true
    }

    private func socketGone() {
        guard !channel.ended else { return }
        // Stopped for the handoff: Screen Sharing dropped it before it was held; macOS locks again. Over.
        if channel.state == .handingOff { send(channel.end(.closed), endingFrom: .sessionGone); return }
        // Screen Sharing closed after the account was accepted: still wait for macOS's own reading.
        if channel.accepted { dropScreen(); return }
        send(channel.end(channel.state == .opening ? .unavailable : .closed))
    }

    private func tick() {
        // Stopped for the handoff: no display reading matters any more; judged again, then its verification window.
        if channel.state == .handingOff {
            judgeHandoff()
            send(channel.tick(now: Self.clock()), endingFrom: .rawLockFence)
            return
        }
        if let source = displayCloseSource() { send(channel.end(.closed), endingFrom: source); return }
        send(channel.tick(now: Self.clock()))
        pumpScreen()
    }

    private func displayCloseSource() -> CloseSource? {
        guard !live else { return nil }
        return channel.ended ? .unknown : .displayGeometry
    }

    private func send(_ frames: [ScreenSignIn.Frame], endingFrom source: CloseSource = .unknown) {
        // Ended: no longer live before its final `close` or `error` goes, so nothing queued for it follows.
        if channel.ended { liveLock.lock(); liveFlag = false; liveLock.unlock() }
        for f in frames { deliver(f) { [weak self] in self?.live == true } }
        if channel.ended { finish(source: source) }
    }

    private var finished = false
    private func finish(source: CloseSource) {
        guard !finished else { return }
        finished = true
        screenEpoch &+= 1
        screen?.discard()
        screen = nil
        rfb.close()
        socket?.cancel()
        socket = nil
        timer?.cancel()
        timer = nil
        print("Screen sign-in: attempt ended (source: \(source.rawValue)).")
        if case .ended(let reason) = channel.state {
            switch reason {
            case .denied: print("Screen sign-in: the attempt was denied.")
            case .timeout: print("Screen sign-in: the attempt timed out.")
            case .locked: print("Screen sign-in: the console stayed locked after authentication.")
            default: break
            }
            ended(reason, source)
        }
    }
}
