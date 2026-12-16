package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * IME deletion for one mirror editor: both InputConnection length APIs take
 * the same bounded path, a retired editor's request is dropped, and a handled
 * request always reports true.
 */
class MirrorImeDeletionTest {
  private val deletes = mutableListOf<Pair<Int, Int>>()
  private var current = true
  private val deleting = MirrorImeDeletion(
    current = { current },
    delete = { backspace, forward -> deletes += (backspace to forward) },
  )

  @Test
  fun bothApisForwardOneActionInEachDirection() {
    assertTrue(deleting.deleteSurroundingText(3, 2))
    assertTrue(deleting.deleteSurroundingTextInCodePoints(1, 4))

    assertEquals(listOf(3 to 2, 1 to 4), deletes)
  }

  @Test
  fun bothApisClampNegativeAndOverlongLengths() {
    deleting.deleteSurroundingText(-5, Int.MAX_VALUE)
    deleting.deleteSurroundingTextInCodePoints(Int.MAX_VALUE, -1)

    assertEquals(
      listOf(0 to MirrorImeDeletion.MAX_DELETES, MirrorImeDeletion.MAX_DELETES to 0),
      deletes,
    )
  }

  @Test
  fun bothApisDropARequestFromARetiredEditor() {
    current = false
    assertTrue(deleting.deleteSurroundingText(2, 1))
    assertTrue(deleting.deleteSurroundingTextInCodePoints(2, 1))
    assertTrue(deletes.isEmpty())

    current = true
    deleting.deleteSurroundingTextInCodePoints(1, 0)
    assertEquals(listOf(1 to 0), deletes)
  }

  @Test
  fun anEmptyPairIsStillHandedToTheHostOnce() {
    assertTrue(deleting.deleteSurroundingText(0, 0))
    assertTrue(deleting.deleteSurroundingTextInCodePoints(0, 0))

    assertEquals(listOf(0 to 0, 0 to 0), deletes)
  }
}
