package expo.modules.appsharemirror

import android.graphics.Bitmap
import android.graphics.Rect
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

/** One recognized line, in the frozen picture's own pixel space. */
internal data class MirrorTextLine(val text: String, val bounds: Rect?)

/**
 * What one still's recognition found: the text in reading order and its
 * lines. The frozen frame never leaves the native side; only this text does,
 * into the still's own selectable view.
 */
internal data class MirrorTextRecognition(
  val text: String,
  val lines: List<MirrorTextLine>
) {
  val isEmpty: Boolean get() = text.isBlank()

  companion object {
    val EMPTY = MirrorTextRecognition("", emptyList())

    /** Keeps reading order, drops blank rows and joins them as one text. */
    fun of(lines: List<MirrorTextLine>): MirrorTextRecognition {
      val kept = lines.filter { it.text.isNotBlank() }
      return MirrorTextRecognition(kept.joinToString("\n") { it.text }, kept)
    }
  }
}

/** The recognizer seam: ML Kit on a device, a fake in the JVM tests. */
internal interface MirrorTextRecognizer {
  suspend fun recognize(frame: Bitmap): MirrorTextRecognition

  fun close() = Unit
}

/**
 * One Select text run: the frame it froze, its generation, and the rule that
 * a late read never lands on a newer still.
 *
 * Ending clears the frame in the same turn, and the generation moves on both
 * begin and end, so a result of an older read can never install afterwards.
 */
internal class MirrorTextSelectionRun {
  private var generation = 0L
  private var frame: Any? = null

  var isShowing: Boolean = false
    private set

  /** Whether any part of the still's frame is still held. */
  val holdsFrame: Boolean get() = frame != null

  /** Starts the run; null while one already shows. */
  fun begin(frame: Any): Long? {
    if (isShowing) return null
    isShowing = true
    generation += 1
    this.frame = frame
    return generation
  }

  /** Whether a recognition result of [generation] may install now. */
  fun accept(generation: Long): Boolean = isShowing && generation == this.generation

  /** Ends the run at once; true only for the call that ended it. */
  fun end(): Boolean {
    if (!isShowing) return false
    isShowing = false
    generation += 1
    frame = null
    return true
  }
}

/**
 * The native still's recognition: freeze one frame, read it, and hand the
 * text back only while that exact run still shows. The frame stays here;
 * [end] cancels the read, closes the recognizer and lets go of the frame in
 * one turn.
 */
internal class MirrorTextSelection(
  private val recognizer: MirrorTextRecognizer,
  private val onText: (MirrorTextRecognition) -> Unit,
  dispatcher: CoroutineDispatcher = Dispatchers.Main.immediate
) {
  private val scope = CoroutineScope(SupervisorJob() + dispatcher)
  private val run = MirrorTextSelectionRun()
  private var job: Job? = null

  val isShowing: Boolean get() = run.isShowing
  val holdsFrame: Boolean get() = run.holdsFrame

  /** Freezes [frame] and reads it; false when a still already shows. */
  fun begin(frame: Bitmap): Boolean {
    val generation = run.begin(frame) ?: return false
    job = scope.launch {
      val result = try {
        recognizer.recognize(frame)
      } catch (cancelled: CancellationException) {
        throw cancelled
      } catch (_: Exception) {
        // A failed read is the same still with nothing selectable: the
        // person sees "No text found." and can leave, never a stuck still.
        MirrorTextRecognition.EMPTY
      }
      if (run.accept(generation)) onText(result)
    }
    return true
  }

  /** Ends the still at once; true only for the call that ended it. */
  fun end(): Boolean {
    if (!run.end()) return false
    job?.cancel()
    job = null
    scope.cancel()
    recognizer.close()
    return true
  }
}
