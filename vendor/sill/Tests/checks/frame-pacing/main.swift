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
home.requestedRecovery(uptime: 100)
let stalled = FramePacing.Backlog(bytes: 600_000, messages: 7, oldestWait: 1)
check(!home.recoveryRequestDue(uptime: 101.99) && !FramePacing.readyToAsk(home, backlog: stalled),
      "an unanswered home request respects its retry delay and cannot force frames into a stalled queue")
check(home.recoveryRequestDue(uptime: 102) && FramePacing.readyToAsk(home, backlog: .init()),
      "the drain sweep can retry an unanswered request while the picture is still")
check(FramePacing.frame(away: false, keyframe: true, hasFormat: true, backlog: .init(),
                        now: 2, state: &home) == .send(parameterSets: true)
      && !home.recoveryRequestDue(uptime: 104), "admitting the recovery keyframe stops retries")

var pausedHome = FramePacing.State(needsKeyframe: true, awaitingFirst: false, wantsKeyframe: true)
check(FramePacing.frame(away: false, keyframe: true, hasFormat: true,
                        backlog: .init(bytes: 80_000, frames: 1, oldestWait: 0.3), now: 1, state: &pausedHome) == .wait(counted: true)
      && FramePacing.frame(away: false, keyframe: true, hasFormat: true,
                           backlog: .init(bytes: 300_000, oldestWait: 0.3), now: 1.1, state: &pausedHome) == .wait(counted: true),
      "a short hotspot pause cannot stack recovery behind queued video or a large non-video prefix")
check(FramePacing.frame(away: false, keyframe: true, hasFormat: true,
                        backlog: .init(bytes: 256 << 10), now: 1.2, state: &pausedHome) == .send(parameterSets: true),
      "the same home viewer receives its recovery after the picture drains and the prefix fits")

var homeCredit = ViewerCredit(now: 1, away: false)
_ = homeCredit.acknowledge(0, now: 1.01)
homeCredit.handed(80_000, frameAt: 1.1)
check(homeCredit.fits(20_000, bitrate: 15_000_000)
      && !FramePacing.creditRecoveryFits(away: false, recovering: true, credit: homeCredit)
      && FramePacing.creditRecoveryFits(away: false, recovering: false, credit: homeCredit)
      && FramePacing.creditRecoveryFits(away: true, recovering: true, credit: homeCredit),
      "fitting credit must not place home recovery behind video, while ordinary and away keys retain admission")
_ = homeCredit.acknowledge(80_000, now: 1.2)
homeCredit.handed(300_000)
check(!FramePacing.creditRecoveryFits(away: false, recovering: true, credit: homeCredit),
      "an empty video queue still bounds the non-video prefix for paired home recovery")
_ = homeCredit.acknowledge(homeCredit.sent, now: 1.3)
check(FramePacing.creditRecoveryFits(away: false, recovering: true, credit: homeCredit),
      "paired home recovery resumes after its own connection drains")

var creditRecovery = FramePacing.State(wantsKeyframe: true)
check(creditRecovery.recoveryRequestDue(uptime: 100), "credit can request its first keyframe promptly")
creditRecovery.requestedRecovery(uptime: 100)
check(creditRecovery.recoveryRequestDue(uptime: 102), "credit can retry an unanswered first keyframe")
creditRecovery.admittedKeyframe()
check(!creditRecovery.recoveryRequestDue(uptime: 104), "a queued credit keyframe supplies the missing picture")
creditRecovery.needsKeyframe = true
creditRecovery.wantsKeyframe = true
check(creditRecovery.recoveryRequestDue(uptime: 101), "a new credit loss can request promptly")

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

var fast = ViewerCredit(now: 150, away: true)
_ = fast.acknowledge(0, now: 150.1)
let fastBitrate = 15_000_000
let fastWindow = fast.budget(bitrate: fastBitrate)
let largeKey = 3 * fastWindow / 4
fast.handed(fastWindow / 3, frameAt: 151)
check(!fast.fits(largeKey, bitrate: fastBitrate)
      && fast.canSendKeyframe(largeKey, bitrate: fastBitrate, now: 151.1),
      "a large keyframe can follow a fresh prefix on a responsive away path")
fast.handed(largeKey, frameAt: 151.1, indivisibleAt: 151.1)
check(fast.fits(fastWindow / 2, bitrate: fastBitrate, followingKeyframe: true)
      && !fast.canSendKeyframe(largeKey, bitrate: fastBitrate, now: 151.11),
      "dependent frames retain their credit and a second large keyframe waits")

let remaining = fastWindow - fastWindow / 3
check(fast.fits(remaining, bitrate: fastBitrate, followingKeyframe: true)
      && !fast.fits(remaining, bitrate: fastBitrate, followingKeyframe: true, reservingAudio: true),
      "a dependent frame cannot consume the audio reserve behind a large keyframe")
fast.handed(remaining - (12 << 10), frameAt: 151.12)
check(fast.fits(200, bitrate: fastBitrate, followingKeyframe: true)
      && !fast.fits(200, bitrate: fastBitrate, followingKeyframe: true, reservingAudio: true),
      "audio can use the remaining ordinary credit behind a large keyframe")

// The replacement socket probes through macInfo. Legacy messages ahead of the offer
// are outside the window. Both buffered and live bytes after it count on this socket.
var replacement = ViewerCredit(now: 200, away: false)
var reader = ViewerCreditReader(hostTime: 200, now: 500)
let offerAck = reader.acknowledgement(now: 500, force: true)!
check(replacement.acknowledge(offerAck.readBigEndian(UInt64.self, at: 0), now: 200.01),
      "replaying the move offer confirms credit on the new socket")
for (kind, payloadBytes) in [(StreamMessageKind.windowList, 5_000), (.hostSettings, 400), (.macInfo, 900)] {
    let bytes = StreamMessage(kind: kind, timestamp: 200, isKeyframe: false, payload: Data(count: payloadBytes)).serialized()
    replacement.handed(bytes.count)
    reader.receivedBufferedMessage(payloadBytes: payloadBytes)
}
let replayAck = reader.acknowledgement(now: 500, force: true)!
check(replacement.acknowledge(replayAck.readBigEndian(UInt64.self, at: 0), now: 200.02)
      && replacement.pending == 0, "buffer replay acknowledges the exact cumulative offset")
replacement.handed(80_014, frameAt: 200.03, indivisibleAt: 200.15)
check(!replacement.fits(1000, bitrate: 650_000)
      && replacement.fits(1000, bitrate: 650_000, followingKeyframe: true),
      "ordinary credit remains available behind an indivisible keyframe")
reader.receivedBytes(20_000, now: 500.8)
let partial = reader.acknowledgement(now: 500.8)!
check(replacement.acknowledge(partial.readBigEndian(UInt64.self, at: 0), now: 200.8)
      && !replacement.staleVideo(now: 201.5) && replacement.staleVideo(now: 201.81),
      "only advancing bytes in the indivisible frame defer stale video recovery")
reader.receivedBytes(60_014, now: 502)
let liveAck = reader.acknowledgement(now: 502, force: true)!
check(replacement.acknowledge(liveAck.readBigEndian(UInt64.self, at: 0), now: 202)
      && replacement.pending == 0 && replacement.video.oldest == nil,
      "live credit continues from the buffered offset")

var changedRTT = ViewerCredit(now: 0, away: true)
_ = changedRTT.acknowledge(0, now: 0.02)
for second in 1...28 { changedRTT.observeRTT(milliseconds: 180, now: Double(second)) }
check(changedRTT.minimumRTT == 0.18 && changedRTT.rtt > 0.16, "RTT baseline learns a persistent path change")

var resuming = ViewerCredit(now: 0, away: true)
_ = resuming.acknowledge(0, now: 0.1)
resuming.handed(90_000, frameAt: 0.2)
check(!resuming.shouldSample(backgroundPaused: false, now: 1), "a second with no progress on queued video is stalled")
_ = resuming.acknowledge(30_000, now: 2)
check(!resuming.shouldSample(backgroundPaused: false, now: 2), "the first advancing second skips stall withholds")
resuming.acknowledgedThisSecond = 0
for i in 1...4 { _ = resuming.acknowledge(30_000 + UInt64(i) * 1000, now: 2 + Double(i) / 4) }
check(resuming.staleVideo(now: 3) && resuming.shouldSample(backgroundPaused: false, now: 3),
      "ongoing delivery trains the ladder even with old video still in flight")

var straddling = ViewerCredit(now: 0, away: true)
_ = straddling.acknowledge(0, now: 0.1)
straddling.handed(90_000, frameAt: 0.5)
_ = straddling.acknowledge(10_000, now: 0.6)
check(straddling.shouldSample(backgroundPaused: false, now: 1), "a short open ACK gap still allows sampling")
straddling.acknowledgedThisSecond = 0
_ = straddling.acknowledge(20_000, now: 1.9)
check(straddling.staleVideo(now: 2) && !straddling.shouldSample(backgroundPaused: false, now: 2),
      "stale video with ACKs in both sweeps still skips the cross-sweep stall")
for sweep in 3...4 {
    straddling.acknowledgedThisSecond = 0
    for i in 1...5 {
        _ = straddling.acknowledge(UInt64(sweep * 10_000 + i), now: Double(sweep - 1) + Double(i) / 5)
    }
    check(straddling.shouldSample(backgroundPaused: false, now: Double(sweep)) == (sweep == 4),
          "skip one advancing sweep after the cross-sweep stall")
}

var changedRung = ViewerCredit(now: 0, away: true)
changedRung.observeThroughput(carried: 4_000_000, offered: 60, withheld: 30)
changedRung.resetThroughputEstimate()
changedRung.observeThroughput(carried: 1_000_000, offered: 60, withheld: 30)
check(changedRung.measuredBitrate == nil, "the first pressure second on a new rung cannot carry over the old streak")
changedRung.observeThroughput(carried: 2_000_000, offered: 60, withheld: 30)
check(changedRung.measuredBitrate == 2_000_000, "the new rung's estimate uses its own two pressure samples")

let pickerGraces: [(Int?, TimeInterval)] = [
    (0, 0.35), (35, 0.35), (36, 1.5), (80, 1.5), (130, 1.5),
    (165, 2.9), (200, 4.5), (nil, 4.5),
]
for (rttMs, expected) in pickerGraces {
    let rtt = rttMs.map { Double($0) / 1000 }
    check(abs(FramePacing.idleCatalogGrace(rtt: rtt) - expected) < 0.000_001,
          "idle catalog grace at \(rttMs.map(String.init) ?? "unknown") ms is \(expected) s")
}

print("\(passed) frame-pacing checks passed")
