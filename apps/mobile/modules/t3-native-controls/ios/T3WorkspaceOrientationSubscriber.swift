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

  /// A hinged window, or one UIKit already lays out at regular width, follows the device:
  /// nothing pins it to portrait, so no geometry request ever fights a Duo pose.
  /// Regular width is a size class, not an iPad: the Duo's outer display is compact.
  static func rotatesFreely(_ window: UIWindow) -> Bool {
    if followsHinge(window) { return true }
    return window.traitCollection.horizontalSizeClass == .regular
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
