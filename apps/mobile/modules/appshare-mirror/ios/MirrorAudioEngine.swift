import AVFAudio
import AudioToolbox
import Foundation
#if os(iOS)
import UIKit
#endif

enum MirrorAudioFailure: Error { case format, conversion, inactive }

/// Convert on the input tap's serial thread. No AVAudioBuffer escapes the tap.
final class MirrorPCM {
  private let converter: AVAudioConverter
  private var pending = Data()

  init(input: AVAudioFormat) throws {
    guard input.sampleRate > 0, input.channelCount > 0,
      let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48000,
        channels: 1, interleaved: true),
      let converter = AVAudioConverter(from: input, to: output)
    else { throw MirrorAudioFailure.format }
    self.converter = converter
  }

  func consume(_ buffer: AVAudioPCMBuffer, send: (Data) -> Void) throws {
    guard buffer.format == converter.inputFormat else { throw MirrorAudioFailure.format }
    let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * 48000 / buffer.format.sampleRate)) + 128
    guard let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity)
    else { throw MirrorAudioFailure.format }
    var error: NSError?
    var sent = false
    let status = converter.convert(to: output, error: &error) { _, state in
      if sent { state.pointee = .noDataNow; return nil }
      sent = true
      state.pointee = .haveData
      return buffer
    }
    guard status != .error, let samples = output.int16ChannelData else { throw MirrorAudioFailure.conversion }
    pending.append(Data(bytes: samples[0], count: Int(output.frameLength) * 2))
    while pending.count >= 960 {
      let bytes = min(10, pending.count / 960) * 960
      send(Data(pending.prefix(bytes)))
      pending.removeFirst(bytes)
    }
  }
}

final class MirrorAAC {
  let converter: AVAudioConverter
  private let frames: AVAudioFrameCount
  private var priming = 0

  init(frames: Int, cookie: Data) throws {
    var stream = AudioStreamBasicDescription()
    stream.mFormatID = kAudioFormatMPEG4AAC_ELD
    stream.mSampleRate = 48000
    stream.mChannelsPerFrame = 2
    var size = UInt32(MemoryLayout.size(ofValue: stream))
    guard AudioFormatGetProperty(kAudioFormatProperty_FormatInfo, 0, nil, &size, &stream) == noErr
    else { throw MirrorAudioFailure.format }
    stream.mFramesPerPacket = UInt32(frames)
    guard let input = AVAudioFormat(streamDescription: &stream),
      let output = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2),
      let converter = AVAudioConverter(from: input, to: output)
    else { throw MirrorAudioFailure.format }
    converter.magicCookie = cookie
    self.converter = converter
    self.frames = AVAudioFrameCount(frames)
  }

  func reset(drop: Int) {
    converter.reset()
    priming = drop
  }

  func decode(_ packet: Data) throws -> AVAudioPCMBuffer? {
    let input = AVAudioCompressedBuffer(format: converter.inputFormat,
      packetCapacity: 1, maximumPacketSize: packet.count)
    packet.copyBytes(to: input.data.assumingMemoryBound(to: UInt8.self), count: packet.count)
    input.byteLength = UInt32(packet.count)
    input.packetCount = 1
    input.packetDescriptions?[0] = AudioStreamPacketDescription(
      mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(packet.count))
    guard let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: frames)
    else { throw MirrorAudioFailure.format }
    var error: NSError?
    var sent = false
    let status = converter.convert(to: output, error: &error) { _, state in
      if sent { state.pointee = .noDataNow; return nil }
      state.pointee = .haveData
      sent = true
      return input
    }
    guard status != .error, let channels = output.floatChannelData else { throw MirrorAudioFailure.conversion }
    let skip = min(priming, Int(output.frameLength))
    priming -= skip
    guard skip < output.frameLength else { return nil }
    if skip > 0 {
      output.frameLength -= AVAudioFrameCount(skip)
      for channel in 0..<2 {
        let start = channels[channel]
        memmove(start, start + skip, Int(output.frameLength) * MemoryLayout<Float>.size)
      }
    }
    return output
  }
}

#if os(iOS)
@MainActor
final class MirrorAudioEngine: NSObject, MirrorAudioDevice {
  var interrupted: (() -> Void)?
  private var engine: AVAudioEngine?
  private var player: AVAudioPlayerNode?
  private var decoder: MirrorAAC?
  private var recording = false
  private var queued = 0
  private var previous: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?

  var permitted: Bool { AVAudioApplication.shared.recordPermission == .granted }

  /// An iPad may sit in a split view: foreground means this app's scene is
  /// active, not merely that some window of the app exists.
  private static var sceneActive: Bool {
    UIApplication.shared.connectedScenes.contains { $0.activationState == .foregroundActive }
  }

  func requestPermission() async -> Bool {
    guard Self.sceneActive,
      Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil
    else { return false }
    let granted = await AVAudioApplication.requestRecordPermission()
    // The alert can resolve just before the scene becomes active again.
    for _ in 0..<20 where granted && !Self.sceneActive {
      try? await Task.sleep(for: .milliseconds(50))
    }
    return granted && permitted && Self.sceneActive
  }

  func prepareSound(frames: Int, cookie: Data) throws {
    decoder = try MirrorAAC(frames: frames, cookie: cookie)
    if engine == nil { try start(input: nil) }
  }

  func play(_ packets: [Data], reset: Bool, drop: Int) throws {
    guard let decoder, let player, engine?.isRunning == true else { throw MirrorAudioFailure.inactive }
    if reset { decoder.reset(drop: drop) }
    for packet in packets {
      guard let buffer = try decoder.decode(packet), queued < 16 else { continue }
      queued += 1
      player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self, weak player] _ in
        Task { @MainActor in
          guard let self, let player, player === self.player else { return }
          self.queued = max(0, self.queued - 1)
        }
      }
      if !player.isPlaying { player.play() }
    }
  }

  func stopSound() {
    decoder = nil
    player?.stop()
    if !recording { shutdown() }
  }

  func record(_ deliver: @escaping @MainActor (Data) -> Void) throws {
    guard permitted else { throw MirrorAudioFailure.inactive }
    try start(input: deliver)
  }

  func stopRecording() {
    guard recording else { return }
    shutdown()
    if decoder != nil {
      do { try start(input: nil) }
      catch { interrupted?() }
    }
  }

  private func start(input: (@MainActor (Data) -> Void)?) throws {
    halt()
    let session = AVAudioSession.sharedInstance()
    if previous == nil { previous = (session.category, session.mode, session.categoryOptions) }
    do {
      if input != nil {
        try session.setCategory(.playAndRecord, mode: .voiceChat,
          options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP])
      } else {
        try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
      }
      try session.setActive(true)
      let next = AVAudioEngine()
      let player = AVAudioPlayerNode()
      next.attach(player)
      if let input {
        guard permitted, Self.sceneActive else { throw MirrorAudioFailure.inactive }
        let node = next.inputNode
        try node.setVoiceProcessingEnabled(true)
        let format = node.outputFormat(forBus: 0)
        let pcm = try MirrorPCM(input: format)
        let tap = Self.makeTap(pcm, deliver: input, failed: { [weak self, weak next] in
          guard let self, let next, engine === next else { return }
          interrupted?()
        })
        node.installTap(onBus: 0, bufferSize: 960, format: format, block: tap)
      }
      next.connect(player, to: next.mainMixerNode,
        format: AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
      try next.start()
      self.engine = next
      self.player = player
      recording = input != nil
      NotificationCenter.default.addObserver(self, selector: #selector(lostRoute),
        name: AVAudioSession.interruptionNotification, object: session)
      NotificationCenter.default.addObserver(self, selector: #selector(lostRoute),
        name: AVAudioSession.mediaServicesWereResetNotification, object: session)
      NotificationCenter.default.addObserver(self, selector: #selector(lostRoute),
        name: .AVAudioEngineConfigurationChange, object: next)
      NotificationCenter.default.addObserver(self, selector: #selector(routeChanged),
        name: AVAudioSession.routeChangeNotification, object: session)
      NotificationCenter.default.addObserver(self, selector: #selector(sceneChanged(_:)),
        name: UIScene.willDeactivateNotification, object: nil)
      NotificationCenter.default.addObserver(self, selector: #selector(sceneChanged(_:)),
        name: UIApplication.didEnterBackgroundNotification, object: nil)
    } catch {
      shutdown()
      throw error
    }
  }

  nonisolated private static func makeTap(
    _ pcm: MirrorPCM, deliver: @escaping @MainActor (Data) -> Void, failed: @escaping @MainActor () -> Void
  ) -> AVAudioNodeTapBlock {
    let slots = DispatchSemaphore(value: 2)
    return { buffer, _ in
      do {
        try pcm.consume(buffer) { data in
          guard slots.wait(timeout: .now()) == .success else { return }
          Task { @MainActor in
            defer { slots.signal() }
            deliver(data)
          }
        }
      } catch { Task { @MainActor in failed() } }
    }
  }

  @objc nonisolated private func lostRoute() {
    Task { @MainActor [weak self] in self?.interrupted?() }
  }

  /// Capture is foreground-only: when the last active scene leaves, the input
  /// and its orange indicator end now instead of on the next failed write.
  /// The leaving scene is excluded because will-deactivate arrives before its
  /// state changes; another active scene of this app still keeps capture.
  @objc nonisolated private func sceneChanged(_ note: Notification) {
    let leaving = note.object as? UIScene
    Task { @MainActor [weak self] in
      guard let self else { return }
      let active = UIApplication.shared.connectedScenes.contains {
        $0.activationState == .foregroundActive && $0 !== leaving
      }
      if !active { interrupted?() }
    }
  }

  /// The device the sound was on went away (headphones unplugged, Bluetooth
  /// lost): the system would move it to the speaker. A media app ends it
  /// instead. Other reasons (a new device, our own category change) keep the
  /// engine, and an engine reconfiguration is already `lostRoute`.
  @objc nonisolated private func routeChanged(_ note: Notification) {
    let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
    guard raw == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
    Task { @MainActor [weak self] in self?.interrupted?() }
  }

  private func halt() {
    NotificationCenter.default.removeObserver(self)
    if recording { engine?.inputNode.removeTap(onBus: 0) }
    engine?.stop()
    player?.stop()
    recording = false
    engine = nil
    player = nil
    queued = 0
  }

  private func shutdown() {
    halt()
    guard let previous else { return }
    self.previous = nil
    let session = AVAudioSession.sharedInstance()
    try? session.setActive(false, options: .notifyOthersOnDeactivation)
    try? session.setCategory(previous.0, mode: previous.1, options: previous.2)
  }
}
#endif
