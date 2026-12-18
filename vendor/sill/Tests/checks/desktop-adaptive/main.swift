import Foundation

var checks = 0
var failures = 0
func check(_ condition: Bool, _ message: String) {
    checks += 1
    if !condition { failures += 1; print("FAIL: \(message)") }
}

// MARK: Toggle on and off

let on = DesktopAdaptive.steps(enabled: true, wasEnabled: false, ceiling: 60, wasCeiling: 60,
                               fullCadence: false, wasFullCadence: false)
check(on == [.reset(enabled: true, ceiling: 60, fullCadence: false)],
      "turning the Desktop gate on makes it at the ceiling")
let off = DesktopAdaptive.steps(enabled: false, wasEnabled: true, ceiling: 60, wasCeiling: 60,
                                fullCadence: false, wasFullCadence: false)
check(off == [.flushPending, .reset(enabled: false, ceiling: 60, fullCadence: false)],
      "turning it off flushes the pending picture before the gate is replaced")
check(DesktopAdaptive.steps(enabled: true, wasEnabled: true, ceiling: 60, wasCeiling: 60,
                            fullCadence: false, wasFullCadence: false).isEmpty,
      "an unchanged setting leaves the gate alone")

// MARK: Plain viewport enter and leave

check(DesktopAdaptive.viewerFPS([120]) == 120, "one 120 Hz viewer is the ceiling")
check(DesktopAdaptive.viewerFPS([120, 60]) == 60, "a 60 Hz viewer beside it lowers the ceiling to the slowest")
check(DesktopAdaptive.viewerFPS([120]) == 120, "the 60 Hz viewer leaving raises it back")
check(DesktopAdaptive.viewerFPS([Int]()) == nil, "no viewer said: the capture rate is the ceiling")
check(DesktopAdaptive.viewerFPS([10]) == 24 && DesktopAdaptive.viewerFPS([240]) == 120,
      "a rate is held to the stream's 24 to 120 as wantedFPS holds it")
check(DesktopAdaptive.rate(nil) == 60, "a client that did not say runs at 60")
check(DesktopAdaptive.steps(enabled: true, wasEnabled: true, ceiling: 120, wasCeiling: 60,
                            fullCadence: false, wasFullCadence: false) == [.ceiling(120)],
      "a viewer entering with a higher rate moves the ceiling only")
check(DesktopAdaptive.steps(enabled: true, wasEnabled: true, ceiling: 60, wasCeiling: 120,
                            fullCadence: false, wasFullCadence: false) == [.ceiling(60)],
      "a viewer leaving moves the ceiling only")
check(DesktopAdaptive.steps(enabled: true, wasEnabled: true, ceiling: 60, wasCeiling: 60,
                            fullCadence: true, wasFullCadence: false) == [.fullCadence(true)],
      "a full-cadence change moves only that policy")
check(DesktopAdaptive.steps(enabled: false, wasEnabled: true, ceiling: 60, wasCeiling: 60,
                            fullCadence: true, wasFullCadence: false)
        == [.flushPending, .reset(enabled: false, ceiling: 60, fullCadence: true)],
      "turning it off keeps the live full-cadence policy in the new gate")

// MARK: The last frame

var gate = AdaptiveFrameGate<Int>.display(ceiling: 60, now: 0)
var submitted: [Int] = []
func apply(_ delivery: AdaptiveFrameGate<Int>.Delivery) {
    if case .submit(let frame) = delivery { submitted.append(frame) }
}
apply(gate.offer(0, damage: nil, now: 0))
apply(gate.offer(1, damage: nil, now: 0.001))
check(gate.hasPending && submitted == [0], "a second picture waits for its interval")
// The toggle goes off: the flush step hands the waiting picture over before the gate is replaced.
for step in off {
    if case .flushPending = step { apply(gate.boost(now: 0.002, forcePending: true)) }
}
check(submitted == [0, 1], "turning the gate off hands over the pending picture, not just a deadline")

// MARK: A change during the start's await

// The start was configured while the toggle was off and no viewport had said a rate. During its
// await for ScreenCaptureKit the toggle turned on and a 120 Hz viewport arrived.
let epoch = UUID()
let live: (enabled: Bool, viewerFPS: Int?) = (true, 120)
check(DesktopAdaptive.reapply(scope: nil, live: epoch, placeholder: false,
                              enabled: live.enabled, viewerFPS: live.viewerFPS) == nil,
      "the nil-scope wildcard is never used for the re-application")
check(DesktopAdaptive.reapply(scope: epoch, live: UUID(), placeholder: false,
                              enabled: live.enabled, viewerFPS: live.viewerFPS) == nil,
      "a stale epoch is not acted on")
check(DesktopAdaptive.reapply(scope: epoch, live: epoch, placeholder: true,
                              enabled: live.enabled, viewerFPS: live.viewerFPS) == nil,
      "the placeholder has no gate to re-apply to")
let reapply = DesktopAdaptive.reapply(scope: epoch, live: epoch, placeholder: false,
                                      enabled: live.enabled, viewerFPS: live.viewerFPS)
check(reapply == DesktopAdaptive.Reapply(scope: epoch, plan: .init(enabled: true, viewerFPS: 120)),
      "a change during the await reaches the committed capture")

// The committed capture was made from the stale snapshot (the toggle was off), so it has no
// gate. Only the re-application gives it the live one.
var committed: AdaptiveFrameGate<Int>?
if let reapply {
    for step in DesktopAdaptive.steps(enabled: reapply.plan.enabled, wasEnabled: false,
                                      ceiling: reapply.plan.viewerFPS ?? 60, wasCeiling: 60,
                                      fullCadence: false, wasFullCadence: false) {
        if case .reset(let enabled, let ceiling, _) = step, enabled {
            committed = .display(ceiling: ceiling, now: 0)
        }
    }
}
check(committed?.ceiling == 120, "the committed capture is gated at the viewport's rate")

// MARK: The menu follows the live gate

// A start was made with the toggle off; during its await the toggle turned on and the
// re-application made the gate at 120. The menu must show the gate that is live.
let startedOff = DesktopAdaptive.Plan(enabled: false, viewerFPS: nil)
let appliedOn = DesktopAdaptive.reapply(scope: epoch, live: epoch, placeholder: false,
                                        enabled: true, viewerFPS: 120)?.plan
check(DesktopAdaptive.published(started: startedOff, applied: appliedOn)?.enabled == true,
      "the menu shows the gate that is live, not the start's snapshot")
check(DesktopAdaptive.published(started: startedOff, applied: appliedOn)?.viewerFPS == 120,
      "at the viewport's rate")

// The reverse: the start had it on, the toggle went off during the await. The menu must not keep
// showing a rate the live gate no longer has.
let startedOn = DesktopAdaptive.Plan(enabled: true, viewerFPS: 60)
let appliedOff = DesktopAdaptive.reapply(scope: epoch, live: epoch, placeholder: false,
                                         enabled: false, viewerFPS: 60)?.plan
check(DesktopAdaptive.published(started: startedOn, applied: appliedOff)?.enabled == false,
      "the menu stops showing adaptive when the live gate was turned off")

// Nothing was re-applied: the start's setting stands.
check(DesktopAdaptive.published(started: startedOn, applied: nil) == startedOn,
      "without a re-application the start's setting stands")

// MARK: The test pattern reports off

// A --synthetic Desktop has no real capture or filter, so no gate attaches and the menu must
// report off even with the toggle on and a viewport rate.
let syntheticLive = DesktopAdaptive.started(enabled: true, viewerFPS: 120, synthetic: true, hasFilter: true)
check(syntheticLive == nil, "a synthetic capture attaches no gate")
check(DesktopAdaptive.published(started: syntheticLive, applied: nil) == nil,
      "the menu reports off for the test pattern")
check(DesktopAdaptive.started(enabled: true, viewerFPS: 120, synthetic: false, hasFilter: false) == nil,
      "a start with no real filter attaches no gate")
check(DesktopAdaptive.started(enabled: true, viewerFPS: 120, synthetic: false, hasFilter: true)
        == DesktopAdaptive.Plan(enabled: true, viewerFPS: 120),
      "a real capture with a real filter attaches the plan")

print("desktop-adaptive: \(checks - failures) of \(checks) checks passed")
exit(failures == 0 ? 0 : 1)
