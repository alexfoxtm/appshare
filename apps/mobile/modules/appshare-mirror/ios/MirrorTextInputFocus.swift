import CoreGraphics
import Foundation

/// The Mac's text focus: whether the shared display or window
/// has editable text focused, and the caret's frame in that content's own
/// points (the space the Mac's pointer positions use). A report that leaves
/// text carries no frame.
struct MirrorTextInputFocus: Equatable {
  let editable: Bool
  let frame: CGRect?
}

/// Decodes the host's text-focus message `{"type":"textInputFocus",
/// "editable":…,"frame":{…}}` (`TextInputFocus.swift` on the Mac).
///
/// The wire kind is not bound here: the payload names itself with `type`, so
/// a kind this build's enum does not know yet is still routed to the focus
/// lane by its content. `namedByKind` is for a caller that already knows from
/// the kind: the host's own decoder then leaves `type` optional and ignores
/// it. Unknown extra keys are ignored, but every field read must be present
/// and well typed, and the payload is bounded, so a malformed or oversized
/// message changes nothing.
enum MirrorTextInputFocusDecoder {
  static let maxBytes = 512
  static let typeName = "textInputFocus"

  static func decode(_ payload: Data, namedByKind: Bool = false) -> MirrorTextInputFocus? {
    guard payload.count <= maxBytes,
      let object = try? JSONSerialization.jsonObject(with: payload),
      let message = object as? [String: Any],
      namedByKind || message["type"] as? String == typeName,
      let editable = boolean(message["editable"])
    else { return nil }
    // The focus is the claim; the frame only places the caret. A frame that
    // is present but malformed is dropped, never the focus itself, and a
    // report that leaves text keeps no frame.
    let frame = editable ? frame(message["frame"]) : nil
    return MirrorTextInputFocus(editable: editable, frame: frame)
  }

  private static func frame(_ value: Any?) -> CGRect? {
    guard let object = value as? [String: Any],
      let x = number(object["x"]),
      let y = number(object["y"]),
      let width = number(object["width"]),
      let height = number(object["height"]),
      // The Mac's own rule: a zero-side rectangle is legal, a negative side is not.
      width >= 0, height >= 0
    else { return nil }
    return CGRect(x: x, y: y, width: width, height: height)
  }

  /// A JSON boolean. NSNumber bridges 1 and 0 to Bool, so the type is checked
  /// as the JSON parser produced it, never by truthiness.
  private static func boolean(_ value: Any?) -> Bool? {
    guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID()
    else { return nil }
    return number.boolValue
  }

  /// A finite coordinate. JSON booleans bridge to NSNumber too, so a boolean
  /// is refused, and the bound keeps a hostile payload from claiming a frame
  /// far outside any display.
  private static func number(_ value: Any?) -> Double? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID()
    else { return nil }
    let double = number.doubleValue
    guard double.isFinite, abs(double) <= 1_000_000 else { return nil }
    return double
  }
}
