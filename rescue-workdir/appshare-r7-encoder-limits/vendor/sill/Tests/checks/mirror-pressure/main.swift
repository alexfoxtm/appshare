import Foundation

var failures = 0
func check(_ condition: Bool, _ name: String) {
    if condition { print("ok \(name)") } else { failures += 1; print("FAIL \(name)") }
}

let genA = UUID(), genB = UUID(), genC = UUID()

func evidence(offered: Int = 0, withheld: Int = 0, queued: Int = 0, oldest: TimeInterval = 0,
              late: TimeInterval = 0, pending: Int = 0, window: Int? = nil, confirmed: Bool = false,
              stale: Bool = false, congested: Bool = false, recovering: Bool = false,
              awaitingFirst: Bool = false) -> MirrorPressure.Evidence {
    MirrorPressure.Evidence(offered: offered, withheld: withheld, queuedFrames: queued,
                            oldestWait: oldest, lateWait: late, pendingBytes: pending,
                            creditWindow: window, creditConfirmed: confirmed, creditStale: stale,
                            creditCongested: congested, recovering: recovering,
                            awaitingFirst: awaitingFirst)
}

let slow = evidence(offered: 30, withheld: 8, queued: 6, oldest: 1.4, late: 1.4)
let healthy = evidence(offered: 60)
let idle = evidence()
let drop = evidence(offered: 10, withheld: 5, recovering: true)
let dropNoRecovery = evidence(offered: 10, withheld: 5)
let idleRecovering = evidence(recovering: true)

// Pressured after two seconds of backlog, at most once a second, no repeat while it lasts.
do {
    var s = MirrorPressure.State()
    check(s.sample(generation: genA, slow, now: 100) == nil, "slow: first second is not yet sustained")
    check(s.sample(generation: genA, slow, now: 100.4) == nil, "slow: a second reading in the same second is ignored")
    check(s.sample(generation: genA, slow, now: 101) == true, "slow: two seconds of backlog report pressure")
    check(s.sample(generation: genA, slow, now: 102) == nil, "slow: pressure is reported once")

    // Idle proves nothing: it neither clears congestion nor counts as health.
    check(s.sample(generation: genA, idle, now: 103) == nil, "idle: no report")
    check(s.sample(generation: genA, idle, now: 104) == nil, "idle: still no report")
    check(s.sample(generation: genA, idle, now: 105) == nil, "idle: never reads healthy")

    // Sustained delivery clears it, after two seconds.
    check(s.sample(generation: genA, healthy, now: 106) == nil, "healthy: first second is not yet sustained")
    check(s.sample(generation: genA, healthy, now: 107) == false, "healthy: two seconds report health")
    check(s.sample(generation: genA, healthy, now: 108) == nil, "healthy: health is reported once")

    // A drop keeps congestion even when its queue empties.
    check(s.sample(generation: genA, drop, now: 109) == nil, "drop: first second")
    check(s.sample(generation: genA, idleRecovering, now: 110) == true, "drop: an empty queue still recovering reports pressure")
    check(s.sample(generation: genA, idle, now: 111) == nil, "drop: congestion is not lost")
    check(s.sample(generation: genA, healthy, now: 112) == nil, "drop: recovery needs two healthy seconds")
    check(s.sample(generation: genA, healthy, now: 113) == false, "drop: then clears")
}

// Withheld frames alone are pressure, without a recovery flag.
do {
    var s = MirrorPressure.State()
    check(s.sample(generation: genA, dropNoRecovery, now: 200) == nil, "withheld: first second")
    check(s.sample(generation: genA, dropNoRecovery, now: 201) == true, "withheld: two seconds report pressure")
}

// A new Mirror generation starts over; an old one's streak does not carry.
do {
    var s = MirrorPressure.State()
    check(s.sample(generation: genA, healthy, now: 300) == nil, "generation: first healthy second")
    check(s.sample(generation: genB, healthy, now: 301) == nil, "generation: a new one restarts the streak")
    check(s.sample(generation: genB, healthy, now: 302) == false, "generation: then reports health")
    check(s.sample(generation: genC, idle, now: 303) == nil, "generation: idle changes nothing")
}

// Credit evidence: only confirmed credit counts, and a window that is behind is pressure.
do {
    var s = MirrorPressure.State()
    let unconfirmed = evidence(offered: 1, pending: 999_999, window: 1000, confirmed: false)
    check(s.sample(generation: genA, unconfirmed, now: 400) == nil, "credit: unconfirmed, first second")
    check(s.sample(generation: genA, unconfirmed, now: 401) == nil, "credit: unconfirmed is not pressure")
    let behind = evidence(offered: 1, pending: 5000, window: 1000, confirmed: true)
    check(s.sample(generation: genA, behind, now: 402) == nil, "credit: behind, first second")
    check(s.sample(generation: genA, behind, now: 403) == true, "credit: a confirmed window behind reports pressure")
}

// Stale video and a measured congested link are each pressure on their own.
do {
    var s = MirrorPressure.State()
    let stale = evidence(offered: 1, window: 1 << 20, confirmed: true, stale: true)
    check(s.sample(generation: genA, stale, now: 500) == nil, "stale: first second")
    check(s.sample(generation: genA, stale, now: 501) == true, "stale: reports pressure")
    var t = MirrorPressure.State()
    let congested = evidence(offered: 1, window: 1 << 20, confirmed: true, congested: true)
    check(t.sample(generation: genA, congested, now: 600) == nil, "congested: first second")
    check(t.sample(generation: genA, congested, now: 601) == true, "congested: reports pressure")
}

// The oldest wait and the time cap are each backlog on their own.
do {
    var s = MirrorPressure.State()
    let oldest = evidence(offered: 1, queued: 3, oldest: 1.2)
    check(s.sample(generation: genA, oldest, now: 700) == nil, "oldest: first second")
    check(s.sample(generation: genA, oldest, now: 701) == true, "oldest: reports pressure")
    var t = MirrorPressure.State()
    let late = evidence(offered: 1, queued: 1, late: 1.2)
    check(t.sample(generation: genA, late, now: 800) == nil, "late: first second")
    check(t.sample(generation: genA, late, now: 801) == true, "late: reports pressure")
}

// Delivery with frames still queued, or before the first keyframe, is not health yet.
do {
    var s = MirrorPressure.State()
    let queued = evidence(offered: 1, queued: 1)
    check(s.sample(generation: genA, queued, now: 900) == nil, "queued: first second")
    check(s.sample(generation: genA, queued, now: 901) == nil, "queued: a frame still waiting is not health")
    var t = MirrorPressure.State()
    let first = evidence(offered: 1, awaitingFirst: true)
    check(t.sample(generation: genA, first, now: 950) == nil, "first: first second")
    check(t.sample(generation: genA, first, now: 951) == nil, "first: a keyframe still owed is not health")
}

print(failures == 0 ? "mirror-pressure: all checks passed" : "mirror-pressure: \(failures) failed")
exit(failures == 0 ? 0 : 1)
