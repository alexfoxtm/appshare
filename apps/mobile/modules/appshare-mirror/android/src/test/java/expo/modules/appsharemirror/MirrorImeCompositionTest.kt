package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The held IME composition of one mirror editor: compose then finish delivers
 * exactly once, invalidation or a retired editor drops it, and an explicit
 * commit replaces it.
 */
class MirrorImeCompositionTest {
  private val delivered = mutableListOf<String>()
  private var current = true
  private val composition = MirrorImeComposition(
    current = { current },
    deliver = { delivered += it.toString() },
  )

  @Test
  fun composedTextIsDeliveredOnceWhenTheCompositionFinishes() {
    composition.setComposingText("にほん")
    composition.finishComposingText()
    composition.finishComposingText()

    assertEquals(listOf("にほん"), delivered)
  }

  @Test
  fun invalidationDropsTheHeldComposition() {
    composition.setComposingText("abc")
    composition.discard()
    composition.finishComposingText()

    assertTrue(delivered.isEmpty())
  }

  @Test
  fun aRetiredEditorNeverDelivers() {
    composition.setComposingText("abc")
    current = false
    composition.finishComposingText()
    current = true
    composition.finishComposingText()

    assertTrue(delivered.isEmpty())
  }

  @Test
  fun anExplicitCommitReplacesTheCompositionAndIsDeliveredOnce() {
    composition.setComposingText("ab")
    composition.commitText("abc")
    composition.finishComposingText()

    assertEquals(listOf("abc"), delivered)
  }

  @Test
  fun theLastCompositionWins() {
    composition.setComposingText("a")
    composition.setComposingText("ab")
    composition.finishComposingText()

    assertEquals(listOf("ab"), delivered)
  }
}
