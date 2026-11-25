import Foundation

var passed = 0
func check(_ condition: @autoclosure () -> Bool, _ name: String) {
    guard condition() else {
        print("FAIL: \(name)")
        exit(1)
    }
    passed += 1
}

for away in [false, true] {
    var state = FramePacing.State()
    let busy = FramePacing.Backlog(bytes: 600_000, messages: 7, oldestWait: 1)
    func frame(_ key: Bool, _ backlog: FramePacing.Backlog, at now: Double, hasFormat: Bool = true)
        -> FramePacing.Decision {
        FramePacing.frame(away: away, keyframe: key, hasFormat: hasFormat, backlog: backlog,
                          now: now, state: &state)
    }
    check(frame(false, busy, at: 0) == .wait(counted: false), "initial deltas are uncounted")
    check(frame(true, busy, at: 0, hasFormat: false) == .wait(counted: false), "keyframe needs its format")
    check(frame(true, busy, at: 0) == .send(parameterSets: true), "first keyframe starts the stream")
    check(frame(false, .init(), at: 0.1) == .send(parameterSets: false), "healthy delta")
    check(frame(true, busy, at: 1) == .drop(askNow: false), "congested keyframe is dropped")
    check(frame(true, busy, at: 1.1) == .wait(counted: true), "keyframe recovery waits for drain")
    check(!FramePacing.readyToAsk(state, backlog: busy), "no recovery request in a full queue")
    check(FramePacing.readyToAsk(state, backlog: .init(bytes: 16 << 10)), "sweep can ask when idle")
    check(frame(true, .init(), at: 3) == .send(parameterSets: true), "drained client receives format and keyframe")
    check(!FramePacing.readyToAsk(state, backlog: .init()), "recovered client stops requesting")
    state.restart()
    check(frame(true, busy, at: 4) == .send(parameterSets: true), "restart keyframe retains startup exception")
}

var home = FramePacing.State(needsKeyframe: false, awaitingFirst: false)
check(FramePacing.frame(away: false, keyframe: false, hasFormat: true, backlog: .init(messages: 3),
                        now: 0, state: &home) == .drop(askNow: true), "one-off home jam requests at once")
var away = FramePacing.State(needsKeyframe: false, awaitingFirst: false)
check(FramePacing.frame(away: true, keyframe: false, hasFormat: true,
                        backlog: .init(bytes: 2_000_000, keyframeBytes: 1_800_000),
                        now: 0, state: &away) == .send(parameterSets: false), "deltas follow a large away keyframe")

check(!FramePacing.requestDue(now: 1.99, lastRequest: 0, lastKeyframe: 0, besideHealthyHome: false), "two-second spacing")
check(FramePacing.requestDue(now: 2, lastRequest: 0, lastKeyframe: 0, besideHealthyHome: false), "request due when alone")
check(!FramePacing.requestDue(now: 4, lastRequest: 0, lastKeyframe: 1, besideHealthyHome: true), "protect healthy peer after periodic key")
check(FramePacing.requestDue(now: 5, lastRequest: 0, lastKeyframe: 1, besideHealthyHome: true), "request due after four seconds")

for awayOrBackground in [false, true] {
    let limit: Double = awayOrBackground ? 30 : 10
    func eviction(_ connected: Double, bytes: Int = 0, age: Double = 0, drain: Double? = nil)
        -> FramePacing.Eviction? {
        FramePacing.eviction(awayOrBackground: awayOrBackground, connectedFor: connected,
                             backlog: .init(bytes: bytes, oldestWait: age), sinceDrain: drain)
    }
    check(eviction(1, bytes: FramePacing.ceiling) == nil, "ceiling inclusive")
    check(eviction(1, bytes: FramePacing.ceiling + 1) == .backlog, "ceiling applies during grace")
    check(eviction(1, drain: limit) == nil, "startup grace")
    check(eviction(50, drain: limit - 0.01) == nil, "drain limit boundary")
    check(eviction(50, drain: limit) == .drain, "stalled viewer is evicted")
    check(eviction(50, age: limit, drain: 1) == .backlog, "new progress does not hide old frames")
    check(eviction(50) == nil, "still stream with no pending frame remains connected")
}

var times = FramePacing.FrameTimes()
for time in 0..<3000 { times.append(Double(time)) }
for _ in 0..<2048 { times.removeOldest() }
check(times.oldest == 2048, "FIFO timestamps survive compaction")
for _ in 2048..<3000 { times.removeOldest() }
check(times.oldest == nil, "empty queue has no stale frame age")
var credit = ViewerCredit(now: 100, away: true)
check(!credit.fits(1, bitrate: 1_000_000) && credit.acknowledge(0, now: 100.2),
      "video credit starts only after the viewer confirms the offer")
let window = credit.budget(bitrate: 1_000_000)
credit.handed(window, frameAt: 101)
check(!credit.fits(1, bitrate: 1_000_000) && !credit.acknowledge(UInt64(window + 1), now: 101.5)
      && credit.video.oldest == 101, "transport completion cannot spend receiver credit")
check(credit.acknowledge(UInt64(window / 2), now: 101.55) && credit.video.oldest == 101
      && credit.fits(window / 2, bitrate: 1_000_000), "a partial keyframe acknowledgement frees bytes but keeps the frame pending")
check(credit.acknowledge(UInt64(window), now: 101.6) && credit.video.oldest == nil
      && credit.fits(window + 1, bitrate: 1_000_000), "a drained wire permits one indivisible access unit")

print("\(passed) frame-pacing checks passed")
