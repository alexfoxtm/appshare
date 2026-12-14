import Foundation

// Offline probe for the iOS Quality live lane (no device, no socket, no shell,
// no user data). The real MirrorSession runs against a fake transport, exactly
// like the Kotlin MirrorQualitySettingsTest rig:
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorHostSettings.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorQualityLane.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorTransport.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorControlConsent.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorPicturePolicy.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorGeometry.swift \
//     apps/mobile/modules/appshare-mirror/ios/HomeTerminalWire.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorLiveTransport.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorSession.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorInputMode.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorFocusPolicy.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorFocusKeyboard.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorReconnectPolicy.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorModuleLifecycle.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorQualitySettingsProbe.swift \
//     -o /tmp/MirrorQualitySettingsProbe && /tmp/MirrorQualitySettingsProbe
//
// The vectors mirror the Kotlin ones: fps-only and scale-only kind 17 bodies,
// Auto without a pin writing nothing, the readback that pins, a refusal, a
// value the Mac does not advertise, a host update retiring the pin, choices
// parsing and an old reply that settles nothing. The writer gate is proved by
// holding the Auto write inside the link, moving the Mac's state, and letting
// it reach its commit check.

// The two types MirrorSession reaches that the real build supplies from
// ExpoModulesCore/UIKit (the view) and AppShareNetwork (the Home route gate).
// The probe never draws, focuses input or holds a route, so they are inert.
final class AppShareMirrorView {
  enum ShareTarget: String { case screen, window }
  func inputModeChanged() {}
  func clearControlInput() {}
  func setControlKeyboard(_ visible: Bool) -> Bool { false }
  func tapHIDKey(_ hidUsage: UInt32) -> Bool { false }
}

final class HomeRouteGate: @unchecked Sendable {
  struct Token: Equatable { let kind: Int; let id: String }
  static let shared = HomeRouteGate()
  private init() {}
  func acquireMirror() -> Token? { nil }
  func release(_ token: Token) {}
}

@main
private struct MirrorQualitySettingsProbe {
  @MainActor
  static func main() async {
    await frameRateChangeSendsOnlyMaxFPS()
    await resolutionChangeSendsOnlyCaptureScale()
    await autoWithoutAPinWritesNothing()
    await theAnswerPinsAndAutoRestoresTheValueBeforeIt()
    await aRefusalKeepsThePreviousWorkingValue()
    await aValueTheMacDoesNotOfferIsRefusedBeforeAnyWrite()
    await aHostUpdateThatMovesTheFrameRateRetiresThePin()
    await choicesComeFromTheMacOrThisBuild()
    await anOldReplySettlesNothing()
    await theWriterGateRechecksThePinValueAndDomain()
    parseRejectsMalformedSettingsWhole()
    print(
      "PASS mirror quality settings: kind 17 one field, readback pin, refusal, "
        + "unadvertised refused, host update retires, choices, old reply, writer gate"
    )
  }

  // MARK: - One field per change

  @MainActor
  private static func frameRateChangeSendsOnlyMaxFPS() async {
    let rig = Rig()
    let link = try! await rig.connect()
    link.settings(settings(15_000_000))

    let changing = Task { @MainActor in
      try await rig.session.changeQualityField(.maxFPS, 120)
    }
    await waitUntil { link.sent.count == 1 }
    let payload = json(link.sent.last!.payload!)
    expect(Set(payload.keys) == ["token", "maxFPS"], "kind 17 names only maxFPS")
    expect(payload["maxFPS"] as? Int == 120)
    expect(rig.session.qualityPendingMaxFPS == 120)
    expect(rig.session.qualityPendingBitrate == nil)
    expect(rig.session.qualityPendingCaptureScale == nil)
    // Only the frame rate: no share, display, resolution or bitrate request rides along.
    expect(link.writes == [.changeSettings], "one kind 17 write")

    link.settings(settings(15_000_000, answering: payload["token"] as? Int, maxFPS: 120))
    let answer = try! await changing.value
    expect(answer.applied)
    expect(answer.field == .maxFPS)
    expect(answer.requested == 120)
    // The answer is the shown state: the Mac's 120, pinned by this device.
    expect(rig.session.hostSettings?.maxFPS == 120)
    expect(rig.session.qualityPinnedMaxFPS == 120)
    expect(rig.session.qualityPendingMaxFPS == nil)
    // The bitrate did not ride along.
    expect(rig.session.hostSettings?.bitrate == 15_000_000)
    await rig.session.disconnect()
  }

  @MainActor
  private static func resolutionChangeSendsOnlyCaptureScale() async {
    let rig = Rig()
    let link = try! await rig.connect()
    link.settings(settings(15_000_000))

    let changing = Task { @MainActor in
      try await rig.session.changeQualityField(.captureScale, 1.0)
    }
    await waitUntil { link.sent.count == 1 }
    let payload = json(link.sent.last!.payload!)
    expect(Set(payload.keys) == ["token", "captureScale"], "kind 17 names only captureScale")
    expect(payload["captureScale"] as? Double == 1.0)
    expect(rig.session.qualityPendingCaptureScale == 1.0)
    expect(link.writes == [.changeSettings], "one kind 17 write")

    link.settings(settings(15_000_000, answering: payload["token"] as? Int, captureScale: 1.0))
    let answer = try! await changing.value
    expect(answer.applied)
    expect(rig.session.hostSettings?.captureScale == 1.0)
    expect(rig.session.qualityPinnedCaptureScale == 1.0)
    expect(rig.session.hostSettings?.maxFPS == 60)
    await rig.session.disconnect()
  }

  // MARK: - Auto without a pin

  @MainActor
  private static func autoWithoutAPinWritesNothing() async {
    let rig = Rig()
    let link = try! await rig.connect()
    link.settings(settings(15_000_000))

    let automatic = try! await rig.session.changeQualityField(.maxFPS, nil)
    expect(automatic.applied)
    expect(automatic.requested == nil)
    expect(link.attempts.isEmpty, "Auto without a pin sends nothing")
    expect(rig.session.qualityPinnedMaxFPS == nil)
    expect(rig.session.hostSettings?.maxFPS == 60)
    await rig.session.disconnect()
  }

  // MARK: - Readback

  @MainActor
  private static func theAnswerPinsAndAutoRestoresTheValueBeforeIt() async {
    let rig = Rig()
    let link = try! await rig.connect()
    link.settings(settings(8_000_000))
    let pinning = Task { @MainActor in
      try await rig.session.changeQualityField(.bitrate, 25_000_000)
    }
    await waitUntil { link.sent.count == 1 }
    link.settings(settings(25_000_000, answering: token(link)))
    _ = try! await pinning.value
    expect(rig.session.qualityPinnedBitrate == 25_000_000)

    let automatic = Task { @MainActor in
      try await rig.session.changeQualityField(.bitrate, nil)
    }
    await waitUntil { link.sent.count == 2 }
    let restore = json(link.sent.last!.payload!)
    expect(restore["bitrate"] as? Int == 8_000_000, "Auto restores the value before the change")
    expect(rig.session.qualityPendingBitrate == 8_000_000)
    // The pin stands until the Mac answers the restore itself.
    expect(rig.session.qualityPinnedBitrate == 25_000_000)

    link.settings(settings(8_000_000, answering: restore["token"] as? Int))
    let answer = try! await automatic.value
    expect(answer.applied)
    expect(answer.settings.bitrate == 8_000_000)
    expect(rig.session.qualityPinnedBitrate == nil)
    expect(rig.session.qualityPendingBitrate == nil)
    await rig.session.disconnect()
  }

  // MARK: - Refusal

  @MainActor
  private static func aRefusalKeepsThePreviousWorkingValue() async {
    let rig = Rig()
    let link = try! await rig.connect()
    link.settings(settings(8_000_000))
    let pinning = Task { @MainActor in
      try await rig.session.changeQualityField(.bitrate, 25_000_000)
    }
    await waitUntil { link.sent.count == 1 }
    link.settings(settings(25_000_000, answering: token(link)))
    _ = try! await pinning.value
    expect(rig.session.qualityPinnedBitrate == 25_000_000)

    // The Mac keeps 25 and answers in the field that was asked: the pin that
    // still names what runs survives the refusal.
    let changing = Task { @MainActor in
      try await rig.session.changeQualityField(.bitrate, 40_000_000)
    }
    await waitUntil { link.sent.count == 2 }
    link.settings(settings(25_000_000, answering: token(link)))
    let answer = try! await changing.value
    expect(!answer.applied)
    expect(answer.settings.bitrate == 25_000_000)
    expect(rig.session.hostSettings?.bitrate == 25_000_000)
    expect(rig.session.qualityPinnedBitrate == 25_000_000)

    // The kept value is still the one Auto can undo.
    let automatic = Task { @MainActor in
      try await rig.session.changeQualityField(.bitrate, nil)
    }
    await waitUntil { link.sent.count == 3 }
    expect(json(link.sent.last!.payload!)["bitrate"] as? Int == 8_000_000)
    link.settings(settings(8_000_000, answering: token(link)))
    _ = try! await automatic.value
    expect(rig.session.qualityPinnedBitrate == nil)
    await rig.session.disconnect()
  }

  // MARK: - Choices are the gate, not just the UI's

  @MainActor
  private static func aValueTheMacDoesNotOfferIsRefusedBeforeAnyWrite() async {
    let rig = Rig()
    let link = try! await rig.connect()
    // SettingsChoices.maxFPS is 60 and 120: 30 is not offered.
    link.settings(settings(15_000_000))
    do {
      _ = try await rig.session.changeQualityField(.maxFPS, 30)
      expect(false, "30 must be refused")
    } catch let failure as MirrorModuleError {
      expect(failure.code == "notOffered")
    } catch {
      expect(false, "unexpected error: \(error)")
    }
    expect(link.attempts.isEmpty, "a refused value never reaches the link")

    // A Mac that advertises 30 widens what this client takes.
    link.settings(settings(15_000_000, choices: #"{"maxFPS":[30,60,120]}"#))
    let changing = Task { @MainActor in
      try await rig.session.changeQualityField(.maxFPS, 30)
    }
    await waitUntil { link.sent.count == 1 }
    expect(json(link.sent.last!.payload!)["maxFPS"] as? Int == 30)
    link.settings(settings(15_000_000, answering: token(link), maxFPS: 30))
    expect(try! await changing.value.applied)
    await rig.session.disconnect()
  }

  // MARK: - A host update retires the pin

  @MainActor
  private static func aHostUpdateThatMovesTheFrameRateRetiresThePin() async {
    let rig = Rig()
    let link = try! await rig.connect()
    link.settings(settings(15_000_000))
    let pinning = Task { @MainActor in
      try await rig.session.changeQualityField(.maxFPS, 120)
    }
    await waitUntil { link.sent.count == 1 }
    link.settings(settings(15_000_000, answering: token(link), maxFPS: 120))
    _ = try! await pinning.value
    expect(rig.session.qualityPinnedMaxFPS == 120)

    // The Mac's user moves it: the pin no longer names what runs.
    link.settings(settings(15_000_000, maxFPS: 60))
    expect(rig.session.qualityPinnedMaxFPS == nil)
    let writes = link.attempts.count
    let automatic = try! await rig.session.changeQualityField(.maxFPS, nil)
    expect(automatic.applied)
    expect(link.attempts.count == writes, "Auto after a retirement writes nothing")
    await rig.session.disconnect()
  }

  // MARK: - Choices parsing

  @MainActor
  private static func choicesComeFromTheMacOrThisBuild() async {
    let rig = Rig()
    let link = try! await rig.connect()
    link.settings(settings(15_000_000))
    guard let plain = rig.session.hostSettings else { expect(false, "settings parsed"); return }
    // No choices on the wire: this build's copy of the Mac's menu choices.
    expect(plain.maxFPSChoices() == mirrorMaxFPSChoices)
    expect(plain.captureScaleChoices() == mirrorCaptureScaleChoices)
    expect(plain.bitrateChoices() == mirrorQualityPresets)

    link.settings(
      settings(
        15_000_000, choices: #"{"maxFPS":[30,60,120],"captureScale":[2,1.5,1],"bitrate":[1000000]}"#))
    guard let advertised = rig.session.hostSettings else { expect(false, "choices parsed"); return }
    expect(advertised.maxFPSChoices() == [30, 60, 120])
    expect(advertised.captureScaleChoices() == [2.0, 1.5, 1.0])
    expect(advertised.bitrateChoices() == [1_000_000])

    // Advisory choices never cost the settings: a malformed one is ignored.
    link.settings(settings(15_000_000, choices: #"{"maxFPS":"all"}"#))
    expect(rig.session.hostSettings?.bitrate == 15_000_000)
    expect(rig.session.hostSettings?.choices == nil)
    await rig.session.disconnect()
  }

  // MARK: - Old replies

  @MainActor
  private static func anOldReplySettlesNothing() async {
    // An older host sends no choices, away or stream: still the whole state.
    let oldHost = parseMirrorHostSettings(
      Data(#"{"settings":{"maxFPS":60,"bitrate":15000000,"captureScale":2}}"#.utf8))
    expect(oldHost?.bitrate == 15_000_000)
    expect(oldHost?.choices == nil)
    expect(oldHost?.maxFPSChoices() == [60, 120], "an old host offers this build's choices")

    let rig = Rig()
    let link = try! await rig.connect()
    link.settings(settings(15_000_000))
    let changing = Task { @MainActor in
      try await rig.session.changeQualityField(.maxFPS, 120)
    }
    await waitUntil { link.sent.count == 1 }
    let asked = token(link)

    // An answer carrying another token, or no token at all, is a plain update:
    // it moves the Mac's value but settles nothing.
    link.settings(settings(15_000_000, answering: asked + 1, maxFPS: 90))
    link.settings(settings(15_000_000, maxFPS: 90))
    expect(rig.session.qualityPendingMaxFPS == 120, "the change still waits")
    expect(rig.session.hostSettings?.maxFPS == 90)

    // Only the waiting change's own answer resolves it, and an older Mac that
    // ignored the field answers with the value it kept: applied is false.
    link.settings(settings(15_000_000, answering: asked, maxFPS: 90))
    let answer = try! await changing.value
    expect(!answer.applied, "an old Mac's reply is a refusal, not a crash")
    expect(answer.settings.maxFPS == 90)
    expect(rig.session.qualityPinnedMaxFPS == nil)
    await rig.session.disconnect()
  }

  // MARK: - The writer gate

  @MainActor
  private static func theWriterGateRechecksThePinValueAndDomain() async {
    // A same-value update keeps the pin's ownership: the queued restore still
    // commits and waits for its own answer.
    do {
      let rig = Rig()
      let link = try! await rig.connect()
      link.settings(settings(8_000_000))
      let pinning = Task { @MainActor in
        try await rig.session.changeQualityField(.bitrate, 25_000_000)
      }
      await waitUntil { link.sent.count == 1 }
      link.settings(settings(25_000_000, answering: token(link)))
      _ = try! await pinning.value

      let hold = Gate()
      link.writeHold = hold
      let automatic = Task { @MainActor in
        try await rig.session.changeQualityField(.bitrate, nil)
      }
      await hold.waitUntilReached()
      // A plain update that moves neither the value nor the domain.
      link.settings(settings(25_000_000))
      hold.open()
      await waitUntil { link.sent.count == 2 }
      expect(rig.session.qualityPendingBitrate == 8_000_000, "the restore is still queued")
      let restore = json(link.sent.last!.payload!)
      expect(restore["bitrate"] as? Int == 8_000_000)
      link.settings(settings(8_000_000, answering: restore["token"] as? Int))
      expect(try! await automatic.value.applied)
      expect(rig.session.qualityPinnedBitrate == nil)
      await rig.session.disconnect()
    }

    // The Mac's user moves the value while the restore waits inside the
    // writer: the pin retires, the commit check cancels, nothing is written.
    do {
      let rig = Rig()
      let link = try! await rig.connect()
      link.settings(settings(8_000_000))
      let pinning = Task { @MainActor in
        try await rig.session.changeQualityField(.bitrate, 25_000_000)
      }
      await waitUntil { link.sent.count == 1 }
      link.settings(settings(25_000_000, answering: token(link)))
      _ = try! await pinning.value

      let hold = Gate()
      link.writeHold = hold
      let automatic = Task { @MainActor in
        try await rig.session.changeQualityField(.bitrate, nil)
      }
      await hold.waitUntilReached()
      link.settings(settings(40_000_000))
      hold.open()
      do {
        _ = try await automatic.value
        expect(false, "the stale restore must be cancelled")
      } catch let failure as MirrorModuleError {
        expect(failure.code == "cancelled")
      } catch {
        expect(false, "unexpected error: \(error)")
      }
      expect(rig.session.qualityPendingBitrate == nil)
      expect(rig.session.qualityPinnedBitrate == nil)
      expect(rig.session.hostSettings?.bitrate == 40_000_000)
      expect(link.writes == [.changeSettings], "only the pin's own change reached the wire")
      await rig.session.disconnect()
    }

    // Same value, but the connection now sets the away quality: also stale.
    do {
      let rig = Rig()
      let link = try! await rig.connect()
      link.settings(settings(8_000_000))
      let pinning = Task { @MainActor in
        try await rig.session.changeQualityField(.bitrate, 25_000_000)
      }
      await waitUntil { link.sent.count == 1 }
      link.settings(settings(25_000_000, answering: token(link)))
      _ = try! await pinning.value

      let hold = Gate()
      link.writeHold = hold
      let automatic = Task { @MainActor in
        try await rig.session.changeQualityField(.bitrate, nil)
      }
      await hold.waitUntilReached()
      link.settings(settings(25_000_000, away: true))
      hold.open()
      do {
        _ = try await automatic.value
        expect(false, "a domain change must cancel the restore")
      } catch let failure as MirrorModuleError {
        expect(failure.code == "cancelled")
      } catch {
        expect(false, "unexpected error: \(error)")
      }
      expect(rig.session.qualityPendingBitrate == nil)
      expect(rig.session.qualityPinnedBitrate == nil)
      expect(rig.session.hostSettings?.away?.thisConnectionAway == true)
      expect(link.writes == [.changeSettings])
      await rig.session.disconnect()
    }
  }

  // MARK: - Strict parser

  private static func parseRejectsMalformedSettingsWhole() {
    for invalid in [
      #"{"settings":{"maxFPS":60,"bitrate":"15000000","captureScale":2}}"#,
      #"{"settings":{"maxFPS":60,"bitrate":15000000.5,"captureScale":2}}"#,
      #"{"settings":{"maxFPS":60,"captureScale":2}}"#,
      #"{"settings":{"maxFPS":60,"bitrate":15000000,"captureScale":0}}"#,
      #"{"settings":{"maxFPS":60,"bitrate":15000000,"captureScale":2},"answering":"7"}"#,
      #"{"settings":{"maxFPS":true,"bitrate":15000000,"captureScale":2}}"#,
      "not json",
    ] {
      expect(parseMirrorHostSettings(Data(invalid.utf8)) == nil, "rejected: \(invalid)")
    }
    let ok = parseMirrorHostSettings(
      Data(
        #"{"settings":{"maxFPS":60,"bitrate":15000000,"captureScale":2},"answering":7}"#.utf8))
    expect(ok?.bitrate == 15_000_000)
    expect(ok?.answering == 7)
  }

  // MARK: - Helpers

  private static func expect(
    _ condition: Bool, _ message: @autoclosure () -> String = "", line: Int = #line
  ) {
    precondition(condition, "line \(line): \(message())")
  }

  private static func json(_ payload: Data) -> [String: Any] {
    guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
      preconditionFailure("not a JSON object: \(String(decoding: payload, as: UTF8.self))")
    }
    return object
  }

  @MainActor
  private static func token(_ link: FakeLink) -> Int {
    json(link.sent.last!.payload!)["token"] as! Int
  }

  /// Lets queued main-actor work run until `condition` holds. No sleeps.
  @MainActor
  private static func waitUntil(_ condition: @MainActor () -> Bool) async {
    for _ in 0..<100_000 {
      if condition() { return }
      await Task.yield()
    }
    preconditionFailure("condition never became true")
  }

  private static func settings(
    _ bitrate: Int, answering: Int? = nil, captureScale: Double = 2.0, maxFPS: Int = 60,
    away: Bool? = nil, choices: String? = nil
  ) -> String {
    let awayJSON = away.map {
      ",\"away\":{\"homeBitrate\":15000000,\"awayBitrate\":4000000,"
        + "\"thisConnectionAway\":\($0),\"awayRunning\":false}"
    } ?? ""
    let choicesJSON = choices.map { ",\"choices\":\($0)" } ?? ""
    let answeringJSON = answering.map { ",\"answering\":\($0)" } ?? ""
    return """
      {"settings":{"maxFPS":\(maxFPS),"bitrate":\(bitrate),"captureScale":\(captureScale),
        "prioritizeSpeed":false,"virtualDisplay":false},
       "persistent":true,"virtualDisplayAvailable":true,"softwareEncoder":false,
       "stream":{"width":1512,"height":982,"fps":\(maxFPS),"mbps":\(bitrate / 1_000_000),"onVirtualDisplay":false}
       \(awayJSON)\(choicesJSON)\(answeringJSON)}
      """
  }
}

// MARK: - Fixtures

@MainActor
private final class Rig {
  let session = MirrorSession()
  private let fake = FakeTransport()
  private var link: FakeLink?

  init() {
    session.transport = fake
  }

  func connect() async throws -> FakeLink {
    _ = try await session.connect(macId: "fixture", macName: "fixture")
    return fake.link!
  }
}

@MainActor
private final class FakeTransport: MirrorTransport {
  var link: FakeLink?

  func open(
    macId: String, selection: MirrorHomeSelection?, owner: Int,
    onMessage: @escaping @MainActor (MirrorInbound) -> Void,
    onClose: @escaping @MainActor (MirrorGoodbye) -> Void
  ) async throws -> any MirrorLink {
    let link = FakeLink(owner: owner, onMessage: onMessage)
    self.link = link
    return link
  }
}

@MainActor
private final class FakeLink: MirrorLink {
  let owner: Int
  let onMessage: @MainActor (MirrorInbound) -> Void
  var attempts: [MirrorWireKind] = []
  var writes: [MirrorWireKind] = []
  var sent: [(kind: MirrorWireKind, payload: Data?)] = []
  /// Pauses a write after it is attempted and before its commit check.
  var writeHold: Gate?

  init(owner: Int, onMessage: @escaping @MainActor (MirrorInbound) -> Void) {
    self.owner = owner
    self.onMessage = onMessage
  }

  func send(kind: MirrorWireKind, payload: Data?, commit: @escaping MirrorWriteCommit)
    async throws
  {
    attempts.append(kind)
    if let writeHold { await writeHold.wait() }
    var delivered = false
    let accepted = commit { delivered = true }
    if accepted && delivered {
      writes.append(kind)
      sent.append((kind, payload))
    }
  }

  func close() async {}

  func settings(_ json: String) {
    onMessage(MirrorInbound(owner: owner, kind: .hostSettings, payload: Data(json.utf8)))
  }
}

/// One suspension point a probe can open exactly when it wants.
@MainActor
private final class Gate {
  private var openWaiters: [CheckedContinuation<Void, Never>] = []
  private var reachedWaiters: [CheckedContinuation<Void, Never>] = []
  private var opened = false
  private var reached = false

  func wait() async {
    reached = true
    for waiter in reachedWaiters { waiter.resume() }
    reachedWaiters.removeAll()
    guard !opened else { return }
    await withCheckedContinuation { openWaiters.append($0) }
  }

  func waitUntilReached() async {
    guard !reached else { return }
    await withCheckedContinuation { reachedWaiters.append($0) }
  }

  func open() {
    opened = true
    for waiter in openWaiters { waiter.resume() }
    openWaiters.removeAll()
  }
}
