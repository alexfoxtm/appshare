package expo.modules.appsharemirror

import java.io.DataInputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

/**
 * The focus lane at the wire: an ordinary Mirror link reads the Mac's kind 225
 * text focus, and never reads a kind that belongs to another channel as focus,
 * however much its payload looks like one.
 */
class MirrorFocusLaneTest {
  private val focus =
    """{"type":"textInputFocus","editable":true,"frame":{"x":1,"y":2,"width":3,"height":4}}"""
      .toByteArray()

  @Test
  fun onlyTheTextFocusKindReachesTheFocusLane() = runBlocking {
    ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { server ->
      val client = Socket(InetAddress.getByName("127.0.0.1"), server.localPort)
      val host = server.accept()
      try {
        host.soTimeout = 4_000
        val input = DataInputStream(host.getInputStream())
        val transport = MirrorLiveTransport(
          dialer = MirrorLocalDialer { _, _ ->
            MirrorAuthenticatedSocket(client, abort = { client.close() })
          },
          hello = MirrorNegotiatedHello("0.7.0", "1", 1, "Fixture"),
        )
        val inbound = Channel<MirrorInbound>(Channel.UNLIMITED)
        val closed = CompletableDeferred<MirrorGoodbye>()
        val link = transport.open(
          "paired", 1,
          onMessage = { inbound.trySend(it) },
          onClose = { closed.complete(it) },
        )

        // The link's hello goes out first; the host reads it.
        val helloHeader = ByteArray(14)
        input.readFully(helloHeader)
        assertEquals(MirrorWireKind.HELLO.value, helloHeader[0].toInt() and 255)
        input.readFully(ByteArray(ByteBuffer.wrap(helloHeader).getInt(10)))

        // 209 (Files) and 210 (Terminal) with a focus payload: refused, not read.
        host.getOutputStream().write(header(MirrorWireKind.FILE.value, focus.size) + focus)
        host.getOutputStream().write(header(MirrorWireKind.TERMINAL.value, focus.size) + focus)
        // A kind no contract names: routed by its payload shape.
        host.getOutputStream().write(header(254, focus.size) + focus)
        // The catalog is always read, so it proves the refused ones left nothing.
        host.getOutputStream().write(header(MirrorWireKind.WINDOW_LIST.value, 1) + byteArrayOf(9))

        val shape = withTimeout(4_000) { inbound.receive() }
        assertEquals(MirrorWireKind.SCOPED_FIELD_FOCUS, shape.kind)
        assertEquals(focus.toList(), shape.payload.toList())
        val list = withTimeout(4_000) { inbound.receive() }
        assertEquals(MirrorWireKind.WINDOW_LIST, list.kind)
        assertEquals(listOf<Byte>(9), list.payload.toList())

        // Kind 225 is the contract's own kind, with its own cap and channel gate.
        host.getOutputStream().write(header(MirrorWireKind.TEXT_INPUT_FOCUS.value, focus.size) + focus)
        val named = withTimeout(4_000) { inbound.receive() }
        assertEquals(MirrorWireKind.TEXT_INPUT_FOCUS, named.kind)
        assertEquals(focus.toList(), named.payload.toList())

        assertFalse(closed.isCompleted)
        link.close()
      } finally {
        host.close()
      }
    }
  }

  private fun header(kind: Int, size: Int): ByteArray =
    ByteBuffer.allocate(14).put(kind.toByte()).putLong(0).put(0).putInt(size).array()
}
