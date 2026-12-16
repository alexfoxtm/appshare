package expo.modules.appsharenetwork

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager

/**
 * The one camera-permission decision both the prompt and its action button
 * read. `asked` is this activity's own request; the system rationale is the
 * only other fact Android gives us, and its absence after a request is what
 * "blocked" means (the dialog would no longer show).
 */
internal object PairingCameraAccess {
  enum class Action { ALLOWED, REQUEST, SETTINGS }

  fun action(granted: Boolean, asked: Boolean, rationale: Boolean): Action = when {
    granted -> Action.ALLOWED
    !asked || rationale -> Action.REQUEST
    else -> Action.SETTINGS
  }

  fun action(activity: Activity, asked: Boolean): Action = action(
    granted = activity.checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED,
    asked = asked,
    rationale = activity.shouldShowRequestPermissionRationale(Manifest.permission.CAMERA),
  )
}
