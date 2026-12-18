import Foundation

/// Why a capture-access check could not say yes or no.
package enum CaptureUnavailable: Equatable, Sendable {
    /// macOS did not answer the bounded ScreenCaptureKit query in time.
    case timedOut
    case emptyCatalog
    /// The Mac is locked: nothing is asked of ScreenCaptureKit (LockPolicy).
    case locked
    /// ScreenCaptureKit answered with an error that is not a refusal.
    case failed(code: Int)
}

/// Whether AppShare can capture a window now, as the last live ScreenCaptureKit query said
/// (CaptureAccessGate). `CGPreflightScreenCaptureAccess()` alone is not the answer: it can report
/// false for a signed build that ScreenCaptureKit serves, so an explicit check (Check Access, the
/// local picker's Refresh, a device's pick, a grant) asks ScreenCaptureKit itself. No TCC record is
/// read or written here, and nothing is approved on anyone's behalf.
package enum CaptureReadiness: Equatable, Sendable {
    /// Never checked, or the last answer was invalidated (it aged out, or preflight went true to false).
    case unchecked
    /// An explicit live query is in flight.
    case checking
    /// macOS listed windows to AppShare. `eligibleWindows` is how many of them can be shared now;
    /// 0 means access is fine but no window qualifies. Nil means the probe has not counted them yet
    /// (a grant, a device's pick or the background reverify only ask macOS): access is granted, and
    /// the count is unknown, so it must not read as "no windows".
    case ready(eligibleWindows: Int?)
    /// ScreenCaptureKit explicitly refused permission.
    case denied
    /// No answer that can be trusted either way.
    case unavailable(CaptureUnavailable)

    package var accessGranted: Bool { if case .ready = self { return true }; return false }

    /// A short label for the Mac's permission row or idle panel.
    package var title: String {
        switch self {
        case .unchecked: return "Not checked"
        case .checking: return "Checking…"
        case .ready(.some(0)): return "No windows to share"
        case .ready: return "Access granted"
        case .denied: return "Screen Recording off"
        case .unavailable(.locked): return "Mac locked"
        case .unavailable: return "Couldn’t check access"
        }
    }

    /// One sentence for the Mac: the local picker's note and the idle panel. Nil when nothing needs saying.
    package var detail: String? {
        switch self {
        case .unchecked:
            return "AppShare hasn’t asked macOS yet. Click Check Access."
        case .checking:
            return nil
        case .ready(.some(0)):
            return "Screen Recording works, but no window can be shared now. Open or show a window, then click Refresh."
        case .ready:
            return nil
        case .denied:
            return "macOS refused screen capture for AppShare. Turn on AppShare in System Settings › Privacy & Security › Screen & System Audio Recording, then quit and reopen AppShare."
        case .unavailable(.emptyCatalog):
            return "macOS returned no on-screen windows. Bring a Mac window forward and check again."
        case .unavailable(.timedOut):
            return "macOS didn’t answer in time. Click Check Access to try again."
        case .unavailable(.locked):
            return "Unlock this Mac, then try again."
        case .unavailable(.failed(let code)):
            return "macOS couldn’t list windows (error \(code)). Click Check Access to try again."
        }
    }

    /// One sentence under a chooser's empty window list (Share One Window). The choosers have
    /// Refresh and no Check Access button, so this never sends anyone to a control they lack.
    package var chooserNote: String? {
        switch self {
        case .unchecked:
            return "AppShare hasn’t asked macOS yet. Click Refresh."
        case .checking:
            return nil
        case .ready(.some(0)):
            return "Screen Recording works, but no window can be shared now. Open or show a window, then click Refresh."
        case .ready:
            return nil
        case .denied:
            return "macOS refused screen capture for AppShare. Turn on AppShare in System Settings › Privacy & Security › Screen & System Audio Recording, then click Refresh."
        case .unavailable(.emptyCatalog):
            return "macOS returned no on-screen windows. Bring a Mac window forward and click Refresh."
        case .unavailable(.timedOut):
            return "macOS didn’t answer in time. Click Refresh to try again."
        case .unavailable(.locked):
            return "Unlock this Mac, then click Refresh."
        case .unavailable(.failed(let code)):
            return "macOS couldn’t list windows (error \(code)). Click Refresh to try again."
        }
    }

    /// The chooser's note when it has no device, no window, or both. A device hint alone must not
    /// hide a Screen Recording refusal, so a refusal comes first; another capture reason follows
    /// the device hint.
    package func chooserHint(recipientCount: Int, windowCount: Int) -> String? {
        let device = recipientCount == 0 ? "Open this Mac on a paired device, then click Refresh." : nil
        let capture = windowCount == 0 ? chooserNote : nil
        switch (device, capture) {
        case let (device?, capture?):
            return self == .denied ? "\(capture) \(device)" : "\(device) \(capture)"
        case let (device?, nil):
            return device
        case let (nil, capture?):
            return capture
        case (nil, nil):
            return nil
        }
    }

    /// The note a paired device shows when its pick cannot stream. Nil when access is granted.
    package var deviceNote: String? {
        switch self {
        case .ready: return nil
        case .denied, .unchecked:
            return "Turn on Screen Recording for AppShare in Mac System Settings to stream this app."
        case .unavailable(.emptyCatalog): return "macOS returned no on-screen windows to share."
        case .checking, .unavailable(.timedOut), .unavailable(.failed):
            return "The Mac couldn’t confirm screen access in time. Try again."
        case .unavailable(.locked):
            return "Unlock the Mac to stream this app."
        }
    }
}

/// What one bounded ScreenCaptureKit content query returned (CaptureAccessProbe).
package enum CaptureProbeOutcome: Equatable, Sendable {
    /// Content, with the number of windows of any kind macOS listed (on screen).
    case content(windows: Int)
    case refused
    case timedOut
    case failed(code: Int)

    /// ScreenCaptureKit's SCStreamErrorDomain and SCStreamError.Code.userDeclined, spelled out so this
    /// file needs no ScreenCaptureKit (CaptureAccessProbe checks them against the framework's own).
    package static let streamErrorDomain = "com.apple.ScreenCaptureKit.SCStreamErrorDomain"
    package static let userDeclinedCode = -3801

    /// One completion's arguments as an outcome: an error in the stream domain with userDeclined is a
    /// refusal. An empty catalog without an error does not establish that permission was denied.
    package static func classify(windowCount: Int?, errorDomain: String?, errorCode: Int?) -> CaptureProbeOutcome {
        if let errorDomain {
            if errorDomain == streamErrorDomain && errorCode == userDeclinedCode { return .refused }
            return .failed(code: errorCode ?? 0)
        }
        guard let windowCount else { return .failed(code: errorCode ?? 0) }
        return .content(windows: windowCount)
    }
}

/// The host's one rule for "may AppShare capture now", shared by the local picker, a grant, the live
/// share's watch, its input, the device catalog's titles and a device's pick (StreamCoordinator).
///
/// - Preflight true admits cheaply, as before, unless a live query just refused (that wins).
/// - Preflight false admits only on a live query's `.ready` no older than `lifetime`; stale or
///   unknown fails closed.
/// - Preflight seen true and then false is a genuine change: the verdict is dropped at once
///   (`admit` returns `.revoked`), the live share stops, and the next use asks macOS again.
/// - A probe started before an invalidation is ignored when it lands (`epoch`).
/// - While a share lives on a `.ready` alone, `wantsReverify` asks again every `reverifyAfter`; a
///   background timeout leaves the old verdict to age out, a refusal applies at once.
///
/// Pure: the clock and the outcomes come from the caller, so a check drives it with fakes.
package struct CaptureAccessGate: Sendable {
    package static let lifetime: TimeInterval = 15
    package static let reverifyAfter: TimeInterval = 5
    package static let probeTimeout: TimeInterval = 3

    package enum Admission: Equatable, Sendable { case allowed, notAllowed, revoked }

    /// The last settled answer (never `.checking`).
    package private(set) var verdict: CaptureReadiness = .unchecked
    /// When `verdict` was recorded, on the caller's monotonic clock.
    package private(set) var verdictAt: TimeInterval?
    /// Bumped by every invalidation; a probe carries the value it started with.
    package private(set) var epoch: UInt64 = 0
    private var inFlight: (token: UInt64, explicit: Bool)?
    private var preflightWasTrue = false

    package init() {}

    /// What the Mac shows: `.checking` while an explicit query runs, else the verdict.
    package var readiness: CaptureReadiness { inFlight?.explicit == true ? .checking : verdict }
    package var probing: Bool { inFlight != nil }

    private func fresh(_ now: TimeInterval) -> Bool {
        guard let at = verdictAt else { return false }
        return now - at >= 0 && now - at <= Self.lifetime
    }

    /// The verdict as it stands at `now` for display: an aged-out answer reads `.unchecked`, except
    /// a `.ready` while preflight still reports access, which stays verified so the Mac never says
    /// AppShare has not asked right after it did. A fresh refusal still shows at once, and preflight
    /// going false drops the aged-out grant. Admission is `effectiveAccess`, not this.
    package func current(preflight: Bool, now: TimeInterval) -> CaptureReadiness {
        if case .unavailable = verdict { return verdict }
        if fresh(now) { return verdict }
        return preflight && verdict.accessGranted ? verdict : .unchecked
    }

    /// Effective access for display: preflight or a fresh `.ready`, never over a fresh refusal.
    package func effectiveAccess(preflight: Bool, now: TimeInterval) -> Bool {
        if verdict == .denied && fresh(now) { return false }
        if preflight { return true }
        return verdict.accessGranted && fresh(now)
    }

    /// Records preflight and answers whether capture may go on. Every capture guard calls this.
    package mutating func admit(preflight: Bool, now: TimeInterval) -> Admission {
        if preflight {
            preflightWasTrue = true
        } else if preflightWasTrue {
            preflightWasTrue = false
            invalidate()
            return .revoked
        }
        return effectiveAccess(preflight: preflight, now: now) ? .allowed : .notAllowed
    }

    /// Starts a probe; its outcome is accepted only while `epoch` is unchanged.
    package mutating func beginProbe(explicit: Bool) -> UInt64 {
        inFlight = (epoch, explicit || inFlight?.explicit == true)
        return epoch
    }

    /// A probe's outcome. False when the probe was overtaken by an invalidation (nothing changes).
    @discardableResult
    package mutating func finishProbe(_ outcome: CaptureProbeOutcome, token: UInt64, explicit: Bool,
                                      now: TimeInterval) -> Bool {
        guard token == epoch else { return false }
        inFlight = nil
        switch outcome {
        case .content(let count):
            verdict = count > 0 ? .ready(eligibleWindows: nil) : .unavailable(.emptyCatalog)
            verdictAt = now
        case .refused:
            verdict = .denied
            verdictAt = now
        case .timedOut, .failed:
            let reason: CaptureUnavailable
            if case .failed(let code) = outcome { reason = .failed(code: code) } else { reason = .timedOut }
            // In the background a slow answer lets a `.ready` age out on its own; asked for, it is shown.
            if explicit || !(verdict.accessGranted && fresh(now)) {
                verdict = .unavailable(reason)
                verdictAt = now
            }
        }
        return true
    }

    /// How many windows qualify, after a `.ready` (the catalog's own filter decides).
    package mutating func setEligible(_ count: Int, token: UInt64) {
        guard token == epoch, verdict.accessGranted else { return }
        verdict = .ready(eligibleWindows: max(0, count))
    }

    /// A refusal seen elsewhere (a stream that stopped with userDeclined, or would not start).
    package mutating func recordRefusal(now: TimeInterval) {
        epoch &+= 1
        inFlight = nil
        verdict = .denied
        verdictAt = now
    }

    /// Drops the verdict and any probe in flight; the next use must ask macOS again.
    package mutating func invalidate() {
        epoch &+= 1
        inFlight = nil
        verdict = .unchecked
        verdictAt = nil
    }

    /// Whether a live share that stands on a `.ready` alone should ask macOS again now.
    package func wantsReverify(preflight: Bool, now: TimeInterval) -> Bool {
        guard !preflight, inFlight == nil, verdict.accessGranted, let at = verdictAt else { return false }
        return now - at >= Self.reverifyAfter
    }
}
