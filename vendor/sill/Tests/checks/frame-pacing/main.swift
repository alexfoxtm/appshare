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
        FramePacing.frame(away: away, keyframe: key, hasFormat: hasFormat, frameBytes: 8_000, backlog: backlog,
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
check(FramePacing.frame(away: false, keyframe: false, hasFormat: true, frameBytes: 8_000, backlog: .init(messages: 3),
                        now: 0, state: &home) == .drop(askNow: true), "one-off home jam requests at once")
home.requestedRecovery(uptime: 100)
let stalled = FramePacing.Backlog(bytes: 600_000, messages: 7, oldestWait: 1)
check(!home.recoveryRequestDue(uptime: 101.99) && !FramePacing.readyToAsk(home, backlog: stalled),
      "an unanswered home request respects its retry delay and cannot force frames into a stalled queue")
check(home.recoveryRequestDue(uptime: 102) && FramePacing.readyToAsk(home, backlog: .init()),
      "the drain sweep can retry an unanswered request while the picture is still")
check(FramePacing.frame(away: false, keyframe: true, hasFormat: true, frameBytes: 150_000, backlog: .init(),
                        now: 2, state: &home) == .send(parameterSets: true)
      && !home.recoveryRequestDue(uptime: 104), "admitting the recovery keyframe stops retries")

var pausedHome = FramePacing.State(needsKeyframe: true, awaitingFirst: false, wantsKeyframe: true)
check(FramePacing.frame(away: false, keyframe: true, hasFormat: true, frameBytes: 150_000,
                        backlog: .init(bytes: 80_000, frames: 1, oldestWait: 0.3), now: 1, state: &pausedHome) == .wait(counted: true)
      && FramePacing.frame(away: false, keyframe: true, hasFormat: true, frameBytes: 150_000,
                           backlog: .init(bytes: 300_000, oldestWait: 0.3), now: 1.1, state: &pausedHome) == .wait(counted: true),
      "a short hotspot pause cannot stack recovery behind queued video or a large non-video prefix")
check(FramePacing.frame(away: false, keyframe: true, hasFormat: true, frameBytes: 150_000,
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
check(FramePacing.frame(away: true, keyframe: false, hasFormat: true, frameBytes: 8_000,
                        backlog: .init(bytes: 2_000_000, keyframeBytes: 1_800_000),
                        now: 0, state: &away) == .send(parameterSets: false), "deltas follow a large away keyframe")

check(!FramePacing.requestDue(now: 1.99, lastRequest: 0, lastKeyframe: 0, besideHealthyHome: false), "two-second spacing")
check(FramePacing.requestDue(now: 2, lastRequest: 0, lastKeyframe: 0, besideHealthyHome: false), "request due when alone")
check(!FramePacing.requestDue(now: 4, lastRequest: 0, lastKeyframe: 1, besideHealthyHome: true), "protect healthy peer after periodic key")
check(FramePacing.requestDue(now: 5, lastRequest: 0, lastKeyframe: 1, besideHealthyHome: true), "request due after four seconds")

// Sill's HomePacing.Requests: one keyframe serves every home viewer that waits for one.
var requests = FramePacing.Requests()
check(requests.due(now: 0), "the first home request is not spaced")
requests.recordRequest(now: 10)
check(!requests.due(now: 10.249, oneOff: true) && requests.due(now: 10.25, oneOff: true),
      "back-to-back home requests are at least 0.25 s apart")
requests.recordKeyframe(now: 10.3)
check(!requests.due(now: 11.3, otherHomeKeyframeInFlight: true, oneOff: true)
      && requests.due(now: 11.3, otherHomeKeyframeInFlight: false, oneOff: true)
      && !requests.due(now: 14.299, otherHomeKeyframeInFlight: true, oneOff: true)
      && requests.due(now: 14.3, otherHomeKeyframeInFlight: true, oneOff: true),
      "a request waits for another home viewer's keyframe, but not without end")
requests.recordRequest(now: 20)
check(!requests.due(now: 21.99) && requests.due(now: 22), "a repeat keeps its 2 s")
requests.recordKeyframe(now: 30)
requests.recordRequest(now: 30)
check(!requests.due(now: 33.99, besideCalm: true) && requests.due(now: 34, besideCalm: true),
      "beside a calm home viewer a request keeps its 4 s")
requests.recordRequest(now: 40)
requests.recordKeyframe(now: 40)
check(requests.due(now: 40.25, oneOff: true), "a one-off asks at the spacing, not the repeat")
requests.reset()
check(requests.due(now: 40.01), "a stream stop cancels the wait")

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
var lateTimes = FramePacing.FrameTimes()
lateTimes.append(0, keyframe: true)
lateTimes.append(0.5)
lateTimes.append(0.6)
lateTimes.removeOldest(at: 1.0)
check(lateTimes.oldest == 0.5 && abs(lateTimes.lateWait(now: 1.9) - 0.9) < 0.000_001
      && lateTimes.lateWait(now: 2.0) == 1.0,
      "a follower's wait counts from when the keyframe ahead was taken")
lateTimes.removeOldest(at: 1.5)
check(abs(lateTimes.lateWait(now: 1.9) - 0.9) < 0.000_001, "taking a delta does not restart the late clock")
lateTimes.removeOldest(at: 2.2)
check(lateTimes.count == 0 && lateTimes.lateWait(now: 3) == 0, "an empty queue has no late wait")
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


// MARK: A home viewer without credit, one decision at a time (the loss that remains of Saffsanity/sill#442)

func homeFrame(_ key: Bool, _ backlog: FramePacing.Backlog, at now: Double, _ state: inout FramePacing.State, bytes: Int = 8_000)
    -> FramePacing.Decision {
    FramePacing.frame(away: false, keyframe: key, hasFormat: true, frameBytes: bytes, backlog: backlog, now: now, state: &state)
}

/// A home viewer whose picture runs: its first keyframe, a loss, and the keyframe that recovered
/// it at `now`. The keyframe it follows from here on is not a stream's first.
func runningHome(at now: Double) -> FramePacing.State {
    var state = FramePacing.State()
    _ = homeFrame(true, .init(), at: now - 10, &state)
    _ = homeFrame(false, .init(messages: 3), at: now - 9, &state)
    _ = homeFrame(true, .init(), at: now, &state)
    return state
}

let largeKeyframe = 2_500_000
let hiddenKeyframe = 256 << 10
/// `extra` bytes of deltas waiting behind a keyframe that is still being taken.
func behindKeyframe(_ extra: Int, keyframe: Int = largeKeyframe, wait: Double = 0.4, messages: Int = 6)
    -> FramePacing.Backlog {
    .init(bytes: keyframe + extra, messages: messages, frames: messages, oldestWait: wait,
          keyframeBytes: keyframe, homeKeyframeBytes: keyframe)
}
/// Deltas still waiting `since` seconds after that keyframe was taken, which took `took`.
func afterKeyframe(_ since: Double, keyframe: Int = largeKeyframe, took: Double = 0.1, wait: Double = 0.4)
    -> FramePacing.Backlog {
    .init(bytes: 200_000, messages: 6, frames: 6, oldestWait: wait, sinceKeyframe: since,
          takenKeyframeBytes: keyframe, keyframeTook: took)
}

// A. Deltas follow a keyframe too large for the socket buffer to hide.
var follower = runningHome(at: 100)
check(homeFrame(false, behindKeyframe(900_000), at: 100.4, &follower) == .send(parameterSets: false),
      "deltas follow a large home keyframe that is still being taken")
let nearCappedSlack = behindKeyframe(FramePacing.followSlack - 8_000)
check(homeFrame(false, nearCappedSlack, at: 100.4, &follower) == .send(parameterSets: false)
      && homeFrame(false, nearCappedSlack, at: 100.4, &follower, bytes: 8_001) == .drop(askNow: true),
      "what waits beyond a home keyframe never passes the follow slack")
follower = runningHome(at: 100)
let nearHalfKeyframe = behindKeyframe(400_000, keyframe: 1_000_000)
check(homeFrame(false, nearHalfKeyframe, at: 100.4, &follower, bytes: 100_000) == .send(parameterSets: false)
      && homeFrame(false, nearHalfKeyframe, at: 100.4, &follower, bytes: 100_001) == .drop(askNow: true),
      "the legacy follower exception counts the incoming delta against half the keyframe size")
follower = runningHome(at: 100)
check(homeFrame(false, behindKeyframe(8_000, keyframe: hiddenKeyframe + 1, messages: 3), at: 100.1, &follower)
      == .send(parameterSets: false)
      && homeFrame(false, behindKeyframe(8_000, keyframe: hiddenKeyframe, messages: 3), at: 100.1, &follower)
      == .drop(askNow: true),
      "a home keyframe the socket buffer should hide keeps the three-message rule")
follower = runningHome(at: 100)
check(homeFrame(false, afterKeyframe(FramePacing.followWake - 0.001), at: 100.7, &follower) == .send(parameterSets: false)
      && homeFrame(false, afterKeyframe(FramePacing.followWake), at: 100.7, &follower) == .drop(askNow: true),
      "the wake behind a home keyframe taken at once ends on time")
follower = runningHome(at: 100)
check(homeFrame(false, afterKeyframe(1.199, took: 1.2), at: 102.4, &follower) == .send(parameterSets: false)
      && homeFrame(false, afterKeyframe(1.2, took: 1.2), at: 102.4, &follower) == .drop(askNow: true),
      "the wake behind a slow home keyframe lasts as long as the keyframe took")
follower = runningHome(at: 100)
check(homeFrame(false, afterKeyframe(0.1, keyframe: hiddenKeyframe), at: 100.7, &follower) == .drop(askNow: true),
      "a small taken keyframe leaves no wake")
var firstPicture = FramePacing.State()
check(homeFrame(true, .init(), at: 100, &firstPicture) == .send(parameterSets: true)
      && homeFrame(false, behindKeyframe(31_000, messages: 3), at: 100.05, &firstPicture) == .drop(askNow: true),
      "a stream's first keyframe keeps the three-message rule")
firstPicture = runningHome(at: 100)
firstPicture.restart()
check(homeFrame(true, .init(), at: 105, &firstPicture) == .send(parameterSets: true)
      && homeFrame(false, behindKeyframe(31_000, messages: 3), at: 105.05, &firstPicture) == .drop(askNow: true),
      "a restart's keyframe keeps the three-message rule")

func restartOpening(lastLoss: Double?) -> [FramePacing.Decision] {
    var state = FramePacing.State(needsKeyframe: false, awaitingFirst: false, lastLoss: lastLoss)
    state.requestedRecovery(uptime: 104)
    state.restart()
    var decisions = [homeFrame(true, .init(), at: 105, &state)]
    for messages in 1...3 {
        decisions.append(homeFrame(false, behindKeyframe((messages - 1) * 31_000, messages: messages),
                                   at: 105 + Double(messages) / 60, &state))
    }
    return decisions
}
// The base gives the same opening from each matched pre-restart state.
let restartPrefix: [FramePacing.Decision] = [.send(parameterSets: true), .send(parameterSets: false), .send(parameterSets: false)]
check(restartOpening(lastLoss: 104) == restartPrefix + [.drop(askNow: false)]
      && restartOpening(lastLoss: nil) == restartPrefix + [.drop(askNow: true)],
      "the same pre-restart loss history preserves the base's restart decisions")

var scheduled = FramePacing.State(needsKeyframe: false, awaitingFirst: false)
check(homeFrame(true, .init(), at: 100, &scheduled) == .send(parameterSets: false)
      && homeFrame(false, behindKeyframe(900_000), at: 100.4, &scheduled) == .send(parameterSets: false),
      "deltas follow a scheduled home keyframe as they do a recovery's")
var awayFollower = FramePacing.State(needsKeyframe: false, awaitingFirst: false)
check(FramePacing.frame(away: true, keyframe: false, hasFormat: true, frameBytes: 8_000,
                        backlog: behindKeyframe(600_000), now: 100, state: &awayFollower) == .drop(askNow: false),
      "away from home the hold behind a keyframe is unchanged")

// B. A keyframe still being taken is not late for its own size, up to a hard limit.
follower = runningHome(at: 100)
check(homeFrame(false, behindKeyframe(400_000, wait: FramePacing.keyframeLimit - 0.001), at: 102, &follower)
      == .send(parameterSets: false), "a home keyframe still being taken is not late for its own size")
check(homeFrame(false, behindKeyframe(400_000, wait: FramePacing.keyframeLimit), at: 102, &follower)
      == .drop(askNow: false), "a home keyframe that takes too long makes its queue late")
follower = runningHome(at: 100)
check(homeFrame(false, afterKeyframe(0.5, took: 1.9, wait: FramePacing.keyframeLimit - 0.001), at: 102.4, &follower)
      == .send(parameterSets: false)
      && homeFrame(false, afterKeyframe(0.5, took: 1.9, wait: FramePacing.keyframeLimit), at: 102.4, &follower)
      == .drop(askNow: false), "no home delta waits past the hard limit in a keyframe's wake")
follower = runningHome(at: 100)
check(homeFrame(false, behindKeyframe(0, keyframe: hiddenKeyframe, wait: 1, messages: 1), at: 101, &follower)
      == .drop(askNow: false), "a small home keyframe is late after a second")
follower = runningHome(at: 100)
check(homeFrame(false, .init(bytes: 8_000, messages: 1, frames: 1, oldestWait: 1), at: 101, &follower)
      == .drop(askNow: false), "home deltas are late after a second")

// D. The time cap: after the keyframe ahead was taken, a follower's wait is bounded from then
// (Sill's HomePacing.homeLate), whatever the follower allowance.
var cappedState = runningHome(at: 100)
cappedState.lastLoss = 100
let cappedBacklog = FramePacing.Backlog(bytes: 200_000, messages: 6, frames: 6, oldestWait: 1.5,
                                       sinceKeyframe: 1.5, takenKeyframeBytes: largeKeyframe, keyframeTook: 1.9,
                                       lateWait: 1.5)
check(homeFrame(false, cappedBacklog, at: 100.4, &cappedState) == .drop(askNow: false),
      "a follower waits no longer than the cap after its keyframe was taken")
var uncappedState = runningHome(at: 100)
uncappedState.lastLoss = 100
var uncapped = cappedBacklog
uncapped.lateWait = FramePacing.homeLate
check(homeFrame(false, uncapped, at: 100.4, &uncappedState) == .send(parameterSets: false),
      "the same frame within the cap still follows its keyframe")
var normalState = runningHome(at: 100)
check(homeFrame(false, .init(bytes: 8_000, messages: 1, frames: 1, oldestWait: 0.2, lateWait: 0.2), at: 100.2,
                &normalState) == .send(parameterSets: false),
      "an ordinary frame is unchanged by the cap")
var inFlightState = runningHome(at: 100)
var inFlightBacklog = behindKeyframe(400_000, wait: 1.5)
inFlightBacklog.lateWait = 1.5
check(homeFrame(false, inFlightBacklog, at: 100.4, &inFlightState) == .send(parameterSets: false),
      "a keyframe still in flight keeps its followers' allowance")

// C. One early repeat, for a one-off loss whose keyframe came before the queue had drained.
let draining = FramePacing.Backlog(bytes: 60_000, messages: 2, frames: 2, oldestWait: 0.05)
func legacyRetryDue(_ state: FramePacing.State, uptime: TimeInterval, backlog: FramePacing.Backlog = .init()) -> Bool {
    state.recoveryRequestDue(uptime: uptime, early: state.canRepeatEarly(legacyHome: true, backlog: backlog))
}
var early = runningHome(at: 100)
check(homeFrame(false, .init(messages: 3), at: 110, &early) == .drop(askNow: true) && !early.repeatsEarly,
      "a one-off home loss asks at once and has no early repeat yet")
early.requestedRecovery(uptime: 500)
check(!legacyRetryDue(early, uptime: 501.99), "an unanswered home request keeps its 2 s")
check(homeFrame(true, draining, at: 110.02, &early) == .wait(counted: true) && early.repeatsEarly
      && !legacyRetryDue(early, uptime: 500 + FramePacing.earlyRepeatDelay - 0.001)
      && legacyRetryDue(early, uptime: 500 + FramePacing.earlyRepeatDelay),
      "a one-off loss whose keyframe came too soon repeats its request early")
let oneQueuedDelta = FramePacing.Backlog(bytes: 8_000, messages: 1, frames: 1, oldestWait: 0.05)
check(FramePacing.readyToAsk(early, backlog: oneQueuedDelta)
      && !legacyRetryDue(early, uptime: 500.25, backlog: oneQueuedDelta)
      && legacyRetryDue(early, uptime: 502, backlog: oneQueuedDelta)
      && legacyRetryDue(early, uptime: 500.25, backlog: .init(bytes: 8_000, messages: 1)),
      "an early retry waits for video to drain while regular and non-video backlog behavior is preserved")
var lateCredit = early
check(!lateCredit.canRepeatEarly(legacyHome: false, backlog: .init()),
      "the away and credit paths cannot use a legacy early repeat")
lateCredit.clearEarlyRecovery()
check(!lateCredit.repeatsEarly && lateCredit.recoveryRequestedAt == 500
      && !lateCredit.recoveryRequestDue(uptime: 501.99) && lateCredit.recoveryRequestDue(uptime: 502)
      && !legacyRetryDue(lateCredit, uptime: 500.25),
      "offering credit clears an armed legacy repeat and preserves the request timestamp through fallback")
check(!FramePacing.requestDue(now: 500.249, lastRequest: 500, lastKeyframe: 0, besideHealthyHome: false, early: true)
      && FramePacing.requestDue(now: 500.25, lastRequest: 500, lastKeyframe: 0, besideHealthyHome: false, early: true)
      && !FramePacing.requestDue(now: 501.99, lastRequest: 500, lastKeyframe: 0, besideHealthyHome: false),
      "the early repeat passes the home spacing once")
check(!FramePacing.requestDue(now: 503.99, lastRequest: 500, lastKeyframe: 0, besideHealthyHome: true, early: true)
      && FramePacing.requestDue(now: 504, lastRequest: 500, lastKeyframe: 0, besideHealthyHome: true, early: true),
      "beside a healthy home viewer the early repeat waits its 4 s")
early.requestedRecovery(uptime: 500.25)
check(!early.repeatsEarly && homeFrame(true, draining, at: 110.3, &early) == .wait(counted: true) && !early.repeatsEarly
      && !legacyRetryDue(early, uptime: 502.24) && legacyRetryDue(early, uptime: 502.25),
      "every later repeat keeps its 2 s")
var lateAnswer = runningHome(at: 100)
let lateAnswerLoss = homeFrame(false, .init(messages: 3), at: 110, &lateAnswer)
lateAnswer.requestedRecovery(uptime: 500)
let ordinaryRetry = legacyRetryDue(lateAnswer, uptime: 502)
lateAnswer.requestedRecovery(uptime: 502)
let refusal = homeFrame(true, .init(bytes: 300_000, messages: 3), at: 112.02, &lateAnswer)
check(lateAnswerLoss == .drop(askNow: true) && ordinaryRetry && refusal == .wait(counted: true)
      && !lateAnswer.repeatsEarly && !legacyRetryDue(lateAnswer, uptime: 502.25)
      && !legacyRetryDue(lateAnswer, uptime: 503.999) && legacyRetryDue(lateAnswer, uptime: 504),
      "a refused answer after the ordinary retry cannot shorten the third request")
early = runningHome(at: 100)
_ = homeFrame(false, .init(messages: 3), at: 110, &early)
_ = homeFrame(true, .init(), at: 110.5, &early)
check(homeFrame(false, .init(messages: 3), at: 111, &early) == .drop(askNow: false)
      && homeFrame(true, draining, at: 111.02, &early) == .wait(counted: true) && !early.repeatsEarly,
      "a repeated home loss has no early repeat")
early = runningHome(at: 100)
check(homeFrame(false, behindKeyframe(8_000, keyframe: 150_000, messages: 3), at: 110, &early) == .drop(askNow: true)
      && homeFrame(true, draining, at: 110.02, &early) == .wait(counted: true) && !early.repeatsEarly,
      "a loss behind a keyframe the socket buffer should hide has no early repeat")
early = runningHome(at: 100)
let expiredSmallKeyframe = afterKeyframe(FramePacing.followWake + 0.01, keyframe: 150_000)
let expiredSmallLoss = homeFrame(false, expiredSmallKeyframe, at: 110, &early)
early.requestedRecovery(uptime: 500)
check(expiredSmallLoss == .drop(askNow: true)
      && homeFrame(true, draining, at: 110.02, &early) == .wait(counted: true)
      && !legacyRetryDue(early, uptime: 501.99) && legacyRetryDue(early, uptime: 502),
      "a 150 KB legacy recovery still waits two seconds after the keyframe's wake expires")
early = runningHome(at: 100)
_ = homeFrame(false, .init(messages: 3), at: 110, &early)
early.requestedRecovery(uptime: 500)
early.clearEarlyRecovery()
check(homeFrame(true, draining, at: 110.02, &early) == .wait(counted: true) && !early.repeatsEarly,
      "offering credit also clears a legacy loss whose answering keyframe has not arrived")
early = runningHome(at: 100)
check(homeFrame(false, .init(bytes: 8_000, messages: 1, frames: 1, oldestWait: 1), at: 110, &early) == .drop(askNow: false)
      && homeFrame(true, draining, at: 110.02, &early) == .wait(counted: true) && !early.repeatsEarly,
      "a late home queue has no early repeat")
early = runningHome(at: 100)
_ = homeFrame(false, .init(messages: 3), at: 110, &early)
_ = homeFrame(true, draining, at: 110.02, &early)
early.restart()
check(!early.repeatsEarly, "a restart forgets the early repeat")
early = runningHome(at: 100)
_ = homeFrame(false, .init(messages: 3), at: 110, &early)
_ = homeFrame(true, draining, at: 110.02, &early)
check(early.repeatsEarly && homeFrame(true, .init(), at: 110.1, &early) == .send(parameterSets: true) && !early.repeatsEarly,
      "an admitted keyframe forgets the early repeat")

// The keyframe asked for after a pause can go out and still be lost behind the path. One more
// request then uses the 0.25 s delay. An unanswered request keeps its 2 s. Sill #450 fa22ee7b.
var quick = runningHome(at: 100)
check(quick.quickLeft == 1 && quick.quickArmed,
      "the recovery inside a running home viewer keeps one quick repeat")
quick.clearEarlyRecovery()
check(quick.quickLeft == 0 && !quick.quickArmed, "clearing that recovery leaves no quick repeat")
check(homeFrame(false, .init(messages: 3), at: 110, &quick) == .drop(askNow: true)
      && quick.oneOffLoss && quick.quickLeft == FramePacing.quickRepeats && !quick.quickArmed,
      "a loss after keeping up is a one-off with one quick repeat")
quick.requestedRecovery(uptime: 500)
check(!quick.canRepeatEarly(legacyHome: true, backlog: .init()) && quick.quickLeft == 1
      && !legacyRetryDue(quick, uptime: 500.25) && legacyRetryDue(quick, uptime: 502),
      "the first request keeps the quick repeat, and an unanswered request still waits 2 s")
check(homeFrame(true, .init(), at: 110.05, &quick) == .send(parameterSets: true)
      && !quick.oneOffLoss && quick.quickLeft == 1 && quick.quickArmed,
      "the keyframe that ends the wait keeps the quick repeat")
check(homeFrame(false, .init(messages: 3), at: 110.1, &quick) == .drop(askNow: false)
      && !quick.oneOffLoss && quick.quickArmed && quick.quickLeft == 1,
      "a follower lost before it keeps up is not a new one-off")
check(quick.canRepeatEarly(legacyHome: true, backlog: .init())
      && quick.recoveryRequestDue(uptime: 500.25, early: true)
      && !FramePacing.requestDue(now: 500.249, lastRequest: 500, lastKeyframe: 0, besideHealthyHome: false, early: true)
      && FramePacing.requestDue(now: 500.25, lastRequest: 500, lastKeyframe: 0, besideHealthyHome: false, early: true)
      && !FramePacing.requestDue(now: 501.99, lastRequest: 500, lastKeyframe: 0, besideHealthyHome: false),
      "that follower's request is due 0.25 s after the first, not 2 s")
quick.requestedRecovery(uptime: 500.25)
check(quick.quickLeft == 0 && !quick.quickArmed, "the quick repeat is spent")
check(homeFrame(true, .init(), at: 110.3, &quick) == .send(parameterSets: true)
      && quick.quickLeft == 0 && !quick.quickArmed,
      "the keyframe after the quick request does not refill it")
check(homeFrame(false, .init(messages: 3), at: 110.4, &quick) == .drop(askNow: false)
      && quick.quickLeft == 0 && !quick.canRepeatEarly(legacyHome: true, backlog: .init()),
      "a further loss before it keeps up brings no new quick repeat")
check(homeFrame(true, .init(), at: 110.5, &quick) == .send(parameterSets: true) && quick.quickLeft == 0,
      "the picture is back, still without a quick repeat")
check(homeFrame(false, .init(messages: 3), at: 112.5, &quick) == .drop(askNow: true)
      && quick.oneOffLoss && quick.quickLeft == 1 && !quick.quickArmed,
      "kept up for 2 s: the next loss is a one-off with a quick repeat again")


// MARK: A home viewer without credit, in virtual time (the loss that remains of Saffsanity/sill#442)
//
// One connection: a link of `rate` bytes a second behind `buffer` bytes the host cannot see (the
// kernel's send buffer and the path's queue). A message is taken, as StreamServer's contentProcessed
// reports it, when its last byte enters that buffer, and reaches the device when its last byte
// leaves the link. The host is StreamServer's own steps for a home viewer without credit (`pace`,
// `requestRecovery`, the 1 s sweep, `send`, `sendAudio`) around the real FramePacing rules. The
// encoder is the pacing harness's: a keyframe on the next frame after a request, and every `gop`
// seconds. No sockets and no wall clock. Every input is fixed.

final class HomeViewer {
    struct Sent {
        var end: Double
        var bytes: Int
        var frame = false
        var key = false
        var sound = false
        var stamp = 0.0
    }
    let rate: (Double) -> Double
    let buffer: Double
    var handed = 0.0
    var carried = 0.0
    var untaken: [Sent] = []
    var crossing: [Sent] = []
    // StreamServer.Client's
    var pacing = FramePacing.State()
    var frameTimes = FramePacing.FrameTimes()
    var pendingBytes = 0
    var inflight = 0
    var audioUnsent = 0
    var homeKeyframe = FramePacing.HomeKeyframe()
    var lastFrameDrainAt: Double?
    var evicted = false
    // What the device saw, and what the host decided.
    var arrivals: [(at: Double, age: Double, key: Bool)] = []
    /// One letter a frame: P a keyframe sent with its format, s sent, w withheld for a keyframe,
    /// d dropped, a dropped and a keyframe asked for at once. A capital is a keyframe's.
    var decisions = ""
    /// How many frames it had been offered when the stream started again.
    var restartedAfter = 0
    var withheld = 0
    var soundSkipped = 0
    var largestQueue = 0

    init(mbps: Double, buffer: Int = 256 << 10, pauses: [(at: Double, for: Double)] = []) {
        rate = { now in pauses.contains { now >= $0.at && now < $0.at + $0.for } ? 0 : mbps * 125_000 }
        self.buffer = Double(buffer)
    }

    func advance(by step: Double, now: Double) {
        carried = min(handed, carried + rate(now) * step)
        while let message = untaken.first, message.end <= carried + buffer {
            untaken.removeFirst()
            crossing.append(message)
            pendingBytes -= message.bytes
            if message.sound { audioUnsent -= 1 } else { inflight -= 1 }
            if message.frame {
                homeKeyframe.frameTaken(at: now)
                frameTimes.removeOldest(at: now)
                lastFrameDrainAt = frameTimes.oldest == nil ? nil : now
            }
        }
        while let message = crossing.first, message.end <= carried {
            crossing.removeFirst()
            if message.frame { arrivals.append((now, now - message.stamp, message.key)) }
        }
    }
}

struct HomeStream {
    var fps = 60
    var gop = 4.0
    var key: Int
    var delta: Int
    var seconds = 40.0
    var sound = false
    /// Catalog bytes queued when the viewer connects, ahead of its first keyframe.
    var catalog = 0
    /// The stream starts again here, as a picked window or a rotation does.
    var restartAt: Double?
}

final class HomeModel {
    static let stepsPerSecond = 3600
    /// The model's clock starts here, as a Mac's uptime is never near zero.
    static let start = 1000.0
    let stream: HomeStream
    let viewers: [HomeViewer]
    var now = HomeModel.start
    var forced = true
    var sinceKey = 0
    var homeRequests = FramePacing.Requests()
    var requests = 0

    init(_ stream: HomeStream, _ viewers: [HomeViewer]) {
        self.stream = stream
        self.viewers = viewers
    }

    func backlog(_ viewer: HomeViewer) -> FramePacing.Backlog {
        FramePacing.Backlog(bytes: viewer.pendingBytes, messages: viewer.inflight, frames: viewer.frameTimes.count,
                            oldestWait: viewer.frameTimes.oldest.map { max(0, now - $0) } ?? 0,
                            homeKeyframeBytes: viewer.homeKeyframe.outstandingBytes,
                            framesBeforeHomeKeyframe: viewer.homeKeyframe.hasOlderFrames,
                            sinceKeyframe: viewer.homeKeyframe.takenAt.map { max(0, now - $0) },
                            takenKeyframeBytes: viewer.homeKeyframe.takenBytes, keyframeTook: viewer.homeKeyframe.took,
                            lateWait: viewer.frameTimes.lateWait(now: now))
    }

    func exceedsLimits(_ viewer: HomeViewer, adding bytes: Int = 0) -> Bool {
        if viewer.evicted { return true }
        var pending = backlog(viewer)
        pending.bytes += bytes
        let eviction = FramePacing.eviction(awayOrBackground: false, connectedFor: now - Self.start, backlog: pending,
                                            sinceDrain: viewer.lastFrameDrainAt.map { now - $0 })
        if eviction != nil { viewer.evicted = true }
        return viewer.evicted
    }

    func send(_ bytes: Int, to viewer: HomeViewer, frame: Bool = false, key: Bool = false) {
        guard !exceedsLimits(viewer, adding: bytes) else { return }
        viewer.inflight += 1
        viewer.pendingBytes += bytes
        if frame {
            if key { viewer.homeKeyframe.sent(bytes: bytes, framesAhead: viewer.frameTimes.count, at: now) }
            if viewer.frameTimes.oldest == nil { viewer.lastFrameDrainAt = now }
            viewer.frameTimes.append(now, keyframe: key)
        }
        viewer.handed += Double(bytes)
        viewer.untaken.append(.init(end: viewer.handed, bytes: bytes, frame: frame, key: key, stamp: now))
        viewer.largestQueue = max(viewer.largestQueue, viewer.pendingBytes)
    }

    func sendSound(to viewer: HomeViewer) {
        if viewer.audioUnsent >= 100 { viewer.soundSkipped += 1; return }
        guard !exceedsLimits(viewer, adding: 190) else { return }
        viewer.audioUnsent += 1
        viewer.pendingBytes += 190
        viewer.handed += 190
        viewer.untaken.append(.init(end: viewer.handed, bytes: 190, sound: true))
    }

    func note(_ viewer: HomeViewer) {
        homeRequests.recordRequest(now: now)
        viewer.pacing.requestedRecovery(uptime: now)
        requests += 1
    }

    func requestRecovery(for viewer: HomeViewer, backlog: FramePacing.Backlog) -> Bool {
        let early = viewer.pacing.canRepeatEarly(legacyHome: true, backlog: backlog)
        guard !viewer.evicted, viewer.pacing.recoveryRequestDue(uptime: now, early: early),
              FramePacing.readyToAsk(viewer.pacing, backlog: backlog) else { return false }
        let beside = viewers.contains { $0 !== viewer && !$0.evicted && FramePacing.calm($0.pacing, now: now) }
        let inFlight = viewers.contains { $0.homeKeyframe.outstandingBytes > 0 }
        guard homeRequests.due(now: now, otherHomeKeyframeInFlight: inFlight,
                               besideCalm: beside, oneOff: early) else { return false }
        note(viewer)
        return true
    }

    func pace(_ viewer: HomeViewer, key: Bool, bytes: Int) -> Bool {
        guard !exceedsLimits(viewer) else { return false }
        let queue = backlog(viewer)
        let decision = FramePacing.frame(away: false, keyframe: key, hasFormat: true, frameBytes: bytes, backlog: queue, now: now,
                                         state: &viewer.pacing)
        func log(_ letter: String) { viewer.decisions += key ? letter.uppercased() : letter }
        switch decision {
        case .send(let format):
            log(format ? "p" : "s")
            if format { send(100, to: viewer) }
            send(bytes, to: viewer, frame: true, key: key)
            return false
        case .wait:
            log("w")
            viewer.withheld += 1
            return !key && requestRecovery(for: viewer, backlog: queue)
        case .drop(let askNow):
            log(askNow ? "a" : "d")
            viewer.withheld += 1
            if askNow { note(viewer) }
            return askNow
        }
    }

    func run() {
        let steps = Self.stepsPerSecond
        for viewer in viewers where stream.catalog > 0 {
            for _ in 0..<(stream.catalog / 6000) { send(6000, to: viewer) }
        }
        var restarted = false
        for step in 0..<Int(stream.seconds * Double(steps)) {
            now = Self.start + Double(step) / Double(steps)
            for viewer in viewers { viewer.advance(by: 1 / Double(steps), now: now) }
            if let at = stream.restartAt, !restarted, now - Self.start >= at {
                restarted = true
                forced = true
                for viewer in viewers {
                    viewer.restartedAfter = viewer.decisions.count
                    viewer.pacing.restart()
                }
            }
            if stream.sound, step % (steps / 100) == 0 {
                for viewer in viewers where !viewer.evicted { sendSound(to: viewer) }
            }
            if step % (steps / stream.fps) == 0 {
                let key = forced || sinceKey >= Int(Double(stream.fps) * stream.gop)
                if key { forced = false; sinceKey = 0 } else { sinceKey += 1 }
                if key { homeRequests.recordKeyframe(now: now) }
                var wantKeyframe = false
                for viewer in viewers where !viewer.evicted {
                    if key { send(100, to: viewer) }
                    if pace(viewer, key: key, bytes: key ? stream.key : stream.delta) { wantKeyframe = true }
                }
                if wantKeyframe { forced = true }
            }
            if step > 0, step % steps == 0 {
                for viewer in viewers where !exceedsLimits(viewer) {
                    if requestRecovery(for: viewer, backlog: backlog(viewer)) { forced = true }
                }
            }
        }
    }

    struct Result {
        var fps = 0.0
        var median = 0.0
        var p95 = 0.0
        var firstThird = 0.0
        var lastThird = 0.0
        var requests = 0.0
        var gap = 0.0
        var queue = 0
        var keys = 0
        var withheld = 0
        var soundSkipped = 0
        var evicted = false
    }

    /// From the first picture on: what summarize.py reads from a device's lines.
    func result(_ viewer: HomeViewer) -> Result {
        var result = Result(requests: Double(requests) / stream.seconds, queue: viewer.largestQueue,
                            keys: viewer.arrivals.filter(\.key).count, withheld: viewer.withheld,
                            soundSkipped: viewer.soundSkipped, evicted: viewer.evicted)
        guard let first = viewer.arrivals.first(where: \.key)?.at else { return result }
        let end = Self.start + stream.seconds
        let seen = viewer.arrivals.filter { $0.at > first }
        func median(_ ages: [Double]) -> Double { ages.isEmpty ? 0 : ages.sorted()[ages.count / 2] }
        let ages = seen.map(\.age).sorted()
        result.fps = Double(seen.count) / (end - first)
        result.median = ages.isEmpty ? 0 : ages[ages.count / 2]
        result.p95 = ages.isEmpty ? 0 : ages[min(ages.count - 1, ages.count * 95 / 100)]
        let third = (end - first) / 3
        result.firstThird = median(seen.filter { $0.at < first + third }.map(\.age))
        result.lastThird = median(seen.filter { $0.at >= end - third }.map(\.age))
        let times = [first] + seen.map(\.at) + [end]
        result.gap = zip(times, times.dropFirst()).map { $1 - $0 }.max() ?? 0
        return result
    }
}

/// A run of decisions as letters and counts: "Ps2aWw14" is a keyframe, two deltas, a loss, …
func runs(_ decisions: Substring) -> String {
    var text = ""
    var index = decisions.startIndex
    while index < decisions.endIndex {
        let letter = decisions[index]
        let end = decisions[index...].firstIndex { $0 != letter } ?? decisions.endIndex
        let count = decisions.distance(from: index, to: end)
        text += count > 1 ? "\(letter)\(count)" : "\(letter)"
        index = end
    }
    return text
}

/// A viewer's decisions from the frame `from` until its picture is whole again after its first
/// loss there: the first keyframe, what followed it, the loss, and the wait for the next keyframe.
func openingDecisions(_ viewer: HomeViewer, from: Int = 0) -> String {
    let all = viewer.decisions.dropFirst(from)
    guard let first = all.firstIndex(of: "P") else { return runs(all) }
    let end = all[all.index(after: first)...].firstIndex(of: "P") ?? all.endIndex
    return runs(all[..<end])
}

func homeRun(_ name: String, _ stream: HomeStream, _ viewers: [HomeViewer]) -> [HomeModel.Result] {
    let model = HomeModel(stream, viewers)
    model.run()
    let results = viewers.map(model.result)
    for (index, r) in results.enumerated() {
        let label = viewers.count > 1 ? "\(name)#\(index + 1)" : name
        print(String(format: "%@ fps %.1f  age %.1f/%.1f ms (thirds %.1f %.1f)  req/s %.2f  gap %.2f s  queue %d kB  keys %d  withheld %d  sound skipped %d%@",
                     label.padding(toLength: 18, withPad: " ", startingAt: 0), r.fps, r.median * 1000, r.p95 * 1000,
                     r.firstThird * 1000, r.lastThird * 1000, r.requests, r.gap, r.queue / 1000, r.keys, r.withheld,
                     r.soundSkipped, r.evicted ? "  EVICTED" : ""))
    }
    return results
}

let overlapViewer = HomeViewer(mbps: 8, buffer: 0)
let overlapModel = HomeModel(.init(key: 150_000, delta: 8_000), [overlapViewer])
overlapModel.send(150_000, to: overlapViewer, frame: true, key: true)
overlapModel.send(150_000, to: overlapViewer, frame: true, key: true)
overlapModel.send(8_000, to: overlapViewer, frame: true)
var overlap = overlapModel.backlog(overlapViewer)
overlap.keyframeBytes = 300_000
var overlapState = runningHome(at: 900)
let overlapLoss = homeFrame(false, overlap, at: overlapModel.now, &overlapState)
overlapState.requestedRecovery(uptime: 500)
check(overlap.homeKeyframeBytes == 150_000 && overlapLoss == .drop(askNow: true)
      && homeFrame(true, overlap, at: overlapModel.now + 0.02, &overlapState) == .wait(counted: true)
      && !legacyRetryDue(overlapState, uptime: 501.99) && legacyRetryDue(overlapState, uptime: 502),
      "two outstanding 150 KB keys neither qualify for follower slack nor shorten recovery")
overlapViewer.advance(by: 0.15, now: overlapModel.now + 0.15)
check(overlapViewer.homeKeyframe.outstandingBytes == 150_000 && overlapViewer.homeKeyframe.takenAt == nil
      && !overlapViewer.homeKeyframe.hasOlderFrames,
      "completion of the older overlapped key leaves the latest key in flight")
overlapViewer.advance(by: 0.15, now: overlapModel.now + 0.30)
check(overlapViewer.homeKeyframe.outstandingBytes == 0 && overlapViewer.homeKeyframe.takenBytes == 150_000,
      "only completion of the latest key starts its wake")
for sizes in [[500_000, 150_000], [150_000, 500_000], [115_000, 150_000]] {
    let viewer = HomeViewer(mbps: 8, buffer: 0)
    for size in sizes { overlapModel.send(size, to: viewer, frame: true, key: true) }
    overlapModel.send(8_000, to: viewer, frame: true)
    overlapState = runningHome(at: 900)
    var queue = overlapModel.backlog(viewer)
    queue.keyframeBytes = sizes[0] + sizes[1]
    let expected: FramePacing.Decision = sizes[1] == 150_000 ? .drop(askNow: true) : .send(parameterSets: false)
    check(homeFrame(false, queue, at: overlapModel.now, &overlapState) == expected,
          "overlapping differently sized keys use the latest key in send order")
}
overlap.bytes = 700_000
var awayOverlap = FramePacing.State(needsKeyframe: false, awaitingFirst: false)
check(FramePacing.frame(away: true, keyframe: false, hasFormat: true, frameBytes: 8_000, backlog: overlap,
                        now: overlapModel.now, state: &awayOverlap) == .send(parameterSets: false),
      "away pacing retains its combined keyframe byte budget")

let prefixViewer = HomeViewer(mbps: 8, buffer: 0)
let prefixModel = HomeModel(.init(key: 1_000_000, delta: 8_000), [prefixViewer])
prefixModel.send(8_000, to: prefixViewer, frame: true)
prefixModel.now += 0.9
prefixModel.send(1_000_000, to: prefixViewer, frame: true, key: true)
prefixModel.send(8_000, to: prefixViewer, frame: true)
var prefixState = runningHome(at: 900)
check(homeFrame(false, prefixModel.backlog(prefixViewer), at: prefixModel.now, &prefixState) == .send(parameterSets: false),
      "a large key can admit bounded followers while the older prefix is still within one second")
prefixModel.now += 0.11
check(homeFrame(false, prefixModel.backlog(prefixViewer), at: prefixModel.now, &prefixState) == .drop(askNow: false),
      "a later large key cannot extend the one-second deadline of a preceding delta")
prefixViewer.advance(by: 0.008, now: prefixModel.now)
prefixModel.now += 1
prefixModel.send(8_000, to: prefixViewer, frame: true)
prefixState = runningHome(at: 900)
check(!prefixViewer.homeKeyframe.hasOlderFrames
      && homeFrame(false, prefixModel.backlog(prefixViewer), at: prefixModel.now, &prefixState) == .send(parameterSets: false),
      "after the prefix drains, the in-flight large key and followers retain the two-second bound")

print("home model         frames a second, frame age median/p95, requests a second, longest gap, largest queue")
let wake = homeRun("follower-wake", .init(key: 2_500_000, delta: 31_000), [.init(mbps: 40)])[0]
let slower = homeRun("slower-link", .init(key: 2_500_000, delta: 8_000), [.init(mbps: 20)])[0]
let pauses: [(at: Double, for: Double)] = [(1010, 0.1), (1020, 0.2), (1030, 0.3), (1040, 0.15)]
let pauseViewer = HomeViewer(mbps: 40, pauses: pauses)
let pauseStream = HomeStream(fps: 120, key: 1_500_000, delta: 15_600, seconds: 48)
let paused = homeRun("pause-120", pauseStream, [pauseViewer])[0]
let sound = homeRun("slow-with-sound", .init(key: 150_000, delta: 8_000, seconds: 45, sound: true), [.init(mbps: 4)])[0]
let beside = homeRun("slow-beside-fast", .init(key: 250_000, delta: 31_000, seconds: 45), [.init(mbps: 6), .init(mbps: 1000)])
let startupViewer = HomeViewer(mbps: 40)
let startup = homeRun("startup-restart", .init(key: 2_500_000, delta: 31_000, seconds: 12, catalog: 1_140_000, restartAt: 8),
                      [startupViewer])[0]
print("  its startup      \(openingDecisions(startupViewer))")
print("  its restart      \(openingDecisions(startupViewer, from: startupViewer.restartedAfter))")
let slowKey = homeRun("keyframe-of-1.7-s", .init(key: 2_500_000, delta: 8_000), [.init(mbps: 12)])[0]
let upstream = homeRun("k15-at-30-mbit", .init(key: 1_500_000, delta: 31_000), [.init(mbps: 30)])[0]
let hiddenViewer = HomeViewer(mbps: 40)
let hidden = homeRun("startup-small-key", .init(key: 250_000, delta: 31_000, seconds: 12, catalog: 1_140_000, restartAt: 8),
                     [hiddenViewer])[0]
print("  every decision   \(runs(hiddenViewer.decisions[...]))")

// The base's figures are FramePacing at AppShare 8521c6bd under this model, with the same inputs.
check(wake.fps >= 30 && wake.requests <= 0.5 && wake.gap <= 1,
      "deltas follow a 2.5 MB home keyframe on 40 Mbit/s (the base: 1.5 frames a second)")
check(slower.fps >= 5 * 1.5 && slower.lastThird <= slower.firstThird + 0.1,
      "a 2.5 MB home keyframe that takes a second on 20 Mbit/s keeps its picture (the base: 1.5 frames a second)")
let pauseStart = pauses.map(\.at).min() ?? 0
let pauseEnd = pauses.map { $0.at + $0.for }.max() ?? 0
let pauseArrivals = pauseViewer.arrivals
let firstDeliveredKeyframe = pauseArrivals.first(where: \.key)
let pictureAfterPause = firstDeliveredKeyframe.flatMap { key in
    pauseArrivals.first { $0.at > key.at && $0.at > pauseEnd }
}
let pauseRunEnd = HomeModel.start + pauseStream.seconds
let pauseGap: Double = {
    guard let key = firstDeliveredKeyframe else { return 0 }
    var times = pauseArrivals.filter { $0.at >= key.at && $0.at <= pauseRunEnd }.map(\.at)
    if times.last != pauseRunEnd { times.append(pauseRunEnd) }
    return zip(times, times.dropFirst()).map { $1 - $0 }.max() ?? 0
}()
check(firstDeliveredKeyframe.map { $0.at < pauseStart } == true && pictureAfterPause != nil
      && pauseGap > 0 && pauseGap < 1,
      "a pause at 120 frames a second costs under a second (the base: 2.26 s)")
check(slowKey.fps >= 30 && slowKey.requests <= 0.5,
      "a 2.5 MB home keyframe that takes 1.7 s on 12 Mbit/s keeps its picture (the base: 1.5 frames a second)")
check(upstream.fps >= 30 && upstream.requests <= 0.5 && upstream.gap <= 1,
      "deltas follow a 1.5 MB home keyframe at half of 30 Mbit/s (the base: 1.6 frames a second)")
check(sound.median <= 0.2969 + 0.010 && sound.p95 <= 0.3006 + 0.050 && sound.fps >= 41.0 - 1 && sound.soundSkipped == 0,
      "a home link slower than its stream, with sound, is no older and no slower than on the base")
check(beside[0].median <= 0.4078 + 0.010 && beside[0].p95 <= 0.4569 + 0.050 && beside[0].fps >= 1.6 - 1,
      "a slow home viewer beside a healthy one is no older than on the base")
check(beside[1].keys <= 13 && beside[1].withheld == 0 && beside[1].fps >= 59.9,
      "a healthy home viewer gets no more keyframes than on the base and loses no frame")
check(openingDecisions(startupViewer).hasPrefix("PaW") && startup.fps >= 30,
      "a first keyframe onto a busy queue, the loss behind it and its refused keyframe are the base's")
let restartDecisions = openingDecisions(startupViewer, from: startupViewer.restartedAfter)
check(restartDecisions.hasPrefix("Ps2a") || restartDecisions.hasPrefix("Ps2d"),
      "a restart's keyframe keeps the three-message rule in the model")
check(runs(hiddenViewer.decisions[...]) == "PaWw119Ps240Ss116Ps239" && hidden.requests * 12 == 2,
      "with a keyframe the socket buffer hides, every startup and restart decision is the base's")
check(![wake, slower, paused, sound, startup, hidden, slowKey, upstream].contains(where: \.evicted) && !beside.contains(where: \.evicted),
      "no modelled home viewer is evicted")

do {
    var hold = FramePacing.HomeFollowerHold()
    hold.sentKeyframe(bytes: 150_000)
    hold.sentKeyframe(bytes: 150_000)
    let pending = 300_000 + (512 << 10) - 8_000
    check(hold.admits(deltaBytes: 8_000, pendingBytes: pending)
          && !hold.admits(deltaBytes: 8_001, pendingBytes: pending),
          "the hold counts both outstanding keys and caps serialized followers")
    hold.bytesTaken(pendingBytes: 250_000, keyframeBytes: 150_000)
    hold.bytesTaken(pendingBytes: 100_000, keyframeBytes: 150_000)
    hold.bytesTaken(pendingBytes: 5_000)
    let backlog = FramePacing.Backlog(bytes: 5_000, messages: 3, homeFollowerHold: hold)
    var viewing = FramePacing.State(needsKeyframe: false, awaitingFirst: false)
    check(FramePacing.frame(away: false, keyframe: false, hasFormat: true, frameBytes: 8_000,
                            backlog: backlog, now: 1, state: &viewing) == .send(parameterSets: false),
          "the drained key's byte floor admits a bounded legacy-home follower")
    hold.bytesTaken(pendingBytes: 0)
    check(!hold.admits(deltaBytes: 8_000, pendingBytes: 0), "a drained queue clears its follower hold")
}

print("\(passed) frame-pacing checks passed")
