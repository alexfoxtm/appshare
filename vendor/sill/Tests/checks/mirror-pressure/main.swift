import Foundation

var failures = 0
func check(_ condition: Bool, _ name: String) {
    if condition { print("ok \(name)") } else { failures += 1; print("FAIL \(name)") }
}

let bitrate = 15_000_000
let playing = FramePacing.State(needsKeyframe: false, awaitingFirst: false)
var viewer = MirrorPressure()
var credit = ViewerCredit(now: 0, away: true)

func ack(_ offset: UInt64, at now: TimeInterval) {
    precondition(credit.acknowledge(offset, now: now))
    viewer.acknowledged(credit)
}

func sweep(_ now: TimeInterval, waiting: Bool = false, allowance: TimeInterval = 0,
           withheld: Int = 0, pacing: FramePacing.State = playing) -> MirrorPressure.Reading {
    viewer.sample(pacing: pacing, withheld: withheld, backlog: .init(), credit: credit,
                  waiting: waiting, bitrate: bitrate, allowance: allowance, now: now)
}

// A moving picture, then a still one, then a new generation on the same connection.
check(sweep(0, pacing: .init()) == .idle, "waiting for the first keyframe is idle")
credit.handed(1_000_000, frameAt: 0)
check(sweep(0.01) == .idle, "unconfirmed credit cannot be behind")
check(sweep(0.02, withheld: 1) == .idle
      && sweep(0.03, pacing: .init(needsKeyframe: true, awaitingFirst: false)) == .idle,
      "loss and recovery stay idle until credit is confirmed")
ack(0, at: 0.04)
check(sweep(0.04, pacing: .init()) == .idle, "confirmed credit still waits for the first keyframe")
check(sweep(0.05) == .pressured, "ordinary video beyond confirmed credit is pressure")
ack(credit.sent, at: 0.1)
credit.handed(100)
ack(credit.sent, at: 0.2)
credit.handed(1_000, frameAt: 0.9)
check(sweep(1) == .healthy, "a later non-video ACK and fresh in-flight video preserve progress")
ack(credit.sent, at: 1.1)
check(sweep(2) == .healthy, "consecutive good sweeps both report")
check(sweep(3) == .idle, "no replay of the last completed video")
credit.handed(400)
ack(credit.sent, at: 3.1)
viewer.drainedLegacyFrame()
check(sweep(4) == .idle, "socket drainage and non-video ACKs cannot prove video delivery")
credit.handed(1_000, frameAt: 4.1)
check(sweep(5) == .idle, "sending alone cannot prove delivery")
ack(credit.sent, at: 5.1)
check(sweep(6, waiting: true) == .idle, "a frame waiting for credit prevents health")
credit.handed(1_000, frameAt: 6.2)
viewer = MirrorPressure(credit: credit, withheld: 2)
ack(credit.sent, at: 6.3)
check(sweep(7, withheld: 2) == .idle, "the prior picture's ACK and losses stay with it")
credit.handed(1_000, frameAt: 7.1)
ack(credit.sent, at: 7.2)
check(sweep(8) == .healthy, "new picture's own ACK counts immediately")

// Pressure and recovery, including an indivisible keyframe on a thin link.
credit.handed(2_000_000, frameAt: 8.1, indivisibleAt: 8.1, keyframe: true)
ack(credit.sent - 1_500_000, at: 8.9)
check(sweep(9.2) == .idle, "an advancing keyframe is allowed but incomplete")
check(sweep(10, allowance: 1) == .pressured, "a stopped oversized keyframe loses its window allowance")
ack(credit.sent, at: 10.1)
credit.handed(1_000, frameAt: 10.2)
check(sweep(11.3, allowance: 0.3) == .healthy, "a trial's drain allowance survives")
check(sweep(12) == .pressured, "stale video is pressure")
check(sweep(13) == .pressured, "pressure reports on every sweep")
ack(credit.sent, at: 13.1)
credit.observeThroughput(carried: 2_000_000, offered: 10, withheld: 4)
check(sweep(14) == .pressured, "current congestion overrides delivery")
credit.observeThroughput(carried: 2_000_000, offered: 10, withheld: 4)
credit.observeThroughput(carried: 2_000_000, offered: 10, withheld: 0)
credit.handed(1_000, frameAt: 14.1)
ack(credit.sent, at: 14.2)
check(credit.measuredBitrate != nil && sweep(15) == .healthy, "past congestion cannot latch pressure")
check(sweep(16, withheld: 1) == .pressured, "withheld frames alone are pressure")
check(sweep(17, pacing: .init(needsKeyframe: true, awaitingFirst: false)) == .pressured,
      "post-loss recovery stays pressured with an empty queue")

// Startup is not recovery, and it is not health either: real congestion is pressure, a clean
// second is idle, and an ACK alone never makes it healthy.
credit = ViewerCredit(now: 0, away: true)
_ = credit.acknowledge(0, now: 0.04)
credit.handed(1_000_000, frameAt: 0)
viewer = MirrorPressure(credit: credit)
let startup = FramePacing.State()
check(sweep(0.5, pacing: startup) == .idle, "a fresh in-flight first keyframe is not pressure")
check(sweep(1.5, pacing: startup) == .pressured, "a first keyframe stalled past the stale window is pressure")
credit.congestedSeconds = 1
check(sweep(0.5, pacing: startup) == .pressured, "throughput congestion during startup is pressure")
credit.congestedSeconds = 0
credit.handed(1_000, frameAt: 1.55)
_ = credit.acknowledge(credit.sent, now: 1.6)
viewer.acknowledged(credit)
check(sweep(1.7, pacing: startup) == .idle, "an ACK during startup is never health")

var startingLegacy = MirrorPressure()
check(startingLegacy.sample(pacing: .init(), withheld: 0, backlog: .init(frames: 1, oldestWait: 1),
                            credit: nil, waiting: false, bitrate: bitrate, allowance: 0, now: 0) == .pressured,
      "a late legacy queue during startup is pressure")
startingLegacy = MirrorPressure()
startingLegacy.drainedLegacyFrame()
check(startingLegacy.sample(pacing: .init(), withheld: 0, backlog: .init(),
                            credit: nil, waiting: false, bitrate: bitrate, allowance: 0, now: 0) == .idle,
      "legacy drainage during startup is not health")

// An ACK batch can span the picture floor: the newest end, not the last one, decides.
credit = ViewerCredit(now: 0, away: true)
_ = credit.acknowledge(0, now: 0.04)
credit.handed(500, frameAt: 0)
viewer = MirrorPressure(credit: credit)
credit.handed(500, frameAt: 0.5)
ack(1_000, at: 1)
check(sweep(1.1) == .healthy, "an ACK batch spanning the picture floor counts this picture's newest end")

var legacy = MirrorPressure()
func socket(_ backlog: FramePacing.Backlog = .init()) -> MirrorPressure.Reading {
    legacy.sample(pacing: playing, withheld: 0, backlog: backlog, credit: nil,
                  waiting: false, bitrate: bitrate, allowance: 0, now: 0)
}
check(socket() == .idle, "an empty socket alone proves nothing")
legacy.drainedLegacyFrame()
check(socket() == .healthy && socket() == .idle, "only fresh legacy frame drainage counts")
legacy.drainedLegacyFrame()
check(socket(.init(frames: 1, oldestWait: 0.1)) == .idle, "legacy video still queued")
check(socket(.init(frames: 1, oldestWait: 1)) == .pressured, "legacy socket backlog")

print(failures == 0 ? "mirror-pressure: all checks passed" : "mirror-pressure: \(failures) failed")
exit(failures == 0 ? 0 : 1)
