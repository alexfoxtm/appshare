package expo.modules.appsharemirror

/**
 * What a drag onto the Mirror may become. The view reads the ClipData; every
 * decision is here so it can be checked without Android.
 */
internal object MirrorDrop {
  /**
   * The MIME types of one drag, in the order the platform lists them. A
   * ClipDescription has no list of its own, only a count and a getter.
   */
  fun mimeTypes(count: Int, typeAt: (Int) -> String?): List<String> =
    (0 until count).mapNotNull(typeAt)

  /**
   * A drag is offered to the Mirror whenever it carries a type: the drop is
   * where the items are read. A text drag is offered too, because a text file
   * arrives as text/plain with a URI item, and only the URI decides.
   */
  fun accepts(mimeTypes: List<String>?): Boolean = !mimeTypes.isNullOrEmpty()

  /** The picture highlights for a drag that may carry a file, never for text. */
  fun highlights(mimeTypes: List<String>?): Boolean =
    mimeTypes != null && mimeTypes.any { !it.startsWith("text/") }

  /**
   * The file items of one drop, in clip order and without duplicates. An item
   * without a URI is text, and only a content URI is a file: a file:// or
   * http(s) path is never opened for another app's drag.
   */
  fun fileUris(uris: List<String?>): List<String> =
    uris.filterNotNull().filter { it.startsWith("content://") }.distinct()
}
