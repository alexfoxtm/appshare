package android.provider

import android.net.Uri

object DocumentsContract {
  /** Only "/tree/..." paths model a directory grant; the probe never uses one. */
  fun isTreeUri(uri: Uri): Boolean = uri.path.startsWith("/tree/")
}

object OpenableColumns {
  const val DISPLAY_NAME: String = "_display_name"
  const val SIZE: String = "_size"
}
