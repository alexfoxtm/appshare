import Foundation

// Offline proof for the Home retry admission after a transport loss.
//
// The decision is two halves, both compiled here exactly as shipped:
// HomeRetrySeam.admits (owner + durable row + lazy engine read) and
// NetworkEngine.retryEngineState (the read runs on the engine's serial queue
// and is denied while a Stop/Logout reset is in flight). The engine read is
// injected, so no filesystem, C ABI or device is touched.
//
// Build + run (from the repo root):
//   swiftc -o /tmp/retry-admission-proof \
//     apps/mobile/modules/appshare-network/ios/AppShareNetworkPolicy.swift \
//     apps/mobile/modules/appshare-network/ios/HomePathStatus.swift \
//     apps/mobile/modules/appshare-network/ios/NetworkEngine.swift \
//     apps/mobile/modules/appshare-network/ios/HomeRetrySeam.swift \
//     apps/mobile/modules/appshare-network/ios/RetryAdmissionProof/main.swift \
//   && /tmp/retry-admission-proof
//
// Excluded from the pod on purpose: the podspec's `source_files = '*.swift'`
// glob is top-level only, so this subdirectory never joins the app build.

var failures = 0
func check(_ name: String, _ cond: @autoclosure () -> Bool, _ detail: String = "") {
    if cond() {
        print("PASS \(name)")
    } else {
        failures += 1
        print("FAIL \(name) \(detail)")
    }
}

// The pure decision: every fact must hold, resetting always refuses.
for owner in [false, true] {
    for durable in [false, true] {
        for running in [false, true] {
            for resetting in [false, true] {
                let expected = owner && durable && running && !resetting
                let decided = HomeRetrySeam.admits(
                    ownerCurrent: owner, durableRow: durable,
                    engine: { (running: running, resetting: resetting) })
                check("admits owner=\(owner) durable=\(durable) running=\(running) resetting=\(resetting)",
                      decided == expected)
            }
        }
    }
}

// A stale owner or a legacy row never touches the engine queue.
var reads = 0
_ = HomeRetrySeam.admits(ownerCurrent: false, durableRow: true, engine: {
    reads += 1
    return (running: true, resetting: false)
})
check("stale owner never reads the engine", reads == 0)
_ = HomeRetrySeam.admits(ownerCurrent: true, durableRow: false, engine: {
    reads += 1
    return (running: true, resetting: false)
})
check("legacy row never reads the engine", reads == 0)

// The engine half: the read runs on NetworkEngine.queue, never on the caller.
let marker = DispatchSpecificKey<String>()
NetworkEngine.queue.setSpecific(key: marker, value: "engine")
check("the caller runs off the engine queue", DispatchQueue.getSpecific(key: marker) == nil)

var state = NetworkEngine.retryEngineState {
    check("the engine read runs on its serial queue",
          DispatchQueue.getSpecific(key: marker) == "engine")
    return (ok: true, state: "running")
}
check("a running engine admits", state.running && !state.resetting)

state = NetworkEngine.retryEngineState { (ok: true, state: "stopped") }
check("a stopped engine refuses", !state.running && !state.resetting)

state = NetworkEngine.retryEngineState { (ok: true, state: "needsApproval") }
check("a pending approval refuses", !state.running && !state.resetting)

state = NetworkEngine.retryEngineState { (ok: false, state: "running") }
check("an error reply refuses even with running text", !state.running && !state.resetting)

// Mid-reset: denied without touching the engine, and only a full unwind ends it.
NetworkEngine.beginReset()
var touched = false
state = NetworkEngine.retryEngineState {
    touched = true
    return (ok: true, state: "running")
}
check("mid-reset refuses", !state.running && state.resetting)
check("mid-reset never reads the engine", !touched)

NetworkEngine.beginReset()
state = NetworkEngine.retryEngineState {
    touched = true
    return (ok: true, state: "running")
}
check("nested reset still refuses", !state.running && state.resetting && !touched)

NetworkEngine.endReset()
state = NetworkEngine.retryEngineState { (ok: true, state: "running") }
check("one reset left still refuses", !state.running && state.resetting)

NetworkEngine.endReset()
state = NetworkEngine.retryEngineState { (ok: true, state: "running") }
check("after the reset the engine admits again", state.running && !state.resetting)

if failures == 0 {
    print("retry admission proof: all checks passed")
} else {
    print("retry admission proof: \(failures) failure(s)")
    exit(1)
}
