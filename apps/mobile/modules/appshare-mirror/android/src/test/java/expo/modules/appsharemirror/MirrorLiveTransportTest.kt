package expo.modules.appsharemirror

import java.io.DataInputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketException
import java.net.SocketTimeoutException
import java.nio.ByteBuffer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MirrorLiveTransportTest {
  @Test
  fun helloAndOrderedIngressPreserveOwnerGrantAndHeaderFlag() = runBlocking {
    Peer().use { peer ->
      val admitted = CompletableDeferred<Unit>()
      val events = Channel<Any>(Channel.UNLIMITED)
      val first = MirrorSession.PictureGrant(17, 1, "first")
      val next = MirrorSession.PictureGrant(17, 2, "next")
      val current = AtomicReference<MirrorSession.PictureGrant?>()
      val transport = transport(peer, pictureSink = MirrorLivePictureSink(
        capture = { owner ->
          assertEquals(17, owner)
          current.get()?.let { grant ->
            MirrorPictureIngress(grant) { submit -> submit() }.also { admitted.complete(Unit) }
          }
        },
        accept = { events.send(it) },
      ))
      val link = transport.open("paired", 17, { events.send(it) }, { events.send(it) })
      checkHello(peer)

      val firstHeader = header(1, 0, 3)
      peer.send(
        header(13, 0, 0) + header(0, 0, 1) + byteArrayOf(8) + header(2, 0, 1) + byteArrayOf(9)
          + firstHeader.copyOfRange(0, 5),
      )
      assertEquals(2, (withTimeout(2_000) { events.receive() } as MirrorInbound).kind.value)
      assertFalse(admitted.isCompleted)
      current.set(first)
      peer.send(firstHeader.copyOfRange(5, 14))
      withTimeout(2_000) { admitted.await() }
      current.set(next)
      peer.send(byteArrayOf(0, 0)) // Length stays incomplete across this send.
      assertTrue(events.tryReceive().isFailure)
      peer.send(byteArrayOf(1) + header(1, 1, 2) + byteArrayOf(4, 5))
      val a = withTimeout(2_000) { events.receive() } as MirrorLivePicture
      val b = withTimeout(2_000) { events.receive() } as MirrorLivePicture
      assertEquals(first, a.ingress.grant)
      assertEquals(next, b.ingress.grant)
      assertEquals(17, a.inbound.owner)
      assertFalse(a.inbound.isKeyframe)
      assertTrue(b.inbound.isKeyframe)
      assertArrayEquals(byteArrayOf(0, 0, 1), a.inbound.payload)
      assertArrayEquals(byteArrayOf(4, 5), b.inbound.payload)

      assertTrue(runCatching { link.send(MirrorWireKind.HELLO, null) { error("second hello authorized") } }.isFailure)
      link.send(MirrorWireKind.VIEWPORT, byteArrayOf(7)) { true }
      assertEquals(9, peer.read().first)
      link.close()
      link.close()
      assertEquals(1, peer.releases.get())
      peer.expectClosed()
      assertTrue(events.tryReceive().isFailure)
    }
  }

  @Test
  fun failuresRevokeQueuedWritesCloseExactSocketsAndReclaimLateDials(): Unit = runBlocking {
    val malformed = listOf(
      header(2, 0, 1).copyOf(6),
      header(2, 0, 4) + byteArrayOf(5),
      header(2, 0, -1),
      header(1, 1, (32 shl 20) + 1),
    )
    for ((index, bad) in malformed.withIndex()) {
      Peer().use { peer ->
        val events = Channel<Any>(Channel.UNLIMITED)
        val link = transport(peer).open("paired", 9, { events.send(it) }, { events.send(it) })
        checkHello(peer)
        peer.send(bad)
        if (index < 2) peer.other.shutdownOutput()
        assertTrue(withTimeout(2_000) { events.receive() } is MirrorGoodbye)
        peer.expectClosed()
        link.close()
        assertEquals(1, peer.releases.get())
        assertTrue(events.tryReceive().isFailure)
      }
    }

    for ((json, expected) in listOf(
      """{"reason":"windowClosed","message":"closed","reconnect":true}""" to
        MirrorGoodbye("closed", false, windowClosed = true, hostReason = "windowClosed"),
      """{"reason":"future","message":"later","reconnect":true}""" to
        MirrorGoodbye("later", true, hostReason = "future"),
      """{"reason":"pairingRequired"}""" to MirrorGoodbye(null, false, hostReason = "pairingRequired"),
      """{"reason":"quit","reconnect":true}""" to MirrorGoodbye(null, true, hostReason = "quit"),
      """{"reason":"sleep","message":"The Mac went to sleep.","reconnect":true}""" to
        MirrorGoodbye("The Mac went to sleep.", true, hostReason = "sleep"),
      """{"message":"ignore","reconnect":true}""" to MirrorGoodbye(null, false),
      """{"reason":"busy","message":123,"reconnect":true}""" to MirrorGoodbye(null, false),
      """{"reason":"busy","message":"ignore","reconnect":"true"}""" to MirrorGoodbye(null, false),
      """{"reason":"busy","message":"try later","reconnect":true}""" to
        MirrorGoodbye("try later", true, hostReason = "busy"),
      """{"reason":"busy","message":null,"reconnect":null}""" to MirrorGoodbye(null, false, hostReason = "busy"),
    )) {
      Peer().use { peer ->
        val closed = CompletableDeferred<MirrorGoodbye>()
        val link = transport(peer).open("paired", 9, { error("unexpected packet") }, { closed.complete(it) })
        checkHello(peer)
        val payload = json.toByteArray()
        peer.send(header(22, 0, payload.size) + payload)
        assertEquals(expected, withTimeout(2_000) { closed.await() })
        peer.expectClosed()
        link.close()
      }
    }

    Peer().use { peer ->
      val closed = CompletableDeferred<MirrorGoodbye>()
      val link = transport(peer).open("paired", 9, {
        throw IllegalStateException("reader callback fixture")
      }, { closed.complete(it) })
      checkHello(peer)
      peer.send(header(2, 0, 1) + byteArrayOf(9))
      assertEquals(MirrorGoodbye(null, false, transportLost = true), withTimeout(2_000) { closed.await() })
      peer.expectClosed()
      assertTrue(peer.clientClosed)
      link.close()
      assertEquals(1, peer.releases.get())
    }

    Peer().use { old ->
      Peer().use { replacement ->
        val closed = CompletableDeferred<MirrorGoodbye>()
        val a = transport(old, writeMillis = 2_000).open("paired", 1, {}, { closed.complete(it) })
        val b = transport(replacement).open("paired", 2, {}, { error("replacement closed") })
        checkHello(old)
        checkHello(replacement)
        val started = CompletableDeferred<Unit>()
        val active = async(start = CoroutineStart.UNDISPATCHED) {
          a.send(MirrorWireKind.VIEWPORT, ByteArray(1 shl 20)) {
            started.complete(Unit)
            true
          }
        }
        withTimeout(2_000) { started.await() }
        assertFalse(active.isCompleted)
        val valid = AtomicBoolean(true)
        val checked = AtomicBoolean()
        val queued = async(start = CoroutineStart.UNDISPATCHED) {
          runCatching {
            a.send(MirrorWireKind.VIEWER_MODE_REQUEST, byteArrayOf(12)) {
              checked.set(true)
              valid.get()
            }
          }
        }
        assertFalse(checked.get())
        valid.set(false)
        assertEquals(9, old.read().first) // Let the first write complete only after revoking the second.
        withTimeout(2_000) { active.await() }
        assertTrue(withTimeout(2_000) { queued.await() }.isFailure)
        assertTrue(checked.get())
        a.send(MirrorWireKind.VIEWPORT, byteArrayOf(15)) { true }
        val oldNext = old.read()
        assertEquals(9, oldNext.first)
        assertArrayEquals(byteArrayOf(15), oldNext.second)

        val blockedStarted = CompletableDeferred<Unit>()
        val blocked = async(start = CoroutineStart.UNDISPATCHED) {
          runCatching {
            a.send(MirrorWireKind.VIEWPORT, ByteArray(1 shl 20)) { blockedStarted.complete(Unit); true }
          }
        }
        withTimeout(2_000) { blockedStarted.await() }
        val retired = async(start = CoroutineStart.UNDISPATCHED) {
          runCatching { a.send(MirrorWireKind.VIEWER_MODE_REQUEST, byteArrayOf(13)) { error("retired write authorized") } }
        }
        assertFalse(blocked.isCompleted)
        withTimeout(500) { a.close(); a.close() }
        assertTrue(withTimeout(500) { blocked.await() }.isFailure)
        assertTrue(withTimeout(500) { retired.await() }.isFailure)
        assertEquals(1, old.releases.get())
        assertFalse(closed.isCompleted)
        assertEquals(0, replacement.releases.get())
        b.send(MirrorWireKind.VIEWPORT, byteArrayOf(14)) { true }
        val next = replacement.read()
        assertEquals(9, next.first)
        assertArrayEquals(byteArrayOf(14), next.second)
        b.close()
      }
    }

    Peer().use { peer ->
      val closed = CompletableDeferred<MirrorGoodbye>()
      val link = transport(peer, writeMillis = 120).open("paired", 9, {}, { closed.complete(it) })
      checkHello(peer)
      assertTrue(withTimeout(2_000) {
        runCatching { link.send(MirrorWireKind.VIEWPORT, ByteArray(1 shl 20)) { true } }
      }.isFailure)
      withTimeout(2_000) { closed.await() }
      assertEquals(1, peer.releases.get())
    }

    for (cancel in listOf(false, true)) {
      Peer().use { peer ->
        val started = CompletableDeferred<Unit>()
        val returnSocket = CompletableDeferred<Unit>()
        val late = MirrorLiveTransport(MirrorLocalDialer { _, _ ->
          withContext(NonCancellable) { started.complete(Unit); returnSocket.await(); peer.endpoint() }
        }, MirrorNegotiatedHello(), openTimeoutMillis = if (cancel) 2_000 else 150)
        val open = async {
          runCatching { late.open("paired", 5, { error("late message") }, { error("late callback") }) }
        }
        withTimeout(2_000) { started.await() }
        if (cancel) open.cancel()
        withTimeout(1_000) { open.join() }
        if (!cancel) assertTrue(open.await().isFailure)
        assertEquals(0, peer.releases.get())
        returnSocket.complete(Unit)
        peer.expectClosed()
        assertEquals(1, peer.releases.get())
      }
    }
  }

  @Test
  fun completedWriteSurvivesItsDeadlineWhileWriterIsHeld(): Unit = runBlocking {
    Peer().use { peer ->
      val abortEntered = CompletableDeferred<Unit>()
      val link = transport(peer, writeMillis = 300, beforeAbort = { abortEntered.complete(Unit) })
        .open("paired", 1, {}, {})
      checkHello(peer)
      val successObserved = CompletableDeferred<Unit>()
      val releaseWriter = CountDownLatch(1)
      // Resume inline from the production result. Hold the writer before its timer cleanup.
      val sending = async(Dispatchers.Unconfined, start = CoroutineStart.UNDISPATCHED) {
        link.send(MirrorWireKind.VIEWPORT, byteArrayOf(21)) { true }
        successObserved.complete(Unit)
        check(releaseWriter.await(4, TimeUnit.SECONDS))
      }
      try {
        withTimeout(2_000) { successObserved.await() }
        assertArrayEquals(byteArrayOf(21), peer.read().second)
        assertEquals("completed write still retired the link", null, withTimeoutOrNull(650) { abortEntered.await() })
      } finally {
        releaseWriter.countDown()
      }
      withTimeout(2_000) { sending.await() }
      link.send(MirrorWireKind.VIEWPORT, byteArrayOf(22)) { true }
      assertArrayEquals(byteArrayOf(22), peer.read().second)
      link.close()
    }
  }

  @Test
  fun deadlineAndConcurrentCloseWaitForExactAbort(): Unit = runBlocking {
    Peer().use { peer ->
      val releaseAbort = CountDownLatch(1)
      val abortEntered = CompletableDeferred<Unit>()
      val link = transport(peer, writeMillis = 300, beforeAbort = {
        abortEntered.complete(Unit)
        check(releaseAbort.await(4, TimeUnit.SECONDS))
      }).open("paired", 1, {}, {})
      checkHello(peer)
      val sending = async(start = CoroutineStart.UNDISPATCHED) {
        runCatching { link.send(MirrorWireKind.VIEWPORT, ByteArray(1 shl 20)) { true } }
      }
      try {
        withTimeout(2_000) { abortEntered.await() }
        val firstReturned = CompletableDeferred<Unit>()
        val cancelledReturned = CompletableDeferred<Unit>()
        val first = async(start = CoroutineStart.UNDISPATCHED) {
          try { link.close() } finally { firstReturned.complete(Unit) }
        }
        val cancelled = async(start = CoroutineStart.UNDISPATCHED) {
          try { link.close() } finally { cancelledReturned.complete(Unit) }
        }
        cancelled.cancel()
        assertFalse("close returned while the native abort was held", firstReturned.isCompleted)
        assertFalse("cancelled close returned before revocation", cancelledReturned.isCompleted)
        assertFalse(peer.clientClosed)
        val sent = withTimeout(2_000) { sending.await() }
        assertTrue("deadline lost the completion claim", sent.exceptionOrNull() is SocketTimeoutException)
        assertEquals(1, peer.releases.get())

        // Drain the genuine write while abort is still held. A native write may now return,
        // but the deadline already owns the only result.
        assertEquals(1 shl 20, peer.read().second.size)
        assertTrue(sending.await().exceptionOrNull() is SocketTimeoutException)
        releaseAbort.countDown()
        withTimeout(2_000) { first.await(); cancelled.join() }
        assertTrue(firstReturned.isCompleted && cancelledReturned.isCompleted && peer.clientClosed)
        peer.expectClosed()
        assertEquals(1, peer.releases.get())
      } finally {
        releaseAbort.countDown()
      }
    }
  }

  @Test
  fun windowArtworkIsBoundedAndAnOversizedOneNeverClosesTheLink() = runBlocking {
    Peer().use { peer ->
      val events = Channel<Any>(Channel.UNLIMITED)
      val closed = CompletableDeferred<MirrorGoodbye>()
      val link = transport(peer).open("paired", 9, { events.send(it) }, { closed.complete(it) })
      checkHello(peer)
      val icon = byteArrayOf(89, 80, 78, 71, 13, 10, 26, 10)
      peer.send(header(MirrorWireKind.WINDOW_ARTWORK.value, 0, icon.size) + icon)
      val first = withTimeout(2_000) { events.receive() } as MirrorInbound
      assertEquals(MirrorWireKind.WINDOW_ARTWORK, first.kind)
      assertArrayEquals(icon, first.payload)
      // Over the cap: drained, not an error, and the next packet still arrives.
      peer.send(header(MirrorWireKind.WINDOW_ARTWORK.value, 0, 65_537) + ByteArray(65_537))
      peer.send(header(2, 0, 1) + byteArrayOf(9))
      val next = withTimeout(4_000) { events.receive() } as MirrorInbound
      assertEquals(MirrorWireKind.WINDOW_LIST, next.kind)
      assertFalse(closed.isCompleted)
      // Past the ordinary packet limit it is no icon: the link ends as for any kind.
      peer.send(header(MirrorWireKind.WINDOW_ARTWORK.value, 0, (4 shl 20) + 1))
      withTimeout(2_000) { closed.await() }
      link.close()
    }
  }

  @Test
  fun terminalLinkRejectsGeneralMetadataKinds() = runBlocking {
    for (kind in listOf(
      MirrorWireKind.HOST_SETTINGS.value, MirrorWireKind.MAC_INFO.value, MirrorWireKind.WINDOW_ARTWORK.value,
    )) {
      Peer().use { peer ->
        val closed = CompletableDeferred<MirrorGoodbye>()
        val link = transport(peer, channel = MirrorLiveChannel.TERMINAL)
          .open("paired", 9, { error("unexpected packet") }, { closed.complete(it) })
        checkHello(peer)
        peer.send(header(kind, 0, 2) + byteArrayOf(1, 2))
        withTimeout(2_000) { closed.await() }
        peer.expectClosed()
        link.close()
      }
    }
  }

  private fun transport(
    peer: Peer,
    writeMillis: Long = 1_000,
    pictureSink: MirrorLivePictureSink? = null,
    beforeAbort: () -> Unit = {},
    channel: MirrorLiveChannel = MirrorLiveChannel.MIRROR,
  ) =
    MirrorLiveTransport(
      MirrorLocalDialer { id, deadline ->
        assertEquals("paired", id)
        assertTrue(deadline - System.nanoTime() > 0)
        peer.endpoint(beforeAbort)
      },
      MirrorNegotiatedHello(appVersion = "0.7", protocolVersion = 1), pictureSink,
      writeTimeoutMillis = writeMillis,
      channel = channel,
    )

  private fun checkHello(peer: Peer) {
    val (kind, payload) = peer.read()
    assertEquals(23, kind)
    val hello = JSONObject(payload.toString(Charsets.UTF_8))
    assertEquals("0.7", hello.getString("appVersion"))
    assertEquals(1, hello.getInt("protocol"))
    assertEquals(1, hello.getInt("viewerModes"))
    assertFalse(hello.has("mirrorAutomaticControl"))
  }

  private class Peer : AutoCloseable {
    val releases = AtomicInteger()
    private val local = InetAddress.getByName("127.0.0.1")
    private val client = Socket()
    val other: Socket

    init {
      ServerSocket(0, 1, local).use { server ->
        client.sendBufferSize = 4096
        client.tcpNoDelay = true
        client.connect(InetSocketAddress(local, server.localPort))
        other = server.accept()
      }
      other.soTimeout = 3_000
    }

    private val input = DataInputStream(other.getInputStream())
    val clientClosed: Boolean get() = client.isClosed
    fun endpoint(beforeAbort: () -> Unit = {}) = MirrorAuthenticatedSocket(client) {
      releases.incrementAndGet()
      try { beforeAbort() } finally { client.close() }
    }
    fun send(bytes: ByteArray) = other.getOutputStream().write(bytes)
    fun read(): Pair<Int, ByteArray> {
      val bytes = ByteArray(14)
      input.readFully(bytes)
      val payload = ByteArray(ByteBuffer.wrap(bytes).getInt(10))
      input.readFully(payload)
      return (bytes[0].toInt() and 255) to payload
    }
    fun expectClosed() {
      try {
        assertEquals(-1, input.read())
      } catch (_: SocketException) {
        // Aborting with unread data may reset a TCP peer.
      }
    }
    override fun close() {
      client.close()
      other.close()
    }
  }

  private fun header(kind: Int, flag: Int, length: Int): ByteArray =
    ByteBuffer.allocate(14).put(kind.toByte()).putLong(0).put(flag.toByte()).putInt(length).array()
}
