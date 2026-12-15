package expo.modules.appsharemirror

import java.io.ByteArrayOutputStream
import java.util.UUID
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The renderer returns one reply for a whole feed, while the writer's encoder
 * accepts at most one protocol frame. These vectors prove the reply is split
 * into ordered, individually valid frames instead of throwing and ending the
 * session.
 */
class HomeTerminalReplyChunksTest {
  private val attachment = UUID.randomUUID().toString()

  @Test
  fun oversizedRendererReplyIsChunkedInOrder() {
    // One reply from a whole feed: two full frames plus a remainder.
    val reply = ByteArray(HomeTerminalProtocol.MAX_DATA_BYTES * 2 + 17) { (it % 251).toByte() }
    val frames = HomeTerminalProtocol.inputChunks(attachment, reply).toList()
    assertEquals(3, frames.size)
    frames.dropLast(1).forEach { frame ->
      assertEquals(HomeTerminalProtocol.MAX_PAYLOAD_BYTES, frame.size)
    }
    val payload = ByteArrayOutputStream()
    for (frame in frames) {
      // Every chunk is a valid frame on its own: the strict encoder never
      // throws, so the writer survives an oversized reply.
      assertTrue(frame.size in HomeTerminalProtocol.HEADER_BYTES + 1..HomeTerminalProtocol.MAX_PAYLOAD_BYTES)
      assertEquals(3, frame[0].toInt())
      assertEquals(
        attachment,
        String(frame, 1, HomeTerminalProtocol.HEADER_BYTES - 1, Charsets.US_ASCII),
      )
      payload.write(frame, HomeTerminalProtocol.HEADER_BYTES, frame.size - HomeTerminalProtocol.HEADER_BYTES)
    }
    assertArrayEquals(reply, payload.toByteArray())
  }

  @Test
  fun exactAndTinyRepliesStayWhole() {
    val exact = HomeTerminalProtocol.inputChunks(attachment, ByteArray(HomeTerminalProtocol.MAX_DATA_BYTES))
      .toList()
    assertEquals(1, exact.size)
    assertEquals(HomeTerminalProtocol.MAX_PAYLOAD_BYTES, exact.single().size)

    val single = HomeTerminalProtocol.inputChunks(attachment, byteArrayOf(7)).toList()
    assertEquals(1, single.size)
    assertEquals(HomeTerminalProtocol.HEADER_BYTES + 1, single.single().size)
    assertEquals(0, HomeTerminalProtocol.inputChunks(attachment, ByteArray(0)).count())
  }
}
