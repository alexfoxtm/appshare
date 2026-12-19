package expo.modules.appsharemirror

import android.graphics.Bitmap
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.Text
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import kotlin.coroutines.resume
import kotlinx.coroutines.suspendCancellableCoroutine

/**
 * ML Kit's on-device Latin recognizer, bridged from its Task callbacks to a
 * suspend read. A failed read resolves empty: the still stays usable and says
 * it found nothing.
 */
internal class MlKitTextRecognizer : MirrorTextRecognizer {
  private val client = TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)

  override suspend fun recognize(frame: Bitmap): MirrorTextRecognition {
    val task = try {
      client.process(InputImage.fromBitmap(frame, 0))
    } catch (_: Exception) {
      return MirrorTextRecognition.EMPTY
    }
    return suspendCancellableCoroutine { continuation ->
      task.addOnSuccessListener { text -> continuation.resume(recognitionOf(text)) }
        .addOnFailureListener { continuation.resume(MirrorTextRecognition.EMPTY) }
    }
  }

  override fun close() {
    client.close()
  }

  private fun recognitionOf(text: Text): MirrorTextRecognition {
    val lines = text.textBlocks.flatMap { block ->
      block.lines.map { line -> MirrorTextLine(line.text, line.boundingBox) }
    }
    val read = MirrorTextRecognition.of(lines)
    // A recognizer may answer text without line boxes: keep that text.
    return if (read.isEmpty && text.text.isNotBlank()) {
      MirrorTextRecognition(text.text.trim(), emptyList())
    } else {
      read
    }
  }
}
