// The once-a-second Mirror pressure sweep:
//
//   Tests/checks/mirror-sweep/run.sh
//
// The server needs Network.framework and the whole host, so a pure check cannot start one. The
// cadence wiring in StreamServer.swift and StreamCoordinator.swift is read as text, and the
// per-second path it drives (ViewerCredit -> MirrorPressure -> AutoStreamPolicy -> caps) is run
// with the host's real types.
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print("\(ok ? "ok" : "FAIL") \(what)")
    if !ok { failures += 1 }
}
func occurrences(of needle: String, in haystack: String) -> Int {
    haystack.components(separatedBy: needle).count - 1
}

// MARK: the wiring, read as text

let root = ProcessInfo.processInfo.environment["CHECK_ROOT"].map { URL(fileURLWithPath: $0) }
    ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
func source(_ path: String) -> String {
    (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
}
let server = source("Sources/SillHost/StreamServer.swift")
let coordinator = source("Sources/SillHost/StreamCoordinator.swift")
check(!server.isEmpty && !coordinator.isEmpty, "the sources read (\(root.path))")

check(server.contains("t.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(100))"),
      "the sweep timer is scheduled once a second")

var sweepBody = ""
if let start = server.range(of: "private func sweep()"),
   let end = server.range(of: "\n    }\n", range: start.upperBound..<server.endIndex) {
    sweepBody = String(server[start.lowerBound..<end.upperBound])
}
check(!sweepBody.isEmpty, "the sweep body is found")
check(occurrences(of: "sampleMirrorPressure(client, now: now)", in: sweepBody) == 1,
      "each client is sampled once a sweep")
if let sample = sweepBody.range(of: "sampleMirrorPressure(client, now: now)") {
    check(sweepBody[..<sample.lowerBound].suffix(600).contains("client.credit = credit"),
          "the credit second closes before its sample")
    let after = sweepBody[sample.upperBound...].prefix(600)
    check(after.contains("client.sentThisSecond = 0") && after.contains("client.withheldThisSecond = 0"),
          "the second's counters close after its sample")
} else {
    check(false, "the sample call is in the sweep")
}
check(occurrences(of: "if let credit = client.credit { client.mirrorPressure.acknowledged(credit) }", in: server) == 1,
      "an ACK is handed to the sampler as it arrives")
check(occurrences(of: "client.mirrorPressure = MirrorPressure", in: server) == 2,
      "the sampler is re-created only for a new picture generation and a new stream")

var sampleBody = ""
if let start = server.range(of: "private func sampleMirrorPressure("),
   let end = server.range(of: "\n    }\n", range: start.upperBound..<server.endIndex) {
    sampleBody = String(server[start.lowerBound..<end.upperBound])
}
check(!sampleBody.isEmpty, "sampleMirrorPressure is found")
check(occurrences(of: "onMirrorPressure?(client.connection, generation, reading)", in: sampleBody) == 1,
      "an admitted sample is reported once")
check(!sampleBody.contains("MirrorPressure(credit"),
      "a sweep that cannot admit the picture keeps its sampler (the ACK is not discarded)")
check(sampleBody.contains("admitsMirror(display: display, generation: generation, epoch: mirror?.epoch ?? scopedCaptureEpoch,"),
      "the sampler is gated on admission for this picture generation")

check(occurrences(of: "takeMirrorPressure(connection: connection, generation: generation, reading: reading)", in: coordinator) == 1,
      "the coordinator takes each reading")
var takeBody = ""
if let start = coordinator.range(of: "private func takeMirrorPressure("),
   let end = coordinator.range(of: "\n    }\n", range: start.upperBound..<coordinator.endIndex) {
    takeBody = String(coordinator[start.lowerBound..<end.upperBound])
}
check(!takeBody.isEmpty, "takeMirrorPressure is found")
check(occurrences(of: "lane.policy.sample(reading)", in: takeBody) == 1,
      "each reading samples the Auto policy once")
check(takeBody.contains("autoStreams[id] = lane"),
      "the sampled policy is stored back")
check(occurrences(of: "if changed { applyMirrorLimits(lane.policy.caps, to: id) }", in: takeBody) == 1,
      "the caps are applied only when they change")

// MARK: the per-second path, with the host's real credit, sampler and policy

/// One Mirror viewer across sweeps: the credit second, the pressure sample, the policy and the
/// caps it applies, then the counters' reset. ACKs arrive between sweeps, as on the server's queue.
struct Viewer {
    private var credit = ViewerCredit(now: 0, away: true)
    private var pacing = FramePacing.State()
    private var pressure = MirrorPressure()
    private(set) var policy = AutoStreamPolicy.State()
    private(set) var readings: [MirrorPressure.Reading] = []
    private(set) var applied: [AutoStreamPolicy.Caps] = []
    var withheld = 0

    init() {
        _ = credit.acknowledge(0, now: 0.04)
        policy.request(longEdge: nil, fps: 60, autoFPS: true, remote: true)
        applied = [policy.caps]
    }

    mutating func admittedFirstKeyframe() {
        pacing.awaitingFirst = false
        pacing.admittedKeyframe()
    }

    mutating func send(_ bytes: Int, video: Bool = true, keyframe: Bool = false, at now: TimeInterval) {
        credit.handed(bytes, frameAt: video ? now : nil,
                      indivisibleAt: keyframe ? now : nil, keyframe: keyframe)
    }

    mutating func acknowledge(at now: TimeInterval) {
        guard credit.acknowledge(credit.sent, now: now) else { return }
        pressure.acknowledged(credit)
    }

    mutating func sweep(at now: TimeInterval) {
        credit.observeThroughput(carried: 0, offered: withheld, withheld: withheld)
        let reading = pressure.sample(pacing: pacing, withheld: withheld, backlog: .init(),
                                      credit: credit, waiting: false, bitrate: 15_000_000,
                                      allowance: 0, now: now)
        readings.append(reading)
        if policy.sample(reading) { applied.append(policy.caps) }
        withheld = 0
    }
}

do {
    var viewer = Viewer()
    viewer.admittedFirstKeyframe()
    for second in 1...2 {
        viewer.withheld = 3
        viewer.sweep(at: Double(second))
    }
    check(viewer.policy.caps.fps == 30 && viewer.policy.caps.longEdge == 1280
            && viewer.applied.count == 1,
          "two pressured seconds do not fall yet")
    viewer.withheld = 3
    viewer.sweep(at: 3)
    check(viewer.readings == [.pressured, .pressured, .pressured],
          "one reading a second, all three pressured")
    check(viewer.policy.caps == AutoStreamPolicy.Caps(longEdge: 1280, fps: 24,
                                                     autoLongEdge: true, autoFPS: true),
          "the third pressured second falls to 24 and 1280")
    check(viewer.applied.count == 2, "the caps were applied once, on the fall")

    for second in 4...31 {
        viewer.send(1_000, at: Double(second) - 0.5)
        viewer.acknowledge(at: Double(second) - 0.1)
        viewer.sweep(at: Double(second))
        if second == 30 {
            check(viewer.policy.caps.fps == 24 && viewer.policy.caps.longEdge == 1280,
                  "27 healthy seconds still wait to raise")
        }
    }
    check(viewer.readings.count == 31, "31 seconds, 31 readings")
    check(viewer.readings[3...].allSatisfy { $0 == .healthy },
          "every delivered second after the fall reads healthy")
    check(viewer.policy.caps.fps == 30 && viewer.policy.caps.longEdge == 1280,
          "28 healthy seconds raise the rate to 30; the edge still waits")
}

if failures > 0 {
    print("\(failures) failed")
    exit(1)
}
print("all ok")
