import Foundation

// Offline proof for the microphone arm/disarm lifetime in MirrorAudio.swift:
// the session button arms capture once, a Mac format only turns samples into
// packets, an idle format silences the wire without stopping capture, and a
// disarm stops it. No audio, device, socket or network.
//
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorAudio.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorAudioCaptureProbe.swift \
//     -o /tmp/mic-capture && /tmp/mic-capture

// The module types MirrorAudio.swift touches, reduced to what this probe uses.

struct MirrorPictureGrantTag {
  var scope: String
}

final class MirrorRouteFocus {
  var isActive = true
}

enum MirrorWireKind {
  case mirrorAudio, scopedAudio, microphone
}

enum MirrorModuleError: Error {
  case superseded, notOffered
}

struct MirrorWindowList {
  struct Audio {
    enum State: String { case off, pending, on, denied, unavailable }
    var version = 1
    var scope = ""
    var sound: State = .off
    var mic: State = .off
    var soundRequest: String?
    var micRequest: String?
    var micNotice: String?
  }
  var mirrorAudio: Audio?
  var scopedAudio: String?
  var scopedMic: String?
  var microphone: Int?
}

@MainActor
class MirrorSession {
  func audioCurrent(_ source: MirrorAudio) -> Bool { true }
  func audioSoundCurrent(_ source: MirrorAudio) -> Bool { true }
  func audioChanged(_ source: MirrorAudio) {}
  func writeAudio(
    _ source: MirrorAudio, kind: MirrorWireKind, payload: Data, allowed: @escaping () -> Bool,
    committed: @escaping () -> Void, failed: @escaping () -> Void
  ) {}
  func endAudio(_ source: MirrorAudio, kind: MirrorWireKind, payload: Data) {}
}

@MainActor
final class ProbeSession: MirrorSession {
  var presented = true
  var writes: [(kind: MirrorWireKind, payload: Data)] = []
  var ends: [(kind: MirrorWireKind, payload: Data)] = []

  override func audioCurrent(_ source: MirrorAudio) -> Bool { presented }
  override func writeAudio(
    _ source: MirrorAudio, kind: MirrorWireKind, payload: Data, allowed: @escaping () -> Bool,
    committed: @escaping () -> Void, failed: @escaping () -> Void
  ) {
    guard allowed() else { failed(); return }
    writes.append((kind, payload))
    committed()
  }
  override func endAudio(_ source: MirrorAudio, kind: MirrorWireKind, payload: Data) {
    ends.append((kind, payload))
  }
}

@MainActor
final class ProbeDevice: MirrorAudioDevice {
  var interrupted: (() -> Void)?
  var permitted = true
  var recordCalls = 0
  var stopRecordingCalls = 0
  var deliver: (@MainActor (Data) -> Void)?

  func requestPermission() async -> Bool { true }
  func prepareSound(frames: Int, cookie: Data) throws {}
  func play(_ packets: [Data], reset: Bool, drop: Int) throws {}
  func stopSound() {}
  func record(_ deliver: @escaping @MainActor (Data) -> Void) throws {
    recordCalls += 1
    self.deliver = deliver
  }
  func stopRecording() {
    stopRecordingCalls += 1
    deliver = nil
  }
}

@main
struct MirrorAudioCaptureProbe {
  static func main() async {
    await run()
  }

  @MainActor
  static func run() async {
    let session = ProbeSession()
    let device = ProbeDevice()
    let audio = MirrorAudio(
      session: session, picture: MirrorPictureGrantTag(scope: "scope"), presentation: UUID(),
      focus: MirrorRouteFocus(), device: device)
    var failures = 0
    func check(_ ok: Bool, _ line: String) {
      print("\(ok ? "PASS" : "FAIL") \(line)")
      if !ok { failures += 1 }
    }
    func ask() -> [String: Any]? {
      guard let write = session.writes.last(where: { $0.kind == .mirrorAudio }),
        let json = try? JSONSerialization.jsonObject(with: write.payload) as? [String: Any]
      else { return nil }
      return json
    }
    func end() -> [String: Any]? {
      guard let write = session.ends.last(where: { $0.kind == .mirrorAudio }),
        let json = try? JSONSerialization.jsonObject(with: write.payload) as? [String: Any]
      else { return nil }
      return json
    }
    func requestID() -> String? { ask()?["request"] as? String }
    func settings(_ id: String, _ state: String) {
      let json: [String: Any] = [
        "scopedMic": id, "microphone": ["state": state, "codecs": ["pcm-s16le"]],
      ]
      audio.settings(try! JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]))
    }
    func micWrites(_ marker: UInt8) -> Int {
      session.writes.filter {
        $0.kind == .microphone && $0.payload.count > 36 && $0.payload[36] == marker
      }.count
    }

    // Arm: the session button's exact string starts capture before any Mac format.
    do { try await audio.set(.microphoneArm, enabled: true) } catch {
      print("FAIL set(.microphoneArm, true): \(error)")
      exit(1)
    }
    check(ask()?["feature"] as? String == "microphone.arm", "the session button arms with microphone.arm")
    check(ask()?["enabled"] as? Bool == true, "the arm is enabled")
    check(device.recordCalls == 1, "the arm starts capture once")
    guard let id = requestID() else {
      print("FAIL no microphone ask")
      exit(1)
    }

    // Samples before a format have no epoch: they are dropped, not sent.
    device.deliver?(Data(repeating: 0, count: 960))
    check(micWrites(2) == 0, "samples before a format are dropped")

    // The Mac approves: the claim goes out, capture is not restarted.
    let host = MirrorWindowList.Audio(scope: "scope", mic: .on, micRequest: id)
    audio.reconcile(
      MirrorWindowList(mirrorAudio: host, scopedMic: id, microphone: 1), host)
    check(audio.snapshot.mic == .on, "the Mac's approval shows on")
    check(device.recordCalls == 1, "the approval does not restart capture")

    // A format turns the already-running capture into packets.
    settings(id, "inUse")
    check(micWrites(1) >= 1, "the format is sent")
    check(device.recordCalls == 1, "the format does not restart capture")
    device.deliver?(Data(repeating: 0, count: 960))
    check(micWrites(2) == 1, "a sample after the format is sent")

    // Idle silences the wire but keeps the armed capture.
    settings(id, "idle")
    device.deliver?(Data(repeating: 0, count: 960))
    check(micWrites(2) == 1, "idle stops sending samples")
    check(device.recordCalls == 1 && device.stopRecordingCalls == 0,
      "idle keeps capture while the button is armed")

    // In use again: a new epoch, on the same capture.
    settings(id, "inUse")
    device.deliver?(Data(repeating: 0, count: 960))
    check(micWrites(2) == 2, "a second format resumes the same capture")
    check(device.recordCalls == 1, "the second format does not restart capture")

    // Disarm stops capture and withdraws both subscriptions.
    do { try await audio.set(.microphoneDisarm, enabled: false) } catch {
      print("FAIL set(.microphoneDisarm, false): \(error)")
      exit(1)
    }
    check(end()?["feature"] as? String == "microphone.disarm", "the session button disarms with microphone.disarm")
    check(end()?["enabled"] as? Bool == false, "the disarm is disabled")
    check(device.stopRecordingCalls == 1, "the disarm stops capture")
    check(audio.snapshot.mic == .off, "the disarm shows off")
    check(session.ends.contains { $0.kind == .microphone }, "the claim is withdrawn")
    check(session.ends.contains { $0.kind == .mirrorAudio }, "the ask is withdrawn")
    device.deliver?(Data(repeating: 0, count: 960))
    check(micWrites(2) == 2, "nothing is sent after the disarm")

    // The older overflow toggle keeps its own published string.
    do { try await audio.set(.mic, enabled: true) } catch {
      print("FAIL set(.mic, true): \(error)")
      exit(1)
    }
    check(ask()?["feature"] as? String == "mic", "the older mic toggle still sends mic")
    check(device.recordCalls == 2, "the older mic toggle still starts capture")
    do { try await audio.set(.mic, enabled: false) } catch {
      print("FAIL set(.mic, false): \(error)")
      exit(1)
    }
    check(end()?["feature"] as? String == "mic", "the older mic toggle withdraws with mic")

    print("MIRROR AUDIO CAPTURE PROBE: arm, format, idle, re-arm and disarm passed")
    exit(failures == 0 ? 0 : 1)
  }
}
