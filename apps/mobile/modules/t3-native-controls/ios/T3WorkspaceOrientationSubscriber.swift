import ExpoModulesCore
import UIKit

public final class T3WorkspaceOrientationSubscriber: ExpoAppDelegateSubscriber {
  private static let hingeWindows = NSHashTable<UIWindow>.weakObjects()

  static func allowHingeOrientations(in window: UIWindow) {
    guard !hingeWindows.contains(window) else { return }
    hingeWindows.add(window)
    window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
  }

  /// A hinged window, or a display that is regular in both size classes, follows the device:
  /// nothing pins it to portrait, so no geometry request ever fights a Duo pose.
  static func rotatesFreely(_ window: UIWindow) -> Bool {
    if hingeWindows.contains(window) { return true }
    guard let display = window.windowScene?.screen.traitCollection else { return false }
    return display.horizontalSizeClass == .regular && display.verticalSizeClass == .regular
  }

  public func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
    guard let window else { return .portrait }
    if Self.hingeWindows.contains(window) { return .allButUpsideDown }
    if Self.rotatesFreely(window) {
      let orientations = Bundle.main.object(forInfoDictionaryKey: "UISupportedInterfaceOrientations~ipad") as? [String] ?? []
      return orientations == ["UIInterfaceOrientationPortrait"] ? .portrait : .all
    }
    return T3MirrorOrientationView.allowsMirror(in: window) ? .allButUpsideDown : .portrait
  }
}
