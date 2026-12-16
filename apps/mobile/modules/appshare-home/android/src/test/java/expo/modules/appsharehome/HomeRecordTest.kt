package expo.modules.appsharehome

import java.io.File
import java.nio.file.Files
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test
import sill.protocol.B64u
import sill.protocol.Json
import sill.protocol.MacId

/** The optional Network peer hint in a saved Home row. */
class HomeRecordTest {
  private val dir = Files.createTempDirectory("home-record").toFile()
  private val file = File(dir, "appshare-home/paired-macs-v1.json").apply { parentFile!!.mkdirs() }

  @After fun clean() {
    dir.deleteRecursively()
  }

  private fun record(seed: Int, node: String? = null) = HomeRecord(
    macID = MacId.make(ByteArray(32) { seed.toByte() }),
    pin = B64u.encode(ByteArray(32) { seed.toByte() }),
    name = "Mac $seed",
    recognition = B64u.encode(ByteArray(32) { (64 + seed).toByte() }),
    device = B64u.encode(ByteArray(32) { 9 }),
    node = node,
    version = "version-$seed",
  )

  private fun storeBytes(rows: List<HomeRecord>) =
    Json.bytes(mapOf("schema" to 1, "rows" to rows.map { it.fields() }))

  private fun read() = HomePairingFiles(file).read(emptyList())

  @Test fun aFileWithoutTheHintReadsAndStaysByteForByte() {
    val saved = record(1)
    file.writeBytes(storeBytes(listOf(saved)))
    val before = file.readBytes()

    assertEquals(listOf(saved), read())
    assertArrayEquals(before, file.readBytes())
    assertArrayEquals(before, storeBytes(read()))
  }

  @Test fun theHintRoundTripsAndStaysCanonical() {
    val saved = record(1, node = "peer-9")
    file.writeBytes(storeBytes(listOf(saved)))

    assertEquals(listOf(saved), read())
    assertEquals("peer-9", read().single().node)
  }

  @Test fun anUnstableHintIsRefused() {
    file.writeBytes(Json.bytes(mapOf("schema" to 1, "rows" to listOf(record(1, node = "bad node").fields()))))

    assertThrows(Exception::class.java) { read() }
  }

  @Test fun anUnknownRowFieldIsRefusedWithoutTouchingTheFile() {
    // The same discipline an older build applies to a row carrying `node`:
    // it shows no Macs, but it never deletes or rewrites the file.
    val row = record(1).fields().toMutableMap().apply { put("future", "x") }
    val bytes = Json.bytes(mapOf("schema" to 1, "rows" to listOf(row)))
    file.writeBytes(bytes)

    assertThrows(Exception::class.java) { read() }
    assertArrayEquals(bytes, file.readBytes())
  }
}
