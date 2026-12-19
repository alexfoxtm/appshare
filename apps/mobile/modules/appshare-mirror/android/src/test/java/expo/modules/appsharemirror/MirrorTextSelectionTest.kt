package expo.modules.appsharemirror

import android.graphics.Bitmap
import android.graphics.Rect
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * The Select text bridge: reading order, the one-still rule and the
 * generation fence that keeps a late read off a newer still. The same vectors
 * as the iOS MirrorTextSelectionProbe, where the frame rules are the ones a
 * device cannot prove.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
@OptIn(ExperimentalCoroutinesApi::class)
class MirrorTextSelectionTest {
  private fun frame(): Bitmap = Bitmap.createBitmap(1, 1, Bitmap.Config.ARGB_8888)

  @Test
  fun `reading order keeps lines and drops blanks`() {
    val first = Rect(0, 0, 10, 10)
    val second = Rect(0, 12, 10, 22)
    val read = MirrorTextRecognition.of(
      listOf(
        MirrorTextLine("first", first),
        MirrorTextLine("  ", null),
        MirrorTextLine("second", second),
      ),
    )
    assertEquals("first\nsecond", read.text)
    assertEquals(listOf("first", "second"), read.lines.map { it.text })
    assertEquals(first, read.lines[0].bounds)
    assertEquals(second, read.lines[1].bounds)
    assertFalse(read.isEmpty)
  }

  @Test
  fun `nothing recognized is no text found`() {
    assertTrue(MirrorTextRecognition.of(emptyList()).isEmpty)
    assertTrue(MirrorTextRecognition.of(listOf(MirrorTextLine("", null))).isEmpty)
    assertTrue(MirrorTextRecognition.EMPTY.isEmpty)
  }

  @Test
  fun `a generation from an ended run never matches the next`() {
    val run = MirrorTextSelectionRun()
    val first = run.begin(Any())
    assertTrue(first != null)
    assertTrue(run.accept(first!!))
    assertTrue(run.holdsFrame)
    assertTrue(run.end())
    assertFalse(run.holdsFrame)
    val second = run.begin(Any())
    assertTrue(second != null)
    assertFalse("the old still's read is late", run.accept(first))
    assertTrue(run.accept(second!!))
  }

  @Test
  fun `one still at a time and a late read never installs`() = runTest {
    val gate = CompletableDeferred<MirrorTextRecognition>()
    val reads = mutableListOf<MirrorTextRecognition>()
    val selection = MirrorTextSelection(
      recognizer = FakeRecognizer(gate),
      onText = { reads += it },
      dispatcher = StandardTestDispatcher(testScheduler),
    )
    assertTrue(selection.begin(frame()))
    assertTrue(selection.holdsFrame)
    assertFalse("a second still is refused", selection.begin(frame()))
    assertTrue(selection.end())
    assertFalse(selection.holdsFrame)
    gate.complete(MirrorTextRecognition("late", emptyList()))
    runCurrent()
    assertTrue("nothing installs after the end", reads.isEmpty())
    assertFalse("a repeat end is a no-op", selection.end())
  }

  @Test
  fun `a read installs once while its still shows`() = runTest {
    val gate = CompletableDeferred<MirrorTextRecognition>()
    val reads = mutableListOf<MirrorTextRecognition>()
    val selection = MirrorTextSelection(
      recognizer = FakeRecognizer(gate),
      onText = { reads += it },
      dispatcher = StandardTestDispatcher(testScheduler),
    )
    assertTrue(selection.begin(frame()))
    val found = MirrorTextRecognition("hello", listOf(MirrorTextLine("hello", null)))
    gate.complete(found)
    runCurrent()
    assertEquals(listOf(found), reads)
    assertTrue("the still stays up after its text lands", selection.isShowing)
    assertTrue(selection.end())
  }

  @Test
  fun `a failed read installs an empty answer`() = runTest {
    val reads = mutableListOf<MirrorTextRecognition>()
    val selection = MirrorTextSelection(
      recognizer = FakeRecognizer(failure = IllegalStateException("read failed")),
      onText = { reads += it },
      dispatcher = StandardTestDispatcher(testScheduler),
    )
    assertTrue(selection.begin(frame()))
    runCurrent()
    assertEquals(listOf(MirrorTextRecognition.EMPTY), reads)
  }

  @Test
  fun `ending closes the recognizer`() = runTest {
    val recognizer = FakeRecognizer(CompletableDeferred())
    val selection = MirrorTextSelection(
      recognizer = recognizer,
      onText = {},
      dispatcher = StandardTestDispatcher(testScheduler),
    )
    assertTrue(selection.begin(frame()))
    assertTrue(selection.end())
    assertTrue(recognizer.closed)
  }

  private class FakeRecognizer(
    private val answer: CompletableDeferred<MirrorTextRecognition>? = null,
    private val failure: Exception? = null
  ) : MirrorTextRecognizer {
    var closed = false

    override suspend fun recognize(frame: Bitmap): MirrorTextRecognition {
      failure?.let { throw it }
      return answer?.await() ?: MirrorTextRecognition.EMPTY
    }

    override fun close() {
      closed = true
    }
  }
}
