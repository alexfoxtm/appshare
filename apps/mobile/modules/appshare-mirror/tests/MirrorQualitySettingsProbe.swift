import Foundation

// Quality settings over the real session: the Mac's kind 16 state, one
// kind 17 change on the existing link, and its readback. The decode and
// encode vectors are Android's (MirrorQualitySettingsTest.kt) so both
// platforms parse and send the same messages. No connection is real and no
// share is started.
//
// swiftc sources: see tests/run-probes.sh's session closure plus
// MirrorHostSettings.swift; on macOS the session needs the lane stubs for
// AppShareMirrorView and HomeRouteGate.

@MainActor
private final class Signal {
  private var ready = false
  private var waiter: CheckedContinuation<Void, Never>?

  func wait() async {
    if !ready { await withCheckedContinuation { waiter = $0 } }
  }

  func fire() {
    ready = true
    waiter?.resume()
    waiter = nil
  }

  func reset() { ready = false }
}

/// One boolean the probe reads after an awaited turn, like Android's
/// `assertFalse(changing.isCompleted)`.
private final class Flag {
  var value = false
}

@MainActor
private final class FakeLink: MirrorLink {
  let owner: Int
  let receive: (MirrorInbound) -> Void
  var attempts: [MirrorWireKind] = []
  var writes: [(MirrorWireKind, Data?)] = []
  var attempted = Signal()
  /// Pauses a write after it is attempted and before its commit authorization.
  var holdWrite: Signal?

  init(owner: Int, receive: @escaping (MirrorInbound) -> Void) {
    self.owner = owner
    self.receive = receive
  }

  func send(
    kind: MirrorWireKind, payload: Data?, commit: @escaping MirrorWriteCommit
  ) async throws {
    attempts.append(kind)
    attempted.fire()
    await holdWrite?.wait()
    guard
      commit({
        self.writes.append((kind, payload))
      })
    else { throw MirrorLiveTransportError.unauthorized }
  }

  func close() async {}

  func message(_ kind: MirrorWireKind, _ json: String) {
    receive(MirrorInbound(owner: owner, kind: kind, payload: Data(json.utf8)))
  }

  func settings(_ json: String) { message(.hostSettings, json) }

  /// The token of the last written kind 17 change.
  func token() -> Int {
    guard let data = writes.last?.1,
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let token = object["token"] as? Int
    else { preconditionFailure("no kind 17 token written") }
    return token
  }
}

@MainActor
private final class FakeTransport: MirrorTransport {
  var links: [FakeLink] = []

  func open(
    macId: String, selection: MirrorHomeSelection?, owner: Int,
    onMessage: @escaping @MainActor (MirrorInbound) -> Void,
    onClose: @escaping @MainActor (MirrorGoodbye) -> Void
  ) async throws -> any MirrorLink {
    let link = FakeLink(owner: owner, receive: onMessage)
    links.append(link)
    return link
  }
}

@main
@MainActor
struct MirrorQualitySettingsProbe {
  static var assertions = 0

  static func check(_ condition: Bool, _ label: String) {
    assertions += 1
    precondition(condition, label)
  }

  private static func connected() async throws -> (MirrorSession, FakeTransport, FakeLink) {
    let transport = FakeTransport()
    let session = MirrorSession()
    session.transport = transport
    _ = try await session.connect(macId: "A", macName: "A")
    return (session, transport, transport.links[0])
  }

  private static func object(_ data: Data) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
  }

  // Android's settings() fixture, byte for byte in the fields the parser reads.
  private static func settings(
    _ bitrate: Int, answering: Int? = nil, captureScale: Double = 2.0, maxFPS: Int = 60,
    away: Bool? = nil, choices: String? = nil
  ) -> String {
    let awayJson =
      away.map {
        ",\"away\":{\"homeBitrate\":15000000,\"awayBitrate\":4000000,"
          + "\"thisConnectionAway\":\($0),\"awayRunning\":false}"
      } ?? ""
    let choicesJson = choices.map { ",\"choices\":\($0)" } ?? ""
    let answeringJson = answering.map { ",\"answering\":\($0)" } ?? ""
    return """
      {"settings":{"maxFPS":\(maxFPS),"bitrate":\(bitrate),"captureScale":\(captureScale),
        "prioritizeSpeed":false,"virtualDisplay":false},
       "persistent":true,"virtualDisplayAvailable":true,"softwareEncoder":false,
       "stream":{"width":1512,"height":982,"fps":\(maxFPS),"mbps":\(bitrate / 1_000_000),"onVirtualDisplay":false}
       \(awayJson)
       \(choicesJson)
       \(answeringJson)}
      """
  }

  // MARK: - Decode

  private static func decodeVectors() {
    let ok = parseMirrorHostSettings(Data(settings(15_000_000).utf8))
    check(ok?.bitrate == 15_000_000, "decode bitrate")
    check(ok?.maxFPS == 60, "decode maxFPS")
    check(ok?.captureScale == 2.0, "decode captureScale")
    check(ok?.stream?.width == 1512 && ok?.stream?.height == 982, "decode stream size")
    check(ok?.stream?.fps == 60 && ok?.stream?.mbps == 15, "decode stream rate")
    check(ok?.away == nil && ok?.answering == nil && ok?.choices == nil, "decode absent parts")
    // No choices on the wire: this build's copy of the Mac's menu choices.
    check(ok?.maxFPSChoices() == mirrorMaxFPSChoices, "decode default maxFPS choices")
    check(ok?.captureScaleChoices() == mirrorCaptureScaleChoices, "decode default scale choices")
    check(ok?.bitrateChoices() == mirrorQualityPresets, "decode default presets")

    let away = parseMirrorHostSettings(Data(settings(4_000_000, away: true).utf8))
    check(away?.away?.homeBitrate == 15_000_000, "decode away home")
    check(away?.away?.awayBitrate == 4_000_000, "decode away away")
    check(away?.away?.thisConnectionAway == true, "decode away domain")
    check(away?.away?.awayRunning == false, "decode away running")

    let withChoices = parseMirrorHostSettings(
      Data(settings(15_000_000, choices: #"{"maxFPS":[30,60,120],"captureScale":[2,1.5,1]}"#).utf8))
    check(withChoices?.maxFPSChoices() == [30, 60, 120], "decode host maxFPS choices")
    check(withChoices?.captureScaleChoices() == [2.0, 1.5, 1.0], "decode host scale choices")

    // Choices are advisory: a malformed list never costs the settings.
    let badChoices = parseMirrorHostSettings(
      Data(settings(15_000_000, choices: #"{"maxFPS":"all"}"#).utf8))
    check(badChoices?.bitrate == 15_000_000, "decode settings survive bad choices")
    check(badChoices?.choices == nil, "decode bad choices dropped")
    let outOfRangeChoices = parseMirrorHostSettings(
      Data(settings(15_000_000, choices: #"{"maxFPS":[0,60]}"#).utf8))
    check(outOfRangeChoices?.choices == nil, "decode out-of-range choices dropped")
    let repeatedChoices = parseMirrorHostSettings(
      Data(settings(15_000_000, choices: #"{"bitrate":[8000000,8000000,15000000]}"#).utf8))
    check(repeatedChoices?.bitrateChoices() == [8_000_000, 15_000_000], "decode choices distinct")

    // Android's malformed vectors, whole message rejected.
    for json in [
      #"{"settings":{"maxFPS":60,"bitrate":"15000000","captureScale":2}}"#,
      #"{"settings":{"maxFPS":60,"bitrate":15000000.5,"captureScale":2}}"#,
      #"{"settings":{"maxFPS":60,"captureScale":2}}"#,
      #"{"settings":{"maxFPS":60,"bitrate":15000000,"captureScale":0}}"#,
      #"{"settings":{"maxFPS":60,"bitrate":15000000,"captureScale":2},"answering":"7"}"#,
      "not json",
      // The same rules for the optional parts: a field read with the wrong
      // type or outside its range rejects the message.
      #"{"settings":{"maxFPS":0,"bitrate":15000000,"captureScale":2}}"#,
      #"{"settings":{"maxFPS":60,"bitrate":0,"captureScale":2}}"#,
      #"{"settings":{"maxFPS":60,"bitrate":15000000,"captureScale":2},"stream":{"width":-1,"height":982,"fps":60,"mbps":15}}"#,
      #"{"settings":{"maxFPS":60,"bitrate":15000000,"captureScale":2},"away":{"homeBitrate":0,"awayBitrate":4000000,"thisConnectionAway":false,"awayRunning":false}}"#,
      #"{"settings":{"maxFPS":60,"bitrate":15000000,"captureScale":2},"stream":"none"}"#,
      "[]",
    ] {
      check(parseMirrorHostSettings(Data(json.utf8)) == nil, "decode rejects: \(json)")
    }

    // Explicit null is absence, not a malformed value; unknown fields are
    // ignored; a fractional scale above zero is legal.
    let nullable = parseMirrorHostSettings(
      Data(
        #"{"settings":{"maxFPS":60,"bitrate":15000000,"captureScale":1.5},"stream":null,"away":null,"answering":null,"choices":null,"future":true}"#
          .utf8))
    check(nullable?.bitrate == 15_000_000, "decode explicit nulls and unknown fields")
    check(nullable?.stream == nil && nullable?.away == nil && nullable?.answering == nil,
      "decode nulls are absent")
    check(nullable?.captureScale == 1.5, "decode fractional scale")
  }

  // MARK: - Encode

  private static func encodeVectors() {
    let maxFPS = mirrorSettingsChange(token: 7, change: MirrorSettingsChange(maxFPS: 120))
    let maxFPSObject = maxFPS.map(object) ?? [:]
    check(maxFPSObject.keys.sorted() == ["maxFPS", "token"], "encode maxFPS keys")
    check(maxFPSObject["token"] as? Int == 7, "encode token")
    check(maxFPSObject["maxFPS"] as? Int == 120, "encode maxFPS")

    let bitrate = mirrorSettingsChange(token: 8, change: MirrorSettingsChange(bitrate: 25_000_000))
    let bitrateObject = bitrate.map(object) ?? [:]
    check(bitrateObject.keys.sorted() == ["bitrate", "token"], "encode bitrate keys")
    check(bitrateObject["bitrate"] as? Int == 25_000_000, "encode bitrate")

    let scale = mirrorSettingsChange(token: 9, change: MirrorSettingsChange(captureScale: 1.5))
    let scaleObject = scale.map(object) ?? [:]
    check(scaleObject.keys.sorted() == ["captureScale", "token"], "encode scale keys")
    check(scaleObject["captureScale"] as? Double == 1.5, "encode scale")

    check(mirrorSettingsChange(token: 0, change: MirrorSettingsChange(bitrate: 1)) == nil,
      "encode refuses token 0")
    check(mirrorSettingsChange(token: 1, change: MirrorSettingsChange()) == nil,
      "encode refuses an empty change")
  }

  // MARK: - Session flows

  private static func pickIsSentOnTheExistingLinkAndConfirmedByTheAnswer() async throws {
    let (session, _, link) = try await connected()
    var seen: [MirrorHostSettings] = []
    session.onHostSettings = { seen.append($0) }
    link.settings(settings(15_000_000))
    check(session.hostSettings?.bitrate == 15_000_000, "pick host state")
    check(session.hostSettings?.captureScale == 2.0, "pick host scale")
    check(session.qualityPinnedBitrate == nil, "pick starts unpinned")
    check(seen.count == 1, "pick publishes the host state")

    link.attempted.reset()
    let settled = Flag()
    let changing = Task { () -> MirrorSession.MirrorQualityAnswer in
      let answer = try await session.changeQuality(25_000_000)
      settled.value = true
      return answer
    }
    await link.attempted.wait()
    let change = link.writes.last
    check(change?.0 == .changeSettings, "pick writes kind 17")
    let payload = change?.1.map(object) ?? [:]
    check(payload["bitrate"] as? Int == 25_000_000, "pick payload bitrate")
    check(Set(payload.keys) == ["token", "bitrate"], "pick payload names only bitrate")
    check(session.qualityPendingBitrate == 25_000_000, "pick publishes pending")
    check(!settled.value, "pick waits for the answer")
    // Only the bitrate: no share, display or resolution request rides along.
    check(link.writes.map { $0.0 } == [.changeSettings], "pick writes only kind 17")
    check(session.hostSettings?.captureScale == 2.0, "pick leaves the scale")

    link.settings(settings(25_000_000, answering: link.token()))
    let answer = try await changing.value
    check(answer.applied, "pick answer applied")
    check(answer.settings.bitrate == 25_000_000, "pick answer carries the state")
    check(session.qualityPinnedBitrate == 25_000_000, "pick pins the confirmed value")
    check(session.qualityPendingBitrate == nil, "pick clears pending")
    check(session.hostSettings?.captureScale == 2.0, "pick answer leaves the scale")
    await session.disconnect()
  }

  private static func anAnswerWithAnotherTokenDoesNotSettleTheWaitingChange() async throws {
    let (session, _, link) = try await connected()
    link.settings(settings(15_000_000))
    let settled = Flag()
    let changing = Task { () -> MirrorSession.MirrorQualityAnswer in
      let answer = try await session.changeQuality(25_000_000)
      settled.value = true
      return answer
    }
    await link.attempted.wait()
    let token = link.token()

    // A kind 16 carrying another token is a plain update (or an older
    // change's answer): it moves the Mac's value but settles nothing.
    link.settings(settings(40_000_000, answering: token + 1))
    await Task.yield()
    check(!settled.value, "stale answer settles nothing")
    check(session.qualityPendingBitrate == 25_000_000, "stale answer keeps pending")
    check(session.hostSettings?.bitrate == 40_000_000, "stale answer still updates the host state")

    // Only the waiting change's own answer resolves it.
    link.settings(settings(25_000_000, answering: token))
    let answer = try await changing.value
    check(answer.applied, "own answer applied")
    check(session.qualityPinnedBitrate == 25_000_000, "own answer pins")
    check(session.qualityPendingBitrate == nil, "own answer clears pending")
    await session.disconnect()
  }

  private static func refusedPresetKeepsThePreviousWorkingValue() async throws {
    let (session, _, link) = try await connected()
    link.settings(settings(15_000_000))
    let changing = Task { try await session.changeQuality(150_000_000) }
    await link.attempted.wait()
    let token = link.token()
    // An older Mac refuses the newer preset and answers with the value it kept.
    link.settings(settings(15_000_000, answering: token))
    let answer = try await changing.value
    check(!answer.applied, "refusal not applied")
    check(answer.settings.bitrate == 15_000_000, "refusal carries the kept value")
    check(session.hostSettings?.bitrate == 15_000_000, "refusal keeps the host state")
    check(session.qualityPinnedBitrate == nil, "refusal pins nothing")
    await session.disconnect()
  }

  private static func selectingTheAlreadyRunningValuePinsNothing() async throws {
    let (session, _, link) = try await connected()
    link.settings(settings(8_000_000))
    // The Mac's own user moved it after this connection started.
    link.settings(settings(25_000_000))

    let noop = try await session.changeQuality(25_000_000)
    check(noop.applied, "running value is a no-op")
    check(noop.settings.bitrate == 25_000_000, "no-op carries the state")
    check(link.attempts.isEmpty, "no-op writes nothing")
    check(session.qualityPinnedBitrate == nil, "no-op pins nothing")

    // Nothing was overridden, so Auto has nothing of its own to undo and
    // must not send the stale 8 this connection found.
    let automatic = try await session.changeQuality(nil)
    check(automatic.applied, "auto without a pin settles")
    check(link.attempts.isEmpty, "auto without a pin writes nothing")
    check(session.qualityPinnedBitrate == nil, "auto without a pin stays unpinned")
    check(session.hostSettings?.bitrate == 25_000_000, "auto keeps the Mac's newer choice")
    await session.disconnect()
  }

  private static func autoRestoresTheValueBeforeTheChange() async throws {
    let (session, _, link) = try await connected()
    link.settings(settings(8_000_000))
    let pinning = Task { try await session.changeQuality(25_000_000) }
    await link.attempted.wait()
    link.settings(settings(25_000_000, answering: link.token()))
    _ = try await pinning.value
    check(session.qualityPinnedBitrate == 25_000_000, "auto starts pinned")

    let settled = Flag()
    link.attempted.reset()
    let automatic = Task { () -> MirrorSession.MirrorQualityAnswer in
      let answer = try await session.changeQuality(nil)
      settled.value = true
      return answer
    }
    await link.attempted.wait()
    let restore = link.writes.last?.1.map(object) ?? [:]
    check(restore["bitrate"] as? Int == 8_000_000, "auto restores the earlier value")
    check(session.qualityPendingBitrate == 8_000_000, "auto publishes pending")
    check(!settled.value, "auto waits for its own answer")
    // The pin stands until the Mac answers the restore itself.
    check(session.qualityPinnedBitrate == 25_000_000, "auto keeps the pin while waiting")

    link.settings(settings(8_000_000, answering: link.token()))
    let answer = try await automatic.value
    check(answer.applied, "auto answer applied")
    check(answer.settings.bitrate == 8_000_000, "auto answer carries the restored value")
    check(session.qualityPinnedBitrate == nil, "auto clears the pin")
    check(session.qualityPendingBitrate == nil, "auto clears pending")
    await session.disconnect()
  }

  private static func aHostUpdateAfterTheChangeRetiresThePin() async throws {
    let (session, _, link) = try await connected()
    link.settings(settings(8_000_000))
    let pinning = Task { try await session.changeQuality(25_000_000) }
    await link.attempted.wait()
    link.settings(settings(25_000_000, answering: link.token()))
    _ = try await pinning.value
    check(session.qualityPinnedBitrate == 25_000_000, "retire starts pinned")

    // The Mac's user picks another value: the pin no longer names what runs.
    link.settings(settings(40_000_000))
    check(session.qualityPinnedBitrate == nil, "retire host update drops the pin")
    let writes = link.attempts.count
    let automatic = try await session.changeQuality(nil)
    check(automatic.applied, "retire auto settles")
    check(link.attempts.count == writes, "retire auto writes nothing")
    check(session.hostSettings?.bitrate == 40_000_000, "retire keeps the Mac's choice")
    await session.disconnect()
  }

  private static func frameRateChangeSendsOnlyMaxFPS() async throws {
    let (session, _, link) = try await connected()
    link.settings(settings(15_000_000))
    let changing = Task { try await session.changeQualityField(.maxFPS, value: 120) }
    await link.attempted.wait()
    let payload = link.writes.last?.1.map(object) ?? [:]
    check(Set(payload.keys) == ["token", "maxFPS"], "fps payload names only maxFPS")
    check(payload["maxFPS"] as? Int == 120, "fps payload value")
    check(session.qualityPendingMaxFPS == 120, "fps pending")
    check(session.qualityPendingBitrate == nil, "fps does not pend the bitrate")
    check(session.qualityPendingCaptureScale == nil, "fps does not pend the scale")

    link.settings(settings(15_000_000, answering: link.token(), maxFPS: 120))
    let answer = try await changing.value
    check(answer.applied && answer.field == .maxFPS, "fps answer applied")
    check(answer.requested == 120, "fps answer requested")
    check(session.qualityPinnedMaxFPS == 120, "fps pins")
    check(session.hostSettings?.bitrate == 15_000_000, "fps leaves the bitrate")
    await session.disconnect()
  }

  private static func aValueTheMacDoesNotOfferIsRefused() async throws {
    let (session, _, link) = try await connected()
    // SettingsChoices.maxFPS is 60 and 120: 30 is not offered.
    link.settings(settings(15_000_000))
    do {
      _ = try await session.changeQualityField(.maxFPS, value: 30)
      check(false, "unoffered value must be refused")
    } catch {
      check((error as? MirrorModuleError)?.code == "notOffered", "unoffered value code")
    }
    check(link.attempts.isEmpty, "unoffered value writes nothing")

    // A Mac that advertises 30 widens what this client takes.
    link.settings(settings(15_000_000, choices: #"{"maxFPS":[30,60,120]}"#))
    let changing = Task { try await session.changeQualityField(.maxFPS, value: 30) }
    await link.attempted.wait()
    let payload = link.writes.last?.1.map(object) ?? [:]
    check(payload["maxFPS"] as? Int == 30, "advertised value is sent")
    link.settings(settings(15_000_000, answering: link.token(), maxFPS: 30))
    check(try await changing.value.applied, "advertised value applied")
    await session.disconnect()
  }

  private static func disconnectRejectsAWaitingChange() async throws {
    let (session, _, link) = try await connected()
    link.settings(settings(15_000_000))
    let changing = Task { try await session.changeQuality(25_000_000) }
    await link.attempted.wait()
    await session.disconnect()
    do {
      _ = try await changing.value
      check(false, "disconnect must reject the change")
    } catch {
      check(error is MirrorModuleError, "disconnect rejects with a mirror error")
    }
    check(session.hostSettings == nil, "disconnect clears the host state")
    check(session.qualityPendingBitrate == nil, "disconnect clears pending")
  }

  private static func aLateAnswerAfterReconnectIsIgnored() async throws {
    let (session, transport, first) = try await connected()
    first.settings(settings(15_000_000))
    let changing = Task { try await session.changeQuality(25_000_000) }
    await first.attempted.wait()
    let oldToken = first.token()
    await session.disconnect()
    _ = try? await changing.value
    _ = try await session.connect(macId: "A", macName: "A")
    let second = transport.links[1]
    check(second !== first, "reconnect is a fresh link")

    // The Mac's late answer to the retired change arrives on the new link.
    second.settings(settings(25_000_000, answering: oldToken))
    check(session.hostSettings?.bitrate == 25_000_000, "late answer updates the host state")
    check(session.qualityPinnedBitrate == nil, "late answer pins nothing")

    let settled = Flag()
    let next = Task { () -> MirrorSession.MirrorQualityAnswer in
      let answer = try await session.changeQuality(40_000_000)
      settled.value = true
      return answer
    }
    await second.attempted.wait()
    // Another late answer, for the older token, must not settle the new change.
    second.settings(settings(25_000_000, answering: oldToken))
    await Task.yield()
    check(!settled.value, "late answer does not settle the next change")
    check(session.qualityPendingBitrate == 40_000_000, "next change still pending")
    second.settings(settings(40_000_000, answering: second.token()))
    check(try await next.value.applied, "next change settles on its own answer")
    await session.disconnect()
  }

  private static func aMalformedSettingsMessageClearsNothing() async throws {
    let (session, _, link) = try await connected()
    link.settings(settings(15_000_000))
    var seen = 0
    session.onHostSettings = { _ in seen += 1 }
    link.settings("not json")
    check(session.hostSettings?.bitrate == 15_000_000, "malformed kind 16 keeps the state")
    check(seen == 0, "malformed kind 16 publishes nothing")
    await session.disconnect()
  }

  private static func anOlderMacHasNoSection() async throws {
    let (session, _, _) = try await connected()
    check(session.hostSettings == nil, "no kind 16: no settings")
    do {
      _ = try await session.changeQuality(25_000_000)
      check(false, "no settings must refuse a change")
    } catch {
      check((error as? MirrorModuleError)?.code == "notConnected", "no settings code")
    }
    await session.disconnect()
  }

  static func main() async throws {
    decodeVectors()
    encodeVectors()
    try await pickIsSentOnTheExistingLinkAndConfirmedByTheAnswer()
    try await anAnswerWithAnotherTokenDoesNotSettleTheWaitingChange()
    try await refusedPresetKeepsThePreviousWorkingValue()
    try await selectingTheAlreadyRunningValuePinsNothing()
    try await autoRestoresTheValueBeforeTheChange()
    try await aHostUpdateAfterTheChangeRetiresThePin()
    try await frameRateChangeSendsOnlyMaxFPS()
    try await aValueTheMacDoesNotOfferIsRefused()
    try await disconnectRejectsAWaitingChange()
    try await aLateAnswerAfterReconnectIsIgnored()
    try await aMalformedSettingsMessageClearsNothing()
    try await anOlderMacHasNoSection()
    print("PASS MirrorQualitySettingsProbe: \(assertions) assertions")
  }
}
