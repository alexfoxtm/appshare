package sill.android

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings

internal const val PERMISSION_ALLOWED_COLOR = 0xff76df91.toInt()

internal enum class ViewerPermission(val platformName: String, val title: String, val reason: String) {
    CAMERA(Manifest.permission.CAMERA, "Camera", "AppShare uses the camera to scan the pairing code on your Mac."),
    MICROPHONE(Manifest.permission.RECORD_AUDIO, "Microphone", "AppShare uses the microphone when you start voice chat or share it with a Mac app.");

    fun action(activity: Activity): PermissionAction {
        val granted = activity.checkSelfPermission(platformName) == PackageManager.PERMISSION_GRANTED
        val prefs = activity.getSharedPreferences("viewer-permissions", Activity.MODE_PRIVATE)
        val denied = prefs.getBoolean(platformName, false)
        if (granted && denied) prefs.edit().remove(platformName).apply()
        return permissionAction(granted, denied, activity.shouldShowRequestPermissionRationale(platformName))
    }

    fun recordResult(activity: Activity, granted: Boolean) {
        activity.getSharedPreferences("viewer-permissions", Activity.MODE_PRIVATE)
            .edit().putBoolean(platformName, !granted).apply()
    }
}

internal enum class PermissionAction(val button: String?) {
    ALLOWED(null),
    REQUEST("Allow"),
    SETTINGS("Open Settings"),
}

internal fun permissionAction(granted: Boolean, previouslyDenied: Boolean, showRationale: Boolean) = when {
    granted -> PermissionAction.ALLOWED
    previouslyDenied && !showRationale -> PermissionAction.SETTINGS
    else -> PermissionAction.REQUEST
}

internal fun Activity.openPermissionSettings() {
    startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null)))
}
