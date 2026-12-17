package expo.modules.appsharemirror

import android.content.Intent
import android.os.Build
import android.provider.MediaStore

/**
 * The system pickers the Files screen offers. Photos are images and videos,
 * as on the iPhone; none of these needs a permission, only the read grant the
 * picker returns with each URI.
 */
internal object HomeFilePicker {
  fun photos(sdk: Int): Intent =
    if (sdk >= Build.VERSION_CODES.TIRAMISU) {
      Intent(MediaStore.ACTION_PICK_IMAGES).apply {
        // The photo picker shows only photos and videos: */* offers both.
        type = "*/*"
        putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX, HomeFileWire.MAX_FILES)
      }
    } else {
      Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
        type = "*/*"
        addCategory(Intent.CATEGORY_OPENABLE)
        putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("image/*", "video/*"))
        putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
      }
    }

  fun files(): Intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
    type = "*/*"
    addCategory(Intent.CATEGORY_OPENABLE)
    putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
  }
}
