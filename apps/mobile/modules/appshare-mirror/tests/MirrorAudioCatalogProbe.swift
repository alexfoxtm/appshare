import Foundation

/// Offline proof for the Mirror mic catalog. The device and the session are
/// fakes; the catalog decision in MirrorAudio.swift is the production code.
/// A retired ask may only be ignored while the ask that replaced it is still
/// unacknowledged and no recording runs. Once the Mac names the new ask, or a
/// recording is live, any ownership mismatch stops it. A revoke of the live
/// ask, Stop and unavailable still land, and no microphone starts without an
/// inUse settings message.

enum MirrorModuleError: Error {
  case notConnected
  case pairingRequired
  case macOffline
  case homeRouteUnavailable
  case homeRouteAmbiguous
  case homeIdentityUnavailable
  case homePinMismatch
  case homeProtocolMismatch
  case connectionFailed
  case appBackgrounded
  case moduleInactive
  case moduleReplaced
  case moduleDestroyed
  case notOffered
  case offerExpired
  case noPicture
  case superseded
  case cancelled
  case timeout
}

@MainActor
private final class FakeDevice: MirrorAudioDevice {
  var interrupted: (() -> Void)?
  var permitted = true
  var records = 0
  var stops = 0

  func requestPermission() async -> Bool { permitted = true; return true }
  func prepareSound(frames: Int, cookie: Data) throws {}
  func play(_ packets: [Data], reset: Bool, drop: Int) throws {}
  func stopSound() {}
  func record(_ deliver: @escaping @MainActor (Data) -> Void) throws { records += 1 }
  func stopRecording() { stops += 1 }
}

/// MirrorAudio holds its session weakly, so the fake must be a class.
@MainActor
final class FakeSession {
  enum Write {
    case audio(MirrorWireKind, Data)
    case ended(MirrorWireKind, Data)
  }

  var writes = [Write]()

  func audioCurrent(_ source: MirrorAudio) -> Bool { true }
  func audioChanged(_ source: MirrorAudio) {}

  func writeAudio(
    _ source: MirrorAudio, kind: MirrorWireKind, payload: Data, allowed: @escaping () -> Bool,
    committed: @escaping () -> Void, failed: @escaping () -> Void
  ) {
    guard allowed() else {
      failed()
      return
    }
    writes.append(.audio(kind, payload))
    committed()
  }

  func endAudio(_ source: MirrorAudio, kind: MirrorWireKind, payload: Data) {
    writes.append(.ended(kind, payload))
  }
}

typealias MirrorSession = FakeSession

@main
@MainActor
struct MirrorAudioCatalogProbe {
  private static var assertions = 0

  private static func check(_ condition: Bool, _ label: String) {
    assertions += 1
    precondition(condition, label)
  }

  private static let scope = "40000000-0000-4000-8000-000000000004"
  private static let display = "50000000-0000-4000-8000-000000000005"
  private static let stranger = "60000000-0000-4000-8000-000000000006"

  /// Every mic ask the session wrote, in order, as (request, enabled).
  private static func asks(_ writes: [FakeSession.Write]) -> [(request: String, enabled: Bool)] {
    writes.compactMap { write in
      let data: Data
      switch write {
      case .audio(MirrorWireKind.mirrorAudio, let payload), .ended(MirrorWireKind.mirrorAudio, let payload):
        data = payload
      default:
        return nil
      }
      let ask = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
      return (ask["request"] as! String, ask["enabled"] as! Bool)
    }
  }

  private static func catalog(
    mic: String, request: String?, owned: Bool = false
  ) -> (MirrorWindowList, MirrorWindowList.Audio) {
    let echo = request.map { ",\"micRequest\":\"\($0)\"" } ?? ""
    let owner = owned && request != nil ? ",\"scopedMic\":\"\(request!)\",\"microphone\":1" : ""
    let json = "{\"macName\":\"Fixture\",\"windows\":[],\"scopedWindow\":true,\"active\":{\"desktop\":{}}," +
      "\"mirrorAudio\":{\"version\":1,\"scope\":\"\(scope)\",\"sound\":\"off\",\"mic\":\"\(mic)\"\(echo)}\(owner)}"
    let list = try! JSONDecoder().decode(MirrorWindowList.self, from: Data(json.utf8))
    return (list, list.mirrorAudio!)
  }

  private static func settings(_ request: String) -> Data {
    Data(("{\"scopedMic\":\"\(request)\",\"microphone\":{\"state\":\"inUse\"," +
      "\"codecs\":[\"pcm-s16le\"]}}").utf8)
  }

  static func main() async throws {
    let session = FakeSession()
    let device = FakeDevice()
    let picture = MirrorPictureGrantTag(
      owner: 1, generation: 1, scope: scope, request: nil, windowId: nil, display: display)
    let audio = MirrorAudio(
      session: session, picture: picture, presentation: UUID(),
      focus: MirrorRouteFocus(macId: "A"), device: device)

    func enable() async throws -> String {
      try await audio.set(.mic, enabled: true)
      return asks(session.writes).last { $0.enabled }!.request
    }

    func reconcile(_ mic: String, _ request: String?, owned: Bool = false) {
      let (list, offer) = catalog(mic: mic, request: request, owned: owned)
      audio.reconcile(list, offer)
    }

    // A catalog can approve the ask, but a claim never starts the microphone.
    let first = try await enable()
    reconcile("on", first, owned: true)
    check(audio.snapshot.mic == .on, "the Mac confirmed the first ask")
    check(device.records == 0, "a claim never starts the microphone")

    // The system interrupts audio: the ask retires and the Mac is told.
    device.interrupted!()
    check(audio.snapshot.mic == .off, "an interruption retires the live ask")

    // Quick re-enable: the Mac still publishes the retired ask as on. The new
    // ask is unacknowledged and nothing records, so the stale catalog is inert.
    let second = try await enable()
    check(second != first, "the re-enable is a new ask")
    let beforeStale = session.writes.count
    reconcile("on", first)
    check(audio.snapshot.mic == .pending, "a stale catalog does not stop the new ask")
    check(session.writes.count == beforeStale, "a stale catalog writes nothing")
    check(device.records == 0, "a stale catalog never starts the microphone")

    // Pending retry: once the Mac acknowledges the new ask as pending, the same
    // retired echo is an ownership mismatch and must stop it.
    reconcile("pending", second)
    check(audio.snapshot.mic == .pending, "the Mac acknowledged the new ask as pending")
    reconcile("on", first)
    check(audio.snapshot.mic == .off, "a retired echo stops an acknowledged ask")
    check(asks(session.writes).last?.enabled == false, "the stopped ask is revoked")

    // Stop still stops a live ask.
    _ = try await enable()
    try await audio.set(.mic, enabled: false)
    check(audio.snapshot.mic == .off, "Stop stops the live ask")

    // A revoke of the live ask still lands.
    let third = try await enable()
    reconcile("on", third, owned: true)
    check(audio.snapshot.mic == .on, "the Mac confirmed the third ask")
    reconcile("denied", third)
    check(audio.snapshot.mic == .denied, "a revoke of the live ask still lands")

    // Unavailable is preserved, and a later off catalog clears it.
    let fourth = try await enable()
    reconcile("unavailable", fourth)
    check(audio.snapshot.mic == .unavailable, "unavailable is preserved")
    reconcile("off", nil)
    check(audio.snapshot.mic == .off, "an off catalog clears unavailable")

    // Permission loss: a retired echo cannot excuse an unpermitted microphone.
    let fifth = try await enable()
    device.interrupted!()
    _ = try await enable()
    device.permitted = false
    reconcile("on", fifth)
    check(audio.snapshot.mic == .off, "a retired echo does not hide a lost permission")
    device.permitted = true

    // Active recording: an ownership mismatch stops the ask and the capture.
    let sixth = try await enable()
    reconcile("on", sixth, owned: true)
    check(audio.snapshot.mic == .on, "the Mac confirmed the recording ask")
    audio.settings(settings(sixth))
    check(device.records == 1, "inUse settings start the microphone")
    let stopsBefore = device.stops
    reconcile("on", fifth)
    check(audio.snapshot.mic == .off, "a retired echo stops an active recording")
    check(device.stops == stopsBefore + 1, "the active recording was stopped")

    // Adverse ownership: a stranger ask that was never retired stops the ask.
    _ = try await enable()
    reconcile("on", stranger)
    check(audio.snapshot.mic == .off, "an unknown owner stops the unacknowledged ask")

    print("MIC CATALOG PROBE: \(assertions) assertions passed")
  }
}
