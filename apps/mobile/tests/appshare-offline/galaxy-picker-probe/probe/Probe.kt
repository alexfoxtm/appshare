package expo.modules.appsharehome

import android.content.ContentResolver
import android.content.Context
import android.database.Cursor
import android.net.Uri
import android.provider.OpenableColumns
import androidx.activity.result.ActivityResultCaller
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContract
import androidx.activity.result.contract.ActivityResultContracts
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream

/**
 * Offline JVM probe for the real [ContentFilePicker] lifecycle.
 *
 * Compile together with ContentFilePicker.kt, FileSelection.kt and the fakes under
 * fakes/: one kotlinc invocation, no Android SDK, no device, no provider, no file I/O.
 * Events are dispatched synchronously; there are no sleeps and no logging.
 */
fun main() {
  mainPath()
  rejectionPath()
}

private fun mainPath() {
  val provider = MemoryProvider()
  val caller = FakeCaller()
  val picker = ContentFilePicker(FakeContext(provider.resolver()), caller)
  picker.onForeground()

  val payload = byteArrayOf(0x41, 0x42, 0x43, 0x44, 0x45)
  val sourceUri = Uri.content("probe", "/document/source")
  provider.documents[sourceUri] = MemoryDocument("report.bin", payload.size.toLong(), payload)

  val sourceGeneration = picker.beginSource() ?: error("source launch refused")
  expect(caller.sourceLaunches == listOf(listOf("*/*")), "source launched with */*")
  expect(picker.beginSource() == null, "second launch refused while pending")
  expect(picker.selected(sourceGeneration) == null, "no selection before dispatch")

  caller.deliverSource(sourceUri)
  val selected = picker.selected(sourceGeneration) ?: error("source selection missing")
  expect(selected.generation == sourceGeneration, "source generation")
  expect(selected.kind == FilePickerKind.Source, "source kind")
  expect(selected.name == "report.bin", "source safe name")
  expect(selected.size == payload.size.toLong(), "source provider size")
  expect(provider.queryCount == 1, "source metadata read once")

  expect(picker.openSource(sourceGeneration) == null, "open refused before consent")
  expect(picker.approveSource(sourceGeneration), "consent accepted")
  val input = picker.openSource(sourceGeneration) ?: error("open after consent")
  expect(picker.openSource(sourceGeneration) == null, "second open refused")
  expect(provider.inputOpened == 1, "source opened once")

  val read = input.readBytes()
  expect(read.contentEquals(payload), "source byte equality")
  picker.finish(sourceGeneration)
  expect(provider.lastInput?.closed == true, "source closed on finish")
  expect(picker.selected(sourceGeneration) == null, "selection dropped on finish")
  expect(picker.openSource(sourceGeneration) == null, "spent source never reopens")

  expect(picker.beginDestination(-1L, "negative.bin") == null, "negative length refused")
  expect(
    picker.beginDestination(FILE_RECEIVE_MAX_BYTES + 1L, "oversized.bin") == null,
    "length above the receive limit refused",
  )
  expect(picker.beginDestination(4L, "   ") == null, "blank destination name refused")

  val verifiedLength = 4L
  val destinationGeneration =
    picker.beginDestination(verifiedLength, "incoming.bin") ?: error("destination launch refused")
  expect(caller.destinationLaunches == listOf("incoming.bin"), "destination suggested name")
  expect(picker.openDestination(destinationGeneration) == null, "open before dispatch refused")
  expect(picker.beginSource() == null, "source launch refused while destination pending")

  val destinationUri = Uri.content("probe", "/document/destination")
  provider.documents[destinationUri] = MemoryDocument("incoming.bin", null, ByteArray(0))
  caller.deliverDestination(destinationUri)
  val destination = picker.selected(destinationGeneration) ?: error("destination selection missing")
  expect(destination.kind == FilePickerKind.Destination, "destination kind")
  expect(destination.size == verifiedLength, "destination verified length")

  val output = picker.openDestination(destinationGeneration) ?: error("destination open")
  expect(picker.openDestination(destinationGeneration) == null, "second destination open refused")
  expect(provider.outputOpened == 1, "destination opened once")
  val outgoing = byteArrayOf(1, 2, 3, 4)
  output.write(outgoing, 0, outgoing.size)
  expectThrows<IOException>("write one byte past the verified length") { output.write(5) }
  expectThrows<IOException>("block write past the verified length") {
    output.write(ByteArray(1), 0, 1)
  }
  picker.finish(destinationGeneration)
  expect(provider.lastOutput?.closed == true, "destination closed on finish")
  expect(provider.lastOutput?.bytes()?.contentEquals(outgoing) == true, "destination byte equality")
  expect(picker.selected(destinationGeneration) == null, "destination selection dropped")
}

private fun rejectionPath() {
  val provider = MemoryProvider()
  val caller = FakeCaller()
  val picker = ContentFilePicker(FakeContext(provider.resolver()), caller)
  picker.onForeground()

  val pending = picker.beginSource() ?: error("pending source launch refused")
  picker.cancel()
  expect(picker.beginSource() == null, "cancelled launch keeps its slot until the callback drains")

  val lateUri = Uri.content("probe", "/document/late")
  provider.documents[lateUri] = MemoryDocument("late.bin", 1L, byteArrayOf(9))
  caller.deliverSource(lateUri)
  expect(provider.queryCount == 0, "late selection is not inspected")

  val next = picker.beginSource() ?: error("slot not freed after drain")
  expect(next > pending, "fresh generation after drain")
  expect(picker.selected(next) == null, "late selection never reaches the next owner")
  expect(picker.openSource(next) == null, "next owner has no uri")

  val realUri = Uri.content("probe", "/document/real")
  provider.documents[realUri] = MemoryDocument("real.bin", 2L, byteArrayOf(1, 2))
  caller.deliverSource(realUri)
  expect(picker.selected(next)?.name == "real.bin", "next owner selection")
  expect(picker.approveSource(next), "next owner consent")

  picker.onBackground()
  expect(picker.selected(next) == null, "background drops the delivered selection")
  expect(picker.openSource(next) == null, "background revokes open access")
  picker.onForeground()
  expect(picker.openSource(next) == null, "foreground never resurrects the owner")
  expect(picker.beginSource() != null, "slot reusable after background")
}

private fun expect(condition: Boolean, label: String) {
  check(condition) { "probe assertion failed: $label" }
}

private inline fun <reified T : Throwable> expectThrows(label: String, block: () -> Unit) {
  try {
    block()
  } catch (failure: Throwable) {
    check(failure is T) { "probe assertion failed: $label" }
    return
  }
  error("probe assertion failed: $label did not throw")
}

private class FakeContext(override val contentResolver: ContentResolver) : Context()

private class MemoryDocument(val name: String?, val size: Long?, val payload: ByteArray)

private class MemoryProvider {
  val documents = mutableMapOf<Uri, MemoryDocument>()
  var queryCount = 0
  var inputOpened = 0
  var outputOpened = 0
  var lastInput: TrackingInputStream? = null
  var lastOutput: TrackingOutputStream? = null

  fun resolver(): ContentResolver = ContentResolver().apply {
    openInput = { uri ->
      documents[uri]?.let { document ->
        inputOpened++
        TrackingInputStream(document.payload).also { lastInput = it }
      }
    }
    openOutput = { uri, _ ->
      documents[uri]?.let {
        outputOpened++
        TrackingOutputStream().also { lastOutput = it }
      }
    }
    queryRows = { uri ->
      queryCount++
      documents[uri]?.let { document -> MetadataCursor(document.name, document.size) }
    }
  }
}

private class MetadataCursor(name: String?, size: Long?) : Cursor {
  private val values = listOf(
    OpenableColumns.DISPLAY_NAME to name,
    OpenableColumns.SIZE to size,
  )

  override fun moveToFirst(): Boolean = true
  override fun getColumnIndex(column: String): Int = values.indexOfFirst { it.first == column }
  override fun isNull(index: Int): Boolean = values[index].second == null
  override fun getString(index: Int): String? = values[index].second as String?
  override fun getLong(index: Int): Long = values[index].second as Long
  override fun close() = Unit
}

private class TrackingInputStream(payload: ByteArray) : InputStream() {
  private val inner = ByteArrayInputStream(payload)
  var closed = false
    private set

  override fun read(): Int = inner.read()
  override fun read(buffer: ByteArray, offset: Int, length: Int): Int =
    inner.read(buffer, offset, length)

  override fun close() {
    closed = true
    inner.close()
  }
}

private class TrackingOutputStream : OutputStream() {
  private val inner = ByteArrayOutputStream()
  var closed = false
    private set

  override fun write(value: Int) = inner.write(value)
  override fun write(buffer: ByteArray, offset: Int, length: Int) =
    inner.write(buffer, offset, length)

  override fun close() {
    closed = true
  }

  fun bytes(): ByteArray = inner.toByteArray()
}

@Suppress("UNCHECKED_CAST")
private class FakeCaller : ActivityResultCaller {
  val sourceLaunches = mutableListOf<List<String>>()
  val destinationLaunches = mutableListOf<String>()
  private var sourceCallback: ((Uri?) -> Unit)? = null
  private var destinationCallback: ((Uri?) -> Unit)? = null

  fun deliverSource(uri: Uri?) {
    sourceCallback?.invoke(uri) ?: error("source launcher not registered")
  }

  fun deliverDestination(uri: Uri?) {
    destinationCallback?.invoke(uri) ?: error("destination launcher not registered")
  }

  override fun <I, O> registerForActivityResult(
    contract: ActivityResultContract<I, O>,
    callback: (O) -> Unit,
  ): ActivityResultLauncher<I> {
    when (contract) {
      is ActivityResultContracts.OpenDocument -> sourceCallback = callback as (Uri?) -> Unit
      is ActivityResultContracts.CreateDocument -> destinationCallback = callback as (Uri?) -> Unit
      else -> error("unexpected contract")
    }
    return object : ActivityResultLauncher<I> {
      override fun launch(input: I) {
        when (contract) {
          is ActivityResultContracts.OpenDocument -> sourceLaunches += (input as Array<String>).toList()
          is ActivityResultContracts.CreateDocument -> destinationLaunches += input as String
          else -> error("unexpected launch")
        }
      }
    }
  }
}
