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

// MARK: Why a kept window waits (#390)

check(CatalogWindows.waitReason(.offscreen(frame), appHidden: false, minimized: true) == .minimized,
      "a minimized window waits as minimized")
check(CatalogWindows.waitReason(.offscreen(frame), appHidden: false, minimized: false) == .otherSpace,
      "an off-screen window that is not minimized is on another Space")
check(CatalogWindows.waitReason(.offscreen(nil), appHidden: true, minimized: nil) == .appHidden,
      "a hidden app's window waits as appHidden, whatever Accessibility answers")
check(CatalogWindows.waitReason(.live(frame), appHidden: false, minimized: true) == nil
        && CatalogWindows.waitReason(.closed, appHidden: true, minimized: nil) == nil
        && CatalogWindows.waitReason(.unknown, appHidden: false, minimized: nil) == nil,
      "a live, closed or not-yet-judged window names no wait reason")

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

/// The capture-loss callback of a scoped share: a recoverable loss keeps a window that is off
/// screen or unknown, and restarts only on screen; a loss that cannot restart follows the existing
/// end policy. A single window retries the same way while its exact window is still chosen.
func lossOutcome(_ p: Presence, canRestart: Bool) -> Outcome {
    guard canRestart, CatalogWindows.keepsSelectedWindow(p) else { return .end }
    return p.liveBounds == nil ? .wait : .resume
}

/// A single window's loss: retry or wait while its exact window is still the bound one, but a move,
/// a close or a refusal ends the frozen choice instead of following another window.
func singleLossOutcome(_ p: Presence, frame: CGRect, canRestart: Bool) -> Outcome {
    guard canRestart, CatalogWindows.keepsSelectedWindow(p) else { return .reset }
    guard let b = p.liveBounds else { return .wait }
    return b == frame ? .resume : .reset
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
for (name, p) in [("live at its frame", Presence.live(frame)),
                  ("minimized", .offscreen(nil)), ("a failed enumeration", .unknown)] {
    check(singleLossOutcome(p, frame: frame, canRestart: true) == lossOutcome(p, canRestart: true),
          "a single window retries like any share, \(name)")
}
check(singleLossOutcome(.live(moved), frame: frame, canRestart: true) == .reset,
      "a moved single window ends its frozen choice")
check(singleLossOutcome(.live(frame), frame: frame, canRestart: false) == .reset,
      "a refusal or a spent start ends a single window")
check(singleLossOutcome(.closed, frame: frame, canRestart: true) == .reset,
      "a confirmed close ends a single window")

/// The exact-window watch: a published share, or one whose grant is reserved while its capture
/// is suspended for a retry. A revoked generation ends the watch.
func singleWatchOutcome(published: Bool, reserved: Bool) -> Outcome {
    published || reserved ? .keep : .reset
}
check(singleWatchOutcome(published: false, reserved: true) == .keep,
      "a suspended single window stays watched through its retry")
check(singleWatchOutcome(published: false, reserved: false) == .reset,
      "a revoked single window ends the watch")

/// A pending resume is taken once the exact window is back with real bounds; off screen it waits.
func singleResumeOutcome(_ p: Presence, pending: Bool) -> Outcome {
    guard pending else { return .keep }
    guard let b = p.liveBounds, b.width >= 1, b.height >= 1 else { return .wait }
    return .resume
}
check(singleResumeOutcome(.live(frame), pending: true) == .resume,
      "a returning exact window restarts its suspended capture")
check(singleResumeOutcome(.offscreen(nil), pending: true) == .wait
        && singleResumeOutcome(.unknown, pending: true) == .wait,
      "a pending exact-window resume waits while it is off screen or unknown")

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

// MARK: Delivery, the granted list and input

/// The picture source check: live only at the granted frame; off screen, unknown or moved while
/// the frozen choice retires waits; only a close or a lost selection ends it.
enum Source: Equatable, CustomStringConvertible {
    case live, waiting, windowClosed, ended
    var description: String {
        switch self {
        case .live: return "live"
        case .waiting: return "waiting"
        case .windowClosed: return "windowClosed"
        case .ended: return "ended"
        }
    }
}
func sourceState(_ p: Presence, frame: CGRect, selected: Bool = true) -> Source {
    guard selected else { return .ended }
    switch p {
    case .live(let b): return b == frame ? .live : .waiting
    case .offscreen, .unknown: return .waiting
    case .closed: return .windowClosed
    }
}

/// What the send queue does with one queued picture: handed over only when live; dropped but kept
/// while waiting, never stored for later; dropped and the connection cancelled when ended.
func delivery(_ s: Source) -> (sent: Bool, cancelled: Bool) {
    switch s {
    case .live: return (true, false)
    case .waiting, .windowClosed: return (false, false)
    case .ended: return (false, true)
    }
}

/// The granted list carries no picture and names only this device's window: only an end refuses it,
/// so a waiting device is never stranded in pending.
func publishesList(_ s: Source) -> Bool { s == .live || s == .waiting }

/// Input: delivered only live at the bound frame; a stroke in progress is ended whenever it is not;
/// the share stops only on a confirmed close.
func input(_ p: Presence, frame: CGRect) -> (delivered: Bool, strokeEnded: Bool, stopped: Bool) {
    guard let b = p.liveBounds, b.width >= 1, b.height >= 1 else {
        return (false, true, !CatalogWindows.keepsSelectedWindow(p))
    }
    return (b == frame, false, false)
}

let sourceRows: [(String, Presence, CGRect, Source)] = [
    ("on screen at its frame", .live(frame), frame, .live),
    ("on screen, moved", .live(moved), frame, .waiting),
    ("minimized, still listed", .offscreen(frame), frame, .waiting),
    ("minimized, no bounds", .offscreen(nil), frame, .waiting),
    ("a failed enumeration", .unknown, frame, .waiting),
    ("closed", .closed, frame, .windowClosed),
]
for (name, p, bound, want) in sourceRows {
    let got = sourceState(p, frame: bound)
    check(got == want, "the picture source, \(name): \(got)")
    check(delivery(got) == (sent: want == .live, cancelled: want == .ended), "the send queue, \(name)")
    check(publishesList(got) == (want != .ended && want != .windowClosed), "the granted list, \(name)")
    let i = input(p, frame: bound)
    check(i.delivered == (want == .live), "input only while live at the frame, \(name)")
    check(i.strokeEnded == (p.liveBounds == nil), "a stroke is ended only when the live bounds are gone, \(name)")
    check(i.stopped == (p == .closed), "only a confirmed close stops the share from input, \(name)")
}
check(sourceState(.live(frame), frame: frame, selected: false) == .ended,
      "a picture with no matching active selection is ended")

// MARK: The source, bound to the model

func body(_ source: String, from start: String, to end: String) -> String? {
    guard let s = source.range(of: start), let e = source.range(of: end, range: s.upperBound..<source.endIndex) else { return nil }
    return String(source[s.lowerBound..<e.lowerBound])
}

let shareSource = try! String(contentsOfFile: "Sources/SillHost/ScopedShare.swift", encoding: .utf8)
let coordinator = try! String(contentsOfFile: "Sources/SillHost/StreamCoordinator.swift", encoding: .utf8)
let server = try! String(contentsOfFile: "Sources/SillHost/StreamServer.swift", encoding: .utf8)
let modesSource = try! String(contentsOfFile: "Sources/SillHost/HostViewerModeSession.swift", encoding: .utf8)
func section(_ source: String?, from start: String, to end: String) -> String? { source.flatMap { body($0, from: start, to: end) } }

let lookup = body(coordinator, from: "private func publishSingleWindowChoices(", to: "var used: Set<String>")
check(lookup?.contains("if failure?.stage == .captureDenied,") == true
      && lookup?.contains("else if failure?.stage == .emptyCatalog, session.publishChoices([])") == true,
      "only an explicit capture denial ends the wait with a permission code")
check(lookup?.contains("offeredViewerModes(to: recipient.connection).contains(.mirror),") == true
      && lookup?.contains("session.publishChoices([], captureDenied: true)") == true
      && lookup?.contains("viewerModeOwner = nil") == true,
      "recheck the viewer after lookup and release the denied window slot immediately")
let permissionOffer = body(coordinator, from: "let otherwiseEligible = !stopped && session.mirrorControlConsent", to: "var state = ViewerMirrorState(")
check(permissionOffer?.contains("if consent == nil, otherwiseEligible, controlScope == nil, !mirrorInputPaused,") == true
      && permissionOffer?.contains("else if liveScope == nil, mirrorControlPending == nil, !session.hasPendingControls,") == true
      && permissionOffer?.contains("&& !shuttingDown && viewerModeOwner == id && !revoked.contains(id)") == true
      && permissionOffer?.contains("&& connection.state == .ready && sessionPaired(id)") == true,
      "a competing denial, pending consent or ineligible viewer cannot get the Accessibility note")
check(coordinator.contains("let denied = captureReadiness == .denied && current()"),
      "unavailable capture or a superseded screen request is not a permission denial")
check(server.contains("guard !client.evicted, client.route.encrypted, client.route.fingerprint != nil,")
      && server.contains("if sent, let modeState, modeState.mirror != nil"),
      "permission notes require a pinned viewer and the first grant must have been handed off")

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
check(watchSource?.contains("pending != share.frame, share.publication.singleWindowID != nil") == true
        && watchSource?.contains("self.retireMovedSingleWindow(share, presence: presence)") == true,
      "a returning single window that moved retires its choice and keeps the device")
let watchReturn = section(watchSource, from: "let presence = share.windowPresence()",
                          to: "if !share.switchingSibling, let resume")
check(watchReturn?.contains("self.reportWindowBack(share)") == true,
      "the watch reports the window back before it resumes capture")
let waitSource = body(shareSource, from: "func windowWaitReason(", to: "nonisolated static func presence(")
check(waitSource?.contains("CatalogWindows.waitReason(presence") == true
        && waitSource?.contains("process.isHidden ? nil : WindowSizer.isMinimized(window)") == true,
      "the wait reason names a hidden app first, else Accessibility's minimized answer for the window")
let waitReport = body(coordinator, from: "private func reportWindowWait(", to: "/// Ends one wait report")
check(waitReport?.contains("if case .reason = share.reportedWindowWait { return }") == true
        && waitReport?.contains("share.windowWaiting reason=") == true
        && waitReport?.contains("sendWindowWait(share, reason: reason)") == true,
      "one waiting message per wait, and its reason in the log")
let waitBack = body(coordinator, from: "private func reportWindowBack(", to: "/// Kind 226")
check(waitBack?.contains("share.windowBack") == true
        && waitBack?.contains("sendWindowWait(share, reason: nil)") == true,
      "the return logs windowBack and tells the device once")
let waitSend = body(coordinator, from: "private func sendWindowWait(", to: "/// Ends a frozen single-window choice")
check(waitSend?.contains("server.sendSharedWindowWait(message, to: share.connection, generation: share.publication.generation)") == true,
      "the wait goes to its exact recipient under the live generation, on a dedicated socket too")
let waitServer = body(server, from: "func sendSharedWindowWait(", to: "/// Kind 202's one-shot open reply")
check(waitServer?.contains("allowsWindowWait(to: id, generation: generation) == true") == true
        && waitServer?.contains("!lockGate.locked") == true,
      "the wait is sent only under its reserved grant and an unlocked Mac")

let lossSource = body(coordinator, from: "let onUnavailable: ((WindowCapture.ScopedLoss) -> Void)? = scopedGeneration.map",
                      to: "let streamStart = ProcessInfo.processInfo.systemUptime")
check(lossSource?.contains("CatalogWindows.keepsSelectedWindow(presence)") == true
        && lossSource?.contains("share.captureResumePending = .init(lostEpoch: captureEpoch)") == true,
      "the capture loss keeps an off-screen or unknown window and resumes it later")
let singleLoss = section(lossSource, from: "if share.publication.singleWindowID != nil {", to: "// The active retry loop")
check(singleLoss?.contains("CatalogWindows.keepsSelectedWindow(presence)") == true
        && singleLoss?.contains("restartInterruptedScopedCapture(share)") == true
        && singleLoss?.contains("share.captureResumePending = .init(lostEpoch: captureEpoch)") == true,
      "the single-window loss retries a still-open window and waits for an off-screen one")
check(singleLoss?.contains("presence.liveBounds == share.frame") == true
        && singleLoss?.contains("resetViewerMode(share.publication.recipient, presence: presence)") == true,
      "a closed or refused single window still ends the frozen choice")
check(singleLoss?.contains("self.retireMovedSingleWindow(share, presence: presence)") == true,
      "a moved single window retires its choice through the kept-device path")
check(lossSource?.contains("self.reportWindowWait(share, presence: presence)") == true,
      "a capture loss reports the same wait, never a second message")
let movedSingle = body(coordinator, from: "private func retireMovedSingleWindow(",
                       to: "private func resetViewerMode(")
check(movedSingle?.contains("keepingConnection: true)") == true
        && movedSingle?.contains("self.note(note, owner: .picker(id))") == true
        && movedSingle?.contains("publishPicker(id)") == true,
      "a moved single window keeps the device, its note and the list that offers the window again")

let singleChoice = body(coordinator, from: "private func handleSingleWindowChoice(",
                        to: "private enum SingleWindowStartFailure")
check(singleChoice?.contains("Choose App: single window choose refused:") == true
        && singleChoice?.contains("resetViewerMode(id, note: note, keepingConnection: true)") == true
        && singleChoice?.contains("publishPicker(id)") == true,
      "a refused exact choose is logged and answered on the kept connection")
let singleStart = body(coordinator, from: "private func startSingleWindow(",
                       to: "private func requestViewerMode(")
check(singleStart?.contains("return .capture(captureReadiness.deviceNote)") == true
        && singleStart?.contains("return .proof(reason)") == true
        && singleStart?.contains("return .lookup(") == true,
      "a one-window pick names why it did not start")
check(singleStart?.contains("ExactWindowGrant.settleBudget") == true
        && singleStart?.contains("content = next") == true,
      "a transient exact-window miss retries the same window inside the settle budget")
check(coordinator.contains("Choose App: single window pick failed: \\(failure.reason).")
        && coordinator.contains("resetViewerMode(id, note: failure.note, keepingConnection: true)"),
      "a failed one-window start is logged and noted instead of leaving the device waiting")

let publication = try! String(contentsOfFile: "Sources/SillHost/ScopedPublication.swift", encoding: .utf8)
let endCapture = body(publication, from: "func endCapture(", to: "/// Stop delivery for a reserved generation")
check(endCapture?.contains("if !recoverable { value = nil; listening = nil }") == true
        && endCapture?.contains("singleWindowID") == false,
      "a recoverable loss keeps the grant, a single window's too; a refusal or close drops it")
let bindCapture = body(publication, from: "func bindCapture(", to: "/// Suspend only this capture")
check(bindCapture?.contains("if value?.singleWindowID != nil, captureEpoch != nil { return false }") == true,
      "a single window refuses only a second capture at once, and binds again after a loss")
let restartCapture = body(coordinator, from: "private func restartScopedCapture(for share: ScopedWindowShare",
                          to: "private func handleScoped(")
let restartGuard = restartCapture.flatMap { section($0, from: "guard current(), !share.backgroundPaused,",
                                                   to: "let ownedEpoch") }
check(restartGuard?.contains("singleWindowID") == false,
      "the in-place restart is not refused to a single window")
check(restartCapture?.contains("guard share.publication.singleWindowID == nil else { return false }") == true
        && restartCapture?.contains("applyPlacedFrame(bounds, to: share)") == true,
      "a recovery never rebinds a moved single window")

let watchShare = body(coordinator, from: "private func singleWindowWatchShare(",
                      to: "/// Consumes a lost exact window")
check(watchShare?.contains("publishedScopedShare") == true
        && watchShare?.contains("publication.contains(generation)") == true,
      "the exact-window watch keeps a share whose grant is reserved for a retry")
let resumeCapture = body(coordinator, from: "private func resumeSingleWindowCapture(",
                         to: "private func sendScopedCatalog(")
check(resumeCapture?.contains("share.captureResumePending = nil") == true
        && resumeCapture?.contains("restartInterruptedScopedCapture(share)") == true,
      "a returning exact window restarts its suspended capture")
let retryEnd = body(coordinator, from: "private func restartInterruptedScopedCapture(",
                    to: "private func restartScopedCapture(")
check(retryEnd?.contains("resetViewerMode(id, note:") == true
        && retryEnd?.contains("keepingConnection: true") == true
        && retryEnd?.contains("self.publishPicker(id)") == true,
      "retry exhaustion ends the watch but keeps the connection, its note and the list that carries it")
let exhaustion = section(retryEnd, from: "if recovery.keepConnection {", to: "} else if self.scopedShare == nil")
let singleExhaustion = section(exhaustion, from: "if share.publication.singleWindowID != nil {", to: "} else {")
let appExhaustion = section(exhaustion, from: "} else {", to: "}\n                    self.publishPicker(id)")
check(singleExhaustion?.contains("self.resetViewerMode(id, note: \"The Mac couldn’t restart screen capture. Choose the window again to retry.\",") == true
        && singleExhaustion?.contains("keepingConnection: true") == true
        && singleExhaustion?.contains("self.note(\"The Mac couldn’t restart screen capture. Choose the window again to retry.\",") == true,
      "retry exhaustion resets only a single window, keeps its connection and replaces the reconnecting note")
check(appExhaustion?.contains("self.note(text, owner: .picker(id))") == true
        && appExhaustion?.contains("self.viewerModes[id]?.retryNote(text)") == true
        && appExhaustion?.contains("resetViewerMode") == false
        && appExhaustion?.contains("Reconnecting the shared window") == false,
      "an app share at retry exhaustion keeps Windows selected and uses the app note, not the reconnecting note")
let keptExhaustion = section(exhaustion, from: "if recovery.keepConnection {",
                             to: "self.publishPicker(id)")
check(keptExhaustion?.components(separatedBy: "resetViewerMode").count == 2,
      "retry exhaustion resets the picker only in the single-window branch")
let resetMode = body(coordinator, from: "private func resetViewerMode(",
                     to: "private func resetViewerModes()")
check(resetMode?.contains("keepingSingleWindowPicker: keepingConnection && single") == true,
      "a kept single-window picker releases the one-flow mark; another kept session does not")
let sendList = body(coordinator, from: "private func sendScopedList(",
                    to: "private var publishedScopedShare")
check(sendList?.contains("if viewerModes[id]?.isDedicated == true, list.viewerModes?.singleWindow == nil,") == true,
      "only a session still dedicated retires its empty list instead of sending it")

// MARK: A kept single-window picker, as the session runs it

let retryNote = "The Mac couldn’t restart screen capture. Choose the window again to retry."
let kept = HostViewerModeSession(singleWindow: 2)
let firstOffer = kept.offer([.windows], at: 1)
check(firstOffer.singleWindow?.phase == .offered, "a single-window link is offered its one window")
check(kept.begin(ViewerModeRequest(generation: firstOffer.generation, mode: .windows, singleWindow: 2),
                 at: 1) != nil, "its first window request starts the flow")
check(kept.isDedicated, "the flow marks the socket as its own")
// The retry budget is spent: the flow ends with a note while the connection is kept.
kept.reset(note: retryNote, keepingSingleWindowPicker: true)
let again = kept.offer([.windows], at: 2)
check(!kept.isDedicated, "a kept picker is not still dedicated to the ended flow")
check(again.note == retryNote, "the exhaustion note survives the offer")
check(again.singleWindow?.phase == .offered, "the kept picker offers the window again")
let page = HostViewerModeSession.singleWindowList(again, macName: "Mac", launchID: UUID().uuidString, info: nil)
check(page != nil, "the note and the offer make a list")
check(page?.viewerModes?.note == retryNote, "the list carries the exhaustion note to the device")
check(kept.begin(ViewerModeRequest(generation: again.generation, mode: .windows, singleWindow: 2),
                 at: 2) != nil, "the device can choose a window again")
// Every other reset keeps the one-flow mark: a dedicated socket is never recycled.
let ended = HostViewerModeSession(singleWindow: 2)
let endedOffer = ended.offer([.windows], at: 1)
check(ended.begin(ViewerModeRequest(generation: endedOffer.generation, mode: .windows, singleWindow: 2),
                  at: 1) != nil, "a plain flow starts too")
ended.reset()
check(ended.isDedicated, "a plain reset keeps the socket to its one flow")
check(ended.offer([.windows], at: 2).singleWindow == nil, "and offers no window again")
check(ended.begin(ViewerModeRequest(generation: ended.offerGeneration, mode: .windows, singleWindow: 2),
                  at: 2) == nil, "so no second choice is accepted on it")

// An app share's session is not reset at retry exhaustion: its Windows selection stays live.
let appSession = HostViewerModeSession()
let appOffer = appSession.offer([.windows, .mirror], at: 3)
let appSelection = appSession.begin(ViewerModeRequest(generation: appOffer.generation, mode: .windows), at: 3)
check(appSelection?.mode == .windows && appSession.activate(appSelection!) && appSession.activeMode == .windows,
      "an app share has Windows selected")
_ = appSession.offer([.windows, .mirror], at: 4)
check(appSession.selected == appSelection && appSession.activeMode == .windows,
      "a published list without the retry reset keeps the app share's Windows selection")
let resetApp = HostViewerModeSession()
let resetOffer = resetApp.offer([.windows, .mirror], at: 3)
_ = resetApp.begin(ViewerModeRequest(generation: resetOffer.generation, mode: .windows), at: 3)
resetApp.reset(note: "The Mac couldn’t restart screen capture. Choose the app again to retry.")
check(resetApp.selected == nil, "the retry reset would clear an app share's Windows selection")

// The app note reaches the device's list without ending the selection.
let appRetryNote = "The Mac couldn’t restart screen capture. Choose the app again to retry."
let keptApp = HostViewerModeSession()
let keptAppOffer = keptApp.offer([.windows, .mirror], at: 3)
let keptAppSelection = keptApp.begin(ViewerModeRequest(generation: keptAppOffer.generation, mode: .windows), at: 3)
check(keptAppSelection != nil && keptApp.activate(keptAppSelection!),
      "an app share starts on Windows")
check(keptApp.retryNote(appRetryNote), "retry exhaustion can update an app share's note")
let keptAppList = keptApp.offer([.windows, .mirror], at: 4)
check(keptApp.selected == keptAppSelection && keptApp.activeMode == .windows,
      "the app note leaves the Windows selection and its active mode live")
check(keptAppList.note == appRetryNote, "the device's list carries the app retry note")
let keptSingle = HostViewerModeSession(singleWindow: 2)
let keptSingleOffer = keptSingle.offer([.windows], at: 1)
_ = keptSingle.begin(ViewerModeRequest(generation: keptSingleOffer.generation, mode: .windows, singleWindow: 2),
                     at: 1)
check(!keptSingle.retryNote(appRetryNote),
      "a dedicated single-window flow is never kept by the app note")

// A dedicated single-window link delivers the shared window's wait and its return (#390): the
// private send's allowlist is this policy, and `keptSingle` above is a real dedicated flow.
let waitMessage = StreamMessage(kind: .sharedWindowWait, timestamp: 0, isKeyframe: false,
                                payload: Wire.encode(SharedWindowWait(reason: .minimized)))
let backMessage = StreamMessage(kind: .sharedWindowWait, timestamp: 0, isKeyframe: false,
                                payload: Wire.encode(SharedWindowWait(reason: nil)))
check(keptSingle.isDedicated
        && DedicatedLinkPolicy.admits(waitMessage.kind, terminalConsent: false)
        && Wire.decode(SharedWindowWait.self, from: waitMessage.payload)?.reason == .minimized
        && DedicatedLinkPolicy.admits(backMessage.kind, terminalConsent: false)
        && Wire.decode(SharedWindowWait.self, from: backMessage.payload)?.reason == nil,
      "a dedicated link delivers the shared window's wait and its return")
for kind: StreamMessageKind in [.windowList, .captureGeometry, .pong, .tick] {
    check(DedicatedLinkPolicy.admits(kind, terminalConsent: false), "a dedicated link still delivers \(kind)")
}
check(!DedicatedLinkPolicy.admits(.input, terminalConsent: false)
        && !DedicatedLinkPolicy.admits(.hostSettings, terminalConsent: true)
        && !DedicatedLinkPolicy.admits(.terminalSession, terminalConsent: false)
        && DedicatedLinkPolicy.admits(.terminalSession, terminalConsent: true),
      "a dedicated link refuses what it never carries; its Terminal session needs consent")
let dedicatedSend = body(server, from: "private func send(_ data: Data, to client: Client, isKeyframe: Bool = false",
                         to: "let now = Date().timeIntervalSince1970")
check(dedicatedSend?.contains("DedicatedLinkPolicy.admits(kind, terminalConsent: consent)") == true,
      "the dedicated send's allowlist is the policy the check drives")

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

let frozenRebind = body(coordinator, from: "private func rebindScopedBounds(", to: "private func rebindBoundsOnce(")
check(frozenRebind?.contains("retireMovedSingleWindow(share, presence: share.windowPresence())") == true
      && frozenRebind?.contains("resetViewerMode(id)") == false,
      "a moved frozen window is retired with the device kept, never reset")
let rebindSource = body(coordinator, from: "private func rebindBoundsOnce(", to: "private func startScopedHardwareReturn(")
check(rebindSource?.components(separatedBy: "if share.windowPresence() == .closed { await scopedWindowDisappeared(share) }").count == 3,
      "the bounds rebind ends only a confirmed close")

let generation1 = body(coordinator, from: "private func awaitSingleWindow(", to: "private func awaitSingleWindowV2(")
let generation2 = body(coordinator, from: "private func awaitSingleWindowV2(", to: "/// One bounded look at the exact sharable windows")
for (name, source) in [("generation 1", generation1), ("generation 2", generation2)] {
    check(source?.contains("CatalogWindows.windowStillChosen(share.windowPresence(), bound: share.frame)") == false,
          "\(name)'s watch judges presence once, not inline")
    check(source?.contains("CatalogWindows.windowStillChosen(presence, bound: share.frame)") == true,
          "\(name)'s watch keeps an off-screen or unknown exact window")
    check(source?.contains("session.windowClosed(for: selection.id) ? .closed : share.windowPresence()") == true
          && source?.contains("self.resetViewerMode(id, presence: presence)") == true,
          "\(name)'s watch consumes the exact picture queue's close or its own presence")
    check(source?.contains("if presence == .closed {") == true
          && source?.contains("self.retireMovedSingleWindow(share, presence: presence)") == true,
          "\(name)'s watch retires a moved window through the kept-device path")
    check(source?.contains("share.liveBounds() == share.frame") == false,
          "\(name)'s watch no longer reads an off-screen window as gone")
    check(source?.contains("if presence.liveBounds == nil {") == true
            && source?.contains("sawWaiting = true") == true
            && source?.contains("} else if sawWaiting {") == true
            && source?.contains("self.capture.recoverKeyframe(using: encoder)") == true,
          "\(name)'s watch asks once for a fresh picture after a waiting look")
    check(source?.contains("self.singleWindowWatchShare(selection.id)") == true,
          "\(name)'s watch keeps a recovering exact window")
    check(source?.contains("self.resumeSingleWindowCapture(share, presence: presence)") == true,
          "\(name)'s watch restarts capture when the exact window returns")
}

// MARK: The send queue, the granted list and input, bound to the source

let pictureSource = section(server, from: "case .frame, .parameterSets:", to: "case .terminalSession where")
check(pictureSource?.contains("case .windowClosed:\n                    return false") == true
      && coordinator.contains("case .closed: return .windowClosed")
      && coordinator.contains("case .live(let bounds): return bounds == frame ? .live : .waiting")
      && coordinator.contains("closingNotice: presence == .closed ? .windowClosed : nil"),
      "only a confirmed close gets a final notice; a moved window waits instead of cancelling")
check(server.contains("Self.closeWithGoodbye(Wire.encode(reason), on: connection, queue: queue, alreadyReceiving: true)")
      && server.contains("if !alreadyReceiving { drain() }"),
      "the registered client sends a FIN without a second socket reader")
let waitingSend = section(pictureSource, from: "case .waiting:", to: "case .live:")
check(waitingSend?.contains("return false") == true && waitingSend?.contains("connection.cancel()") == false,
      "a waiting picture is dropped and the connection kept")
let endedSend = section(pictureSource, from: "case .ended:", to: "case .waiting:")
check(endedSend?.contains("client.connection.cancel()") == true,
      "an ended picture cancels the connection")
check(server.contains("(client.viewerModes?.sourceStillLive(for: generation) ?? .ended) != .ended"),
      "the granted list is refused only on an end, never while waiting")

let stillLive = section(modesSource, from: "func sourceStillLive(for scope: UUID) -> SourceState {", to: "func admitsWindow(")
check(modesSource.contains("private var sourceCurrent: (@Sendable () -> SourceState)?"),
      "the source check carries presence states, not a Bool")
check(stillLive?.contains("if state == .ended {") == true && stillLive?.contains("window = nil") == true
        && stillLive?.contains("sourceCurrent = nil") == true,
      "only an end clears the session's grant fields; a wait keeps them")

let inputGuard = section(coordinator, from: "let presence = share.windowPresence()\n        guard let bounds = presence.liveBounds",
                         to: "if bounds != share.frame {")
check(inputGuard?.contains("share.actions?.endStroke()") == true,
      "input ends a stroke in progress before dropping")
check(inputGuard?.contains("if !CatalogWindows.keepsSelectedWindow(presence), !share.switchingSibling,") == true
        && inputGuard?.contains("stopScopedShare(reason: \"message.windowBounds\"") == true,
      "input stops the share only on a confirmed close")
if let inputGuard, let stroke = inputGuard.range(of: "endStroke"), let stop = inputGuard.range(of: "stopScopedShare") {
    check(stroke.lowerBound < stop.lowerBound, "the stroke ends before the share could")
}

let drain = body(server, from: "private func drainCreditFrames(", to: "private func creditBitrate(")
check(drain?.contains("if let format = frame.format, !send(format, to: client)") == true
        && drain?.contains("guard send(frame.bytes, to: client") == true,
      "a picture the send queue does not hand over stops the drain")
if let drain, let bytes = drain.range(of: "send(frame.bytes") {
    let before = String(drain[..<bytes.lowerBound]), after = String(drain[bytes.lowerBound...])
    check(!before.contains("sentThisSecond"), "a picture is counted sent only after it is handed over")
    check(after.contains("admittedKeyframe()"), "a keyframe is recorded as admitted only after it is sent")
    check(before.contains("if let format = frame.format, !send(format, to: client)"),
          "its format is handed over first, or neither is")
}

let pacedSend = body(server, from: "case .send(let format):", to: "case .wait(let counted):")
check(pacedSend?.contains("guard send(data, to: client") == true
        && pacedSend?.contains("requireFreshPicture(client)") == true,
      "the paced picture is only counted when handed over")

let stopSource = body(coordinator, from: "private func stopScopedShare(", to: "private func finishScopedCapture(")
check(stopSource?.contains("publication.revoke(share.publication.generation)") == true,
      "Stop still revokes the grant")
check(stopSource?.contains("server.retireScopedRecipient(share.connection, goodbye: .windowClosed)") == true
      && stopSource?.contains("if closingNotice == .windowClosed, connections[id] === share.connection") == true,
      "the single-window notice retires only its current connection")
let closeSource = body(coordinator, from: "private func scopedWindowDisappeared(", to: "private func stopClosedScopedShare(")
check(closeSource?.contains("publication.revoke(share.publication.generation)") == true,
      "a confirmed close still revokes before switching or stopping")

print("scoped-presence: \(cases) checks, \(failures) failed")
if failures > 0 { exit(1) }
