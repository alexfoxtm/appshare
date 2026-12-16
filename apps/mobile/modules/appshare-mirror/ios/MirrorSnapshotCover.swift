import UIKit

/// The opaque cover that stands in for the Mac's picture while the app is not
/// active, so the app-switcher snapshot never shows the Mac's screen.
///
/// iOS takes that snapshot between `willResignActive` and
/// `didEnterBackground`, too early for a React render: only a synchronous
/// native cover is up in time. The notification shade resigns active the same
/// way and cannot be told apart at that moment, so it is covered too, and
/// uncovered as soon as the app is active again.
final class MirrorSnapshotCover: UIView {
  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .black
    isHidden = true
    isUserInteractionEnabled = false
    isAccessibilityElement = false
    accessibilityElementsHidden = true
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  /// Raises the cover before the snapshot. A repeat is not a second cover.
  func cover() {
    isHidden = false
  }

  /// Lowers the cover only for an active scene: while this scene is inactive,
  /// its snapshot must stay covered even if another scene activates first.
  func uncover(sceneState: UIScene.ActivationState?) {
    guard sceneState == .foregroundActive else { return }
    isHidden = true
  }

  /// A surface hosted again takes its new window's state: while it had no
  /// window, no activation could lower the cover raised on the way out.
  func rehosted(sceneState: UIScene.ActivationState?) {
    isHidden = sceneState == .foregroundActive
  }
}
