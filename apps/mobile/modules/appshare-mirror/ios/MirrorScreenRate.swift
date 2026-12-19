import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Which screen's maximum frame rate a Mirror session reads (issue #209).
/// In Stage Manager an iPad window and an external-display window are both
/// foreground-active, and `connectedScenes` is an unordered set: the session's
/// own window's screen must win over the app's other scenes.
enum MirrorScreenRate {
  /// The lowest rate a screen's ceiling is held to.
  static let floor = 30
  /// The rate assumed before any screen is known.
  static let assumed = 60

  /// A screen's ceiling: this session's own window's screen (`owning`), else a
  /// foreground-active connected scene's, else the first connected scene's,
  /// else 60. Never under 30.
  static func maximum(owning: Int?, foregroundActive: Int?, firstConnected: Int?) -> Int {
    max(floor, owning ?? foregroundActive ?? firstConnected ?? assumed)
  }

  #if canImport(UIKit)
  /// The app's key window: the one the person is acting in when a call runs
  /// before its Mirror view is mounted.
  @MainActor
  static var keyWindow: UIWindow? {
    UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap(\.windows)
      .first { $0.isKeyWindow }
  }

  /// `maximum` for one window: its own screen first, then the app's connected
  /// scenes. A nil window falls back to the key window, so a call made from a
  /// screen before its Mirror view mounts still reads the screen it is on.
  @MainActor
  static func maximum(of window: UIWindow?) -> Int {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let active = scenes.first { $0.activationState == .foregroundActive }
    return maximum(
      owning: (window ?? keyWindow)?.screen.maximumFramesPerSecond,
      foregroundActive: active?.screen.maximumFramesPerSecond,
      firstConnected: scenes.first?.screen.maximumFramesPerSecond)
  }
  #endif
}
