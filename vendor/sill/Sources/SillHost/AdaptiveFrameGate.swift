import Foundation

/// Paces complete capture frames before encoding. One capture owns one gate and its timer.
/// The caller supplies monotonic seconds, the effective stream ceiling and conservative damage
/// fractions in 0...1. Missing damage preserves the ceiling. No capture or encoder is restarted.
struct AdaptiveFrameGate<Frame> {
    enum Delivery {
        case submit(Frame)
        /// Schedule one wake at this absolute monotonic instant. A newer offer replaces the frame
        /// waiting for that wake, so the final picture is delivered even if capture then goes idle.
        case wait(until: TimeInterval)
        case none
    }

    /// What the policy did, for the stats line and the fixtures. Counters only: the gate stays pure.
    struct Counters: Equatable {
        /// Every change of the admission rate, up or down.
        var rateChanges = 0
        /// Pictures handed over.
        var delivered = 0
        /// Of those, the ones that waited before the hand-over, and how long they waited. A
        /// picture handed over at once is delivered, never held: a zero wait is not a hold.
        var holds = 0
        var heldSeconds: TimeInterval = 0
        var longestHold: TimeInterval = 0
    }

    private(set) var counters = Counters()
    /// When the picture now waiting was offered. Nil when nothing is pending.
    private(set) var pendingSince: TimeInterval?
    /// The admission interval in force when that picture was offered. A later ceiling drop must
    /// not stretch its hold: the cap below is judged against this, not the current rate.
    private var pendingInterval: TimeInterval?
    var hasPending: Bool { pending != nil }
    /// Slack over one interval, for timer rounding.
    static var holdSlack: TimeInterval { 0.005 }

    private enum Profile {
        case text
        case browser
        case standard

        init(bundleID: String?) {
            switch bundleID {
            case "com.apple.TextEdit", "com.apple.Terminal", "com.googlecode.iterm2",
                 "com.anthropic.claudefordesktop", "com.microsoft.VSCode":
                self = .text
            case "com.apple.Safari", "com.google.Chrome", "com.google.Chrome.beta",
                 "com.google.Chrome.canary", "org.mozilla.firefox":
                self = .browser
            default:
                self = .standard
            }
        }

        var quietRate: Int {
            switch self {
            case .text: 12
            case .browser: 24
            case .standard: 30
            }
        }
    }

    private let profile: Profile
    private(set) var ceiling: Int
    /// Current admission rate. It stays within the ceiling supplied by capture, hardware,
    /// viewer and network policy. This is not a request to change the encoder's configured FPS.
    private(set) var rate: Int
    private var active = true
    private var fullCadence = false
    private var pending: Frame?
    private var lastEventAt: TimeInterval
    private var lastFrameAt: TimeInterval?
    private var lastSubmittedAt: TimeInterval?
    private var burstUntil: TimeInterval
    private var lowerRate: Int?
    private var lowerRateSince: TimeInterval?
    private var motionSince: TimeInterval?
    private var previousMotion = false

    /// When the ceiling is already at or below the quiet rate, damage cannot change cadence.
    var needsDamage: Bool { !fullCadence && ceiling > profile.quietRate }

    init(bundleID: String?, ceiling: Int, now: TimeInterval) {
        profile = Profile(bundleID: bundleID)
        self.ceiling = max(1, ceiling)
        rate = self.ceiling
        let start = now.isFinite ? now : 0
        lastEventAt = start
        burstUntil = start + 0.75
    }

    /// A whole display, not one app: no bundle to profile, so the standard 30 fps quiet floor.
    static func display(ceiling: Int, now: TimeInterval) -> AdaptiveFrameGate<Frame> {
        AdaptiveFrameGate(bundleID: nil, ceiling: ceiling, now: now)
    }

    /// A fresh complete frame. The newest offer supersedes any pending frame. Repeated or
    /// backwards capture instants are discarded so a delayed callback cannot replace new pixels.
    mutating func offer(_ frame: Frame, damage: Double?, now: TimeInterval) -> Delivery {
        guard accepts(now), lastFrameAt.map({ now > $0 }) ?? true else { return .none }
        let gap = lastFrameAt.map { now - $0 }
        lastFrameAt = now
        updateRate(damage: damage, gap: gap, now: now)
        pending = frame
        pendingSince = now
        pendingInterval = 1.0 / Double(rate)
        return delivery(now: now)
    }

    /// A timer wake may be early or stale. It can submit only the frame still pending at its
    /// current cadence deadline, and never replays a frame that was already handed to the encoder.
    mutating func wake(now: TimeInterval) -> Delivery {
        guard accepts(now) else { return .none }
        return delivery(now: now)
    }

    /// Authorized input, playback or an upward network probe restores full permitted cadence.
    /// Recovery passes forcePending to flush the newest complete picture before requesting IDR.
    mutating func boost(now: TimeInterval, forcePending: Bool = false) -> Delivery {
        guard accepts(now) else { return .none }
        promote(now: now)
        return delivery(now: now, force: forcePending)
    }

    /// The caller already combined capture, hardware, viewer and network limits. A changed limit
    /// begins at that ceiling, just as a new or resumed stream does, without changing its session.
    mutating func setCeiling(_ ceiling: Int, now: TimeInterval) -> Delivery {
        guard accepts(now) else { return .none }
        let next = max(1, ceiling)
        guard next != self.ceiling else { return delivery(now: now) }
        self.ceiling = next
        promote(now: now)
        return delivery(now: now)
    }

    /// Change the temporary cadence policy without disturbing the pending frame or its clock.
    mutating func setFullCadence(_ full: Bool, now: TimeInterval) -> Delivery {
        guard accepts(now) else { return .none }
        if full != fullCadence {
            fullCadence = full
            promote(now: now)
        }
        return delivery(now: now)
    }

    /// Retire the gate before replacing its capture or scope. Even a late timer or boost is inert.
    mutating func cancel() {
        active = false
        pending = nil
        pendingSince = nil
        pendingInterval = nil
        lowerRate = nil
        lowerRateSince = nil
        motionSince = nil
    }

    private mutating func accepts(_ now: TimeInterval) -> Bool {
        guard active, now.isFinite, now >= lastEventAt else { return false }
        lastEventAt = now
        return true
    }

    private mutating func updateRate(damage: Double?, gap: TimeInterval?, now: TimeInterval) {
        guard needsDamage, let damage, damage.isFinite, (0...1).contains(damage) else {
            previousMotion = false
            motionSince = nil
            promote(now: now)
            return
        }

        // Repeated moderate damage can be small embedded video or a moving canvas. Promote it
        // after 150 ms of at least 22 captured frames per second, even in a text/browser app.
        if damage >= 0.05 {
            if !previousMotion || gap.map({ $0 > 1.0 / 22.0 }) ?? true { motionSince = now }
            previousMotion = true
        } else {
            previousMotion = false
            motionSince = nil
        }
        if damage >= 0.15 || motionSince.map({ now - $0 >= 0.15 }) == true {
            promote(now: now)
            return
        }

        guard now >= burstUntil else { return }
        let wanted = min(ceiling, damage <= 0.03 ? profile.quietRate : 30)
        if wanted >= rate {
            setRate(wanted)
            lowerRate = nil
            lowerRateSince = nil
            return
        }
        // A transient quiet interval does not immediately lower cadence. Alternating damage
        // bands must settle for 750 ms before a slower rate is chosen.
        guard lowerRate == wanted, let since = lowerRateSince else {
            lowerRate = wanted
            lowerRateSince = now
            return
        }
        guard now - since >= 0.75 else { return }
        setRate(wanted)
        lowerRate = nil
        lowerRateSince = nil
    }

    private mutating func setRate(_ next: Int) {
        guard next != rate else { return }
        rate = next
        counters.rateChanges += 1
    }

    private mutating func promote(now: TimeInterval) {
        setRate(ceiling)
        burstUntil = max(burstUntil, now + 0.5)
        lowerRate = nil
        lowerRateSince = nil
    }

    private mutating func delivery(now: TimeInterval, force: Bool = false) -> Delivery {
        guard let frame = pending else { return .none }
        // Hard hold cap, independent of the trailing wake: a picture waits no longer than the
        // interval that applied when it was captured (plus slack), even if a later ceiling drop
        // would otherwise schedule its hand-over further out.
        let cap = pendingSince.flatMap { since in pendingInterval.map { since + $0 + Self.holdSlack } }
        if let last = lastSubmittedAt {
            let due = min(last + 1.0 / Double(rate), cap ?? .infinity)
            if now < due && !force { return .wait(until: due) }
            // A force flush is still a fresh hand-over, never a second one at the same instant.
            if now <= last { return .wait(until: due) }
        }
        counters.delivered += 1
        if let since = pendingSince {
            let held = max(0, now - since)
            if held > 0 {
                counters.holds += 1
                counters.heldSeconds += held
                counters.longestHold = max(counters.longestHold, held)
            }
        }
        pending = nil
        pendingSince = nil
        pendingInterval = nil
        lastSubmittedAt = now
        return .submit(frame)
    }
}
