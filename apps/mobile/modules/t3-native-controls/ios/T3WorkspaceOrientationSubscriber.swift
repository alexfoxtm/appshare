import ExpoModulesCore
import UIKit

public final class T3WorkspaceOrientationSubscriber: ExpoAppDelegateSubscriber {
  private static let hingeWindows = NSHashTable<UIWindow>.weakObjects()

  static func allowHingeOrientations(in window: UIWindow) {
    guard !hingeWindows.contains(window) else { return }
    hingeWindows.add(window)
    window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
  }

  static func followsHinge(_ window: UIWindow) -> Bool {
    hingeWindows.contains(window)
  }

  /// The short side below which a window takes the phone's grammar. The Mirror layout
  /// uses the same fallback when a size class is missing.
  private static let compactWindowShortSide: CGFloat = 600

  /// A hinged window, or a tablet-sized regular-width window, follows the device:
  /// nothing pins it to portrait, so no geometry request ever fights a Duo pose.
  /// A compact-width window keeps the portrait lock, and regular width alone is not
  /// an iPad: a Max phone in landscape is regular but still phone-sized.
  static func rotatesFreely(_ window: UIWindow) -> Bool {
    if followsHinge(window) { return true }
    guard window.traitCollection.horizontalSizeClass == .regular else { return false }
    let bounds = window.bounds
    return min(bounds.width, bounds.height) >= compactWindowShortSide
  }

  public func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
    guard let window else { return .portrait }
    if Self.rotatesFreely(window) { return Self.declaredOrientations() }
    return T3MirrorOrientationView.allowsMirror(in: window) ? .allButUpsideDown : .portrait
  }

  /// The app's own orientations, read without assuming a regular-width window is an iPad.
  private static func declaredOrientations() -> UIInterfaceOrientationMask {
    let names = Bundle.main.object(forInfoDictionaryKey: "UISupportedInterfaceOrientations") as? [String] ?? []
    var mask: UIInterfaceOrientationMask = []
    for name in names {
      switch name {
      case "UIInterfaceOrientationPortrait": mask.insert(.portrait)
      case "UIInterfaceOrientationPortraitUpsideDown": mask.insert(.portraitUpsideDown)
      case "UIInterfaceOrientationLandscapeLeft": mask.insert(.landscapeLeft)
      case "UIInterfaceOrientationLandscapeRight": mask.insert(.landscapeRight)
      default: break
      }
    }
    return mask.isEmpty ? .allButUpsideDown : mask
  }
}
