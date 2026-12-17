import Foundation

/// A transport that can say an off microphone was taken, not stopped. The real
/// Audio conforms in MirrorTransport; a stub without the field forwards nothing.
protocol MirrorMicNoticeSource {
  var micNotice: String? { get }
}

@MainActor
protocol MirrorAudioDevice: AnyObject {
  var interrupted: (() -> Void)? { get set }
  var permitted: Bool { get }
  func requestPermission() async -> Bool
  func prepareSound(frames: Int, cookie: Data) throws
  func play(_ packets: [Data], reset: Bool, drop: Int) throws
  func stopSound()
  func record(_ deliver: @escaping @MainActor (Data) -> Void) throws
  func stopRecording()
}

/// A catalog can approve a request, never create one. Each accepted picture and
/// presentation starts with both directions off, even on a replayed "on" list.
@MainActor
final class MirrorAudio {
  enum Feature: String, Codable {
    case sound, mic
    /// The session button's exact commands, carried by the same control.
    case microphoneArm = "microphone.arm"
    case microphoneDisarm = "microphone.disarm"

    /// The direction a wire feature drives. The session button still arms and
    /// stops the one microphone, so capture and state stay on `mic`.
    var direction: Feature {
      switch self {
      case .microphoneArm, .microphoneDisarm: return .mic
      default: return self
      }
    }
  }
  typealias State = MirrorWindowList.Audio.State
  struct Snapshot: Equatable {
    let revision: String
    var sound: State = .off
    var mic: State = .off
    /// The Mac's reason an off microphone is not plain off. It rides the same
    /// change as the off state, so a takeover is never announced as a stop.
    var micNotice: String?
  }

  private final class Request {
    /// The feature this request withdraws with: a session arm disarms.
    let off: Feature
    let id = UUID().uuidString.lowercased()
    var sent = false

    init(off: Feature) { self.off = off }
    var acknowledged = false
    var approved = false
    var subscribed = false
    var timeout: Task<Void, Never>?
  }

  private struct Ask: Encodable {
    let scope: String
    let request: String
    let feature: Feature
    let enabled: Bool
  }

  private struct Listen: Encodable {
    let grant: String
    let subscription: String
    let listen: Bool
  }

  let picture: MirrorPictureGrantTag
  let presentation: UUID
  let focus: MirrorRouteFocus
  private weak var session: MirrorSession?
  private let device: MirrorAudioDevice
  private var requests: [Feature: Request] = [:]
  private var format: SoundFormat?
  private var nextSoundPacket: UInt32?
  private var capturing = false
  private var recording: UInt16?
  private var nextMicEpoch = UInt16.random(in: .min ... .max)
  private var sequence: UInt32 = 0
  private var queued = 0
  private var permissionRequest: UUID?
  private(set) var snapshot = Snapshot(revision: UUID().uuidString.lowercased())

  init(session: MirrorSession, picture: MirrorPictureGrantTag, presentation: UUID,
       focus: MirrorRouteFocus, device: MirrorAudioDevice) {
    self.session = session
    self.picture = picture
    self.presentation = presentation
    self.focus = focus
    self.device = device
    device.interrupted = { [weak self] in self?.stopAll() }
  }

  private var current: Bool { session?.audioCurrent(self) == true }

  /// The sound is playback, not input: a brief loss of the presentation keeps it
  /// while the exact picture, focus and owner still hold (MirrorSession.audioSoundCurrent).
  private var soundCurrent: Bool { session?.audioSoundCurrent(self) == true }

  func set(_ feature: Feature, enabled: Bool) async throws {
    let direction = feature.direction
    guard current else { throw MirrorModuleError.superseded }
    // A disarm is a stop of the one microphone, named by the button's own
    // command even when the older toggle started the request.
    if feature == .microphoneDisarm {
      stop(.mic, wire: .microphoneDisarm)
      return
    }
    guard enabled else {
      stop(direction, wire: feature == .microphoneArm ? .microphoneDisarm : feature)
      return
    }
    guard requests[direction] == nil else { return }
    if direction == .mic {
      guard snapshot.mic != .unavailable, permissionRequest == nil else { throw MirrorModuleError.notOffered }
      if !device.permitted {
        let attempt = UUID()
        permissionRequest = attempt
        let allowed = await device.requestPermission()
        guard permissionRequest == attempt else { throw MirrorModuleError.superseded }
        permissionRequest = nil
        guard current, snapshot.mic != .unavailable else { throw MirrorModuleError.superseded }
        guard allowed, device.permitted else {
          update(.mic, .denied)
          throw MirrorModuleError.notOffered
        }
      }
    } else if snapshot.sound == .unavailable {
      throw MirrorModuleError.notOffered
    }
    let request = Request(off: feature == .microphoneArm ? .microphoneDisarm : feature)
    requests[direction] = request
    update(direction, .pending)
    // The session button is the arm: capture starts with it, not with the
    // Mac's first format, so the input is already warm when a reader opens.
    if direction == .mic { startCapture() }
    request.timeout = Task { [weak self, weak request] in
      do { try await Task.sleep(for: .seconds(60)) } catch { return }
      guard let self, let request, requests[direction] === request, !request.approved else { return }
      stop(direction, state: .denied)
    }
    send(.mirrorAudio, try JSONEncoder().encode(Ask(
      scope: picture.scope, request: request.id, feature: feature, enabled: true)),
      direction, request, committed: { request.sent = true })
  }

  private func update(_ feature: Feature, _ state: State, notice: String? = nil) {
    if feature == .sound {
      snapshot.sound = state
    } else {
      snapshot.mic = state
      snapshot.micNotice = notice
    }
    session?.audioChanged(self)
  }

  private func shown(_ feature: Feature) -> State {
    feature == .sound ? snapshot.sound : snapshot.mic
  }

  func reconcile(_ list: MirrorWindowList, _ audio: MirrorWindowList.Audio) {
    for feature in [Feature.sound, .mic] {
      let state = feature == .sound ? audio.sound : audio.mic
      let echo = feature == .sound ? audio.soundRequest : audio.micRequest
      // Only an off microphone has a notice, and it must land with the off state.
      let notice = feature == .mic && state == .off
        ? (audio as? MirrorMicNoticeSource)?.micNotice : nil
      guard let request = requests[feature] else {
        if state == .unavailable || state == .denied { update(feature, state) }
        else if shown(feature) == .unavailable { update(feature, .off, notice: notice) }
        continue
      }
      // A catalog for the other direction can cross the outstanding ask.
      if !request.acknowledged, echo != request.id, state == .off || state == .denied { continue }
      guard request.sent, echo == request.id, state == .on || (state == .pending && !request.approved) else {
        stop(feature, state: state == .denied || state == .unavailable ? state : .off,
          notice: notice)
        continue
      }
      request.acknowledged = true
      guard state == .on else { continue }
      let granted = feature == .sound ? list.scopedAudio == picture.scope
        : list.scopedMic == request.id && list.microphone == 1 && device.permitted
      guard granted else { stop(feature); continue }
      guard !request.approved else { continue }
      request.approved = true
      request.timeout?.cancel()
      update(feature, .on)
      if feature == .sound {
        guard let payload = try? JSONEncoder().encode(Listen(
          grant: picture.scope, subscription: request.id, listen: true)) else { stop(.sound); continue }
        send(.scopedAudio, payload, feature, request, committed: { request.subscribed = true })
      } else {
        send(.microphone, Data(request.id.utf8) + Data([1]) + Data(#"{"claim":true}"#.utf8),
          feature, request, committed: { request.subscribed = true })
      }
    }
  }

  private func send(
    _ kind: MirrorWireKind, _ data: Data, _ feature: Feature, _ request: Request,
    epoch: UInt16? = nil, committed: @escaping () -> Void = {}
  ) {
    session?.writeAudio(self, kind: kind, payload: data, allowed: { [weak self] in
      guard let self, requests[feature] === request else { return false }
      if feature == .mic, !device.permitted { return false }
      return epoch == nil || recording == epoch
    }, committed: committed, failed: { [weak self] in
      guard let self, requests[feature] === request, epoch == nil || recording == epoch else { return }
      stop(feature, state: .denied)
    })
  }

  func stopAll() {
    stop(.sound)
    stop(.mic)
  }

  func suspend() {
    // A brief presentation loss (screenshot, notification shade, Control Center)
    // keeps the Mac's sound: it is playback, and every packet still proves the
    // picture, focus and owner (soundCurrent). The microphone is input and stops:
    // the system permission sheet itself may deactivate the scene, and only the
    // unanswered permission prompt can survive that, never a Mac request.
    if requests[.mic] != nil { stop(.mic) }
  }

  private func stop(
    _ feature: Feature, state: State = .off, wire: Feature? = nil, notice: String? = nil
  ) {
    if feature == .mic { permissionRequest = nil }
    guard let request = requests.removeValue(forKey: feature) else { return }
    request.timeout?.cancel()
    if feature == .mic {
      stopCapture()
      if request.subscribed {
        session?.endAudio(self, kind: .microphone, payload: Data(request.id.utf8) + Data([3]))
      }
    } else {
      format = nil
      nextSoundPacket = nil
      device.stopSound()
      if request.subscribed, let data = try? JSONEncoder().encode(Listen(
        grant: picture.scope, subscription: request.id, listen: false)) {
        session?.endAudio(self, kind: .scopedAudio, payload: data)
      }
    }
    if request.sent, let data = try? JSONEncoder().encode(Ask(
      scope: picture.scope, request: request.id, feature: wire ?? request.off, enabled: false)) {
      session?.endAudio(self, kind: .mirrorAudio, payload: data)
    }
    update(feature, state, notice: notice)
  }

  private struct Settings: Decodable {
    struct Microphone: Decodable {
      let state: String
      let codecs: [String]?
    }
    let scopedMic: String
    let microphone: Microphone
  }

  private struct PCM: Encodable {
    let codec = "pcm-s16le"
    let sampleRate = 48000
    let channels = 1
    let framesPerPacket = 480
    let primingFrames = 0
    let bitrate = 768000
    let epoch: UInt16
  }

  func settings(_ data: Data) {
    guard let request = requests[.mic], request.subscribed else { return }
    guard current, device.permitted, let settings = try? JSONDecoder().decode(Settings.self, from: data),
      settings.scopedMic == request.id else { stop(.mic); return }
    guard settings.microphone.state == "inUse" else {
      // The button is still armed: stop the wire epoch, keep capturing.
      if settings.microphone.state == "idle" {
        recording = nil
        queued = 0
      }
      else { stop(.mic, state: .unavailable) }
      return
    }
    guard settings.microphone.codecs?.contains("pcm-s16le") == true else {
      stop(.mic, state: .unavailable)
      return
    }
    guard recording == nil else { return }
    guard startCapture() else { stop(.mic, state: .unavailable); return }
    nextMicEpoch &+= 1
    let epoch = nextMicEpoch
    recording = epoch
    sequence = 0
    do {
      let format = try JSONEncoder().encode(PCM(epoch: epoch))
      send(.microphone, Data(request.id.utf8) + Data([1]) + format, .mic, request, epoch: epoch)
    } catch { stop(.mic, state: .unavailable) }
  }

  /// One capture for the whole arm. The tap is installed once and its samples
  /// are dropped until a Mac format gives them an epoch to carry.
  @discardableResult
  private func startCapture() -> Bool {
    guard !capturing else { return true }
    do {
      try device.record { [weak self] pcm in self?.captured(pcm) }
      capturing = true
      return true
    } catch { return false }
  }

  private func captured(_ pcm: Data) {
    guard let request = requests[.mic], let epoch = recording else { return }
    microphone(pcm, request: request, epoch: epoch)
  }

  private func stopCapture() {
    recording = nil
    queued = 0
    guard capturing else { return }
    capturing = false
    device.stopRecording()
  }

  private func microphone(_ pcm: Data, request: Request, epoch: UInt16) {
    guard requests[.mic] === request, recording == epoch else { return }
    guard current, device.permitted else { stop(.mic); return }
    let count = pcm.count / 960
    guard pcm.count == count * 960, (1...10).contains(count) else { return }
    let first = sequence
    sequence &+= UInt32(count)
    guard queued < 3 else { return }
    var payload = Data(request.id.utf8)
    payload.append(2)
    withUnsafeBytes(of: epoch.bigEndian) { payload.append(contentsOf: $0) }
    withUnsafeBytes(of: first.bigEndian) { payload.append(contentsOf: $0) }
    payload.append(first == 0 ? 1 : 0)
    payload.append(UInt8(count))
    for offset in stride(from: 0, to: pcm.count, by: 960) {
      payload.append(contentsOf: [3, 192])
      payload.append(pcm.dropFirst(offset).prefix(960))
    }
    queued += 1
    send(.microphone, payload, .mic, request, epoch: epoch) { [weak self] in
      guard let self else { return }
      queued = max(0, queued - 1)
    }
  }

  private struct SoundFormat: Decodable {
    let codec: String
    let sampleRate: Int
    let channels: Int
    let framesPerPacket: Int
    let primingFrames: Int
    let epoch: UInt16
    let cookie: Data
  }

  /// Just the two fields that say whose format a message is, read before the rest
  /// is trusted: a late format of an earlier subscription or grant is not news
  /// for this stream.
  private struct SoundOwner: Decodable {
    let grant: String
    let subscription: String
  }

  func sound(_ data: Data) {
    guard let request = requests[.sound], request.subscribed else { return }
    guard soundCurrent else { stop(.sound); return }
    do {
      if data.first == 1 {
        // Attribute it first. A format of another subscription or grant leaves the
        // one playing untouched; only this subscription's unusable format ends it.
        guard data.count <= 4096,
          let owner = try? JSONDecoder().decode(SoundOwner.self, from: data.dropFirst()),
          owner.grant == picture.scope, owner.subscription == request.id
        else { return }
        format = nil
        nextSoundPacket = nil
        device.stopSound()
        guard let f = try? JSONDecoder().decode(SoundFormat.self, from: data.dropFirst()),
          f.codec == "aac-eld", f.sampleRate == 48000, f.channels == 2,
          [480, 512].contains(f.framesPerPacket),
          (0...2048).contains(f.primingFrames), (1...256).contains(f.cookie.count)
        else {
          // Nothing after an unusable format can play: without this the row would
          // say on while the sound stays silent for the rest of the subscription.
          stop(.sound, state: .denied)
          return
        }
        try device.prepareSound(frames: f.framesPerPacket, cookie: f.cookie)
        format = f
        return
      }
      guard let f = format, data.first == 2, (9...16384).contains(data.count) else { return }
      let bytes = [UInt8](data)
      let epoch = UInt16(bytes[1]) << 8 | UInt16(bytes[2])
      guard epoch == f.epoch, bytes[8] > 0 else { return }
      let first = bytes[3...6].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
      var offset = 9
      var packets = [Data]()
      for _ in 0..<bytes[8] {
        guard offset + 2 <= bytes.count else { return }
        let size = Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
        offset += 2
        guard size > 0, offset + size <= bytes.count else { return }
        packets.append(Data(bytes[offset..<(offset + size)]))
        offset += size
      }
      guard offset == bytes.count else { return }
      let start = bytes[7] & 1 != 0
      let reset = start || nextSoundPacket != first
      nextSoundPacket = first &+ UInt32(packets.count)
      try device.play(packets, reset: reset,
        drop: reset ? (start ? f.primingFrames : f.framesPerPacket) : 0)
    } catch { stop(.sound, state: .denied) }
  }
}
