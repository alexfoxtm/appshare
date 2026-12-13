package expo.modules.appsharehome

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Pure offline cases for the one-owner SAF selection gate: no activity, URI or provider. */
class FileSelectionGateTest {
  @Test
  fun sourceConsentAndDestinationAreOneForegroundOwner() {
    val gate = FileSelectionGate()
    assertNull(gate.beginSource())
    gate.onForeground()
    val source = requireNotNull(gate.beginSource())
    assertNull(gate.beginSource())
    gate.onBackground()
    assertTrue(gate.isActive(source))
    val picked = requireNotNull(gate.sourcePicked(source, "notes.txt", 1200))
    assertEquals("notes.txt", picked.name)
    assertEquals(1200L, picked.size)
    assertEquals(1200L, requireNotNull(gate.sourceSize(source)))
    assertFalse(gate.approveSource(source))
    gate.onForeground()
    assertFalse(gate.canOpenSource(source))
    assertTrue(gate.approveSource(source))
    assertTrue(gate.canOpenSource(source))
    assertTrue(gate.finish(source))
    assertFalse(gate.canOpenSource(source))
    val destination = requireNotNull(gate.beginDestination(1200))
    assertNull(gate.beginDestination(1200))
    val created = requireNotNull(gate.destinationPicked(destination, "Received notes.txt"))
    assertEquals(FilePickerKind.Destination, created.kind)
    assertTrue(gate.canWriteDestination(destination))
    val bytes = ByteArray(1200) { it.toByte() }
    val out = ByteArrayOutputStream()
    val atCap = BoundedInputStream(ByteArrayInputStream(bytes), 1200, false) { true }
    assertTrue(atCap.readBytes().contentEquals(bytes))
    assertEquals(-1, atCap.read())
    assertEquals(0L, atCap.skip(1))
    val sourceView = BoundedInputStream(ByteArrayInputStream(bytes), 1200, true) { true }
    val destinationView = BoundedOutputStream(out, 1200) { gate.isActive(destination) }
    assertEquals(1200L, sourceView.use { it.copyTo(destinationView) })
    assertTrue(bytes.contentEquals(out.toByteArray()))
    assertTrue(gate.finish(destination))
    assertTrue(runCatching { destinationView.write(0) }.exceptionOrNull() is IOException)
    val next = requireNotNull(gate.beginSource())
    assertTrue(next > source)
  }

  @Test
  fun staleOversizedAndUnsafeSelectionsAreRejected() {
    val gate = FileSelectionGate()
    gate.onForeground()
    val first = requireNotNull(gate.beginSource())
    gate.cancel()
    assertFalse(gate.finish(first))
    assertNull(gate.sourcePicked(first, "notes.txt", 10))
    val second = requireNotNull(gate.beginSource())
    assertNull(gate.sourcePicked(first, "late.txt", 10))
    assertTrue(gate.isActive(second))
    assertNull(gate.sourcePicked(second, "huge.bin", FILE_SEND_MAX_BYTES + 1))
    assertFalse(gate.isActive(second))
    assertNull(gate.beginDestination(FILE_RECEIVE_MAX_BYTES + 1))
    val third = requireNotNull(gate.beginSource())
    gate.onBackground()
    assertTrue(gate.isActive(third))
    assertNull(gate.sourcePicked(third, "..", 10))
    assertFalse(gate.isActive(third))
    assertNull(gate.beginSource())
    gate.onForeground()
    val fourth = requireNotNull(gate.beginSource())
    requireNotNull(gate.sourcePicked(fourth, "ok.txt", 10))
    gate.onBackground()
    assertFalse(gate.isActive(fourth))
    assertNull(safeFileName("\u0000\u0001"))
    assertEquals("a_b", safeFileName("a/b"))
    gate.onForeground()
    val unknown = requireNotNull(gate.beginSource())
    val unknownFile = requireNotNull(gate.sourcePicked(unknown, "stream.bin", null))
    assertNull(unknownFile.size)
    assertNull(gate.sourceSize(unknown))
    val buffer = ByteArrayOutputStream()
    val target = BoundedOutputStream(buffer, 3) { true }
    assertTrue(runCatching { target.write(ByteArray(4)) }.exceptionOrNull() is IOException)
    assertEquals(0, buffer.size())
    val grew = BoundedInputStream(ByteArrayInputStream(ByteArray(2)), 1, true) { true }
    assertEquals(0, grew.read())
    assertTrue(runCatching { grew.read() }.exceptionOrNull() is IOException)
    assertTrue(runCatching { grew.skip(1) }.exceptionOrNull() is IOException)
    val zero = BoundedInputStream(ByteArrayInputStream(ByteArray(1)), 0, true) { true }
    assertTrue(runCatching { zero.read() }.exceptionOrNull() is IOException)
    val over = BoundedInputStream(ByteArrayInputStream(ByteArray(2)), 1, false) { true }
    assertEquals(1L, over.skip(1))
    assertTrue(runCatching { over.skip(1) }.exceptionOrNull() is IOException)
    var permitted = true
    val cancelled = object : ByteArrayInputStream(ByteArray(2)) {
      override fun skip(n: Long): Long {
        permitted = false
        return super.skip(n)
      }
    }
    val skipped = BoundedInputStream(cancelled, 2, true) { permitted }
    assertTrue(runCatching { skipped.skip(1) }.exceptionOrNull() is IOException)
    val truncated = BoundedInputStream(ByteArrayInputStream(ByteArray(1)), 2, true) { true }
    assertTrue(runCatching { truncated.readBytes() }.exceptionOrNull() is IOException)
    val live = BoundedInputStream(ByteArrayInputStream(ByteArray(2)), 2, true) { gate.isActive(unknown) }
    assertTrue(gate.finish(unknown))
    assertTrue(runCatching { live.read() }.exceptionOrNull() is IOException)
  }
}
