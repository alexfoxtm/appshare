package android.net

/** Minimal content URI: the picker only reads [scheme] and [authority]. */
class Uri(val scheme: String?, val authority: String?, val path: String) {
  companion object {
    fun content(authority: String, path: String): Uri = Uri("content", authority, path)
  }

  override fun toString(): String = "$scheme://$authority$path"
}
