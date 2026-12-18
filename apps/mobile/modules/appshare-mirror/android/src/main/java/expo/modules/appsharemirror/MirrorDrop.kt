package expo.modules.appsharemirror

/**
 * What a drag onto the Mirror may become. The view reads the ClipData; every
 * decision is here so it can be checked without Android.
 */
internal object MirrorDrop {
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
   * without a URI is text, not a file; an empty URI is not a file either.
   */
  fun fileUris(uris: List<String?>): List<String> =
    uris.filterNotNull().filter { it.isNotEmpty() }.distinct()
}
