import Foundation

// Offline probe for the Match request size rule: only "Match this device"
// takes a size, and it is the device's resting slot, never the IME-shrunk
// pane. It opens no view, socket or wire:
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorGeometry.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorTransport.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorControlConsent.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorPicturePolicy.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorMatchRequestProbe.swift \
//     -o /tmp/MirrorMatchRequestProbe && /tmp/MirrorMatchRequestProbe

@main
private struct MirrorMatchRequestProbe {
  static func main() {
    let match = MirrorMirrorGrant.virtualDisplayID
    let studio = "22222222-2222-4222-8222-222222222222"
    let size = MirrorGeometry.Size(width: 390, height: 700)

    // Only the virtual display takes a size.
    let matched = matchRequestWH(size, for: match)
    precondition(matched?.w == 390 && matched?.h == 700)
    precondition(matchRequestWH(size, for: studio) == nil)
    precondition(matchRequestWH(size, for: nil) == nil)

    // Absent and unusable sizes compose nothing: the Mac keeps its default.
    precondition(matchRequestWH(nil, for: match) == nil)
    for bad in [
      MirrorGeometry.Size(width: 0, height: 700),
      MirrorGeometry.Size(width: 390, height: 0),
      MirrorGeometry.Size(width: -1, height: 700),
      MirrorGeometry.Size(width: .infinity, height: 700),
      MirrorGeometry.Size(width: 390, height: .nan),
    ] {
      precondition(matchRequestWH(bad, for: match) == nil)
    }

    // Rounded and held to the wire bounds, the same rule as the viewport.
    let tiny = matchRequestWH(MirrorGeometry.Size(width: 0.4, height: 0.4), for: match)
    precondition(tiny?.w == 1 && tiny?.h == 1)
    let huge = matchRequestWH(MirrorGeometry.Size(width: 20_000, height: 16_384.4), for: match)
    precondition(huge?.w == 16384 && huge?.h == 16384)
    let exact = matchRequestWH(MirrorGeometry.Size(width: 390.5, height: 700.25), for: match)
    precondition(exact?.w == 391 && exact?.h == 700)
    print("MIRROR MATCH REQUEST PROBE: display gate, absent, bounds and rounding passed")
  }
}
