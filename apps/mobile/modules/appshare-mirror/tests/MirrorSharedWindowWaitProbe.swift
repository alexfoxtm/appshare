import Foundation

/// Offline probe for MirrorSharedWindowWait (kind 225): a named reason
/// decodes, the host's nil reason (`{}`) is the window back, and an unknown
/// reason or a malformed body is no message at all, so the last known wait
/// stands instead of being cleared by a guess. It opens nothing.
@main
struct MirrorSharedWindowWaitProbe {
  private static func decode(_ json: String) -> MirrorSharedWindowWait? {
    try? JSONDecoder().decode(MirrorSharedWindowWait.self, from: Data(json.utf8))
  }

  static func main() {
    precondition(decode(#"{"reason":"minimized"}"#)?.reason == .minimized)
    precondition(decode(#"{"reason":"otherSpace"}"#)?.reason == .otherSpace)
    precondition(decode(#"{"reason":"appHidden"}"#)?.reason == .appHidden)
    // The host encodes a nil reason as an absent key: the window is back.
    let back = decode("{}")
    precondition(back != nil && back?.reason == nil)
    // A newer Mac's reason or a broken body is no message: the last word
    // stands, exactly like a kind this build does not know.
    precondition(decode(#"{"reason":"fullscreen"}"#) == nil)
    precondition(decode(#"{"reason":7}"#) == nil)
    precondition(decode("not json") == nil)
    print("PASS kind 225 decodes a reason, a return, and ignores what it does not know")
  }
}
