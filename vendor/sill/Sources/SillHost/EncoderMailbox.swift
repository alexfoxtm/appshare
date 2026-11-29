import Foundation
import CoreMedia

/// HEVCEncoder's frames on their way into VideoToolbox, kept apart from VideoToolbox itself: the
/// one frame inside it, the one-slot mailbox behind it (a newer frame replaces a waiting one), the
/// watchdog's clock, and what the next frame to go in carries (a timestamp later than the last
/// one's, a requested keyframe). No locking and no dispatching: HEVCEncoder keeps it under its
/// lock, makes the VideoToolbox calls and queues the hand-overs on its serial `encodeQueue`.
///
/// One frame inside at a time, on the hardware and the software encoder alike: the next goes in
/// when the last came back. Two at once was measured against the hardware's slow state and
/// dropped (CLAUDE.md, "The 33 fps plateau").
///
/// Foundation and CoreMedia only, so it is checked on its own with swiftc against a stand-in for
/// VideoToolbox that returns frames after programmable delays, in virtual time
/// (`Tests/checks/encoder-mailbox`, which CI runs).
struct EncoderMailbox<Frame> {
    /// The frame let in and not yet back.
    struct Inside: Equatable {
        let id: Int
        /// When its watchdog clock started: when it was let in, and again when `submit` handed it
        /// to VideoToolbox.
        var since: CFTimeInterval
        /// `submit` has handed it to VideoToolbox. Until then it is on `encodeQueue`, and once the
        /// session is dead it never goes in.
        var handed: Bool
    }
    /// The frame let in and not yet back; nil while the place is free. A dead session never clears
    /// it.
    private(set) var inside: Inside?
    /// The newest frame that found the place taken.
    private(set) var waiting: Frame?
    /// The watchdog gave up on this session, or its owner did: nothing goes in or out any more.
    private(set) var dead = false
    /// The last timestamp handed to VideoToolbox. Timestamps never go backwards (frame reordering
    /// is off): see `handOver`.
    private(set) var lastPTS: CMTime = .invalid
    /// The next frame to go in becomes a keyframe.
    var keyframeRequested = false
    /// A recovery attached to a particular admitted frame. A newer replacement inherits it.
    private var recoveryFromID: Int?
    /// A fresh request or replacement encoder starts a new retry budget. A late failure from
    /// an earlier request cannot spend that budget.
    private(set) var recoveryGeneration: UInt64 = 0
    private var keyframeRetries = 0
    /// Whether this session still owes publication a usable IDR keyframe (with parameter sets and
    /// payload). Starts true for a fresh session and resets to true after a slow-state session swap.
    private(set) var needsUsableKeyframe = true
    /// Monotonic session generation incremented on every slow-state session swap so a retiring
    /// session's late IDR callback cannot clear the new session's `needsUsableKeyframe`.
    private(set) var sessionGeneration: UInt64 = 0
    /// The last id given out: 1 for the first frame let in, 2 for the next, and so on.
    private var lastID = 0

    enum Admission: Equatable {
        /// Let in as frame `id`: hand it to VideoToolbox (`handOver`, then the encode call).
        case goesIn(id: Int)
        /// The place is taken: it waits in the mailbox. `replaced`: it pushed out an older waiting
        /// frame, which is dropped (the newer frame wins).
        case waits(replaced: Bool)
        /// The session is dead: dropped.
        case dropped
    }

    /// A new frame, from the capture or a keyframe's re-encode.
    mutating func admit(_ frame: Frame, now: CFTimeInterval, forceKeyframe: Bool = false) -> Admission {
        guard !dead else { return .dropped }
        if forceKeyframe {
            beginKeyframeRecovery()
            recoveryFromID = lastID + 1
        }
        if inside == nil { return .goesIn(id: letIn(now: now)) }
        let replaced = waiting != nil
        waiting = frame
        return .waits(replaced: replaced)
    }

    private mutating func letIn(now: CFTimeInterval) -> Int {
        lastID += 1
        inside = Inside(id: lastID, since: now, handed: false)
        return lastID
    }

    struct HandOver: Equatable {
        let pts: CMTime
        let keyframe: Bool
        /// The frame's own timestamp was not later than the last one handed over.
        let ptsFixed: Bool
    }

    /// `submit`, on the serial `encodeQueue`, is about to hand frame `id` to VideoToolbox: its
    /// clock starts again, its timestamp is made later than the last one handed over (a keyframe's
    /// re-encode is stamped just after the last frame that went in, and a frame let in before it
    /// may go in first), and a requested keyframe goes with it. Nil when the session died after
    /// the frame was let in.
    mutating func handOver(_ id: Int, pts requested: CMTime, now: CFTimeInterval) -> HandOver? {
        guard !dead else { return nil }
        if inside?.id == id { inside = Inside(id: id, since: now, handed: true) }
        var pts = requested
        var fixed = false
        if lastPTS.isValid, CMTimeCompare(pts, lastPTS) <= 0 {
            pts = CMTimeAdd(lastPTS, CMTime(value: 1, timescale: 1000))
            fixed = true
        }
        lastPTS = pts
        let recovery = recoveryFromID.map { id >= $0 } ?? false
        if recovery { recoveryFromID = nil }
        let keyframe = keyframeRequested || recovery
        keyframeRequested = false
        return HandOver(pts: pts, keyframe: keyframe, ptsFixed: fixed)
    }

    enum Return {
        /// The session is dead: its late output must never be forwarded (its devices have moved on
        /// to a new session, with a new size and new parameter sets).
        case late
        /// A second notice for a frame already back (an error status and a handler call for the
        /// same frame): nothing is freed twice.
        case duplicate
        /// The place is free.
        case freed
        /// The waiting frame takes the place as frame `id`: hand it to VideoToolbox.
        case next(Frame, id: Int)
    }

    /// VideoToolbox let go of frame `id`: its output came, or the encode call refused it.
    /// A usable startup keyframe satisfies the requirement before the waiting frame takes over.
    mutating func returned(_ id: Int, now: CFTimeInterval, usableKeyframeGeneration: UInt64? = nil) -> Return {
        guard !dead else { return .late }
        guard inside?.id == id else { return .duplicate }
        if let usableKeyframeGeneration {
            noteEncodedOutput(isKeyframe: true, hasParameterSets: true, deliveredPayload: true,
                              sessionGeneration: usableKeyframeGeneration)
        }
        inside = nil
        guard let frame = waiting else { return .freed }
        waiting = nil
        return .next(frame, id: letIn(now: now))
    }

    /// A frame is on its way to VideoToolbox: let in and not handed over yet (on `encodeQueue`), or
    /// waiting in the mailbox. The next hand-over then carries a requested keyframe, with no
    /// re-encode needed (HEVCEncoder.keyframeCheck).
    var frameOnItsWay: Bool { waiting != nil || inside?.handed == false }

    /// The watchdog: true, once, when the frame inside has been there more than `after` seconds
    /// by its clock without coming back. The session is dead from then on.
    mutating func giveUpIfHung(now: CFTimeInterval, after: CFTimeInterval) -> Bool {
        guard !dead, let inside, now - inside.since > after else { return false }
        giveUp()
        return true
    }

    /// Nothing more goes in, and the waiting frame is dropped. True when a frame is still inside
    /// VideoToolbox (handed over and not back); a frame still on `encodeQueue` never goes in now.
    @discardableResult
    mutating func giveUp() -> Bool {
        dead = true; waiting = nil
        return inside?.handed == true
    }

    /// A slow-state replacement session took over: advance the session generation and require a
    /// usable IDR keyframe from the new session so a retiring session's late IDR cannot clear it.
    mutating func noteSessionSwapped() {
        sessionGeneration &+= 1
        needsUsableKeyframe = true
        beginKeyframeRecovery()
    }

    private mutating func beginKeyframeRecovery() {
        recoveryGeneration &+= 1
        keyframeRetries = 0
    }

    /// Both a viewer request and a retry can mark the next frame. Only a viewer request renews
    /// the budget. Forced admissions renew it separately without marking an older frame.
    mutating func requestKeyframe(retrying generation: UInt64?) -> Bool {
        guard !dead else { return false }
        if let generation {
            guard generation == recoveryGeneration, keyframeRetries < 3 else { return false }
            keyframeRetries += 1
        } else {
            beginKeyframeRecovery()
        }
        keyframeRequested = true
        return true
    }

    mutating func noteKeyframeDelivered(recoveryGeneration generation: UInt64) {
        guard !dead, generation == recoveryGeneration else { return }
        keyframeRetries = 0
    }

    /// A queued frame can still be forced for startup even if an adaptive recovery belongs to
    /// a newer frame. It must leave that recovery's retries alone.
    func keyframeRecoveryGeneration(for frameID: Int) -> UInt64? {
        if let recoveryFromID, frameID < recoveryFromID { return nil }
        return recoveryGeneration
    }

    /// Record an encoded output after payload extraction. Returns `true` only when a usable IDR
    /// keyframe (sync sample + parameter sets + payload) for the live `sessionGeneration` was
    /// delivered, clearing `needsUsableKeyframe`.
    @discardableResult
    mutating func noteEncodedOutput(isKeyframe: Bool, hasParameterSets: Bool,
                                    deliveredPayload: Bool, sessionGeneration: UInt64) -> Bool {
        guard !dead, sessionGeneration == self.sessionGeneration,
              isKeyframe && hasParameterSets && deliveredPayload else { return false }
        needsUsableKeyframe = false
        return true
    }

    /// Whether VideoToolbox should receive ForceKeyFrame (and retry on failure/non-sync):
    /// requested explicitly, swapping to a fresh session, or still awaiting an initial usable IDR.
    static func forcesKeyframe(requested: Bool, swappedSession: Bool, needsUsableKeyframe: Bool) -> Bool {
        requested || swappedSession || needsUsableKeyframe
    }

    enum Teardown: Equatable {
        /// Nothing to wait for: invalidate the session.
        case idle
        /// A live session with a frame let in: let VideoToolbox finish it first.
        case drain
        /// Given up on with a frame inside VideoToolbox: never wait for it (a stuck encoder never
        /// lets go). Its clock started at `since`, when it was handed over.
        case stalled(since: CFTimeInterval)
    }

    /// What the session's teardown does (HEVCEncoder's deinit).
    var teardown: Teardown {
        guard let inside else { return .idle }
        guard dead else { return .drain }
        return inside.handed ? .stalled(since: inside.since) : .idle
    }
}
