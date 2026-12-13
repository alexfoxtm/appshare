package android.content

import android.database.Cursor
import android.net.Uri
import java.io.InputStream
import java.io.OutputStream

/** Minimal in-memory stand-in for the two ContentResolver calls the picker makes. */
class ContentResolver {
  companion object {
    const val SCHEME_CONTENT: String = "content"
  }

  var openInput: ((Uri) -> InputStream?)? = null
  var openOutput: ((Uri, String) -> OutputStream?)? = null
  var queryRows: ((Uri) -> Cursor?)? = null

  fun openInputStream(uri: Uri): InputStream? = openInput?.invoke(uri)

  fun openOutputStream(uri: Uri, mode: String): OutputStream? = openOutput?.invoke(uri, mode)

  fun query(
    uri: Uri,
    projection: Array<String>?,
    selection: String?,
    selectionArgs: Array<String>?,
    sortOrder: String?,
  ): Cursor? = queryRows?.invoke(uri)
}

abstract class Context {
  abstract val contentResolver: ContentResolver
}
