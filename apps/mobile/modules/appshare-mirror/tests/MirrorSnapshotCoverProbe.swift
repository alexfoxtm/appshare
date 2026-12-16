import UIKit

/// Offline probe for MirrorSnapshotCover. UIKit comes from Mac Catalyst:
///   tests/run-probes.sh --probe MirrorSnapshotCover
///
/// What only a device can prove is the part the probe cannot see: that iOS
/// snapshots the app between willResignActive and didEnterBackground, and that
/// the snapshot is this cover rather than the Mac's picture. The surface wires
/// the cover to those notifications; here the cover's own rule is checked:
/// it stays up for every inactive scene and comes down only for an active one.
@main
struct MirrorSnapshotCoverProbe {
  static var assertions = 0

  static func check(_ condition: Bool, _ label: String) {
    assertions += 1
    precondition(condition, label)
  }

  static func main() {
    let cover = MirrorSnapshotCover(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
    check(cover.isHidden, "a fresh cover is down")

    cover.cover()
    check(!cover.isHidden, "a resignation raises the cover")
    cover.cover()
    check(!cover.isHidden, "a repeat keeps it up")

    // failure: only an active scene may uncover; everything else keeps it up.
    let inactive: [(UIScene.ActivationState?, String)] = [
      (.foregroundInactive, "foreground inactive"),
      (.background, "background"),
      (.unattached, "unattached"),
      (nil, "no scene"),
    ]
    for (state, name) in inactive {
      cover.uncover(sceneState: state)
      check(!cover.isHidden, "\(name) keeps the cover")
    }

    cover.uncover(sceneState: .foregroundActive)
    check(cover.isHidden, "an active scene uncovers")

    cover.cover()
    check(!cover.isHidden, "the next resignation covers again")
    // failure: leaving the app unmounts the view, so the activation finds no
    // window; hosting it again must not leave the Mirror black.
    cover.uncover(sceneState: nil)
    cover.rehosted(sceneState: .foregroundActive)
    check(cover.isHidden, "a surface hosted again in an active scene is uncovered")
    cover.rehosted(sceneState: .foregroundInactive)
    check(!cover.isHidden, "a surface first hosted while inactive is covered")
    print("PASS mirror snapshot cover: raise, repeat, scene-gated uncover (\(assertions) assertions)")
  }
}
