import CoreGraphics
import Foundation

var cases = 0, failures = 0
func check(_ ok: Bool, _ what: String) {
    cases += 1
    if !ok { failures += 1; print("FAIL \(what)") }
}

typealias Presence = CatalogWindows.ScopedPresence
let frame = CGRect(x: 20, y: 40, width: 800, height: 600)
let moved = frame.offsetBy(dx: 40, dy: 0)

// MARK: The rule on its own

check(CatalogWindows.scopedPresence(listed: true, onScreen: true, bounds: frame) == .live(frame),
      "an on-screen row is live at its bounds")
check(CatalogWindows.scopedPresence(listed: true, onScreen: false, bounds: frame) == .offscreen(frame),
      "a minimized (off-screen but listed) row is offscreen, not closed")
check(CatalogWindows.scopedPresence(listed: true, onScreen: false, bounds: nil) == .offscreen(nil),
      "a listed window with no bounds is offscreen, not closed")
check(CatalogWindows.scopedPresence(listed: true, onScreen: true, bounds: nil) == .offscreen(nil),
      "an on-screen claim without bounds is not live")
check(CatalogWindows.scopedPresence(listed: true, onScreen: true, bounds: .zero) == .offscreen(.zero),
      "an on-screen row with empty bounds is not live")
check(CatalogWindows.scopedPresence(listed: false, onScreen: true, bounds: frame) == .closed,
      "a missing row is closed even if a stale flag says on screen")
check(CatalogWindows.scopedPresence(listed: nil, onScreen: true, bounds: frame) == .unknown,
      "a failed enumeration is unknown, never closed")
for p in [Presence.live(frame), .offscreen(frame), .offscreen(nil), .unknown] {
    check(CatalogWindows.keepsSelectedWindow(p), "\(p) keeps the selected window")
}
check(!CatalogWindows.keepsSelectedWindow(.closed), "closed ends the selected window")
check(Presence.live(frame).liveBounds == frame && Presence.offscreen(frame).liveBounds == nil
        && Presence.unknown.liveBounds == nil && Presence.closed.liveBounds == nil,
      "only a live look gives bounds: off screen or unknown is never input's or capture's")

// MARK: The paths, as the coordinator reads them

/// What one path does with one look. `keep`: the share, its exact window and its grant stay.
/// `wait`: the same, with capture suspended until the window is back. `resume`: capture starts again
/// for the same window. `rebind`: the bound frame follows the exact window. `end`: the existing close
/// policy runs (a proved sibling switch or a stop). `reset`: a frozen single-window choice ends and
/// the device picks again.
enum Outcome: Equatable, CustomStringConvertible {
    case keep, wait, resume, rebind(CGRect), end, reset
    var description: String {
        switch self {
        case .keep: return "keep"
        case .wait: return "wait"
        case .resume: return "resume"
        case .rebind(let b): return "rebind \(b)"
        case .end: return "end"
        case .reset: return "reset"
        }
    }
}

/// The liveness watch: off screen or unknown keeps the selected window; a closed one runs the
/// existing switch-or-stop. A pending resume is taken only at the bound frame.
func watchOutcome(_ p: Presence, frame: CGRect, pending: Bool, switching: Bool) -> Outcome {
    if let b = p.liveBounds, b.width >= 1, b.height >= 1 {
        if pending { return b == frame ? .resume : .rebind(b) }
        return b == frame ? .keep : .rebind(b)
    }
    if switching { return .keep }
    return CatalogWindows.keepsSelectedWindow(p) ? .keep : .end
}

/// The capture-loss callback: a recoverable loss keeps a window that is off screen or unknown, and
/// restarts only on screen; a loss that cannot restart follows the existing end policy.
func lossOutcome(_ p: Presence, canRestart: Bool) -> Outcome {
    guard canRestart, CatalogWindows.keepsSelectedWindow(p) else { return .end }
    return p.liveBounds == nil ? .wait : .resume
}

/// A background return: a closed window ends it; any other look keeps the grant, and only a live one
/// restarts capture.
func returnOutcome(_ p: Presence) -> Outcome {
    if p == .closed { return .end }
    return p.liveBounds == nil ? .wait : .resume
}

/// A viewport refit: only from the bound frame. A failed fit stops a live window as before; off
/// screen or unknown keeps it.
func refitOutcome(_ p: Presence, frame: CGRect, fitFailed: Bool) -> Outcome {
    guard let b = p.liveBounds else { return p == .closed ? .end : .keep }
    guard b == frame else { return .keep }
    return fitFailed ? .end : .keep
}

/// A bounds rebind: the exact window's new frame, or a confirmed close; off screen or unknown keeps
/// the share as it is.
func rebindOutcome(_ p: Presence) -> Outcome {
    guard let b = p.liveBounds else { return p == .closed ? .end : .keep }
    return .rebind(b)
}

/// Either exact-window generation watch: the frozen choice survives off screen and unknown; only a
/// close or the same window at another frame ends it.
func generationOutcome(_ p: Presence, frame: CGRect) -> Outcome {
    switch p {
    case .live(let b): return b == frame ? .keep : .reset
    case .closed: return .reset
    case .offscreen, .unknown: return .keep
    }
}

typealias Row = (name: String, p: Presence, watch: Outcome, loss: Outcome, resume: Outcome,
                 refit: Outcome, rebind: Outcome, generation: Outcome)
let rows: [Row] = [
    ("on screen at its frame", .live(frame), .keep, .resume, .resume, .keep, .rebind(frame), .keep),
    ("on screen, moved", .live(moved), .rebind(moved), .resume, .resume, .keep, .rebind(moved), .reset),
    ("minimized, still listed with bounds", .offscreen(frame), .keep, .wait, .wait, .keep, .keep, .keep),
    ("minimized, no bounds", .offscreen(nil), .keep, .wait, .wait, .keep, .keep, .keep),
    ("its app hidden", .offscreen(frame), .keep, .wait, .wait, .keep, .keep, .keep),
    ("a failed enumeration", .unknown, .keep, .wait, .wait, .keep, .keep, .keep),
    ("closed", .closed, .end, .end, .end, .end, .end, .reset),
]
for r in rows {
    let got = (watchOutcome(r.p, frame: frame, pending: false, switching: false), lossOutcome(r.p, canRestart: true),
               returnOutcome(r.p), refitOutcome(r.p, frame: frame, fitFailed: false), rebindOutcome(r.p),
               generationOutcome(r.p, frame: frame))
    check(got.0 == r.watch, "the watch, \(r.name): \(got.0)")
    check(got.1 == r.loss, "the capture loss, \(r.name): \(got.1)")
    check(got.2 == r.resume, "the background return, \(r.name): \(got.2)")
    check(got.3 == r.refit, "the refit, \(r.name): \(got.3)")
    check(got.4 == r.rebind, "the bounds rebind, \(r.name): \(got.4)")
    check(got.5 == r.generation, "the generation watch, \(r.name): \(got.5)")
}
check(watchOutcome(.live(frame), frame: frame, pending: true, switching: false) == .resume,
      "a pending resume is taken at the bound frame")
check(watchOutcome(.offscreen(frame), frame: frame, pending: true, switching: false) == .keep
        && watchOutcome(.unknown, frame: frame, pending: true, switching: false) == .keep,
      "a pending resume waits while the window is off screen or unknown")
check(watchOutcome(.live(moved), frame: frame, pending: true, switching: false) == .rebind(moved),
      "a pending resume rebinds a moved window first")
check(watchOutcome(.closed, frame: frame, pending: true, switching: false) == .end,
      "a pending resume ends with a closed window")
check(watchOutcome(.closed, frame: frame, pending: false, switching: true) == .keep,
      "a switch in flight is left to finish, even with a closed look")
check(refitOutcome(.live(frame), frame: frame, fitFailed: true) == .end,
      "a failed refit of a live window still stops the share")
check(refitOutcome(.offscreen(nil), frame: frame, fitFailed: true) == .keep
        && refitOutcome(.unknown, frame: frame, fitFailed: true) == .keep,
      "a failed refit off screen or unknown keeps the share")
check(lossOutcome(.live(frame), canRestart: false) == .end && lossOutcome(.offscreen(nil), canRestart: false) == .end,
      "a loss that cannot restart follows the existing end policy")

// MARK: Main and failure paths, one after another

/// The share as the paths leave it. The exact window never changes; input is on only while that
/// window is live at the bound frame with a running capture, and media only while capture runs.
struct Session {
    let window: UInt32 = 7
    var frame: CGRect
    var presence: Presence
    var capture = true
    var pending = false
    var ended = false
    var input: Bool { !ended && capture && !pending && presence.liveBounds == frame }

    mutating func apply(_ o: Outcome) {
        switch o {
        case .keep: break
        case .wait: pending = true; capture = false
        case .resume: capture = true; pending = false
        case .rebind(let b): frame = b; capture = true; pending = false
        case .end: ended = true; capture = false; pending = false
        case .reset: break
        }
    }
    mutating func look(_ p: Presence) {
        presence = p
        apply(watchOutcome(p, frame: frame, pending: pending, switching: false))
    }
    mutating func lose(_ p: Presence, canRestart: Bool = true) {
        presence = p
        apply(lossOutcome(p, canRestart: canRestart))
    }
    mutating func cameBack(_ p: Presence) {
        presence = p
        apply(returnOutcome(p))
    }
}

var s = Session(frame: frame, presence: .live(frame))
s.look(.offscreen(nil))
check(!s.ended && !s.input && s.window == 7, "a minimized window keeps the share and its identity, with input off")
s.look(.unknown)
check(!s.ended && s.window == 7, "a failed enumeration never closes it")
s.lose(.unknown)
check(!s.ended && s.pending && !s.input && !s.capture, "a recoverable loss with no enumeration waits, with no input or media")
s.look(.live(frame))
check(!s.ended && !s.pending && s.capture && s.input, "on return the same window resumes and input comes back")
s.look(.closed)
check(s.ended && s.window == 7, "only the confirmed close ends it")

var f = Session(frame: frame, presence: .live(frame))
f.cameBack(.offscreen(nil))
check(!f.ended && f.pending && !f.input && !f.capture, "a background return off screen keeps the grant and waits")
f.look(.live(moved))
check(!f.ended && f.frame == moved && f.input, "it rebinds to the exact window when that returns moved")
f.lose(.closed)
check(f.ended, "a confirmed close still ends a loss")

// MARK: The source, bound to the model

func body(_ source: String, from start: String, to end: String) -> String? {
    guard let s = source.range(of: start), let e = source.range(of: end, range: s.upperBound..<source.endIndex) else { return nil }
    return String(source[s.lowerBound..<e.lowerBound])
}

let shareSource = try! String(contentsOfFile: "Sources/SillHost/ScopedShare.swift", encoding: .utf8)
let coordinator = try! String(contentsOfFile: "Sources/SillHost/StreamCoordinator.swift", encoding: .utf8)

let presenceSource = body(shareSource, from: "nonisolated static func presence(", to: "let bounds = (info[kCGWindowBounds")
check(presenceSource?.contains("as? [[String: Any]] else {\n            return .unknown") == true,
      "a nil enumeration is unknown in ScopedShare.presence")
check(presenceSource?.contains("guard launch.matches(running) else { return .closed }") == true,
      "the launch check still ends a replaced owner")
check(presenceSource?.contains("guard owner == pid else { return .closed }") == true,
      "the owner check still ends a reused window id")

let watchSource = body(coordinator, from: "scopedWatch = Task { @MainActor [weak self, weak share] in",
                       to: "// A viewport that came while the grant ran")
check(watchSource?.contains("CatalogWindows.keepsSelectedWindow(presence)") == true
        && watchSource?.contains("share.captureResumePending") == true
        && watchSource?.contains("rebindScopedBounds(share)") == true,
      "the liveness watch keeps an off-screen or unknown window, resumes at its frame and rebinds a moved one")

let lossSource = body(coordinator, from: "let onUnavailable: ((WindowCapture.ScopedLoss) -> Void)? = scopedGeneration.map",
                      to: "let streamStart = ProcessInfo.processInfo.systemUptime")
check(lossSource?.contains("CatalogWindows.keepsSelectedWindow(presence)") == true
        && lossSource?.contains("share.captureResumePending = .init(lostEpoch: captureEpoch)") == true,
      "the capture loss keeps an off-screen or unknown window and resumes it later")
check(lossSource?.contains("resetViewerMode(share.publication.recipient)") == true,
      "a confirmed close still ends a frozen single-window choice")

let returnSource = body(coordinator, from: "private func resumeScopedShareFromBackground(",
                        to: "private func cancelBackgroundHold(")
check(returnSource?.components(separatedBy: "share.windowPresence() == .closed").count == 3,
      "both background returns end only a confirmed close")
check(returnSource?.components(separatedBy: "share.captureResumePending = .init(lostEpoch: share.captureEpoch)").count == 3,
      "both background returns keep the exact choice and resume it later")

let refitSource = body(coordinator, from: "private func refitOnce(", to: "private func installScopedAdapter(")
check(refitSource?.contains("if presence == .closed { await scopedWindowDisappeared(share) }") == true
        && refitSource?.contains("else if now.liveBounds != nil { stopScopedShare(reason: \"refit.failed\"") == true,
      "the refit ends only a confirmed close, and still stops a live window whose fit failed")

let rebindSource = body(coordinator, from: "private func rebindBoundsOnce(", to: "private func startScopedHardwareReturn(")
check(rebindSource?.components(separatedBy: "if share.windowPresence() == .closed { await scopedWindowDisappeared(share) }").count == 3,
      "the bounds rebind ends only a confirmed close")

let generation1 = body(coordinator, from: "private func awaitSingleWindow(", to: "private func awaitSingleWindowV2(")
let generation2 = body(coordinator, from: "private func awaitSingleWindowV2(", to: "/// One bounded look at the exact sharable windows")
for (name, source) in [("generation 1", generation1), ("generation 2", generation2)] {
    check(source?.contains("CatalogWindows.windowStillChosen(share.windowPresence(), bound: share.frame)") == true,
          "\(name)'s watch keeps an off-screen or unknown exact window")
    check(source?.contains("share.liveBounds() == share.frame") == false,
          "\(name)'s watch no longer reads an off-screen window as gone")
}

let stopSource = body(coordinator, from: "private func stopScopedShare(", to: "private func finishScopedCapture(")
check(stopSource?.contains("publication.revoke(share.publication.generation)") == true,
      "Stop still revokes the grant")
let closeSource = body(coordinator, from: "private func scopedWindowDisappeared(", to: "private func stopClosedScopedShare(")
check(closeSource?.contains("publication.revoke(share.publication.generation)") == true,
      "a confirmed close still revokes before switching or stopping")

print("scoped-presence: \(cases) checks, \(failures) failed")
if failures > 0 { exit(1) }
