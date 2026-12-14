import Foundation

// Offline proof for the iOS Home Mirror LAN-first decision.
//
// HomeMirrorRoute owns the platform browse, the pinned dial and the saved
// fallback; the pure choices it makes for every browse snapshot live in
// HomeMirrorSeam, compiled here exactly as shipped. No Network.framework, no
// peer, no Keychain, no device: snapshots are scripted over a synthetic
// monotonic timeline.
//
// Build + run (from the repo root):
//   swiftc -o /tmp/home-mirror-proof \
//     apps/mobile/modules/appshare-network/ios/HomeMirrorSeam.swift \
//     apps/mobile/modules/appshare-network/ios/HomeMirrorProof/main.swift \
//   && /tmp/home-mirror-proof
//
// Excluded from the pod on purpose: the podspec's `source_files = '*.swift'`
// glob is top-level only, so this subdirectory never joins the app build.

var failures = 0
func check(_ name: String, _ cond: @autoclosure () throws -> Bool, _ detail: String = "") rethrows {
    if try cond() {
        print("PASS \(name)")
    } else {
        failures += 1
        print("FAIL \(name) \(detail)")
    }
}

/// Step is generic over the lease; the probe's lease is Equatable, so the
/// decisions compare directly without touching production code.
extension HomeMirrorSeam.Step: Equatable where Lease: Equatable {
    static func == (a: Self, b: Self) -> Bool {
        switch (a, b) {
        case (.wait, .wait), (.fallback, .fallback), (.cancelled, .cancelled), (.timeout, .timeout):
            return true
        case let (.lan(x), .lan(y)):
            return x == y
        default:
            return false
        }
    }
}

/// The exact saved authorization object: identity is the object, never a
/// value-equal record.
final class Owner {}

struct Lease: HomeMirrorObservation, Equatable {
    let savedOwner: Owner
    let advertisedMacID: String
    let isCurrent: Bool
    let name: String

    static func == (a: Lease, b: Lease) -> Bool {
        a.savedOwner === b.savedOwner && a.advertisedMacID == b.advertisedMacID
            && a.isCurrent == b.isCurrent && a.name == b.name
    }
}

struct DialFailure: Error {}

let base = ContinuousClock.now
func at(_ milliseconds: Int) -> ContinuousClock.Instant { base + .milliseconds(milliseconds) }
let windowEnds = at(3_000)
let deadline = at(8_000)

let owner = Owner()
let macID = "mac-1"

func lease(_ name: String, owner: Owner = owner, mac: String = macID, current: Bool = true) -> Lease {
    Lease(savedOwner: owner, advertisedMacID: mac, isCurrent: current, name: name)
}

func step(
    _ observations: [Lease], at time: Int, exhausted: Bool = false,
    keep: Bool = true, cancelled: Bool = false
) throws -> HomeMirrorSeam.Step<Lease> {
    try HomeMirrorSeam.step(
        observations: observations, owner: owner, macID: macID,
        exhausted: exhausted, keep: keep, now: at(time),
        windowEnds: windowEnds, deadline: deadline, cancelled: cancelled)
}

func lanName(_ decision: HomeMirrorSeam.Step<Lease>) -> String? {
    if case .lan(let lease) = decision { return lease.name }
    return nil
}

// MARK: - The LAN window, one snapshot at a time

// A usable lease in the first snapshot is the route: the fallback is never
// reached while LAN answers.
try check("lan-lease-first", lanName(step([lease("first")], at: 0)) == "first")

// A usable lease outranks a terminal browse state: exhaustion never preempts
// an observation that is already there.
try check("lan-lease-beats-exhausted", lanName(step([lease("live")], at: 100, exhausted: true)) == "live")

// Nothing usable keeps waiting for the whole window.
for time in [0, 150, 1_500, 2_999] {
    try check("empty-\(time)-waits", step([], at: time) == .wait)
}

// The boundary snapshot is not usable: at exactly the window end a delivered
// lease loses to the handoff, and nothing falls back.
try check("boundary-lease-not-selected", step([lease("late")], at: 3_000) == .fallback)
try check("window-end-with-nothing-falls-back", step([], at: 3_000) == .fallback)

// A terminal platform state leaves at once, keeping the rest of the deadline.
try check("exhausted-browse-leaves-early", step([], at: 500, exhausted: true) == .fallback)

// MARK: - Exact owner identity

try check("stale-lease-waits", step([lease("stale", current: false)], at: 0) == .wait)
try check("foreign-owner-waits", step([lease("foreign", owner: Owner())], at: 0) == .wait)
try check("wrong-mac-waits", step([lease("other-mac", mac: "mac-2")], at: 0) == .wait)
try check("exact-owner-among-others-selected",
          lanName(step([lease("foreign", owner: Owner()), lease("mine"), lease("other-mac", mac: "mac-2")],
                       at: 0)) == "mine")

// Two rows for the exact owner are ambiguous: no lease is guessed and the
// caller never falls back.
do {
    let decision = try step([lease("one"), lease("two")], at: 0)
    check("two-matching-leases-ambiguous", false, "selected \(decision)")
} catch let error as HomeMirrorRouteError {
    check("two-matching-leases-ambiguous", error == .ambiguous)
}

// MARK: - Stop / revocation / deadline

try check("revocation-before-fallback-cancels", step([], at: 1_000, keep: false) == .cancelled)
try check("task-cancellation-before-fallback-cancels", step([], at: 1_000, cancelled: true) == .cancelled)
try check("revoked-owner-never-dials", step([lease("revoked")], at: 1_000, keep: false) == .cancelled)

// A deadline shorter than the browse window times out; it never falls back.
do {
    let decision = try HomeMirrorSeam.step(
        observations: [] as [Lease], owner: owner, macID: macID, exhausted: false, keep: true,
        now: at(1_000), windowEnds: at(1_000), deadline: at(1_000), cancelled: false)
    check("deadline-times-out-not-fallback", decision == .timeout)
}

check("handoff-falls-back-in-time",
      HomeMirrorSeam.handoff(keep: true, now: at(3_000), deadline: deadline, cancelled: false) == .fallback)
check("handoff-timeout",
      HomeMirrorSeam.handoff(keep: true, now: at(8_000), deadline: deadline, cancelled: false) == .timeout)
check("handoff-cancelled",
      HomeMirrorSeam.handoff(keep: false, now: at(3_000), deadline: deadline, cancelled: false) == .cancelled)
check("handoff-cancellation-before-timeout",
      HomeMirrorSeam.handoff(keep: false, now: at(9_000), deadline: deadline, cancelled: true) == .cancelled)

// MARK: - The shipped sequence over a timeline

// The same loop HomeMirrorRoute runs: one snapshot per tick, dial on a lease,
// sleep on wait, leave the window on fallback/exhaustion, then hand off.
enum Driven: Equatable {
    case lan(String), fallback, cancelled, timeout, noFallback
}

struct Drive {
    var snapshot: (ContinuousClock.Instant) -> [Lease] = { _ in [] }
    var exhausted: (ContinuousClock.Instant) -> Bool = { _ in false }
    var keep: (ContinuousClock.Instant) -> Bool = { _ in true }
    var cancelled: (ContinuousClock.Instant) -> Bool = { _ in false }
    var fallbackAvailable = true
    var dial: (Lease) throws -> Void = { _ in }
    var fallback: (ContinuousClock.Instant) -> Void = { _ in }
}

func drive(_ script: Drive) throws -> Driven {
    var now = base
    window: while script.keep(now), now < windowEnds {
        let decision = try HomeMirrorSeam.step(
            observations: script.snapshot(now), owner: owner, macID: macID,
            exhausted: script.exhausted(now), keep: script.keep(now), now: now,
            windowEnds: windowEnds, deadline: deadline, cancelled: script.cancelled(now))
        switch decision {
        case .lan(let lease):
            try script.dial(lease)
            return .lan(lease.name)
        case .wait:
            now = now.advanced(by: .milliseconds(150))
        case .fallback:
            break window
        case .cancelled:
            return .cancelled
        case .timeout:
            return .timeout
        }
    }
    switch HomeMirrorSeam.handoff(
        keep: script.keep(now), now: now, deadline: deadline, cancelled: script.cancelled(now)) {
    case .cancelled: return .cancelled
    case .timeout: return .timeout
    case .fallback:
        guard script.fallbackAvailable else { return .noFallback }
        script.fallback(now)
        return .fallback
    }
}

// LAN first: a lease on the first tick wins with zero fallback traffic.
var fallbackCalls = 0
var script = Drive(snapshot: { _ in [lease("first")] })
script.fallback = { _ in fallbackCalls += 1 }
try check("driven-lan-first-never-falls-back", drive(script) == .lan("first") && fallbackCalls == 0)

// No usable lease for the whole window: the fallback starts exactly at the
// window end, never before.
var fallbackAt: ContinuousClock.Instant?
fallbackCalls = 0
script = Drive()
script.fallback = { time in fallbackCalls += 1; fallbackAt = time }
try check("driven-fallback-only-after-window",
          drive(script) == .fallback && fallbackCalls == 1 && fallbackAt == windowEnds)

// A terminal browse state hands off immediately instead of burning the window.
fallbackAt = nil
script = Drive(exhausted: { _ in true })
script.fallback = { fallbackAt = $0 }
try check("driven-exhausted-falls-back-at-once", drive(script) == .fallback && fallbackAt == base)

// A lease that only appears at the boundary is never dialed.
script = Drive(snapshot: { time in time < windowEnds ? [] : [lease("late")] })
script.dial = { _ in throw DialFailure() }
try check("driven-boundary-lease-not-used", drive(script) == .fallback)

// The same lease inside the window is dialed.
script = Drive(snapshot: { time in time < at(300) ? [] : [lease("delayed")] })
try check("driven-delayed-inside-window-used", drive(script) == .lan("delayed"))

// A stale row never blocks a later current one.
script = Drive(snapshot: { time in
    time < at(300) ? [lease("stale", current: false)] : [lease("mine")]
})
try check("driven-stale-then-current-used", drive(script) == .lan("mine"))

// A failed authenticated LAN attempt is terminal: it throws and never dials
// the fallback.
var dials = 0
fallbackCalls = 0
script = Drive(snapshot: { _ in [lease("selected")] })
script.dial = { _ in dials += 1; throw DialFailure() }
script.fallback = { _ in fallbackCalls += 1 }
do {
    _ = try drive(script)
    check("driven-failed-lan-attempt-throws-without-fallback", false, "dial failure was swallowed")
} catch is DialFailure {
    check("driven-failed-lan-attempt-throws-without-fallback", dials == 1 && fallbackCalls == 0)
}

// Stop/revocation during the window ends it cancelled, never in the fallback.
fallbackCalls = 0
script = Drive(keep: { time in time < at(1_000) })
script.fallback = { _ in fallbackCalls += 1 }
try check("driven-owner-revocation-before-fallback-cancels",
          drive(script) == .cancelled && fallbackCalls == 0)

fallbackCalls = 0
script = Drive(cancelled: { time in time >= at(1_000) })
script.fallback = { _ in fallbackCalls += 1 }
try check("driven-task-cancellation-before-fallback-cancels",
          drive(script) == .cancelled && fallbackCalls == 0)

// Ambiguity refuses without dialing either route.
fallbackCalls = 0
script = Drive(snapshot: { _ in [lease("one"), lease("two")] })
script.fallback = { _ in fallbackCalls += 1 }
do {
    _ = try drive(script)
    check("driven-ambiguity-refuses-without-fallback", false, "ambiguous rows were accepted")
} catch let error as HomeMirrorRouteError {
    check("driven-ambiguity-refuses-without-fallback", error == .ambiguous && fallbackCalls == 0)
}

// No saved fallback after the window fails closed: no LAN dial is invented.
script = Drive()
script.fallbackAvailable = false
try check("driven-missing-fallback-fails-closed", drive(script) == .noFallback)

if failures == 0 {
    print("home mirror proof: all checks passed")
} else {
    print("home mirror proof: \(failures) failure(s)")
    exit(1)
}
