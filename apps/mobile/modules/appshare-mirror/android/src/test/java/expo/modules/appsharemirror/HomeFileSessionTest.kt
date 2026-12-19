package expo.modules.appsharemirror

import java.io.ByteArrayInputStream
import java.io.DataInputStream
import java.io.InputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketTimeoutException
import java.nio.ByteBuffer
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class HomeFileSessionTest {
  @get:Rule
  val temp = TemporaryFolder()

  @get:Rule
  val limit: org.junit.rules.Timeout =
    org.junit.rules.Timeout.builder().withTimeout(60, TimeUnit.SECONDS).build()

  private val grant = "0f5c2f5e-6a1b-4c3d-9e8f-0a1b2c3d4e5f"
  private val macId = "ABCDEFGH23456789"

  @Test
  fun helloIsExactlyTheUploadFieldsAndNothingIsSentBeforeTheAnswer() = runBlocking {
    Harness().use { h ->
      val peer = h.open()
      val started = System.nanoTime()
      h.session.start()
      val hello = peer.read()
      // The Mac treats a link that has not sent its Hello within 2 s as a viewer.
      assertTrue((System.nanoTime() - started) / 1_000_000 < 2_000)
      assertEquals(23, hello.first)
      val json = JSONObject(hello.second.toString(Charsets.UTF_8))
      assertEquals(
        setOf("appVersion", "build", "protocol", "device", "fileSend", "uploadGrantBinding", "filesOnly"),
        json.keys().asSequence().toSet(),
      )
      assertEquals(1, json.getInt("filesOnly"))
      peer.expectSilence(300)
      peer.send(status())
      h.events.await { it.link == HomeFileLink.READY }
      h.session.close()
    }
  }

  @Test
  fun aLateGrantWinsAndAMissingOneShowsNotAllowedAfterTheHint() = runBlocking {
    Harness().use { h ->
      val peer = h.open()
      h.session.start()
      peer.read()
      peer.send(status(grant = null))
      h.events.await { it.link == HomeFileLink.NOT_ALLOWED }
      peer.send(status())
      h.events.await { it.link == HomeFileLink.READY }
      h.session.close()
    }
  }

  @Test
  fun anOlderMacWithoutTheAnswerBecomesOutdated() = runBlocking {
    Harness().use { h ->
      val peer = h.open()
      h.session.start()
      peer.read()
      peer.send(status(filesOnly = false))
      h.events.await { it.link == HomeFileLink.OUTDATED }
      // An older Mac sends no filesOnly: nothing is offered, not even an empty file.
      peer.expectNoUpload(200)
      h.session.close()
    }
  }

  @Test
  fun theOfferCarriesTheCurrentGrant() = runBlocking {
    Harness().use { h ->
      val peer = h.open()
      h.session.start()
      peer.read()
      peer.send(status())
      h.events.await { it.link == HomeFileLink.READY }
      val next = "11111111-2222-4333-8444-555555555555"
      peer.send(status(grant = next))
      // Wait until the new grant is the session's before the tap, or the
      // change would cancel the batch it authorized.
      h.events.await { it.link == HomeFileLink.READY }
      val id = h.add(ByteArray(10))
      h.session.send(listOf(id))
      assertEquals(next, peer.readUpload().grant)
      h.session.close()
    }
  }

  @Test
  fun aLockedMacShowsLockedAndStops() = runBlocking {
    Harness().use { h ->
      val peer = h.open()
      h.session.start()
      peer.read()
      peer.send(status(locked = true))
      h.events.await { it.link == HomeFileLink.LOCKED }
      h.session.close()
    }
  }

  @Test
  fun aOnePieceWindowIsObeyed() = runBlocking {
    Harness().use { h ->
      val peer = h.open()
      h.session.start()
      peer.read()
      peer.send(status())
      h.events.await { it.link == HomeFileLink.READY }
      val id = h.add(ByteArray(200_000) { (it % 251).toByte() })
      h.session.send(listOf(id))
      val offer = peer.readUpload()
      assertEquals(HomeFileWire.Op.OFFER.value, offer.op)
      peer.send(accept(offer.id, 65_536))
      assertEquals(65_536, peer.readChunk().size)
      peer.expectNoUpload(250)
      peer.send(ack(offer.id, 65_536))
      assertEquals(65_536, peer.readChunk().size)
      peer.send(ack(offer.id, 131_072))
      assertEquals(65_536, peer.readChunk().size)
      peer.send(ack(offer.id, 196_608))
      assertEquals(200_000 - 196_608, peer.readChunk().size)
      peer.send(receipt(offer.id))
      h.events.await { event -> event.items.single().state == HomeFileState.SENT }
      h.session.close()
    }
  }

  @Test
  fun aReceiptReleasesThePickForTheNextBatch() = runBlocking {
    Harness().use { h ->
      val peer = h.open()
      h.session.start()
      peer.read()
      peer.send(status())
      h.events.await { it.link == HomeFileLink.READY }
      val id = h.add(ByteArray(1000) { 3 })
      h.session.send(listOf(id))
      val offer = peer.readUpload()
      peer.send(accept(offer.id, 65_536))
      peer.readChunk()
      peer.send(receipt(offer.id))
      h.events.await { event -> event.items.single().state == HomeFileState.SENT }
      // The sent row stays in the list, but its pick no longer takes a slot:
      // the next batch must not be refused by the native cap.
      assertNull("a sent pick still holds its slot", h.picks.entry(id))
      h.session.close()
    }
  }

  @Test
  fun aFourPieceWindowIsObeyed() = runBlocking {
    Harness().use { h ->
      val peer = h.open()
      h.session.start()
      peer.read()
      peer.send(status())
      h.events.await { it.link == HomeFileLink.READY }
      val id = h.add(ByteArray(200_000) { (it % 251).toByte() })
      h.session.send(listOf(id))
      val offer = peer.readUpload()
      peer.send(accept(offer.id, 4 * 65_536L))
      assertEquals(65_536, peer.readChunk().size)
      assertEquals(65_536, peer.readChunk().size)
      assertEquals(65_536, peer.readChunk().size)
      assertEquals(200_000 - 196_608, peer.readChunk().size)
      peer.send(ack(offer.id, 200_000))
      peer.send(receipt(offer.id))
      h.events.await { event -> event.items.single().state == HomeFileState.SENT }
      h.session.close()
    }
  }

  @Test
  fun zeroBytesIsUnconfirmedFromTheOfferAndNeedsAReceipt() = runBlocking {
    Harness().use { h ->
      val peer = h.open()
      h.session.start()
      peer.read()
      peer.send(status())
      h.events.await { it.link == HomeFileLink.READY }
      val id = h.add(ByteArray(0))
      h.session.send(listOf(id))
      val offer = peer.readUpload()
      assertEquals(0, offer.size)
      h.events.await { event -> event.items.single().state == HomeFileState.UNCONFIRMED }
      peer.send(accept(offer.id, 65_536))
      peer.send(receipt(offer.id))
      h.events.await { event -> event.items.single().state == HomeFileState.SENT }
      h.session.close()
    }
  }

  @Test
  fun aLostReceiptStaysUnconfirmedWithNoAutomaticResend() = runBlocking {
    Harness().use { h ->
      val peer = h.open()
      h.session.start()
      peer.read()
      peer.send(status())
      h.events.await { it.link == HomeFileLink.READY }
      val id = h.add(ByteArray(1000) { 3 })
      h.session.send(listOf(id))
      val offer = peer.readUpload()
      peer.send(accept(offer.id, 65_536))
      peer.readChunk()
      val ended = h.events.await {
        !it.sending && it.items.single().state == HomeFileState.UNCONFIRMED &&
          it.items.single().reason == HomeFileReason.NO_ANSWER
      }
      // The Mac is told to drop the doubtful transfer; nothing is offered again.
      assertEquals(HomeFileWire.Op.CANCEL.value, peer.readUpload().op)
      peer.expectNoUpload(400)
      h.session.close()
    }
  }

  @Test
  fun aFileChangedBetweenTheReadsFailsBeforeItsLastPiece() = runBlocking {
    Harness().use { h ->
      val peer = h.open()
      h.session.start()
      peer.read()
      peer.send(status())
      h.events.await { it.link == HomeFileLink.READY }
      val source = MemorySource("notes.pdf", ByteArray(10_000) { 1 })
      val id = h.addSource(source)
      h.session.send(listOf(id))
      val offer = peer.readUpload()
      source.identity = source.identity?.copy(size = 10_001)
      peer.send(accept(offer.id, 65_536))
      h.events.await { event -> event.items.single().state == HomeFileState.FAILED }
      assertEquals(HomeFileReason.CHANGED, h.session.event().items.single().reason)
      assertEquals(HomeFileWire.Op.CANCEL.value, peer.readUpload().op)
      peer.expectNoUpload(250)
      h.session.close()
    }
  }

  @Test
  fun aRevokedGrantFailsTheItemWithoutACopy() = runBlocking {
    Harness().use { h ->
      val peer = h.open()
      h.session.start()
      peer.read()
      peer.send(status())
      h.events.await { it.link == HomeFileLink.READY }
      val id = h.addSource(MemorySource("gone.bin", ByteArray(100) { 1 }).apply { failOnRead = true })
      h.session.send(listOf(id))
      h.events.await { event -> event.items.single().state == HomeFileState.FAILED }
      assertEquals(HomeFileReason.UNREADABLE, h.session.event().items.single().reason)
      peer.expectNoUpload(250)
      h.session.close()
    }
  }

  @Test
  fun stopWhileAWriteIsBlockedEndsTheBatch() = runBlocking {
    Harness().use { h ->
      val peer = h.open()
      h.session.start()
      peer.read()
      peer.send(status())
      h.events.await { it.link == HomeFileLink.READY }
      val id = h.add(ByteArray(4 shl 20) { 9 })
      h.session.send(listOf(id))
      val offer = peer.readUpload()
      peer.send(accept(offer.id, 65_536))
      peer.readChunk()
      h.session.stop()
      h.events.await { it.stop == HomeFileStop.CANCELLED && !it.sending }
      h.session.close()
    }
  }

  @Test
  fun leavingAndReturningKeepsTheListAndReconnectsForStatusOnly() = runBlocking {
    Harness().use { h ->
      val peer = h.open()
      h.session.start()
      peer.read()
      peer.send(status())
      h.events.await { it.link == HomeFileLink.READY }
      val id = h.add(ByteArray(64) { 1 })
      h.session.background()
      h.events.await { it.link == HomeFileLink.CLOSED }
      assertEquals(listOf(id), h.session.event().items.map { it.id })

      val replacement = h.open()
      h.session.foreground()
      replacement.read()
      replacement.send(status())
      h.events.await { it.link == HomeFileLink.READY }
      replacement.expectSilence(300)
      h.session.send(listOf(id))
      val offer = replacement.readUpload()
      assertEquals(HomeFileWire.Op.OFFER.value, offer.op)
      h.session.close()
    }
  }

  @Test
  fun tryingAgainAfterALinkLossKeepsThePicksAndReconnects() = runBlocking {
    Harness().use { h ->
      val peer = h.open()
      h.session.start()
      peer.read()
      peer.send(status())
      h.events.await { it.link == HomeFileLink.READY }
      val id = h.add(ByteArray(64) { 1 })
      peer.other.close()
      h.events.await { it.link == HomeFileLink.CLOSED }

      // openHomeFiles again for the same owner: reconnect, same picks, no send.
      val next = h.open()
      h.session.reconnectForStatus()
      next.read()
      next.send(status())
      h.events.await { it.link == HomeFileLink.READY }
      assertEquals(listOf(id), h.session.event().items.map { it.id })
      next.expectSilence(300)
      h.session.close()
    }
  }

  @Test
  fun aFilesLinkIsBlockedWhileAMirrorOrTerminalHoldsTheRoute() = runBlocking {
    Harness().use { h ->
      assertTrue(HomeTerminalAdmission.noteMirror("mirror-1"))
      h.session.start()
      h.events.await { it.link == HomeFileLink.BLOCKED_BY_MIRROR }
      HomeTerminalAdmission.forgetMirror("mirror-1")
      h.session.close()
    }
  }

  // MARK: - Harness

  private inner class Harness : AutoCloseable {
    init {
      HomeTerminalAdmission.invalidate()
    }

    val route = ScriptedRoute()
    val events = Channel<HomeFilesEvent>(Channel.UNLIMITED)
    val picks = HomeFilePicks(temp.newFolder(), maxFileSize = HomeFileWire.MAX_FILE_SIZE)
    val session = HomeFileSession(
      1, macId, "rev-1", route,
      MirrorNegotiatedHello("0.7.0", "1", 1, "Test phone", filesOnly = true),
      picks, { events.trySend(it) },
      timings = HomeFileSession.Timings(
        notAllowedMillis = 250,
        outdatedMillis = 400,
        offerSpacingMillis = 1,
        ackTimeoutMillis = 800,
        rateLimitDelayMillis = 10,
        progressIntervalMillis = 0,
        dialTimeoutMillis = 3_000,
      ),
    )

    fun open(): MacPeer = MacPeer().also { route.pending.put(it) }

    fun add(bytes: ByteArray): String = addSource(MemorySource("file-${bytes.size}.bin", bytes))

    fun addSource(source: HomeFileSource): String {
      val id = session.add(source) ?: error("not added")
      // The add publishes one snapshot, as reading it always has.
      assertEquals(id, session.event().items.last().id)
      return id
    }

    override fun close() {
      session.close()
      HomeTerminalAdmission.invalidate()
    }
  }

  private class ScriptedRoute : MirrorHomeRouteSource {
    val pending = LinkedBlockingQueue<MacPeer>()

    override fun captureTicket(
      macId: String, revision: String?, deadlineNanos: Long, isCurrent: () -> Boolean,
    ): MirrorHomeRouteSource.Ticket = object : MirrorHomeRouteSource.Ticket {
      override fun open(): MirrorHomeRouteSource.Link {
        val peer = pending.poll(5, TimeUnit.SECONDS)
          ?: throw MirrorHomeRouteSource.OpenError(MirrorHomeRouteSource.Reason.UNAVAILABLE)
        return object : MirrorHomeRouteSource.Link {
          override fun socketIfCurrent(): Socket? = peer.client.takeIf { !it.isClosed }
          override fun close() {
            peer.close()
          }
        }
      }

      override fun cancel() = Unit
      override fun observeRevocation(retire: () -> Unit): () -> Unit = { }
    }
  }

  private class MemorySource(
    override val name: String,
    private val bytes: ByteArray,
    override val mimeType: String? = null,
  ) : HomeFileSource {
    override val declaredSize: Long = bytes.size.toLong()
    override val seekable = true
    var identity: HomeFileIdentity? = HomeFileIdentity(bytes.size.toLong(), 1, "memory")
    var failOnRead = false

    override fun identity(): HomeFileIdentity? = identity

    override fun readAt(offset: Long, buffer: ByteArray, length: Int): Int {
      if (failOnRead) throw SecurityException("revoked")
      if (offset >= bytes.size) return -1
      val count = minOf(length.toLong(), bytes.size - offset).toInt()
      bytes.copyInto(buffer, 0, offset.toInt(), offset.toInt() + count)
      return count
    }

    override fun openStream(): InputStream = ByteArrayInputStream(bytes)
    override fun close() = Unit
  }

  private data class Upload(val op: Int, val id: String, val size: Int = 0, val window: Long = 0, val grant: String? = null)

  private inner class MacPeer : AutoCloseable {
    val client = Socket()
    val other: Socket
    private val input: DataInputStream

    init {
      ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { server ->
        client.sendBufferSize = 4096
        client.tcpNoDelay = true
        client.connect(InetSocketAddress(InetAddress.getByName("127.0.0.1"), server.localPort))
        other = server.accept()
      }
      other.soTimeout = 4_000
      input = DataInputStream(other.getInputStream())
    }

    fun send(bytes: ByteArray) = other.getOutputStream().write(bytes)

    fun read(): Pair<Int, ByteArray> {
      val header = ByteArray(14)
      input.readFully(header)
      val length = ByteBuffer.wrap(header).getInt(10)
      val payload = ByteArray(length)
      input.readFully(payload)
      return (header[0].toInt() and 255) to payload
    }

    /** The next app frame, skipping and answering the link's own pings. */
    fun readApp(): Pair<Int, ByteArray> {
      while (true) {
        val packet = read()
        if (packet.first == MirrorWireKind.PING.value) {
          send(header(MirrorWireKind.PONG.value, packet.second.size) + packet.second)
          continue
        }
        return packet
      }
    }

    fun readUpload(): Upload {
      val (kind, payload) = readApp()
      assertEquals(209, kind)
      val op = payload[0].toInt()
      return when (HomeFileWire.Op.entries.first { it.value == op }) {
        HomeFileWire.Op.CHUNK -> {
          val id = payload.decodeToString(1, 37)
          Upload(op, id, payload.size - HomeFileWire.CHUNK_HEADER_BYTES)
        }
        HomeFileWire.Op.OFFER -> {
          val json = JSONObject(payload.decodeToString(1, payload.size))
          Upload(op, json.getString("id"), json.getLong("size").toInt(), 0, json.optString("uploadGrant"))
        }
        else -> Upload(op, JSONObject(payload.decodeToString(1, payload.size)).getString("id"))
      }
    }

    fun readChunk(): ByteArray {
      val (kind, payload) = readApp()
      assertEquals(209, kind)
      assertEquals(HomeFileWire.Op.CHUNK.value, payload[0].toInt())
      return payload.copyOfRange(HomeFileWire.CHUNK_HEADER_BYTES, payload.size)
    }

    fun expectNoUpload(millis: Int) {
      other.soTimeout = millis
      assertThrows(SocketTimeoutException::class.java) {
        while (true) {
          val packet = read()
          if (packet.first == MirrorWireKind.PING.value) {
            send(header(MirrorWireKind.PONG.value, packet.second.size) + packet.second)
            continue
          }
          throw AssertionError("unexpected kind ${packet.first}")
        }
      }
    }

    fun expectSilence(millis: Int) {
      other.soTimeout = millis
      assertThrows(SocketTimeoutException::class.java) {
        while (true) {
          val packet = read()
          if (packet.first == MirrorWireKind.PING.value) {
            send(header(MirrorWireKind.PONG.value, packet.second.size) + packet.second)
            continue
          }
          throw AssertionError("unexpected kind ${packet.first}")
        }
      }
    }

    override fun close() {
      client.close()
      other.close()
    }
  }

  private fun header(kind: Int, length: Int): ByteArray =
    ByteBuffer.allocate(14).put(kind.toByte()).putLong(0).put(0).putInt(length).array()

  private fun packet(kind: Int, payload: ByteArray): ByteArray = header(kind, payload.size) + payload

  private fun status(
    locked: Boolean = false,
    receive: Boolean = true,
    grant: String? = this.grant,
    filesOnly: Boolean = true,
  ): ByteArray {
    val json = JSONObject().put("locked", locked)
    if (filesOnly) json.put("filesOnly", 1)
    if (receive) json.put("hostFileReceive", 1)
    grant?.let { json.put("uploadGrant", it) }
    return packet(MirrorWireKind.WINDOW_LIST.value, json.toString().toByteArray())
  }

  private fun accept(id: String, window: Long): ByteArray =
    packet(MirrorWireKind.FILE.value, byteArrayOf(14) + JSONObject().put("id", id).put("window", window).toString().toByteArray())

  private fun ack(id: String, received: Long): ByteArray =
    packet(MirrorWireKind.FILE.value, byteArrayOf(16) + JSONObject().put("id", id).put("received", received).toString().toByteArray())

  private fun receipt(id: String): ByteArray =
    packet(
      MirrorWireKind.FILE.value,
      byteArrayOf(17) + JSONObject().put("id", id).put("verified", true)
        .put("savedFolder", "/Users/me/Downloads/AppShare").put("savedName", "file.bin").toString().toByteArray(),
    )

  private suspend fun Channel<HomeFilesEvent>.await(predicate: (HomeFilesEvent) -> Boolean): HomeFilesEvent =
    withTimeout(5_000) {
      while (true) {
        val event = receive()
        if (predicate(event)) return@withTimeout event
      }
      @Suppress("UNREACHABLE_CODE")
      error("no event")
    }
}
