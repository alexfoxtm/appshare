package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MirrorDropTest {
  @Test
  fun aDragsTypesAreReadFromItsCountAndGetter() {
    val types = listOf("image/png", "text/plain")
    assertEquals(types, MirrorDrop.mimeTypes(types.size, types::getOrNull))
    // No description and an empty description both offer nothing.
    assertEquals(emptyList<String>(), MirrorDrop.mimeTypes(0) { "image/png" })
    // A type the platform leaves empty is skipped, never a blank entry.
    assertEquals(listOf("image/png"), MirrorDrop.mimeTypes(2) { if (it == 0) null else "image/png" })
  }

  @Test
  fun onlyADragWithATypeIsOffered() {
    assertFalse(MirrorDrop.accepts(null))
    assertFalse(MirrorDrop.accepts(emptyList()))
    assertTrue(MirrorDrop.accepts(listOf("image/png")))
    // A text file arrives as text, and only the URI at the drop decides.
    assertTrue(MirrorDrop.accepts(listOf("text/plain")))
  }

  @Test
  fun textIsNeverHighlightedButAFileIs() {
    assertFalse(MirrorDrop.highlights(null))
    assertFalse(MirrorDrop.highlights(emptyList()))
    assertFalse(MirrorDrop.highlights(listOf("text/plain", "text/html")))
    assertTrue(MirrorDrop.highlights(listOf("text/plain", "image/png")))
    assertTrue(MirrorDrop.highlights(listOf("*/*")))
  }

  @Test
  fun aDropKeepsOnlyFileUrisInOrderAndOnce() {
    assertEquals(
      listOf("content://a/1.jpg", "content://a/2.jpg"),
      MirrorDrop.fileUris(
        listOf("content://a/1.jpg", null, "content://a/2.jpg", "content://a/1.jpg", ""),
      ),
    )
    // Plain text has no URI: nothing to send.
    assertEquals(emptyList<String>(), MirrorDrop.fileUris(listOf(null, "")))
  }

  @Test
  fun aDropNeverOpensANonContentUri() {
    // Another app may drag a private path or a link; only a provider URI is a file.
    assertEquals(
      listOf("content://media/1.jpg"),
      MirrorDrop.fileUris(
        listOf(
          "file:///data/user/0/com.example/files/secret.db",
          "content://media/1.jpg",
          "https://example.com/a.jpg",
          "android.resource://com.example/drawable/icon",
        ),
      ),
    )
  }
}
