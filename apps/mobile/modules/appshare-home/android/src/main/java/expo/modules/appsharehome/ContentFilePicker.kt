package expo.modules.appsharehome

import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import androidx.activity.result.ActivityResultCaller
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContracts
import java.io.Closeable
import java.io.FilterInputStream
import java.io.FilterOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream

/**
 * The Android Storage Access Framework selection owner.
 *
 * Only the single-document contracts are used: [ActivityResultContracts.OpenDocument] for a
 * source and [ActivityResultContracts.CreateDocument] for a verified incoming file. They grant
 * this activity access to exactly the returned content URI; this class never requests a broad
 * storage permission and never calls [ContentResolver.takePersistableUriPermission]. The URI is
 * held in memory only, is never converted to a path, and is dropped when its owner is retired.
 *
 * Construct it from `onCreate`, before the host activity is started, and forward
 * [onForeground]/[onBackground] from `onResume`/`onStop`.
 */
internal class ContentFilePicker(
  context: Context,
  caller: ActivityResultCaller,
) {
  private val resolver = context.contentResolver
  private val gate = FileSelectionGate()
  private val source: ActivityResultLauncher<Array<String>>
  private val destination: ActivityResultLauncher<String>
  private var sourceGeneration = 0L
  private var destinationGeneration = 0L
  private var ownedGeneration = 0L
  private var opened: Closeable? = null
  private var selection: PickedFile? = null
  private var uri: Uri? = null
  private var suggestedName = "file"

  init {
    source = caller.registerForActivityResult(ActivityResultContracts.OpenDocument()) { picked ->
      val generation = sourceGeneration
      sourceGeneration = 0L
      if (generation == 0L || !gate.isActive(generation)) return@registerForActivityResult
      if (picked == null || !content(picked)) retire(generation)
      else deliverSource(generation, picked)
    }
    destination = caller.registerForActivityResult(
      ActivityResultContracts.CreateDocument("application/octet-stream"),
    ) { picked ->
      val generation = destinationGeneration
      destinationGeneration = 0L
      if (generation == 0L || !gate.isActive(generation)) return@registerForActivityResult
      if (picked == null || !content(picked)) retire(generation)
      else deliverDestination(generation, picked)
    }
  }

  fun onForeground() = gate.onForeground()

  fun onBackground() {
    gate.onBackground()
    // A launched picker has no owned URI yet and keeps its generation for the callback.
    if (!gate.isActive(ownedGeneration)) {
      release()
    }
  }

  /** Launches one single-document source picker. Returns its generation, or null if busy. */
  fun beginSource(): Long? {
    if (sourceGeneration != 0L || destinationGeneration != 0L) return null
    val generation = gate.beginSource() ?: return null
    sourceGeneration = generation
    return try {
      source.launch(arrayOf("*/*"))
      generation
    } catch (_: Exception) {
      sourceGeneration = 0L
      retire(generation)
      null
    }
  }

  /**
   * The explicit consent step. The host shows the safe name and size returned by
   * [FileSelectionGate.sourcePicked] and calls this only after the user accepts.
   */
  fun approveSource(generation: Long) = gate.approveSource(generation)

  fun selected(generation: Long): PickedFile? =
    selection?.takeIf { it.generation == generation && gate.isActive(generation) }

  /**
   * Opens the consented source once. The stream is bounded by the send limit even when the
   * provider reports no size, and every read rechecks that the exact generation is still live.
   */
  fun openSource(generation: Long): InputStream? {
    if (opened != null) return null
    if (!gate.canOpenSource(generation) || ownedGeneration != generation) return null
    val owned = uri ?: return null
    val confirmed = gate.sourceSize(generation)
    val stream = try {
      resolver.openInputStream(owned)
    } catch (_: Exception) {
      null
    }
    if (stream == null) {
      retire(generation)
      return null
    }
    // A provider that reports no length is still held to the send maximum.
    return BoundedInputStream(stream, confirmed ?: FILE_SEND_MAX_BYTES, confirmed != null) {
      gate.isActive(generation)
    }.also { opened = it }
  }

  /**
   * Creates one destination document for already verified incoming content. The verified length
   * is captured here and never comes from the picker or the provider.
   */
  fun beginDestination(verifiedLength: Long, name: String): Long? {
    if (sourceGeneration != 0L || destinationGeneration != 0L) return null
    val safe = safeFileName(name) ?: return null
    val generation = gate.beginDestination(verifiedLength) ?: return null
    suggestedName = safe
    destinationGeneration = generation
    return try {
      destination.launch(safe)
      generation
    } catch (_: Exception) {
      destinationGeneration = 0L
      retire(generation)
      null
    }
  }

  /** Opens the created destination once, only after the verified length was accepted. */
  fun openDestination(generation: Long): OutputStream? {
    if (opened != null) return null
    if (!gate.canWriteDestination(generation) || ownedGeneration != generation) return null
    val owned = uri ?: return null
    val confirmed = gate.confirmedLength(generation) ?: return null
    val stream = try {
      resolver.openOutputStream(owned, "w")
    } catch (_: Exception) {
      null
    }
    if (stream == null) {
      retire(generation)
      return null
    }
    return BoundedOutputStream(stream, confirmed) { gate.isActive(generation) }.also { opened = it }
  }

  /** Releases the exact owner after its one use. A spent generation is never reopened. */
  fun finish(generation: Long) {
    if (gate.finish(generation)) release()
  }

  /** Retires the owner and makes every outstanding picker result stale. */
  fun cancel() {
    gate.cancel()
    // A launched picker keeps its slot until its own callback drains, so a late result can
    // never be attributed to the next launch.
    release()
  }

  private fun release() {
    val stream = opened
    opened = null
    selection = null
    ownedGeneration = 0L
    uri = null
    try {
      stream?.close()
    } catch (_: IOException) {
      // Best effort on retirement. Callers close before reporting successful transfer.
    }
  }

  private fun deliverSource(generation: Long, picked: Uri) {
    val details = metadata(picked) ?: return retire(generation)
    val file = gate.sourcePicked(generation, details.first, details.second) ?: return retire(generation)
    selection = file
    ownedGeneration = file.generation
    uri = picked
  }

  private fun deliverDestination(generation: Long, picked: Uri) {
    val name = metadata(picked)?.first ?: suggestedName
    val file = gate.destinationPicked(generation, name) ?: return retire(generation)
    selection = file
    ownedGeneration = file.generation
    uri = picked
  }

  private fun retire(generation: Long) {
    gate.finish(generation)
    if (ownedGeneration == generation) release()
  }

  private fun content(uri: Uri) =
    uri.scheme == ContentResolver.SCHEME_CONTENT && !uri.authority.isNullOrEmpty() &&
      !DocumentsContract.isTreeUri(uri)

  /** Only the exact document's display name and size are read; no directory is listed. */
  private fun metadata(uri: Uri): Pair<String?, Long?>? = try {
    resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)
      ?.use { cursor ->
        if (!cursor.moveToFirst()) null
        else {
          val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
          val sizeIndex = cursor.getColumnIndex(OpenableColumns.SIZE)
          val name = if (nameIndex >= 0 && !cursor.isNull(nameIndex)) cursor.getString(nameIndex) else null
          val size = if (sizeIndex >= 0 && !cursor.isNull(sizeIndex)) cursor.getLong(sizeIndex) else null
          name to size
        }
      }
  } catch (_: Exception) {
    null
  }
}

/**
 * Return only the selected bytes. One extra byte is probed at the boundary to distinguish
 * exact EOF from a stale size or overflow, and is never delivered to the caller.
 */
internal class BoundedInputStream(
  stream: InputStream,
  private val max: Long,
  private val exact: Boolean,
  private val valid: () -> Boolean,
) : FilterInputStream(stream) {
  private var total = 0L
  private var eof = false
  private var exceeded = false

  override fun markSupported() = false
  override fun mark(readlimit: Int) = Unit
  override fun reset(): Unit = throw IOException("file selection cannot rewind")

  override fun read(): Int {
    check()
    if (total >= max) return end()
    val value = super.read()
    check()
    if (value < 0 && exact) throw IOException("file is shorter than expected")
    if (value >= 0) total += 1
    return value
  }

  override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
    check()
    if (length == 0) return 0
    if (total >= max) return end()
    val allowed = minOf(length.toLong(), max - total).toInt()
    val read = super.read(buffer, offset, allowed)
    check()
    if (read < 0 && exact) throw IOException("file is shorter than expected")
    if (read > 0) total += read
    return read
  }

  override fun skip(n: Long): Long {
    check()
    if (n <= 0L) return 0L
    if (total >= max) {
      end()
      return 0L
    }
    val skipped = super.skip(minOf(n, max - total))
    check()
    if (skipped > 0) total += skipped
    return skipped
  }

  private fun end(): Int {
    if (!eof && !exceeded) {
      val extra = super.read()
      check()
      eof = extra < 0
      exceeded = !eof
    }
    if (exceeded) throw IOException(if (exact) "file is longer than expected" else "file exceeds the size limit")
    return -1
  }

  private fun check() {
    if (!valid()) throw IOException("file selection retired")
  }
}

/**
 * A write-only view of one verified destination. It refuses to write past the confirmed length
 * before the bytes reach the provider, fails the next write once the exact owner is retired, and
 * closes the underlying stream best-effort.
 */
internal class BoundedOutputStream(
  stream: OutputStream,
  private val max: Long,
  private val valid: () -> Boolean,
) : FilterOutputStream(stream) {
  private var total = 0L

  override fun write(value: Int) {
    check()
    requireRoom(1)
    out.write(value)
    total += 1
  }

  override fun write(buffer: ByteArray, offset: Int, length: Int) {
    check()
    requireRoom(length.toLong())
    out.write(buffer, offset, length)
    total += length
  }

  private fun requireRoom(bytes: Long) {
    if (bytes < 0 || bytes > max - total) throw IOException("file exceeds the size limit")
  }

  private fun check() {
    if (!valid()) throw IOException("file selection retired")
  }
}
