import Foundation

/// The Mac's settings as kind 16 carries them, in the part a quality control
/// reads and confirms (`HostSettingsState`, StreamProtocol/HostSettings.swift).
///
/// `bitrate` is the target this connection's control sets: the home quality,
/// or the away one for a connection the Mac counts as away. `stream` is the
/// pipeline as it last started, so a change is confirmed by the target first
/// and by the running encoder when the Mac restarts it. Unknown fields are
/// ignored; a field this file reads with the wrong type rejects the whole
/// message, as Android's parser does.
struct MirrorHostSettings: Equatable {
  var bitrate: Int
  var maxFPS: Int
  var captureScale: Double
  var stream: MirrorRunningStream?
  var away: MirrorAwayQuality?
  /// Set only in the Mac's reply to one device's change: that change's token.
  var answering: Int?
  /// The values a device may pick, when this Mac says them. Nil means this
  /// build's copy of the Mac's menu choices, which is what earlier hosts offer.
  var choices: MirrorSettingsChoices?
}

/// The Mac's own menu choices, as a host that sends them lists them.
struct MirrorSettingsChoices: Equatable {
  var maxFPS: [Int]?
  var captureScale: [Double]?
  var bitrate: [Int]?
}

/// The pipeline as it runs: encoded pixels, rate and whole-Mbps target.
struct MirrorRunningStream: Equatable {
  var width: Int
  var height: Int
  var fps: Int
  var mbps: Int
}

/// The Mac's home and away qualities and which one this connection sets.
struct MirrorAwayQuality: Equatable {
  var homeBitrate: Int
  var awayBitrate: Int
  var thisConnectionAway: Bool
  var awayRunning: Bool
}

/// A bitrate no host may advertise: the same ceiling as Android's parser.
private let maxBitrate = 200_000_000

/// Value checks shared by the settings object and its advisory choices.
private func checked(_ value: Int, _ range: ClosedRange<Int>, _ key: String) throws -> Int {
  guard range.contains(value) else {
    throw DecodingError.dataCorrupted(
      .init(codingPath: [], debugDescription: "\(key) out of range: \(value)"))
  }
  return value
}

private func checkedScale(_ value: Double, _ key: String) throws -> Double {
  guard value.isFinite, value > 0 else {
    throw DecodingError.dataCorrupted(
      .init(codingPath: [], debugDescription: "\(key) is not a positive scale: \(value)"))
  }
  return value
}

private func checkedDistinct<T: Hashable>(_ values: [T]) -> [T] {
  var seen = Set<T>()
  return values.filter { seen.insert($0).inserted }
}

extension MirrorHostSettings: Decodable {
  private enum CodingKeys: String, CodingKey {
    case settings, stream, away, answering, choices
  }

  /// Only the fields a quality control reads; the host sends many more.
  private struct Settings: Decodable {
    var bitrate: Int
    var maxFPS: Int
    var captureScale: Double
  }

  /// A choices object as sent: every field optional and unvalidated.
  private struct RawChoices: Decodable {
    var maxFPS: [Int]?
    var captureScale: [Double]?
    var bitrate: [Int]?

    func validated() throws -> MirrorSettingsChoices {
      MirrorSettingsChoices(
        maxFPS: try maxFPS.map {
          try checkedDistinct($0.map { try checked($0, 1...1_000, "choices.maxFPS") })
        },
        captureScale: try captureScale.map {
          try checkedDistinct($0.map { try checkedScale($0, "choices.captureScale") })
        },
        bitrate: try bitrate.map {
          try checkedDistinct($0.map { try checked($0, 1...maxBitrate, "choices.bitrate") })
        })
    }
  }

  init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    let settings = try fields.decode(Settings.self, forKey: .settings)
    bitrate = try checked(settings.bitrate, 1...maxBitrate, "bitrate")
    maxFPS = try checked(settings.maxFPS, 1...1_000, "maxFPS")
    captureScale = try checkedScale(settings.captureScale, "captureScale")
    stream = try fields.decodeIfPresent(MirrorRunningStream.self, forKey: .stream)
    away = try fields.decodeIfPresent(MirrorAwayQuality.self, forKey: .away)
    answering = try fields.decodeIfPresent(Int.self, forKey: .answering)
      .map { try checked($0, 0...Int.max, "answering") }
    // Advisory: a malformed list is ignored rather than rejecting the
    // settings. An older host never sends it, and a newer shape must not cost
    // the device its whole quality section.
    choices = Self.decodeChoices(fields)
  }

  private static func decodeChoices(
    _ fields: KeyedDecodingContainer<CodingKeys>
  ) -> MirrorSettingsChoices? {
    guard let raw = try? fields.decodeIfPresent(RawChoices.self, forKey: .choices) else {
      return nil
    }
    return try? raw.validated()
  }
}

extension MirrorRunningStream: Decodable {
  private enum CodingKeys: String, CodingKey { case width, height, fps, mbps }

  init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    width = try checked(fields.decode(Int.self, forKey: .width), 0...16_384, "stream.width")
    height = try checked(fields.decode(Int.self, forKey: .height), 0...16_384, "stream.height")
    fps = try checked(fields.decode(Int.self, forKey: .fps), 1...1_000, "stream.fps")
    mbps = try checked(fields.decode(Int.self, forKey: .mbps), 0...100_000, "stream.mbps")
  }
}

extension MirrorAwayQuality: Decodable {
  private enum CodingKeys: String, CodingKey {
    case homeBitrate, awayBitrate, thisConnectionAway, awayRunning
  }

  init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    homeBitrate = try checked(
      fields.decode(Int.self, forKey: .homeBitrate), 1...maxBitrate, "away.homeBitrate")
    awayBitrate = try checked(
      fields.decode(Int.self, forKey: .awayBitrate), 1...maxBitrate, "away.awayBitrate")
    thisConnectionAway = try fields.decode(Bool.self, forKey: .thisConnectionAway)
    awayRunning = try fields.decode(Bool.self, forKey: .awayRunning)
  }
}

/// Parses a kind 16 payload. Nil when it is not the host's JSON.
func parseMirrorHostSettings(_ payload: Data) -> MirrorHostSettings? {
  try? JSONDecoder().decode(MirrorHostSettings.self, from: payload)
}

/// One stream field a device may change: the kind 17 key, how kind 16 reports
/// it, and the choices it may be set to.
enum MirrorQualityField: String, CaseIterable {
  case maxFPS
  case bitrate
  case captureScale

  /// The kind 17 key, as Android names it.
  var key: String { rawValue }

  /// This field's value in `settings`.
  func read(_ settings: MirrorHostSettings) -> Double {
    switch self {
    case .maxFPS: return Double(settings.maxFPS)
    case .bitrate: return Double(settings.bitrate)
    case .captureScale: return settings.captureScale
    }
  }

  /// What the Mac offers for this field: its own list when it sends one, else
  /// its menu's.
  func choices(of settings: MirrorHostSettings) -> [Double] {
    switch self {
    case .maxFPS: return settings.maxFPSChoices().map(Double.init)
    case .bitrate: return settings.bitrateChoices().map(Double.init)
    case .captureScale: return settings.captureScaleChoices()
    }
  }

  /// The exact value this field can send, or nil when `value` is not one.
  func exact(_ value: Double) -> Double? {
    switch self {
    case .maxFPS, .bitrate:
      guard value.isFinite, value.truncatingRemainder(dividingBy: 1) == 0,
        value >= 1, value < Double(Int.max)
      else { return nil }
      return value
    case .captureScale:
      return value.isFinite && value > 0 ? value : nil
    }
  }

  /// One kind 17 change naming this field alone.
  func change(to value: Double) -> MirrorSettingsChange {
    switch self {
    case .maxFPS: return MirrorSettingsChange(maxFPS: Int(value))
    case .bitrate: return MirrorSettingsChange(bitrate: Int(value))
    case .captureScale: return MirrorSettingsChange(captureScale: value)
    }
  }
}

/// Bitrate presets, per 60 fps: StreamProtocol's `QualityPreset` raw values,
/// ascending. They are what the Mac accepts from a device
/// (`SettingsChoices.bitrate`) and what the UI names.
let mirrorQualityPresets = [
  4_000_000, 8_000_000, 15_000_000, 25_000_000, 40_000_000, 80_000_000, 150_000_000,
]

/// `SettingsChoices.maxFPS`: a host that does not list its choices offers these.
let mirrorMaxFPSChoices = [60, 120]

/// `SettingsChoices.captureScale`: 2 = Retina, 1 = Standard.
let mirrorCaptureScaleChoices = [2.0, 1.0]

extension MirrorHostSettings {
  /// The frame rate limits this Mac offers: its own list when it sent one.
  func maxFPSChoices() -> [Int] {
    if let list = choices?.maxFPS, !list.isEmpty { return list }
    return mirrorMaxFPSChoices
  }

  /// The capture scales this Mac offers: its own list when it sent one.
  func captureScaleChoices() -> [Double] {
    if let list = choices?.captureScale, !list.isEmpty { return list }
    return mirrorCaptureScaleChoices
  }

  /// The bitrates this Mac offers: its own list when it sent one.
  func bitrateChoices() -> [Int] {
    if let list = choices?.bitrate, !list.isEmpty { return list }
    return mirrorQualityPresets
  }
}

/// One kind 17 `HostSettingsChange`: only the fields it names, plus the token
/// the Mac echoes as `answering`. Resolution, frame rate and bitrate never
/// ride together unless one change asks for them together; a quality pick
/// never resets the picture's size or restarts the connection.
struct MirrorSettingsChange: Equatable {
  var maxFPS: Int?
  var bitrate: Int?
  var captureScale: Double?

  var isEmpty: Bool { maxFPS == nil && bitrate == nil && captureScale == nil }
}

/// Encodes one kind 17 change; nil only for a token or change the wire cannot
/// carry (the session never asks with either).
func mirrorSettingsChange(token: Int, change: MirrorSettingsChange) -> Data? {
  guard token > 0, !change.isEmpty else { return nil }
  var object: [String: Any] = ["token": token]
  if let maxFPS = change.maxFPS { object["maxFPS"] = maxFPS }
  if let bitrate = change.bitrate { object["bitrate"] = bitrate }
  if let captureScale = change.captureScale { object["captureScale"] = captureScale }
  return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
}
