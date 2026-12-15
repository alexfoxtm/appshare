package expo.modules.appsharemirror

import android.content.Context
import android.view.ViewGroup

/**
 * Harness-owned stand-in for the Expo view, which needs ExpoModulesCore and a
 * device. The session test never touches a surface; MirrorPictureBinding only
 * names the type in surfaceHost, so a plain ViewGroup is all it needs.
 */
class AppShareMirrorView(context: Context) : ViewGroup(context) {
  override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {}
}
