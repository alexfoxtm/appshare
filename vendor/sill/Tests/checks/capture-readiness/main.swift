// Pure check of CaptureAccessGate with fake outcomes (run.sh compiles it with CaptureReadiness.swift).
import Foundation
var failures = 0
func expect(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FAIL (line \(line)): \(what)") }
}

// Classification of ScreenCaptureKit's completion.
let D = CaptureProbeOutcome.streamErrorDomain
expect(CaptureProbeOutcome.classify(windowCount: nil, errorDomain: D, errorCode: -3801) == .refused, "userDeclined is a refusal")
expect(CaptureProbeOutcome.classify(windowCount: nil, errorDomain: D, errorCode: -3802) == .failed(code: -3802), "another stream error is a failure")
expect(CaptureProbeOutcome.classify(windowCount: nil, errorDomain: "Other", errorCode: -3801) == .failed(code: -3801), "-3801 outside the stream domain is a failure")
expect(CaptureProbeOutcome.classify(windowCount: 0, errorDomain: nil, errorCode: nil) == .content(windows: 0), "an empty catalog is distinct from an OS refusal")
expect(CaptureProbeOutcome.classify(windowCount: 7, errorDomain: nil, errorCode: nil) == .content(windows: 7), "content")
expect(CaptureProbeOutcome.classify(windowCount: nil, errorDomain: nil, errorCode: nil) == .failed(code: 0), "nothing at all is a failure")

// Nothing checked, preflight false: fail closed.
var g = CaptureAccessGate()
expect(g.admit(preflight: false, now: 0) == .notAllowed, "unchecked + preflight false is not allowed")
expect(g.readiness == .unchecked, "starts unchecked")

// Preflight false but ScreenCaptureKit grants: allowed while fresh, then stale fails closed.
var t = g.beginProbe(explicit: true)
expect(g.readiness == .checking, "explicit probe shows checking")
expect(g.finishProbe(.content(windows: 12), token: t, explicit: true, now: 100), "probe accepted")
g.setEligible(3, token: t)
expect(g.verdict == .ready(eligibleWindows: 3), "ready with eligible count")
expect(g.admit(preflight: false, now: 101) == .allowed, "fresh SCK grant admits despite false preflight")
expect(g.admit(preflight: false, now: 100 + CaptureAccessGate.lifetime) == .allowed, "still fresh at the lifetime")
expect(g.admit(preflight: false, now: 100.01 + CaptureAccessGate.lifetime) == .notAllowed, "stale grant fails closed")
expect(g.current(preflight: false, now: 200) == .unchecked, "a stale grant reads unchecked when preflight is false")
expect(g.current(preflight: true, now: 200) == .ready(eligibleWindows: 3), "a stale grant still reads verified while preflight is true")
expect(g.admit(preflight: false, now: 99) == .notAllowed, "a clock that went back is not fresh")

// No eligible windows: access fine, count 0.
g = CaptureAccessGate(); t = g.beginProbe(explicit: true)
g.finishProbe(.content(windows: 4), token: t, explicit: true, now: 0); g.setEligible(0, token: t)
expect(g.verdict == .ready(eligibleWindows: 0) && g.verdict.accessGranted, "ready(0) is access granted")
expect(g.verdict.title == "No windows to share" && g.verdict.detail != nil, "ready(0) says why")
expect(g.verdict.deviceNote == nil, "no device note when access is granted")

// A successful query containing zero raw windows proves neither capture nor an OS permission denial.
g = CaptureAccessGate(); t = g.beginProbe(explicit: true)
g.finishProbe(.content(windows: 0), token: t, explicit: true, now: 0)
expect(g.verdict == .unavailable(.emptyCatalog) && !g.verdict.accessGranted, "empty raw catalog is unverified")

// Refusal: denied, and a fresh refusal wins over a true preflight.
g = CaptureAccessGate(); t = g.beginProbe(explicit: true)
g.finishProbe(.refused, token: t, explicit: true, now: 0)
expect(g.verdict == .denied, "refused is denied")
expect(g.admit(preflight: true, now: 1) == .notAllowed, "a fresh refusal wins over preflight true")
expect(g.admit(preflight: true, now: 1 + CaptureAccessGate.lifetime + 1) == .allowed, "preflight admits once the refusal is old")
expect(CaptureReadiness.denied.deviceNote?.contains("Screen Recording") == true, "device note for a refusal")

// Share One Window's chooser (issue #212): its note names Refresh, which it has, never Check
// Access, which lives in the menu bar panel and Settings; `detail` keeps that wording for them.
for readiness: CaptureReadiness in [.unchecked, .denied, .unavailable(.timedOut), .unavailable(.failed(code: -1))] {
    expect(readiness.chooserNote?.contains("Refresh") == true, "the chooser note names Refresh: \(readiness)")
    expect(readiness.chooserNote?.contains("Check Access") != true,
           "the chooser note never names Check Access: \(readiness)")
}
expect(CaptureReadiness.unavailable(.timedOut).detail?.contains("Check Access") == true,
       "the menu bar panel and Settings keep Check Access")
expect(CaptureReadiness.unavailable(.failed(code: 1)).detail?.contains("Check Access") == true,
       "a failure keeps Check Access outside the chooser")

// Zero recipients and zero windows: a refusal comes first and the device hint stays; another
// capture reason follows the device hint.
let refusedHint = CaptureReadiness.denied.chooserHint(recipientCount: 0, windowCount: 0)
expect(refusedHint?.hasPrefix("macOS refused screen capture") == true, "a refusal comes first with no device")
expect(refusedHint?.contains("paired device") == true, "the device hint is not hidden by a refusal")
let timedOutHint = CaptureReadiness.unavailable(.timedOut).chooserHint(recipientCount: 0, windowCount: 0)
expect(timedOutHint?.contains("paired device") == true, "a timeout keeps the device hint")
if let hint = timedOutHint, let device = hint.range(of: "paired device"), let refresh = hint.range(of: "Click Refresh") {
    expect(device.lowerBound < refresh.lowerBound, "the device hint comes before a non-refusal reason")
} else {
    expect(false, "the timeout hint has both the device hint and Refresh")
}
expect(CaptureReadiness.unavailable(.failed(code: -2)).chooserHint(recipientCount: 0, windowCount: 0)?.contains("Refresh") == true,
       "a failure with no device names Refresh")
expect(CaptureReadiness.ready(eligibleWindows: 3).chooserHint(recipientCount: 0, windowCount: 4)
       == "Open this Mac on a paired device, then click Refresh.", "no device alone keeps the device hint")

// Timeout, explicit: shown as unavailable, not allowed.
g = CaptureAccessGate(); t = g.beginProbe(explicit: true)
g.finishProbe(.timedOut, token: t, explicit: true, now: 0)
expect(g.verdict == .unavailable(.timedOut), "explicit timeout is unavailable")
expect(g.admit(preflight: false, now: 1) == .notAllowed, "timeout is not allowed")
expect(g.current(preflight: true, now: 1000) == .unavailable(.timedOut), "unavailable stays until asked again")

// Background timeout while a live share stands on a fresh ready: the ready ages out on its own.
g = CaptureAccessGate(); t = g.beginProbe(explicit: true)
g.finishProbe(.content(windows: 3), token: t, explicit: true, now: 0)
expect(!g.wantsReverify(preflight: false, now: CaptureAccessGate.reverifyAfter - 0.1), "no reverify too soon")
expect(!g.wantsReverify(preflight: true, now: CaptureAccessGate.reverifyAfter), "no reverify while preflight is true")
expect(g.wantsReverify(preflight: false, now: CaptureAccessGate.reverifyAfter), "reverify after the interval")
t = g.beginProbe(explicit: false)
expect(g.readiness != .checking, "a background probe does not flicker checking")
expect(!g.wantsReverify(preflight: false, now: 6), "no second probe while one is in flight")
g.finishProbe(.timedOut, token: t, explicit: false, now: 6)
expect(g.admit(preflight: false, now: 7) == .allowed, "background timeout keeps the fresh ready")
expect(g.admit(preflight: false, now: CaptureAccessGate.lifetime + 1) == .notAllowed, "and it still ages out")
// Background refusal applies at once.
g = CaptureAccessGate(); t = g.beginProbe(explicit: true)
g.finishProbe(.content(windows: 3), token: t, explicit: true, now: 0)
t = g.beginProbe(explicit: false); g.finishProbe(.refused, token: t, explicit: false, now: 5)
expect(g.admit(preflight: false, now: 5) == .notAllowed, "background refusal stops at once")

// Preflight true then false: revoked, verdict dropped, the next use must ask again.
g = CaptureAccessGate(); t = g.beginProbe(explicit: true)
g.finishProbe(.content(windows: 3), token: t, explicit: true, now: 0)
expect(g.admit(preflight: true, now: 1) == .allowed, "preflight true admits")
expect(g.admit(preflight: false, now: 2) == .revoked, "true→false is a revocation even with a fresh ready")
expect(g.verdict == .unchecked, "the verdict is dropped")
expect(g.admit(preflight: false, now: 3) == .notAllowed, "and stays closed until asked again")
t = g.beginProbe(explicit: true); g.finishProbe(.content(windows: 3), token: t, explicit: true, now: 4)
expect(g.admit(preflight: false, now: 5) == .allowed, "requalified by a new live answer")

// A probe that lands after an invalidation is ignored (no stale grant).
g = CaptureAccessGate()
_ = g.admit(preflight: true, now: 0)
t = g.beginProbe(explicit: true)
expect(g.admit(preflight: false, now: 1) == .revoked, "revoked while a probe runs")
expect(!g.finishProbe(.content(windows: 3), token: t, explicit: true, now: 2), "the late probe is dropped")
expect(g.admit(preflight: false, now: 2) == .notAllowed, "and grants nothing")
expect(g.readiness == .unchecked, "no checking left behind")
g.setEligible(5, token: t)
expect(g.verdict == .unchecked, "a late eligible count changes nothing")
let fresh = g.beginProbe(explicit: true); g.finishProbe(.content(windows: 2), token: fresh, explicit: true, now: 3)
g.setEligible(5, token: t)
expect(g.verdict == .ready(eligibleWindows: nil), "an old probe's count never lands on a newer ready")

// A probe that has not counted eligible windows: the grant, a device's pick and the background
// reverify only ask macOS (requalifyCapture, scopedCaptureStillAllowed). The count is unknown, not
// zero, so the panel must say Ready to Share, never No Shareable Window.
g = CaptureAccessGate(); t = g.beginProbe(explicit: true)
g.finishProbe(.content(windows: 9), token: t, explicit: true, now: 0)
expect(g.verdict == .ready(eligibleWindows: nil), "a probe without a count is ready, count unknown")
expect(g.verdict.accessGranted && g.verdict.title == "Access granted", "an unknown count reads as access granted")
expect(g.verdict.detail == nil, "an unknown count has nothing to explain")
expect(g.admit(preflight: false, now: 1) == .allowed, "an unknown count still admits")
g.setEligible(0, token: t)
expect(g.verdict == .ready(eligibleWindows: 0) && g.verdict.title == "No windows to share",
       "only a counted zero says no windows")
// A later probe without a count replaces the old zero: the windows may have changed.
g = CaptureAccessGate(); t = g.beginProbe(explicit: true)
g.finishProbe(.content(windows: 3), token: t, explicit: true, now: 0); g.setEligible(0, token: t)
t = g.beginProbe(explicit: false); g.finishProbe(.content(windows: 4), token: t, explicit: false, now: 1)
expect(g.verdict == .ready(eligibleWindows: nil), "a new probe's unknown count replaces an old zero")

// A stream that stopped with userDeclined.
g = CaptureAccessGate(); t = g.beginProbe(explicit: true)
g.finishProbe(.content(windows: 3), token: t, explicit: true, now: 0)
let late = g.beginProbe(explicit: false)
g.recordRefusal(now: 1)
expect(g.verdict == .denied && g.admit(preflight: false, now: 1) == .notAllowed, "stream refusal denies")
expect(!g.finishProbe(.content(windows: 3), token: late, explicit: false, now: 2), "a probe from before the refusal is dropped")

// Display effective access mirrors admission without recording a transition.
g = CaptureAccessGate()
expect(g.effectiveAccess(preflight: true, now: 0) && !g.effectiveAccess(preflight: false, now: 0), "effective access")

// What the Mac shows after the answer ages out (the pane reads it once a second, issue #210): a
// ready that macOS still grants stays verified, so the row keeps "Access granted" and the
// checklist keeps Step 3 instead of falling back to "Not checked" and Step 2.
g = CaptureAccessGate(); t = g.beginProbe(explicit: true)
g.finishProbe(.content(windows: 5), token: t, explicit: true, now: 0)
g.setEligible(2, token: t)
let stale = CaptureAccessGate.lifetime + 1
expect(g.current(preflight: true, now: 0) == .ready(eligibleWindows: 2), "a fresh ready is verified")
expect(g.current(preflight: true, now: stale) == .ready(eligibleWindows: 2),
       "an aged-out ready stays verified while preflight is true")
expect(g.current(preflight: false, now: stale) == .unchecked,
       "an aged-out ready is unchecked once preflight is false")
expect(g.admit(preflight: false, now: stale) == .notAllowed, "display keeps the grant to itself: admission still fails closed")

// A refusal is never dressed up as verified, and it shows at once while fresh.
g = CaptureAccessGate(); t = g.beginProbe(explicit: true)
g.finishProbe(.refused, token: t, explicit: true, now: 0)
expect(g.current(preflight: true, now: 1) == .denied, "a fresh refusal shows at once")
expect(g.current(preflight: true, now: stale) == .unchecked, "an aged-out refusal is not shown as verified")

// Preflight true→false drops the verdict, so display cannot resurrect it with preflight true again.
g = CaptureAccessGate(); t = g.beginProbe(explicit: true)
g.finishProbe(.content(windows: 3), token: t, explicit: true, now: 0)
_ = g.admit(preflight: true, now: 1)
_ = g.admit(preflight: false, now: 2)
expect(g.current(preflight: true, now: 3) == .unchecked, "a revoked verdict stays unchecked for display")

if failures == 0 { print("capture-readiness: every case passed") } else { print("capture-readiness: \(failures) failed"); exit(1) }
