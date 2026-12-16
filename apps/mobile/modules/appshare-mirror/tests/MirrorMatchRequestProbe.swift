import Foundation

// Offline probe for the Match request size rule: only "Match this device"
// takes a size, the resting picture slot when JS laid one out and the live
// pane otherwise. It opens no view, socket or wire.

@main
private struct MirrorMatchRequestProbe {
  static func main() {
    let match = MirrorMirrorGrant.virtualDisplayID
    let studio = "22222222-2222-4222-8222-222222222222"
    let pane = MirrorGeometry.Size(width: 333, height: 444)
    let resting = MirrorGeometry.Size(width: 390, height: 700)

    // Only the virtual display takes a size.
    let matched = matchRequestWH(resting, pane: pane, for: match)
    precondition(matched?.w == 390 && matched?.h == 700)
    precondition(matchRequestWH(resting, pane: pane, for: studio) == nil)
    precondition(matchRequestWH(resting, pane: pane, for: nil) == nil)

    // The resting slot wins; the live pane is the fallback.
    let fallback = matchRequestWH(nil, pane: pane, for: match)
    precondition(fallback?.w == 333 && fallback?.h == 444)
    precondition(matchRequestWH(nil, pane: nil, for: match) == nil)

    // An unusable size composes nothing: the Mac keeps its refusal.
    for bad in [
      MirrorGeometry.Size(width: 0, height: 700),
      MirrorGeometry.Size(width: 390, height: 0),
      MirrorGeometry.Size(width: -1, height: 700),
      MirrorGeometry.Size(width: .infinity, height: 700),
      MirrorGeometry.Size(width: 390, height: .nan),
    ] {
      precondition(matchRequestWH(bad, pane: nil, for: match) == nil)
    }

    // Rounded and held to the wire bounds, the same rule as the viewport.
    let tiny = matchRequestWH(MirrorGeometry.Size(width: 0.4, height: 0.4), pane: nil, for: match)
    precondition(tiny?.w == 1 && tiny?.h == 1)
    let huge = matchRequestWH(
      MirrorGeometry.Size(width: 20_000, height: 16_384.4), pane: nil, for: match)
    precondition(huge?.w == 16384 && huge?.h == 16384)
    let exact = matchRequestWH(
      MirrorGeometry.Size(width: 390.5, height: 700.25), pane: nil, for: match)
    precondition(exact?.w == 391 && exact?.h == 700)

    // The input viewport still follows the drawn pane, never the Match size.
    let preferences = MirrorStreamPreferences(maxFrameRate: 0, maxStreamLongEdge: 0)!
    let viewport = mirrorViewportMessage(
      pane: pane, localCursor: true, displayFPS: 60, preferences: preferences)
    precondition(viewport.width == 333 && viewport.height == 444)

    print(
      "MIRROR MATCH REQUEST PROBE: display gate, resting slot, pane fallback, bounds and rounding passed"
    )
  }
}
