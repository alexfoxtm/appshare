// A scoped share's settings (kind 17) and the quality it applies (kind 16), the live-quality lane:
// the pure decisions (LiveQuality's plan, QualityLimits' target, ScopedPublication.Grant.permits,
// ScopedSettings' state, the away pair) and the coordinator wiring that carries them, read as text.
//
//   Tests/checks/scoped-quality/run.sh
//   Tests/checks/scoped-quality/run.sh --mutants
import CoreGraphics
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print("\(ok ? "ok" : "FAIL") \(what)")
    if !ok { failures += 1 }
}
func eq<T: Equatable>(_ a: T, _ b: T, _ what: String) {
    check(a == b, "\(what): \(a)" + (a == b ? "" : " (want \(b))"))
}

// The coordinator's text: the tracked one, or a mutant copy (mutants.py).
let arguments = CommandLine.arguments
let coordinatorPath = arguments.firstIndex(of: "--coordinator-mutant").flatMap {
    arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil
} ?? "Sources/SillHost/StreamCoordinator.swift"
let coordinator = (try? String(contentsOfFile: coordinatorPath, encoding: .utf8)) ?? ""
check(!coordinator.isEmpty, "the coordinator source is readable at \(coordinatorPath)")

func body(of source: String, from start: String, to end: String) -> String? {
    guard let a = source.range(of: start), let b = source.range(of: end, range: a.upperBound..<source.endIndex) else { return nil }
    return String(source[a.upperBound..<b.lowerBound])
}
func ordered(_ text: String?, _ parts: [String]) -> Bool {
    guard let text else { return false }
    var from = text.startIndex
    for part in parts {
        guard let hit = text.range(of: part, range: from..<text.endIndex) else { return false }
        from = hit.upperBound
    }
    return true
}

let standard = HostConfig.standard

// MARK: The running pipeline and a viewer's pick (LiveQuality)

func running(fps: Int = 60, pipelineFPS: Int = 60, bitrate: Int = 15_000_000, captureScale: CGFloat = 2,
             prioritizeSpeed: Bool = false, virtualDisplay: Bool = true, window: Bool = true) -> LiveQuality.Running {
    .init(fps: fps, pipelineFPS: pipelineFPS, bitrate: bitrate, captureScale: captureScale,
          prioritizeSpeed: prioritizeSpeed, virtualDisplay: virtualDisplay, window: window)
}
func next(fps: Int = 60, pipelineFPS: Int = 60, bitrate: Int = 15_000_000, captureScale: CGFloat = 2,
          prioritizeSpeed: Bool = false, virtualDisplay: Bool = true) -> LiveQuality.Next {
    .init(fps: fps, pipelineFPS: pipelineFPS, bitrate: bitrate, captureScale: captureScale,
          prioritizeSpeed: prioritizeSpeed, virtualDisplay: virtualDisplay)
}

// A rate alone restarts the capture, and carries no bitrate with it: the pipeline is started again
// before anything is applied, so nothing is half applied.
let fpsOnly = LiveQuality.plan(running: running(), next: next(fps: 120, pipelineFPS: 120))
check(fpsOnly.restarts && fpsOnly.encoderBitrate == nil,
      "fps-only: the rate restarts the capture, with no bitrate applied to the old pipeline")
check(!fpsOnly.isLive && fpsOnly.isEmpty == false, "fps-only: a restart is not a live change, and not nothing")
eq(QualityLimits.encoderTarget(bitrate: standard.bitrate, fps: 120), 30_000_000,
   "fps-only: the kind-16 target at the new rate is the knob doubled")
var rateChange = standard
rateChange.maxFPS = standard.maxFPS == 60 ? 120 : 60
check(rateChange.maxFPS != standard.maxFPS && rateChange.bitrate == standard.bitrate,
      "fps-only: a rate change leaves the bitrate knob where it was")

// A size alone restarts too (a VideoToolbox session is made for one width×height), and the
// connection and grant are kept: the restart is the share's own watch, not a Stop.
let sizeOnly = LiveQuality.plan(running: running(), next: next(captureScale: 1))
check(sizeOnly.restarts && sizeOnly.encoderBitrate == nil,
      "size-only: the size restarts the capture, with nothing half applied")

// A bitrate alone goes to the running encoder: no capture restart.
var bitrateOnly = LiveQuality.plan(running: running(), next: next(bitrate: 25_000_000))
check(bitrateOnly == LiveQuality.Plan(encoderBitrate: 25_000_000), "bitrate-only: the encoder's target")
check(bitrateOnly.isLive && !bitrateOnly.restarts, "bitrate-only: live, and no capture restart")
bitrateOnly = LiveQuality.plan(running: running(fps: 120, pipelineFPS: 120),
                               next: next(fps: 120, pipelineFPS: 120, bitrate: 25_000_000))
eq(bitrateOnly.encoderBitrate, 50_000_000, "bitrate-only: at 120 fps the target is the knob doubled")

// A pick beyond the menu's pairs is still a quality change: held, not dropped.
let (held, refused) = QualityLimits.held(HostSettingsChange(maxFPS: 500, bitrate: 400_000_000, captureScale: 3),
                                        sourceScale: 1)
check(held.maxFPS == 120 && held.bitrate == 200_000_000 && held.captureScale == 1 && refused.isEmpty,
      "beyond the pairs: each field held to its range, the source's scale the size's ceiling")

// MARK: The grant a kind 17 needs (ScopedPublication.Grant.permits)

let viewer = NSObject()
let stranger = NSObject()
let viewerID = ObjectIdentifier(viewer)
let strangerID = ObjectIdentifier(stranger)
let ordinary = ScopedPublication.Grant(generation: UUID(), recipient: viewerID, clipboard: false, microphone: false)
check(ordinary.permits(.changeSettings, from: viewerID), "grant: the recipient's settings change")
check(!ordinary.permits(.changeSettings, from: strangerID), "grant: never a stranger's settings change")
check(!ordinary.permits(.input, from: viewerID) && !ordinary.permits(.clipboard, from: viewerID),
      "grant: a settings change needs no control, clipboard or microphone")
let mirror = ScopedPublication.Grant(generation: UUID(), recipient: viewerID, clipboard: false,
                                     microphone: false, mirrorDisplay: 1)
check(mirror.permits(.changeSettings, from: viewerID) && !mirror.permits(.changeSettings, from: strangerID),
      "grant: a Mirror's recipient too, and never a stranger")
let exact = ScopedPublication.Grant(generation: UUID(), recipient: viewerID, clipboard: false,
                                    microphone: false, singleWindowID: 42)
check(!exact.permits(.changeSettings, from: viewerID) && !exact.permits(.changeSettings, from: strangerID),
      "grant: an immutable single-window grant refuses kind 17 from anyone")
check(exact.permits(.keyframeRequest, from: viewerID), "grant: ... while its keyframe request stays")

// MARK: Away or paired, the state pinned to the old domain is retired

// The kind-16 link report is pinned to the bitrate it judged: it shows only while that is the
// running domain's target. A flip home/away (or a pairing change) is a new domain, so the old
// pinned report is retired instead of being shown against the new pair.
func shownLink(_ report: LinkReport?, at bitrate: Int) -> LinkReport? {
    report.flatMap { $0.bitrate == bitrate ? $0 : nil }
}
let behind = LinkReport(state: LinkReport.behind, withheldPerSecond: 3, bitrate: standard.effective(away: false).bitrate)
check(standard.effective(away: false).bitrate != standard.effective(away: true).bitrate,
      "domain: the home and away pairs are not one bitrate")
check(shownLink(behind, at: standard.effective(away: false).bitrate) != nil,
      "domain: the pinned report shows in the domain it judged")
check(shownLink(behind, at: standard.effective(away: true).bitrate) == nil,
      "domain: ... and is retired when the domain (home or away) moves")
let key = Data(repeating: 7, count: 32)
check(!DeviceSettings.paired(key: key, trusted: []) && DeviceSettings.paired(key: key, trusted: [key]),
      "domain: paired is read from the trust list now, not pinned to the session's first answer")

// MARK: What a scoped viewer is told (ScopedSettings)

var state = HostSettingsState(settings: StreamSettings(maxFPS: 120, bitrate: 15_000_000, captureScale: 2,
                                                      prioritizeSpeed: false, virtualDisplay: true,
                                                      directWireless: false, sendAudio: true),
                              persistent: true, virtualDisplayAvailable: true, softwareEncoder: false)
state.microphone = MicrophoneState(state: MicrophoneState.inUse)
let noMic = ScopedSettings.state(state, virtualDisplay: true, microphoneGranted: false)
check(!noMic.virtualDisplayAvailable && noMic.virtualDisplayNote == nil,
      "scoped state: the virtual display switch is not offered")
check(noMic.settings.virtualDisplay && noMic.microphone == nil,
      "scoped state: the Mac's running switch is shown, the microphone only with the grant")
let stripped = DeviceSettings.accepted(HostSettingsChange(virtualDisplay: true), virtualDisplayAvailable: false,
                                      fromRemote: false, paired: true, sourceScale: nil)
check(stripped.0.virtualDisplay == nil && stripped.refused == ["virtual display (unavailable on this Mac)"],
      "scoped state: without the strip, a virtual display change is refused on a host that cannot run it")

// MARK: The mirror takes the rate it runs (QualityLimits)

eq(QualityLimits.encoderTarget(bitrate: 40_000_000, fps: 48), 32_000_000,
   "mirror: the target at the running pipeline rate")
check(QualityLimits.encoderTarget(bitrate: 40_000_000, fps: 48) != QualityLimits.encoderTarget(bitrate: 40_000_000, fps: 120),
      "mirror: the running rate and the requested one give different targets")

// MARK: The coordinator's wiring

let receive = body(of: coordinator, from: "private func receiveSettingsChange(", to: "\n    }\n")
check(ordered(receive, ["var incoming = change",
                        "if scopedWindowMode { incoming.virtualDisplay = nil }",
                        "let sourceScale = active == .none || incoming.virtualDisplay == true ? nil : streamDisplayScale.map(Double.init)",
                        "DeviceSettings.accepted(incoming,"]),
      "coordinator: a scoped change has its virtual display stripped before anything reads it")
check(ordered(receive, ["setTarget(", "sendSettingsAnswer(settingsState(for: id, answering: change.token), to: connection)"])
        && receive?.contains("settingsMessage(settingsState(for: id, answering: change.token))") == false,
      "coordinator: the one kind-16 answer leaves after the target is set, so it carries the new state")

let handleTail = body(of: coordinator, from: "guard let share = scopedShare, share.connection === connection,",
                      to: "if message.kind == .scopedAudioListen {")
check(ordered(handleTail, ["publication.grant == share.publication", "active == share.source",
                           "share.publication.permits(message.kind, from: id) else { return }",
                           "if message.kind == .changeSettings {",
                           "receiveSettingsChange(message, from: connection)",
                           "return"]),
      "coordinator: kind 17 on a scoped share needs the live grant, the active source and the grant's permit")
check(coordinator.contains("message.kind == .changeSettings, publication.grant?.generation == mirror.generation"),
      "coordinator: a Mirror's kind 17 is fenced by its own generation")

let pending = body(of: coordinator, from: "private func applyScopedPending()", to: "\n    }\n")
check(ordered(pending, ["applied.virtualDisplay = config.virtualDisplay",
                        "let moved = LiveQuality.qualityMoved(from: config, to: applied)",
                        "let speedMoved = applied.prioritizeSpeed != config.prioritizeSpeed",
                        "adopt(applied,",
                        "if moved || speedMoved { applyScopedQuality(speedMoved: speedMoved) }"]),
      "coordinator: a scoped pending change keeps the running display and applies only a quality move")
check(pending?.contains("stopScopedShare(") == false && pending?.contains("publication.revoke") == false,
      "coordinator: applying a scoped change never stops the share or revokes the grant")

let quality = body(of: coordinator, from: "private func applyScopedQuality(", to: "\n    }\n")
check(ordered(quality, ["guard share.publication.singleWindowID == nil else { publishSettings(); return }"]),
      "coordinator: an immutable single-window grant takes no quality change")
check(quality?.contains("encoder.retargetBitrate(target.bitrate)") == true
        && quality?.contains("restartScopedCapture") == false,
      "coordinator: a bitrate is retargeted in place, never restarted here")
check(ordered(quality, ["encoder.retargetBitrate(target.bitrate)", "publishStreamBitrate(target.bitrate)",
                        "publishSettings()"]),
      "coordinator: the stream's mbps is the encoder's target, updated before the state is published")
let mirrorBranch = body(of: quality ?? "", from: "} else if mirrorCapture != nil", to: "\n        }\n")
check(mirrorBranch?.contains("QualityLimits.encoderTarget(bitrate: bitrate, fps: max(pipelineFPS, 1))") == true
        && mirrorBranch?.contains("maxFPS") == false,
      "coordinator: a Mirror's target is the knob at the rate it runs, not the requested one")

// The card and the devices show the encoder's target (RunningStream.mbps), never the per-60-fps
// knob: at 120 fps a stream runs at twice the knob.
let publish = body(of: coordinator, from: "private func publishStreamBitrate(", to: "\n    }\n")
check(publish?.contains("$0.stream?.mbps = target / 1_000_000") == true
        && publish?.contains("bitrate / 1_000_000") == false,
      "coordinator: the published mbps is the encoder's target, not the per-60-fps knob")
check(coordinator.contains("mbps: startingBitrate / 1_000_000"),
      "coordinator: the started stream's mbps is the encoder's starting target")
let live = body(of: coordinator, from: "private func applyLive(", to: "\n    }\n")
check(ordered(live, ["encoder?.retargetBitrate(target)", "publishStreamBitrate(target)"]),
      "coordinator: a live retarget publishes the same target it hands the encoder")

let scopedSelect = body(of: coordinator, from: "if scopedWindowMode {\n            // A scoped session streams one approved window",
                        to: "guard !switching, !shuttingDown else { return }")
check(ordered(scopedSelect, ["if pendingConfig != nil || (awayWanted != awayRunning && flipWait == nil) { applyScopedPending() }",
                             "return"]),
      "coordinator: a pending change or an away flip is applied on the live share, and select returns")

let watch = body(of: coordinator, from: "scopedWatch = Task {", to: "let reading = self.lockReading")
check(ordered(watch, ["if !share.switchingSibling, let target = share.awayVideoTarget, target != share.appliedAwayVideoTarget,",
                      "if let applied = share.appliedAwayVideoTarget, applied.fps == target.fps,",
                      "applied.scale == target.scale, let encoder = self.encoder {",
                      "encoder.updateBitrate(target.bitrate)",
                      "self.publishStreamBitrate(target.bitrate)",
                      "continue",
                      "share.refitting = true",
                      "await self.restartScopedCapture(for: share"]),
      "coordinator: the watch keeps a same-picture bitrate live, and restarts the capture for a new rate or size")
check(watch?.contains("stopScopedShare(") == false,
      "coordinator: the watch's quality branch restarts the share's capture without stopping the share")

let restart = body(of: coordinator, from: "private func restartScopedCapture(for share: ScopedWindowShare",
                   to: "private func handleScoped(")
check(restart?.contains("publication.activateCapture(") == true && restart?.contains("startPipeline(") == true,
      "coordinator: a restart activates its capture again on the same grant, so the connection is kept")

let awayOnly = body(of: coordinator, from: "private func applyAwayBitrateOnly(", to: "\n    }\n")
check(ordered(awayOnly, ["encoder.updateBitrate(target.bitrate)", "publishStreamBitrate(target.bitrate)"])
        && awayOnly?.contains("restartScopedCapture") == false,
      "coordinator: the away ladder's bitrate-only step is live too, and published")

let settingsState = body(of: coordinator, from: "private func settingsState(", to: "private func micStatesChanged(")
check(settingsState?.contains("let link = linkReports[id].flatMap { $0.bitrate == t.effective(away: awayWanted).bitrate ? $0 : nil }") == true,
      "coordinator: a link report pinned to another domain's bitrate is retired from the state")
check(settingsState?.contains("sessionPaired: sessionPaired(id)") == true,
      "coordinator: paired is read now for the state, never pinned to the session's first answer")
check(settingsState?.contains("thisConnectionAway: thisAway, awayRunning: awayWanted") == true,
      "coordinator: the away pair the viewer sees follows its domain")

print(failures == 0 ? "scoped-quality: all passed" : "scoped-quality: \(failures) FAILED")
exit(failures == 0 ? 0 : 1)
