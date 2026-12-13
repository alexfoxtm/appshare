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
check(DesktopAdaptive.steps(enabled: true, wasEnabled: true, ceiling: 120, wasCeiling: 60,
                            fullCadence: false, wasFullCadence: false) == [.ceiling(120)],
      "a viewer entering with a higher rate moves the ceiling only")
check(DesktopAdaptive.steps(enabled: true, wasEnabled: true, ceiling: 60, wasCeiling: 120,
                            fullCadence: false, wasFullCadence: false) == [.ceiling(60)],
      "a viewer leaving moves the ceiling only")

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

print("desktop-adaptive: \(checks - failures) of \(checks) checks passed")
exit(failures == 0 ? 0 : 1)
