import CoreFoundation
import Foundation

/// The Mac's settings as kind 16 carries them, in the part a quality control
/// reads and confirms (`HostSettingsState`, StreamProtocol/HostSettings.swift).
///
/// `bitrate` is the target this connection's control sets: the home quality,
/// or the away one for a connection the Mac counts as away. `stream` is the
/// pipeline as it last started, so a change is confirmed by the target first
/// and by the running encoder when the Mac restarts it. Unknown fields are
/// ignored; a field this file reads with the wrong type rejects the whole
/// message, as Swift's decoder does on the host.
struct MirrorHostSettings: Equatable {
  var bitrate: Int
  var maxFPS: Int
  var captureScale: Double
  var stream: MirrorRunningStream?
  var away: MirrorAwayQuality?
  /// Set only in the Mac's reply to one device's change: that change's token.
  var answering: Int?
  /// The values a device may pick, when this Mac says them. It is an optional
  /// later field: nil means this build's copy of the Mac's menu choices
  /// (`MirrorSettingsChoices`), which is what hosts before it offer.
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

/// One stream field a device may change: the kind 17 key, how kind 16 reports
/// it, and the choices it may be set to.
enum MirrorQualityField: String, CaseIterable {
  case maxFPS
  case bitrate
  case captureScale

  /// This field's value in `settings`.
  func read(_ settings: MirrorHostSettings) -> Double {
    switch self {
    case .maxFPS: return Double(settings.maxFPS)
    case .bitrate: return Double(settings.bitrate)
    case .captureScale: return settings.captureScale
    }
  }

  /// What the Mac offers for this field: its own list when it sends one,
  /// else its menu's.
  func choices(in settings: MirrorHostSettings) -> [Double] {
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
        value >= 1, value <= Double(Int.max)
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
/// (`SettingsChoices.bitrate`) and what the UI names. Kept here beside the
/// parser so one list serves validation and the payload.
let mirrorQualityPresets: [Int] = [
  4_000_000, 8_000_000, 15_000_000, 25_000_000, 40_000_000, 80_000_000, 150_000_000,
]

/// `SettingsChoices.maxFPS`: a host that does not list its choices offers these.
let mirrorMaxFPSChoices: [Int] = [60, 120]

/// `SettingsChoices.captureScale`: 2 = Retina, 1 = Standard.
let mirrorCaptureScaleChoices: [Double] = [2.0, 1.0]

extension MirrorHostSettings {
  /// The frame rate limits this Mac offers: its own list when it sent one.
  func maxFPSChoices() -> [Int] {
    choices?.maxFPS.flatMap { $0.isEmpty ? nil : $0 } ?? mirrorMaxFPSChoices
  }

  /// The capture scales this Mac offers: its own list when it sent one.
  func captureScaleChoices() -> [Double] {
    choices?.captureScale.flatMap { $0.isEmpty ? nil : $0 } ?? mirrorCaptureScaleChoices
  }

  /// The bitrates this Mac offers: its own list when it sent one.
  func bitrateChoices() -> [Int] {
    choices?.bitrate.flatMap { $0.isEmpty ? nil : $0 } ?? mirrorQualityPresets
  }
}

/// One kind 17 `HostSettingsChange`: only the fields it names, plus the token
/// the Mac echoes as `answering`. Resolution, frame rate and bitrate never
/// ride together unless one change asks for them together; a quality pick
/// never resets the picture's size or restarts the connection.
struct MirrorSettingsChange: Encodable, Equatable {
  var maxFPS: Int?
  var bitrate: Int?
  var captureScale: Double?

  var isEmpty: Bool { maxFPS == nil && bitrate == nil && captureScale == nil }
}

enum MirrorSettingsChangeError: Error, Equatable {
  case invalidToken
  case emptyChange
}

/// Composes the kind 17 payload. Only the named fields are encoded; the
/// synthesized encoder omits the nil ones.
func mirrorSettingsChange(token: Int, change: MirrorSettingsChange) throws -> Data {
  guard token > 0 else { throw MirrorSettingsChangeError.invalidToken }
  guard !change.isEmpty else { throw MirrorSettingsChangeError.emptyChange }
  return try JSONEncoder().encode(MirrorSettingsChangeWire(token: token, change: change))
}

private struct MirrorSettingsChangeWire: Encodable {
  let token: Int
  let change: MirrorSettingsChange

  enum CodingKeys: String, CodingKey {
    case token, maxFPS, bitrate, captureScale
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(token, forKey: .token)
    try container.encodeIfPresent(change.maxFPS, forKey: .maxFPS)
    try container.encodeIfPresent(change.bitrate, forKey: .bitrate)
    try container.encodeIfPresent(change.captureScale, forKey: .captureScale)
  }
}

private let mirrorMaxBitrate = 200_000_000

/// Parses a kind 16 payload. Nil when it is not the host's JSON.
func parseMirrorHostSettings(_ payload: Data) -> MirrorHostSettings? {
  guard let object = try? JSONSerialization.jsonObject(with: payload),
    let root = object as? [String: Any]
  else { return nil }
  do {
    let settings = try settingsObject(root, "settings")
    return MirrorHostSettings(
      bitrate: try settingsInt(settings, "bitrate", 1, mirrorMaxBitrate),
      maxFPS: try settingsInt(settings, "maxFPS", 1, 1_000),
      captureScale: try settingsScale(settings, "captureScale"),
      stream: try settingsObjectOrNull(root, "stream").map {
        MirrorRunningStream(
          width: try settingsInt($0, "width", 0, 16_384),
          height: try settingsInt($0, "height", 0, 16_384),
          fps: try settingsInt($0, "fps", 1, 1_000),
          mbps: try settingsInt($0, "mbps", 0, 100_000))
      },
      away: try settingsObjectOrNull(root, "away").map {
        MirrorAwayQuality(
          homeBitrate: try settingsInt($0, "homeBitrate", 1, mirrorMaxBitrate),
          awayBitrate: try settingsInt($0, "awayBitrate", 1, mirrorMaxBitrate),
          thisConnectionAway: try settingsBoolean($0, "thisConnectionAway"),
          awayRunning: try settingsBoolean($0, "awayRunning"))
      },
      answering: try settingsIntOrNull(root, "answering"),
      // Advisory, so a malformed list is ignored rather than rejecting the
      // settings: an older host never sends it and a newer shape must not
      // cost the device its whole quality section.
      choices: try settingsObjectOrNull(root, "choices").flatMap(mirrorSettingsChoices))
  } catch {
    return nil
  }
}

private func mirrorSettingsChoices(_ json: [String: Any]) -> MirrorSettingsChoices? {
  do {
    return MirrorSettingsChoices(
      maxFPS: try settingsIntArrayOrNull(json, "maxFPS", 1, 1_000),
      captureScale: try settingsScaleArrayOrNull(json, "captureScale"),
      bitrate: try settingsIntArrayOrNull(json, "bitrate", 1, mirrorMaxBitrate))
  } catch {
    return nil
  }
}

private enum MirrorHostSettingsError: Error {
  case malformed(String)
}

private func settingsObject(_ json: [String: Any], _ key: String) throws -> [String: Any] {
  guard let object = json[key] as? [String: Any] else {
    throw MirrorHostSettingsError.malformed("not an object: \(key)")
  }
  return object
}

private func settingsObjectOrNull(_ json: [String: Any], _ key: String) throws -> [String: Any]? {
  guard let value = json[key], !(value is NSNull) else { return nil }
  return try settingsObject(json, key)
}

/// JSON booleans bridge to NSNumber too; a boolean is never a number here.
private func settingsNumber(_ json: [String: Any], _ key: String) throws -> Double {
  guard let number = json[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
    throw MirrorHostSettingsError.malformed("not a number: \(key)")
  }
  return number.doubleValue
}

private func settingsInt(_ json: [String: Any], _ key: String, _ minimum: Int, _ maximum: Int)
  throws -> Int
{
  let exact = try settingsNumber(json, key)
  guard exact.isFinite, exact.truncatingRemainder(dividingBy: 1) == 0,
    exact >= Double(minimum), exact <= Double(maximum)
  else { throw MirrorHostSettingsError.malformed("not in range: \(key)") }
  return Int(exact)
}

private func settingsIntOrNull(_ json: [String: Any], _ key: String) throws -> Int? {
  guard let value = json[key], !(value is NSNull) else { return nil }
  return try settingsInt(json, key, 0, Int.max)
}

private func settingsBoolean(_ json: [String: Any], _ key: String) throws -> Bool {
  guard let number = json[key] as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
    throw MirrorHostSettingsError.malformed("not a boolean: \(key)")
  }
  return number.boolValue
}

private func settingsScale(_ json: [String: Any], _ key: String) throws -> Double {
  let value = try settingsNumber(json, key)
  guard value.isFinite, value > 0 else {
    throw MirrorHostSettingsError.malformed("not a positive scale: \(key)")
  }
  return value
}

private func settingsIntArrayOrNull(
  _ json: [String: Any], _ key: String, _ minimum: Int, _ maximum: Int
) throws -> [Int]? {
  guard let value = json[key], !(value is NSNull) else { return nil }
  guard let array = value as? [Any] else {
    throw MirrorHostSettingsError.malformed("not an array: \(key)")
  }
  var seen = Set<Int>()
  var result: [Int] = []
  for element in array {
    guard let number = element as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
      throw MirrorHostSettingsError.malformed("not a number: \(key)")
    }
    let exact = number.doubleValue
    guard exact.isFinite, exact.truncatingRemainder(dividingBy: 1) == 0,
      exact >= Double(minimum), exact <= Double(maximum)
    else { throw MirrorHostSettingsError.malformed("not in range: \(key)") }
    let value = Int(exact)
    if seen.insert(value).inserted { result.append(value) }
  }
  return result
}

private func settingsScaleArrayOrNull(_ json: [String: Any], _ key: String) throws -> [Double]? {
  guard let value = json[key], !(value is NSNull) else { return nil }
  guard let array = value as? [Any] else {
    throw MirrorHostSettingsError.malformed("not an array: \(key)")
  }
  var seen = Set<Double>()
  var result: [Double] = []
  for element in array {
    guard let number = element as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
      throw MirrorHostSettingsError.malformed("not a number: \(key)")
    }
    let exact = number.doubleValue
    guard exact.isFinite, exact > 0 else {
      throw MirrorHostSettingsError.malformed("not a positive scale: \(key)")
    }
    if seen.insert(exact).inserted { result.append(exact) }
  }
  return result
}
