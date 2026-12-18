import Foundation

// Offline probe for the screen-rate rule (issue #209): a session's own
// window's screen wins over Stage Manager's unordered connected scenes, the
// connected-scene fallbacks stay for a session without its window, and the
// ceiling is never under 30. It opens no view, socket or wire.

@main
private struct MirrorScreenRateProbe {
  static func main() {
    let ipad = 120
    let external = 60

    precondition(
      MirrorScreenRate.maximum(owning: ipad, foregroundActive: external, firstConnected: external)
        == ipad,
      "an iPad window ignores a foreground-active external scene")
    precondition(
      MirrorScreenRate.maximum(owning: external, foregroundActive: ipad, firstConnected: ipad)
        == external,
      "an external-display window ignores a foreground-active iPad scene")
    precondition(
      MirrorScreenRate.maximum(owning: external, foregroundActive: nil, firstConnected: ipad)
        == external,
      "a 60 Hz own screen wins even when another connected scene is first")
    precondition(
      MirrorScreenRate.maximum(owning: ipad, foregroundActive: nil, firstConnected: nil) == ipad,
      "the own screen is enough")

    // Before a window attaches, the old foreground-active then first-scene
    // rule is unchanged.
    precondition(
      MirrorScreenRate.maximum(owning: nil, foregroundActive: ipad, firstConnected: external)
        == ipad,
      "no owning scene: the foreground-active scene is used")
    precondition(
      MirrorScreenRate.maximum(owning: nil, foregroundActive: nil, firstConnected: external)
        == external,
      "no owning scene and no active scene: the first connected scene is used")
    precondition(
      MirrorScreenRate.maximum(owning: nil, foregroundActive: nil, firstConnected: nil) == 60,
      "no screen at all: 60")

    precondition(
      MirrorScreenRate.maximum(owning: 1, foregroundActive: 120, firstConnected: 120) == 30,
      "the ceiling is held to 30")
    precondition(
      MirrorScreenRate.maximum(owning: 29, foregroundActive: nil, firstConnected: nil) == 30,
      "29 is held to 30")
    precondition(
      MirrorScreenRate.maximum(owning: 60, foregroundActive: 120, firstConnected: 120) == 60,
      "60 stays 60")

    print("MIRROR SCREEN RATE PROBE: own screen, fallbacks, floor passed")
  }
}
