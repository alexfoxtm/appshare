// Stand-in for the UIKit view, which needs ExpoModulesCore and cannot build in
// the offline Catalyst probe. UIKit itself exists on Catalyst, so this is a
// real UIView: bounds, window and superview behave as in the app. Every
// mirrored declaration below must keep matching AppShareMirrorView.swift;
// run-probes.sh fails loudly when one drifts.

import UIKit

final class AppShareMirrorView: UIView {
  enum ShareTarget: String {
    case screen, window
  }

  /// Every Show/Hide the session asked the view for, in order.
  var keyboardRequests: [Bool] = [] // stub-only: the probe reads what the session asked

  func prepareLiveHost(_ surface: MirrorPictureSurface, session: MirrorSession) {}

  func detach() {}

  func syncLivePictureGeometry() {}

  func inputModeChanged() {}

  func tapHIDKey(_ hidUsage: UInt32, modifiers: UInt32 = 0) -> Bool {
    false
  }

  func setControlKeyboard(_ visible: Bool) -> Bool {
    keyboardRequests.append(visible)
    return true
  }

  func clearControlInput() {}
}
