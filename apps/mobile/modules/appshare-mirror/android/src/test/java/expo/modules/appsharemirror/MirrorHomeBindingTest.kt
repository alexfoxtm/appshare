package expo.modules.appsharemirror

import java.io.DataInputStream
import java.io.FilterInputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.DelicateCoroutinesApi
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch
import kotlinx.coroutines.newSingleThreadContext
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class, DelicateCoroutinesApi::class)
class MirrorHomeBindingTest {
  @Test
  fun composedRoutesScopeScreenSharingAndCleanupToTheExactOwner() = onMain {
    Peer().use { firstPeer ->
      Peer().use { secondPeer ->
        val allowFirstClose = CountDownLatch(1)
        val firstTicket = Ticket(firstPeer, releaseClose = allowFirstClose)
        val secondTicket = Ticket(secondPeer)
        val captured = ArrayList<Pair<String, Long>>()
        val source = MirrorHomeRouteSource { mac, deadline, _ ->
          captured += mac to deadline
          if (mac == "first") firstTicket else secondTicket
        }
        val registry = MirrorSessionRegistry()
        val claim = requireNotNull(registry.beginHomeComposition())
        val waiting = async(start = CoroutineStart.UNDISPATCHED) { registry.awaitHomeSettled() }
        assertFalse(waiting.isCompleted)
        assertNull(registry.beginHomeComposition())
        assertTrue(claim.install(source))
        waiting.await()
        claim.decline()
        val session = registry.get { makeSession(source = requireNotNull(it)) }
        assertSame(session, registry.get { error("session already created") })
        val lifetime = MirrorModuleLifetime {}
        val module = Any()
        lifetime.create(module, resumed = true)
        val foreground = lifetime.foreground(module)
        val focus = lifetime.routeFocus(module, requireNotNull(lifetime.beginRouteFocus(module, "first")))
        val openingOwners = ArrayList<String?>()
        session.onConnection = {
          if (it is MirrorSession.Connection.Connecting) openingOwners += session.ownerToken
        }

        val first = session.prepareRoute("first", foreground)
        assertTrue(captured.isEmpty())
        val connectingAt = System.nanoTime()
        session.connectRoute("first", first, foreground)
        assertTrue(captured.single().second - connectingAt >= 8_000_000_000L)
        assertEquals(listOf(first), openingOwners)
        assertEquals(first, session.ownerToken)
        assertFalse(firstPeer.read(23).has("mirrorAutomaticControl"))
        val contender = session.prepareRoute("second", foreground)
        expectError("superseded") { session.connectRoute("second", contender, foreground) }
        expectError("cancelled") { session.connectRoute("second", contender, foreground) }
        expectError("superseded") { session.shareScreenRoute(contender, focus, null) }
        expectError("notOffered") { session.rejectWindowShareRoute(first, focus) }
        assertEquals(listOf("first"), captured.map { it.first })

        val offered = CompletableDeferred<Unit>()
        session.onSources = {
          if (it.screenOffered) {
            assertFalse(it.canControl)
            offered.complete(Unit)
          }
        }
        firstPeer.list(granted = true)
        offered.await()
        val sharing = async { runCatching { session.shareScreenRoute(first, focus, null) } }
        assertFalse(withContext(Dispatchers.IO) { firstPeer.read(216) }.getBoolean("control"))
        session.stopSharingRoute(contender)
        session.disconnectRoute(contender)
        session.releaseRoute(contender)
        assertFalse(sharing.isCompleted)
        assertEquals(first, session.ownerToken)
        val stopped = async(start = CoroutineStart.UNDISPATCHED) { session.stopSharingRoute(first) }
        try {
          assertFalse(stopped.isCompleted)
          assertNull(session.ownerToken)
          val second = session.prepareRoute("second", foreground)
          session.connectRoute("second", second, foreground)
          secondPeer.read(23)
          firstTicket.closing.await()
          assertFalse(firstTicket.closed.isCompleted)
          allowFirstClose.countDown()
          stopped.await()
          firstTicket.closed.await()
          assertTrue(sharing.await().isFailure)
          session.releaseRoute(first)
          assertEquals(second, session.ownerToken)
          assertEquals(0, secondTicket.closes.get())
          session.disconnectRoute(second)
          secondTicket.closed.await()
          assertTrue(session.connection is MirrorSession.Connection.Closed)
        } finally {
          allowFirstClose.countDown()
          session.disconnect()
        }
      }
    }
  }

  @Test
  fun firstGetAndForegroundReplacementInvalidateUnconsumedAuthority() = onMain {
    val source = MirrorHomeRouteSource { _, _, _ -> error("stale reservation captured a ticket") }
    val registry = MirrorSessionRegistry()
    registry.awaitHomeSettled()
    val claim = requireNotNull(registry.beginHomeComposition())
    val waiting = async(start = CoroutineStart.UNDISPATCHED) { registry.awaitHomeSettled() }
    assertFalse(waiting.isCompleted)
    val plain = registry.get {
      assertNull(it)
      MirrorSession()
    }
    waiting.await()
    assertNull(plain.homeTransport)
    assertFalse(claim.install(source))
    assertNull(registry.beginHomeComposition())

    val session = makeSession(source = source)
    val lifetime = MirrorModuleLifetime {}
    val module = Any()
    lifetime.create(module, resumed = true)
    val first = lifetime.foreground(module)
    val attempt = session.prepareRoute("saved", first)
    expectError("cancelled") { session.connectRoute("different", attempt, first) }
    lifetime.pause(module)
    lifetime.resume(module)
    val second = lifetime.foreground(module)
    expectError("cancelled") { session.connectRoute("saved", attempt, second) }
    val released = session.prepareRoute("saved", second)
    assertTrue(attempt != released)
    session.releaseRoute(released)
    expectError("cancelled") { session.connectRoute("saved", released, second) }
    assertEquals(MirrorSession.Connection.Idle, session.connection)
  }

  @Test
  fun onlyTheForegroundModuleOwnsAViewOnlyHomeConnection() = onMain {
    val opened = AtomicInteger()
    val main = Thread.currentThread()
    Peer().use { peer ->
      val ticket = Ticket(peer)
      lateinit var routeCurrent: () -> Boolean
      val source = MirrorHomeRouteSource { macId, deadline, current ->
        assertSame(main, Thread.currentThread())
        assertEquals("saved", macId)
        assertTrue(deadline - System.nanoTime() in 1..8_000_000_000)
        opened.incrementAndGet()
        routeCurrent = current
        ticket
      }
      val sink = TestDecoder()
      val noDecoder: () -> TestDecoder = { error("decoder built") }
      for (unavailable in listOf(
        MirrorHomeBinding.createSession(false, "0.7", 317, "Fixture", source, makeDecoder = noDecoder),
        MirrorHomeBinding.createSession(true, " ", 317, "Fixture", source, makeDecoder = noDecoder),
        MirrorHomeBinding.createSession(true, "0.7", 317, "Fixture", null, makeDecoder = noDecoder),
      )) {
        assertNull(unavailable.pictureBinding)
        expectError("notConnected") { unavailable.connect("saved", "Fixture") }
      }
      assertEquals(0, opened.get())
      val session = MirrorHomeBinding.createSession(true, "0.7.0", 4_294_967_313, "Fixture", source) { sink }
      assertSame(sink, session.decoder)
      requireNotNull(session.pictureBinding)

      val retired = ArrayList<MirrorModuleLifetime.Foreground>()
      val lifetime = MirrorModuleLifetime { retired += it }
      val moduleA = Any()
      val moduleB = Any()
      lifetime.create(moduleA, resumed = true)
      val foregroundA = lifetime.foreground(moduleA)
      lifetime.pause(moduleA)
      expectError("cancelled") { session.connect("saved", "Fixture", foregroundA) }
      assertEquals(0, opened.get())
      lifetime.resume(moduleA)

      session.connect("saved", "Fixture", lifetime.foreground(moduleA))
      assertTrue(routeCurrent())
      val hello = peer.read(23)
      assertEquals("0.7.0", hello.getString("appVersion"))
      assertEquals("4294967313", hello.getString("build"))
      assertEquals("Fixture", hello.getString("device"))
      assertEquals(1, hello.getInt("protocol"))
      assertEquals(1, hello.getInt("viewerModes"))
      assertFalse(hello.has("mirrorAutomaticControl"))
      val offered = CompletableDeferred<Unit>()
      session.onSources = {
        if (it.screenOffered) {
          assertFalse(it.canControl)
          offered.complete(Unit)
        }
      }
      peer.send(1, byteArrayOf(3))
      peer.list(granted = false)
      offered.await()
      assertTrue(sink.submitted.tryReceive().isFailure)
      val share = async { runCatching { session.shareScreen(null, control = true) } }
      // Let the Main writer request enqueue before the blocking loopback read.
      val request = withContext(Dispatchers.IO) { peer.read(216) }
      assertFalse(request.getBoolean("control"))
      peer.list(granted = true)
      peer.send(1, byteArrayOf(9))
      assertEquals(9, sink.submitted.receive())
      assertFalse(share.isCompleted)
      assertNull(session.lastFrame)

      // A stale teardown cannot close a reopened foreground. Current destroy does.
      session.disconnectForeground(retired.single())
      assertTrue(routeCurrent())
      lifetime.destroy(moduleA)
      assertFalse(routeCurrent())
      val closed = CompletableDeferred<Unit>()
      session.onConnection = { if (it is MirrorSession.Connection.Closed) closed.complete(Unit) }
      session.disconnectForeground(retired.last())
      closed.await()
      ticket.closed.await()
      peer.expectEof()
      assertEquals(1, ticket.closes.get())
      assertEquals(0, ticket.cancels.get())
      assertTrue(share.await().isFailure)
      expectError("cancelled") { lifetime.foreground(moduleA) }
      lifetime.create(moduleB, resumed = true)
      val foregroundB = lifetime.foreground(moduleB)
      lifetime.destroy(moduleA)
      assertSame(foregroundB, lifetime.foreground(moduleB))
      assertEquals(1, opened.get())
    }
  }

  @Test
  fun splitPictureIsDroppedOnForegroundRetirementBeforeMainTeardown() = onMain {
    for (replaceModule in listOf(false, true)) {
      Peer().use { oldPeer ->
        Peer().use { newPeer ->
          val oldTicket = Ticket(oldPeer)
          val newTicket = Ticket(newPeer)
          val sink = TestDecoder()
          val source = MirrorHomeRouteSource { id, _, _ -> if (id == "old") oldTicket else newTicket }
          val session = MirrorHomeBinding.createSession(true, "0.7", 317, "Fixture", source) { sink }
          val allowTeardown = CompletableDeferred<Unit>()
          val teardownDone = CompletableDeferred<Unit>()
          val lifetime = MirrorModuleLifetime { retired ->
            launch(Dispatchers.Main) {
              allowTeardown.await()
              session.disconnectForeground(retired)
              teardownDone.complete(Unit)
            }
          }
          val module = Any()
          lifetime.create(module, resumed = true)
          val oldForeground = lifetime.foreground(module)
          session.connect("old", "Old", oldForeground)
          oldPeer.read(23)

          val oldOffer = CompletableDeferred<Unit>()
          session.onSources = { if (it.screenOffered) oldOffer.complete(Unit) }
          oldPeer.list(granted = false)
          oldOffer.await()
          val oldShare = async { runCatching { session.shareScreen(null) } }
          withContext(Dispatchers.IO) { oldPeer.read(216) }
          oldPeer.list(granted = true)
          oldPeer.send(1, byteArrayOf(9))
          assertEquals(9, sink.submitted.receive())

          // Keep Main occupied until the real socket reader finishes dispatching the body.
          val split = oldPeer.splitPictureHeader(if (replaceModule) 0 else 1)
          assertTrue("reader reached the body after admitting the header", split.readingBody.await(2, TimeUnit.SECONDS))
          val newModule = if (replaceModule) Any() else module
          if (replaceModule) lifetime.create(newModule, resumed = true) else lifetime.pause(module)
          assertFalse(oldForeground.isCurrent)
          oldPeer.sendBody(10)
          assertTrue("reader finished handling the body", split.handledBody.await(2, TimeUnit.SECONDS))
          assertTrue("Main teardown is still pending", session.connection is MirrorSession.Connection.Connected)
          assertEquals(0, oldTicket.closes.get())
          assertTrue("revoked payload reached sink.submit", sink.submitted.tryReceive().isFailure)

          if (!replaceModule) lifetime.resume(module)
          session.connect("new", "New", lifetime.foreground(newModule))
          newPeer.read(23)
          allowTeardown.complete(Unit)
          teardownDone.await()
          oldTicket.closed.await()
          oldPeer.expectEof()
          assertEquals(1, oldTicket.closes.get())
          assertEquals(0, newTicket.closes.get())
          assertTrue(oldShare.await().isFailure)

          val newOffer = CompletableDeferred<Unit>()
          session.onSources = { if (it.screenOffered) newOffer.complete(Unit) }
          newPeer.list(granted = false)
          newOffer.await()
          val newShare = async { runCatching { session.shareScreen(null) } }
          withContext(Dispatchers.IO) { newPeer.read(216) }
          newPeer.list(granted = true)
          newPeer.send(1, byteArrayOf(11))
          assertEquals(11, sink.submitted.receive())
          assertNull(session.lastFrame)
          session.disconnect()
          newTicket.closed.await()
          assertTrue(newShare.await().isFailure)
        }
      }
    }
  }

  @Test
  fun splitPictureExpiresAtPendingShareDeadlineWhileMainIsHeld() = onMain {
    Peer().use { peer ->
      val now = AtomicLong()
      val ticket = Ticket(peer)
      val sink = TestDecoder()
      val session = MirrorSession(sink, now::get)
      val binding = MirrorPictureBinding(session, sink)
      session.homeTransport = MirrorHomeTransport(
        MirrorHomeRouteSource { _, _, _ -> ticket },
        MirrorNegotiatedHello("0.7", "317", 1, "Fixture"),
        binding.pictureSink,
        8_000,
      )
      val module = Any()
      val lifetime = MirrorModuleLifetime {}
      lifetime.create(module, resumed = true)
      session.connect("saved", "Fixture", lifetime.foreground(module))
      peer.read(23)
      try {
        val offered = CompletableDeferred<Unit>()
        session.onSources = { if (it.screenOffered) offered.complete(Unit) }
        peer.list(granted = false)
        offered.await()
        val starting = async { runCatching { session.shareScreen(null) } }
        withContext(Dispatchers.IO) { peer.read(216) }
        peer.list(granted = true)

        now.set(9_999_999_999L)
        peer.send(1, byteArrayOf(9))
        assertEquals(9, sink.submitted.receive())

        // Hold Main until the reader handles the body of a header admitted before expiry.
        val split = peer.splitPictureHeader(1)
        assertTrue("reader reached the body", split.readingBody.await(2, TimeUnit.SECONDS))
        now.incrementAndGet()
        peer.sendBody(10)
        assertTrue("reader finished handling the body", split.handledBody.await(2, TimeUnit.SECONDS))
        assertTrue(session.connection is MirrorSession.Connection.Connected)
        assertFalse(starting.isCompleted)
        assertTrue("expired payload reached sink.submit", sink.submitted.tryReceive().isFailure)
      } finally {
        session.disconnect()
        ticket.closed.await()
      }
    }
  }

  @Test
  fun heldOpensAndHeldDisposalCannotKeepACancelledOrExpiredCallerWaiting() = onMain {
    val fixed = mapOf(
      MirrorHomeRouteSource.Reason.UNAVAILABLE to "homeRouteUnavailable",
      MirrorHomeRouteSource.Reason.AMBIGUOUS to "homeRouteAmbiguous",
      MirrorHomeRouteSource.Reason.AUTHENTICATION_UNAVAILABLE to "homeRouteAuthenticationUnavailable",
      MirrorHomeRouteSource.Reason.CANCELLED to "cancelled",
      MirrorHomeRouteSource.Reason.TIMEOUT to "timeout",
    )
    for ((reason, code) in fixed) {
      val session = makeSession { _, _, _ -> throw MirrorHomeRouteSource.OpenError(reason) }
      expectError(code) { session.connect("saved", "Fixture") }
      val closed = session.connection as MirrorSession.Connection.Closed
      val reasonCode = when (reason) {
        MirrorHomeRouteSource.Reason.CANCELLED -> "userDisconnected"
        MirrorHomeRouteSource.Reason.TIMEOUT -> "timeout"
        else -> "refused"
      }
      assertEquals(reasonCode, closed.reason)
      assertFalse(closed.willRetry)
    }

    Peer().use { queued ->
      val module = Any()
      val lifetime = MirrorModuleLifetime {}
      lifetime.create(module, resumed = true)
      val ticket = Ticket(queued)
      val session = makeSession { _, _, _ ->
        lifetime.pause(module)
        ticket
      }
      expectError("cancelled") { session.connect("saved", "Fixture", lifetime.foreground(module)) }
      assertEquals(1, ticket.cancels.get())
      assertFalse(ticket.opening.isCompleted)
    }

    for (stop in listOf("caller", "destroy", "deadline")) {
      Peer().use { late ->
        Peer().use { next ->
          val releaseOpen = CountDownLatch(1)
          val releaseClose = CountDownLatch(1)
          val ticket = Ticket(late, releaseOpen, releaseClose)
          val replacement = Ticket(next)
          val session = makeSession(timeout = if (stop == "deadline") 500 else 8_000) { macId, _, _ ->
            if (macId == "first") ticket else replacement
          }
          val module = Any()
          val retired = CompletableDeferred<MirrorModuleLifetime.Foreground>()
          val lifetime = MirrorModuleLifetime { retired.complete(it) }
          lifetime.create(module, resumed = true)
          try {
            val opening = async { runCatching { session.connect("first", "Fixture", lifetime.foreground(module)) } }
            ticket.opening.await()
            when (stop) {
              "caller" -> opening.cancelAndJoin()
              "destroy" -> {
                lifetime.destroy(module)
                session.disconnectForeground(retired.await())
                assertEquals("cancelled", (opening.await().exceptionOrNull() as MirrorModuleError).code)
              }
              else -> {
                val failure = opening.await().exceptionOrNull() as MirrorModuleError
                assertEquals("timeout", failure.code)
              }
            }
            assertEquals(1, ticket.cancels.get())
            releaseOpen.countDown()
            ticket.closing.await()

            session.connect("second", "Fixture")
            next.read(23)
            releaseClose.countDown()
            ticket.closed.await()
            late.expectEof()
            assertEquals(1, ticket.closes.get())
            assertEquals(0, replacement.closes.get())
            session.disconnect()
            replacement.closed.await()
            next.expectEof()
          } finally {
            releaseOpen.countDown()
            releaseClose.countDown()
          }
        }
      }
    }

    Peer().use { stale ->
      val releaseClose = CountDownLatch(1)
      val ticket = Ticket(stale, releaseClose = releaseClose, canBorrow = false)
      val session = makeSession { _, _, _ -> ticket }
      try {
        expectError("homeRouteUnavailable") { session.connect("saved", "Fixture") }
        ticket.closing.await()
        assertEquals(0, ticket.cancels.get())
      } finally {
        releaseClose.countDown()
      }
      ticket.closed.await()
      stale.expectEof()
      assertEquals(1, ticket.closes.get())
    }

    Peer().use { heldHello ->
      val releaseAdmission = CountDownLatch(1)
      val ticket = Ticket(heldHello, releaseAdmission = releaseAdmission)
      val session = makeSession(timeout = 500) { _, _, _ -> ticket }
      try {
        val opening = async { expectError("timeout") { session.connect("saved", "Fixture") } }
        ticket.checkingAdmission.await()
        opening.await()
        ticket.closed.await()
        heldHello.expectEof()
        assertEquals(0, ticket.cancels.get())
        assertEquals(1, ticket.closes.get())
      } finally {
        releaseAdmission.countDown()
      }
    }
  }

  @Test
  fun explicitLockedCatalogKeepsItsReasonOnTheHomeRoute() = onMain {
    for ((offConsole, reason) in listOf(false to "macLocked", true to "macSessionUnavailable")) {
      Peer().use { peer ->
        val ticket = Ticket(peer)
        val session = makeSession(source = MirrorHomeRouteSource { _, _, _ -> ticket })
        val lifetime = MirrorModuleLifetime {}
        val module = Any()
        lifetime.create(module, resumed = true)
        val foreground = lifetime.foreground(module)
        val owner = session.prepareRoute("saved", foreground)
        try {
          session.connectRoute("saved", owner, foreground)
          peer.read(23)
          val closed = CompletableDeferred<MirrorSession.Connection.Closed>()
          session.onConnection = { if (it is MirrorSession.Connection.Closed) closed.complete(it) }
          val flag = if (offConsole) ",\"offConsole\":true" else ""
          peer.send(2, """{"macName":"Fixture","windows":[],"locked":true$flag}""".toByteArray())
          val state = closed.await()
          assertEquals(reason, state.reason)
          assertFalse(state.willRetry)
          assertNull(session.ownerToken)
          assertFalse(session.sources.screenOffered)
        } finally {
          session.disconnect()
        }
      }
    }
  }

  private fun makeSession(timeout: Long = 8_000, source: MirrorHomeRouteSource) =
    MirrorHomeBinding.createSession(true, "0.7", 317, "Fixture", source, timeout) { TestDecoder() }

  private suspend fun expectError(code: String, call: suspend () -> Unit) {
    val failure = runCatching { call() }.exceptionOrNull() as MirrorModuleError
    assertEquals(code, failure.code)
    assertNull(failure.cause)
  }

  private fun onMain(test: suspend kotlinx.coroutines.CoroutineScope.() -> Unit) {
    newSingleThreadContext("fixture-main").use { main ->
      Dispatchers.setMain(main)
      try {
        runBlocking(main) { withTimeout(5_000, test) }
      } finally {
        Dispatchers.resetMain()
      }
    }
  }

  private class Ticket(
    private val peer: Peer,
    private val releaseOpen: CountDownLatch = CountDownLatch(0),
    private val releaseClose: CountDownLatch = CountDownLatch(0),
    private val canBorrow: Boolean = true,
    private val releaseAdmission: CountDownLatch? = null,
  ) : MirrorHomeRouteSource.Ticket {
    val opening = CompletableDeferred<Unit>()
    val closing = CompletableDeferred<Unit>()
    val closed = CompletableDeferred<Unit>()
    val checkingAdmission = CompletableDeferred<Unit>()
    val closes = AtomicInteger()
    val cancels = AtomicInteger()
    private var borrows = 0

    override fun cancel() { cancels.incrementAndGet() }

    override fun open(): MirrorHomeRouteSource.Link {
      assertFalse(Thread.currentThread().name.startsWith("fixture-main"))
      opening.complete(Unit)
      check(releaseOpen.await(4, TimeUnit.SECONDS))
      return object : MirrorHomeRouteSource.Link {
        override fun socketIfCurrent(): Socket? {
          borrows += 1
          if (borrows == 2 && releaseAdmission != null) {
            checkingAdmission.complete(Unit)
            check(releaseAdmission.await(4, TimeUnit.SECONDS))
          }
          return peer.client.takeIf { canBorrow }
        }
        override fun close() {
          assertFalse(Thread.currentThread().name.startsWith("fixture-main"))
          closes.incrementAndGet()
          closing.complete(Unit)
          check(releaseClose.await(4, TimeUnit.SECONDS))
          peer.client.close()
          closed.complete(Unit)
        }
      }
    }
  }

  private class TestDecoder : MirrorSink, MirrorFrameDecoder by UnavailableFrameDecoder() {
    override val attachmentLedger = MirrorAttachmentLedger()
    override var onRendered: MirrorRenderObserver? = null
    override var onKeyframeRequest: (() -> Unit)? = null
    override var onTerminalError: ((MirrorDecoderError) -> Unit)? = null
    val submitted = Channel<Int>(Channel.UNLIMITED)

    override fun shutdown(onReleased: ((Boolean) -> Unit)?) = true
    override fun beginShare(share: Any) {}
    override fun endShare(share: Any) = true
    override fun submit(share: Any, kind: MirrorWireKind, payload: ByteArray, keyframe: Boolean?): Boolean {
      check(submitted.trySend(payload.single().toInt()).isSuccess)
      return true
    }
  }

  private class Peer : AutoCloseable {
    class SplitRead {
      val readingBody = CountDownLatch(1)
      val handledBody = CountDownLatch(1)
    }

    private val localhost = InetAddress.getByName("127.0.0.1")
    private val splitRead = AtomicReference<SplitRead?>()
    val client: Socket
    private val host: Socket
    private val input: DataInputStream

    init {
      ServerSocket(0, 1, localhost).use { server ->
        client = object : Socket(localhost, server.localPort) {
          override fun getInputStream() = object : FilterInputStream(super.getInputStream()) {
            override fun read(bytes: ByteArray, off: Int, len: Int): Int {
              if (off == 0 && len == 1) splitRead.get()?.readingBody?.countDown()
              return super.read(bytes, off, len)
            }

            override fun read(): Int {
              val split = splitRead.get()
              if (split != null && split.readingBody.count == 0L) split.handledBody.countDown()
              return super.read()
            }
          }
        }
        host = server.accept()
      }
      host.soTimeout = 2_000
      input = DataInputStream(host.getInputStream())
    }

    fun read(kind: Int): JSONObject {
      val header = ByteArray(14)
      input.readFully(header)
      assertEquals(kind, header[0].toInt() and 255)
      val payload = ByteArray(ByteBuffer.wrap(header).getInt(10))
      input.readFully(payload)
      return JSONObject(payload.toString(Charsets.UTF_8))
    }

    fun send(kind: Int, bytes: ByteArray) {
      host.getOutputStream().write(header(kind, bytes.size) + bytes)
    }

    fun splitPictureHeader(kind: Int): SplitRead = SplitRead().also {
      check(splitRead.compareAndSet(null, it))
      host.getOutputStream().write(header(kind, 1))
    }

    fun sendBody(value: Int) { host.getOutputStream().write(value) }

    private fun header(kind: Int, size: Int): ByteArray =
      ByteBuffer.allocate(14).put(kind.toByte()).putLong(0).put(0).putInt(size).array()

    fun list(granted: Boolean) {
      val mirror = if (granted) """
        "active":"mirror","mirror":{"display":"22222222-2222-4222-8222-222222222222",
        "displays":[{"id":"22222222-2222-4222-8222-222222222222","name":"Built-in"}],
        "canControl":true,"pictureScope":"33333333-3333-4333-8333-333333333333"},
      """ else ""
      send(2, """
        {"macName":"Fixture","windows":[],"viewerModes":{
        ${mirror}"generation":"11111111-1111-4111-8111-11111111111${if (granted) 2 else 1}","offered":["mirror"]}}
      """.toByteArray())
    }

    fun expectEof() { assertEquals(-1, input.read()) }

    override fun close() {
      client.close()
      host.close()
    }
  }
}
