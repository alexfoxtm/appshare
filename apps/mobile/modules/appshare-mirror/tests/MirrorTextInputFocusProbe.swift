import Foundation

// Offline probe for the typed host text-focus decoder in
// MirrorTextInputFocus.swift: the payload names itself, so the wire kind is
// not bound here. Malformed, oversized or foreign messages change nothing,
// and a report that leaves text never carries a frame. No view, socket or
// session is opened:
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorTextInputFocus.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorTextInputFocusProbe.swift \
//     -o /tmp/MirrorTextInputFocusProbe && /tmp/MirrorTextInputFocusProbe

@main
private struct MirrorTextInputFocusProbe {
  private static var checks = 0

  static func main() {
    // Editable text with a caret: the frame crosses as points, negatives kept.
    check(
      decode(#"{"type":"textInputFocus","editable":true,"frame":{"x":120.5,"y":240,"width":300,"height":22}}"#)
        == MirrorTextInputFocus(editable: true, frame: CGRect(x: 120.5, y: 240, width: 300, height: 22)),
      "the caret frame is read in points")
    check(
      decode(#"{"type":"textInputFocus","editable":true,"frame":{"x":-40,"y":-12,"width":200,"height":18}}"#)
        == MirrorTextInputFocus(
          editable: true, frame: CGRect(x: -40, y: -12, width: 200, height: 18)),
      "a display left of the main one keeps negative points")

    // Editable without a frame still opens the keyboard; the frame is advisory.
    check(
      decode(#"{"type":"textInputFocus","editable":true}"#)
        == MirrorTextInputFocus(editable: true, frame: nil),
      "an editable report without a frame is accepted")

    // Leaving text: the frame is null, omitted, or dropped even when sent.
    check(
      decode(#"{"type":"textInputFocus","editable":false,"frame":null}"#)
        == MirrorTextInputFocus(editable: false, frame: nil), "a null frame on blur is fine")
    check(
      decode(#"{"type":"textInputFocus","editable":false}"#)
        == MirrorTextInputFocus(editable: false, frame: nil), "an omitted frame on blur is fine")
    check(
      decode(#"{"type":"textInputFocus","editable":false,"frame":{"x":1,"y":2,"width":3,"height":4}}"#)
        == MirrorTextInputFocus(editable: false, frame: nil), "a blur keeps no frame")

    // Unknown extra keys are ignored: a newer host may add metadata.
    check(
      decode(#"{"type":"textInputFocus","editable":true,"pad":"x","frame":{"x":0,"y":0,"width":1,"height":1}}"#)
        == MirrorTextInputFocus(editable: true, frame: CGRect(x: 0, y: 0, width: 1, height: 1)),
      "extra keys are ignored")

    // Foreign and malformed payloads are dropped, never guessed.
    check(decode(#"{"type":"cursorShape","editable":true}"#) == nil, "a foreign type is dropped")
    check(decode(#"{"type":"textInputFocus"}"#) == nil, "editable is required")
    check(decode(#"{"type":"textInputFocus","editable":"yes"}"#) == nil, "editable must be a bool")
    check(decode(#"{"type":"textInputFocus","editable":1}"#) == nil, "a number is not a bool")
    check(decode(#"{"editable":true}"#) == nil, "the type is required")
    check(decode("[]") == nil, "an array is not the message")
    check(decode("not json") == nil, "garbage is dropped")

    // A zero-side rectangle is legal on the wire, as the Mac's own rule says.
    check(
      decode(#"{"type":"textInputFocus","editable":true,"frame":{"x":0,"y":0,"width":0,"height":10}}"#)
        == MirrorTextInputFocus(
          editable: true, frame: CGRect(x: 0, y: 0, width: 0, height: 10)),
      "a zero width is still a frame")

    // A frame that is present but malformed is dropped; the focus survives.
    check(
      decode(#"{"type":"textInputFocus","editable":true,"frame":{"x":0,"y":0,"width":-2,"height":10}}"#)
        == MirrorTextInputFocus(editable: true, frame: nil), "a negative height is no frame")
    check(
      decode(#"{"type":"textInputFocus","editable":true,"frame":{"x":true,"y":0,"width":2,"height":10}}"#)
        == MirrorTextInputFocus(editable: true, frame: nil), "a boolean is not a coordinate")
    check(
      decode(#"{"type":"textInputFocus","editable":true,"frame":{"x":0,"y":0,"width":2}}"#)
        == MirrorTextInputFocus(editable: true, frame: nil), "an incomplete frame is no frame")
    check(
      decode(#"{"type":"textInputFocus","editable":true,"frame":{"x":9000000,"y":0,"width":2,"height":2}}"#)
        == MirrorTextInputFocus(editable: true, frame: nil), "an out-of-range coordinate is no frame")

    // The kind-named path: the type is optional and ignored there, exactly as
    // the host's own decoder reads it.
    check(
      decode(#"{"editable":true}"#, namedByKind: true)
        == MirrorTextInputFocus(editable: true, frame: nil),
      "a named kind needs no type")
    check(
      decode(#"{"type":"other","editable":false}"#, namedByKind: true)
        == MirrorTextInputFocus(editable: false, frame: nil),
      "a named kind ignores the type")
    check(decode(#"{"editable":true}"#) == nil, "the shape route needs the type")

    // The payload bound: exactly the cap decodes (padded with an extra key),
    // one byte more does not.
    let base = #"{"type":"textInputFocus","editable":true,"pad":""#
    let padded = base + String(repeating: "x", count: MirrorTextInputFocusDecoder.maxBytes - base.utf8.count - 2) + #""}"#
    check(padded.utf8.count == MirrorTextInputFocusDecoder.maxBytes, "the padded message is the cap")
    check(decode(padded) == MirrorTextInputFocus(editable: true, frame: nil), "the cap decodes")
    let over = base + String(repeating: "x", count: MirrorTextInputFocusDecoder.maxBytes - base.utf8.count - 1) + #""}"#
    check(over.utf8.count == MirrorTextInputFocusDecoder.maxBytes + 1, "the oversized message is over")
    check(decode(over) == nil, "one byte over the cap is dropped")

    print("MIRROR TEXT INPUT FOCUS PROBE: \(checks) assertions passed")
  }

  private static func decode(_ json: String, namedByKind: Bool = false) -> MirrorTextInputFocus? {
    MirrorTextInputFocusDecoder.decode(Data(json.utf8), namedByKind: namedByKind)
  }

  private static func check(_ ok: Bool, _ what: String) {
    checks += 1
    if !ok {
      print("FAIL: \(what)")
      exit(1)
    }
  }
}
