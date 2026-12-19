package expo.modules.appsharemirror

import java.io.DataInputStream
import java.io.FilterInputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketTimeoutException
import java.nio.ByteBuffer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.DelicateCoroutinesApi
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.newSingleThreadContext
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.yield
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class, DelicateCoroutinesApi::class)
class MirrorHomeBindingTest {
  private val stream = requireNotNull(MirrorStreamPreferences.resolve(60, 0))
  @Test
  fun authenticatedUnavailableCatalogClosesTheHomeRouteWithAnExactReason() = onMain {
    listOf(false to "macLocked", true to "macSessionUnavailable").forEach { (offConsole, reason) ->
      Peer().use { peer ->
        val ticket = Ticket(peer)
        val session = makeSession(source = MirrorHomeRouteSource { _, _, _, _ -> ticket })
        val lifetime = MirrorModuleLifetime { _, _ -> }
        val module = Any()
        lifetime.create(module, resumed = true)
        val foreground = lifetime.foreground(module)
        val owner = session.prepareRoute("saved", foreground)
        try {
          session.connectRoute("saved", owner, foreground)
          peer.read(23)
          val offer = CompletableDeferred<Unit>()
          session.onSources = { if (it.screenOffered) offer.complete(Unit) }
          peer.list(granted = false)
          offer.await()
          val closed = CompletableDeferred<MirrorSession.Connection.Closed>()
          session.onConnection = { if (it is MirrorSession.Connection.Closed) closed.complete(it) }
          peer.send(2, """{"macName":"Fixture","windows":[],"locked":true,"offConsole":$offConsole}""".toByteArray())
          val state = closed.await()
          assertEquals(reason, state.reason)
          assertNull(session.ownerToken)
          assertNull(session.lastFrame)
          assertFalse(session.sources.screenOffered)
          assertFalse(session.sources.canControl)
        } finally {
          session.disconnect()
        }
      }
    }
  }

  @Test
  fun authenticatedUnavailableCatalogClosesALiveHomeShareWithAnExactReason() = onMain {
    listOf(false to "macLocked", true to "macSessionUnavailable").forEach { (offConsole, reason) ->
      Peer().use { peer ->
        val ticket = Ticket(peer)
        val session = makeSession(source = MirrorHomeRouteSource { _, _, _, _ -> ticket })
        val lifetime = MirrorModuleLifetime { _, _ -> }
        val module = Any()
        lifetime.create(module, resumed = true)
        val foreground = lifetime.foreground(module)
        val owner = session.prepareRoute("saved", foreground)
        try {
          session.connectRoute("saved", owner, foreground)
          peer.read(23)
          val offer = CompletableDeferred<Unit>()
          session.onSources = { if (it.screenOffered) offer.complete(Unit) }
          peer.list(granted = false)
          offer.await()
          val share = async { runCatching { session.shareScreen(null, preferences = stream) } }
          withContext(Dispatchers.IO) { peer.readUntil(216) }
          val closed = CompletableDeferred<MirrorSession.Connection.Closed>()
          session.onConnection = { if (it is MirrorSession.Connection.Closed) closed.complete(it) }
          peer.send(2, """{"macName":"Fixture","windows":[],"locked":true,"offConsole":$offConsole}""".toByteArray())
          val state = closed.await()
          assertEquals(reason, state.reason)
          assertNull(session.ownerToken)
          assertNull(session.lastFrame)
          assertFalse(session.sources.screenOffered)
          assertFalse(session.sources.canControl)
          assertTrue(share.await().isFailure)
        } finally {
          session.disconnect()
        }
      }
    }
  }

  @Test
  fun hostGoodbyeNamesItsReasonOnTheClosedConnection() = onMain {
    val cases = listOf(
      """{"reason":"pairingRequired"}""" to "pairingRequired",
      """{"reason":"quit"}""" to "macQuit",
      """{"reason":"busy"}""" to "busy",
      """{"reason":"update","message":"Update AppShare."}""" to "updateRequired",
      """{"reason":"removed"}""" to "removed",
      """{"reason":"remoteOff"}""" to "remoteAccessOff",
      """{"reason":"internetOff"}""" to "remoteAccessOff",
      """{"reason":"future","message":"later"}""" to "networkLost",
    )
    for ((goodbye, reason) in cases) {
      Peer().use { peer ->
        val ticket = Ticket(peer)
        val session = makeSession(source = MirrorHomeRouteSource { _, _, _, _ -> ticket })
        val lifetime = MirrorModuleLifetime { _, _ -> }
        val module = Any()
        lifetime.create(module, resumed = true)
        val foreground = lifetime.foreground(module)
        val owner = session.prepareRoute("saved", foreground)
        try {
          session.connectRoute("saved", owner, foreground)
          peer.read(23)
          val closed = CompletableDeferred<MirrorSession.Connection.Closed>()
          session.onConnection = { if (it is MirrorSession.Connection.Closed) closed.complete(it) }
          peer.send(22, goodbye.toByteArray())
          val state = closed.await()
          assertEquals("$goodbye names $reason", reason, state.reason)
        } finally {
          session.disconnect()
        }
      }
    }
  }

  @Test
  fun aRetryWindowThatCannotStartKeepsTheHostsReason() = onMain {
    Peer().use { peer ->
      val ticket = Ticket(peer)
      val session = makeSession(source = MirrorHomeRouteSource { _, _, _, _ -> ticket })
      session.reconnect = MirrorReconnectPolicy(maxAttempts = 0)
      val lifetime = MirrorModuleLifetime { _, _ -> }
      val module = Any()
      lifetime.create(module, resumed = true)
      val foreground = lifetime.foreground(module)
      val owner = session.prepareRoute("saved", foreground)
      try {
        session.connectRoute("saved", owner, foreground)
        peer.read(23)
        val closed = CompletableDeferred<MirrorSession.Connection.Closed>()
        session.onConnection = { if (it is MirrorSession.Connection.Closed) closed.complete(it) }
        peer.send(22, """{"reason":"sleep","message":"The Mac went to sleep.","reconnect":true}""".toByteArray())
        val state = closed.await()
        assertEquals("macSleeping", state.reason)
      } finally {
        session.disconnect()
      }
    }
  }

  @Test
  fun aSleepingMacWithNoRouteEndsTheRetrySayingItSleeps() = onMain {
    Peer().use { peer ->
      val ticket = Ticket(peer)
      var asleep = false
      val session = makeSession(source = MirrorHomeRouteSource { _, _, _, _ ->
        if (asleep) throw MirrorModuleError("homeRouteUnavailable", "No route.") else ticket
      })
      session.reconnect = MirrorReconnectPolicy(maxAttempts = 1)
      val lifetime = MirrorModuleLifetime { _, _ -> }
      val module = Any()
      lifetime.create(module, resumed = true)
      val foreground = lifetime.foreground(module)
      val owner = session.prepareRoute("saved", foreground)
      try {
        session.connectRoute("saved", owner, foreground)
        peer.read(23)
        val closed = CompletableDeferred<MirrorSession.Connection.Closed>()
        session.onConnection = { if (it is MirrorSession.Connection.Closed) closed.complete(it) }
        asleep = true
        peer.send(22, """{"reason":"sleep","message":"The Mac went to sleep.","reconnect":true}""".toByteArray())
        assertEquals("macSleeping", closed.await().reason)
      } finally {
        session.disconnect()
      }
    }
  }

  @Test
  fun homeFailureReadersNameTheExactAttemptAndNothingElse() = onMain {
    Peer().use { peer ->
      val ticket = Ticket(peer)
      var refusal: Exception? = null
      val session = makeSession(source = MirrorHomeRouteSource { _, _, _, _ ->
        refusal?.let { throw it } ?: ticket
      })
      val lifetime = MirrorModuleLifetime { _, _ -> }
      val module = Any()
      lifetime.create(module, resumed = true)
      val foreground = lifetime.foreground(module)
      val owner = session.prepareRoute("saved", foreground)
      refusal = MirrorHomeRouteSource.OpenError(MirrorHomeRouteSource.Reason.AMBIGUOUS)
      expectError("homeRouteAmbiguous") { session.connectRoute("saved", owner, foreground) }
      assertEquals("homeRouteAmbiguous", session.currentHomeRouteFailure("saved", owner))
      assertNull(session.currentHomeRouteFailure("saved", "other"))
      assertNull(session.currentHomeRouteFailure("other", owner))
      assertNull(session.currentMirrorStartOutcome("saved", owner))

      // A fresh connect retires the old attempt's fact, and an empty catalog
      // names its start outcome before the close.
      refusal = null
      val next = session.prepareRoute("saved", foreground)
      session.connectRoute("saved", next, foreground)
      peer.read(23)
      assertNull(session.currentHomeRouteFailure("saved", owner))
      val closed = CompletableDeferred<MirrorSession.Connection.Closed>()
      session.onConnection = { if (it is MirrorSession.Connection.Closed) closed.complete(it) }
      peer.send(2, """{"macName":"Fixture","windows":[]}""".toByteArray())
      closed.await()
      assertEquals("emptyOffer", session.currentMirrorStartOutcome("saved", next))
      assertNull(session.currentMirrorStartOutcome("saved", owner))
      session.disconnect()
    }
  }

  @Test
  fun foregroundRetirementCarriesTheLifecycleReason() {
    val reasons = ArrayList<Pair<MirrorModuleLifetime.Foreground, String>>()
    val lifetime = MirrorModuleLifetime { foreground, reason -> reasons += foreground to reason }
    val module = Any()
    lifetime.create(module, resumed = true)
    val first = lifetime.foreground(module)
    lifetime.pause(module)
    assertEquals("appBackgrounded", reasons.single().second)
    assertSame(first, reasons.single().first)
    lifetime.resume(module)
    val second = lifetime.foreground(module)
    val replacement = Any()
    lifetime.create(replacement, resumed = true)
    assertEquals("moduleReplaced", reasons.last().second)
    assertSame(second, reasons.last().first)
    lifetime.destroy(replacement)
    assertEquals("moduleDestroyed", reasons.last().second)
  }

  @Test
  fun composedRoutesScopeScreenSharingAndCleanupToTheExactOwner() = onMain {
    Peer().use { firstPeer ->
      Peer().use { secondPeer ->
        val allowFirstClose = CountDownLatch(1)
        val firstTicket = Ticket(firstPeer, releaseClose = allowFirstClose)
        val secondTicket = Ticket(secondPeer)
        val captured = ArrayList<Pair<String, Long>>()
        val source = MirrorHomeRouteSource { mac, _, deadline, _ ->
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
        val lifetime = MirrorModuleLifetime { _, _ -> }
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
        expectError("superseded") { session.shareScreenRoute(contender, focus, null, stream) }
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
        val sharing = async { runCatching { session.shareScreenRoute(first, focus, null, stream) } }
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
    val source = MirrorHomeRouteSource { _, _, _, _ -> error("stale reservation captured a ticket") }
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
    val lifetime = MirrorModuleLifetime { _, _ -> }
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
      val source = MirrorHomeRouteSource { macId, _, deadline, current ->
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
      val lifetime = MirrorModuleLifetime { foreground, _ -> retired += foreground }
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
      val share = async { runCatching { session.shareScreen(null, control = true, preferences = stream) } }
      // Let the Main writer request enqueue before the blocking loopback read.
      val request = withContext(Dispatchers.IO) { peer.read(216) }
      assertFalse(request.getBoolean("control"))
      peer.list(granted = true)
      peer.send(1, byteArrayOf(9))
      assertEquals(9, sink.submitted.receive())
      assertFalse(share.isCompleted)
      assertNull(session.lastFrame)

      // A stale teardown cannot close a reopened foreground. Current destroy does.
      session.disconnectForeground(retired.single(), "userDisconnected")
      assertTrue(routeCurrent())
      lifetime.destroy(moduleA)
      assertFalse(routeCurrent())
      val closed = CompletableDeferred<Unit>()
      session.onConnection = { if (it is MirrorSession.Connection.Closed) closed.complete(Unit) }
      session.disconnectForeground(retired.last(), "userDisconnected")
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
          val source = MirrorHomeRouteSource { id, _, _, _ -> if (id == "old") oldTicket else newTicket }
          val session = MirrorHomeBinding.createSession(true, "0.7", 317, "Fixture", source) { sink }
          val allowTeardown = CompletableDeferred<Unit>()
          val teardownDone = CompletableDeferred<Unit>()
          val lifetime = MirrorModuleLifetime { retired, reason ->
            launch(Dispatchers.Main) {
              allowTeardown.await()
              session.disconnectForeground(retired, reason)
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
          val oldShare = async { runCatching { session.shareScreen(null, preferences = stream) } }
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
          val newShare = async { runCatching { session.shareScreen(null, preferences = stream) } }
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
        MirrorHomeRouteSource { _, _, _, _ -> ticket },
        MirrorNegotiatedHello("0.7", "317", 1, "Fixture"),
        binding.pictureSink,
        8_000,
      )
      val module = Any()
      val lifetime = MirrorModuleLifetime { _, _ -> }
      lifetime.create(module, resumed = true)
      session.connect("saved", "Fixture", lifetime.foreground(module))
      peer.read(23)
      try {
        val offered = CompletableDeferred<Unit>()
        session.onSources = { if (it.screenOffered) offered.complete(Unit) }
        peer.list(granted = false)
        offered.await()
        val starting = async { runCatching { session.shareScreen(null, preferences = stream) } }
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
      val session = makeSession { _, _, _, _ -> throw MirrorHomeRouteSource.OpenError(reason) }
      expectError(code) { session.connect("saved", "Fixture") }
      val closed = session.connection as MirrorSession.Connection.Closed
      val reasonCode = when (reason) {
        MirrorHomeRouteSource.Reason.CANCELLED -> "userDisconnected"
        MirrorHomeRouteSource.Reason.TIMEOUT -> "timeout"
        else -> "refused"
      }
      assertEquals(reasonCode, closed.reason)
    }

    Peer().use { queued ->
      val module = Any()
      val lifetime = MirrorModuleLifetime { _, _ -> }
      lifetime.create(module, resumed = true)
      val ticket = Ticket(queued)
      val session = makeSession { _, _, _, _ ->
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
          val session = makeSession(timeout = if (stop == "deadline") 500 else 8_000) { macId, _, _, _ ->
            if (macId == "first") ticket else replacement
          }
          val module = Any()
          val retired = CompletableDeferred<MirrorModuleLifetime.Foreground>()
          val lifetime = MirrorModuleLifetime { foreground, _ -> retired.complete(foreground) }
          lifetime.create(module, resumed = true)
          try {
            val opening = async { runCatching { session.connect("first", "Fixture", lifetime.foreground(module)) } }
            ticket.opening.await()
            when (stop) {
              "caller" -> opening.cancelAndJoin()
              "destroy" -> {
                lifetime.destroy(module)
                session.disconnectForeground(retired.await(), "moduleDestroyed")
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
      val session = makeSession { _, _, _, _ -> ticket }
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
      val session = makeSession(timeout = 500) { _, _, _, _ -> ticket }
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

  /** The Mac's settings reach Quality on a Home route too, with or without audio running. */
  @Test
  fun qualityChangesAndConfirmsOverAHomeRoute() = onMain {
    val viewer = WindowViewer()
    Peer().use { peer ->
      try {
        viewer.open(peer, windowPackets[0])
        fun settings(bitrate: Int, answering: Int? = null) = peer.send(
          MirrorWireKind.HOST_SETTINGS.value,
          ("{\"settings\":{\"maxFPS\":60,\"bitrate\":$bitrate,\"captureScale\":2.0}" +
            (answering?.let { ",\"answering\":$it" } ?: "") + "}").toByteArray(),
        )
        val shown = Channel<Int>(Channel.UNLIMITED)
        viewer.session.onHostSettings = { shown.trySend(it.bitrate) }
        settings(15_000_000)
        assertEquals(15_000_000, withTimeout(2_000) { shown.receive() })
        val change = async { viewer.session.changeQualityField(MirrorQualityField.BITRATE, 8_000_000.0) }
        val sent = withContext(Dispatchers.IO) { peer.read(MirrorWireKind.CHANGE_SETTINGS.value) }
        assertEquals(8_000_000, sent.getInt("bitrate"))
        settings(8_000_000, sent.getInt("token"))
        assertTrue(change.await().applied)
        assertEquals(8_000_000, viewer.session.qualityPinnedBitrate)
      } finally {
        viewer.session.disconnect()
      }
    }
  }

  @Test
  fun devicePickerPublishesOnlyTheRecipientsAcknowledgedWindow() = onMain {
    for (packets in windowPackets) {
      val a = WindowViewer()
      val b = WindowViewer()
      Peer().use { first ->
        Peer().use { second ->
          try {
            a.open(first, packets)
            b.open(second, packets)
            expectError("superseded") { a.session.shareMacWindowRoute("wrong", a.focus) }
            val start = requestWindow(a, first, packets)
            a.session.stopSharingRoute("wrong")
            expectError("notOffered") { a.session.shareScreenRoute(a.owner, a.focus, null, stream) }
            first.send(1, byteArrayOf(5))
            a.now.set(30_000_000_000L)
            val ack = a.approve(first, packets)
            val grant = requireNotNull(a.session.pictureAccess.ingress)
            assertEquals(71L, grant.window?.windowId)
            assertNull(a.session.capturePictureIngress(grant.owner + 1))
            assertEquals(packets.scope, grant.scope)
            assertEquals(65_000_000_000L, a.session.pictureAccess.ingressDeadline)
            assertNull(a.session.pictureAccess.display)
            assertFalse(start.isCompleted)
            assertEquals(MirrorSession.Share.Starting("window"), a.session.share)
            assertFalse(a.shown)
            assertTrue(b.session.sources.devicePicker)
            assertNull(b.session.pictureAccess.ingress)
            assertTrue(b.sink.submitted.tryReceive().isFailure)
            assertEquals(MirrorSession.Share.None, b.session.share)
            a.sink.onRendered!!.deliver(ack)
            start.await().getOrThrow()
            assertEquals(MirrorSession.ShareTarget.WINDOW, a.notice.await().target)
            assertEquals(MirrorSession.Share.SharingWindow("Fixture", "Approved sample", ack.size), a.session.share)
            assertTrue(a.shown)
            assertFalse(b.shown)
            val sibling = JSONObject(packets.approved)
            sibling.getJSONArray("windows").put(JSONObject(packets.sibling))
            assertNull(parseMirrorWindowList(sibling.toString().toByteArray()))
            first.send(2, packets.freshOffer.toByteArray())
            a.closed.await()
            assertFalse(a.shown)
            assertNull(a.session.pictureAccess.display)
            assertNull(a.session.lastFrame)
            assertTrue(b.session.sources.devicePicker)
          } finally {
            a.session.disconnect()
            b.session.disconnect()
          }
        }
      }
    }
  }

  @Test
  fun windowGoodbyeRetiresOnlyItsOwnPictureWithoutRetry() = onMain {
    val viewer = WindowViewer()
    val packets = windowPackets.first()
    Peer().use { peer ->
      try {
        viewer.open(peer, packets)
        val start = requestWindow(viewer, peer, packets)
        viewer.sink.onRendered!!.deliver(viewer.approve(peer, packets))
        start.await().getOrThrow()
        peer.send(22, """{"reason":"windowClosed","reconnect":true}""".toByteArray())
        viewer.closed.await()
        assertEquals(MirrorSession.Share.Ended("windowClosed", viewer.owner), viewer.session.share)
        assertNull(viewer.session.pictureAccess.display)
        assertFalse(viewer.shown)
      } finally {
        viewer.session.disconnect()
      }
    }
  }

  @Test
  fun cancelledOrStaleWindowCannotRestorePixelsAfterReconnect() = onMain {
    for (packets in windowPackets) {
      val approved = packets.approved
      fun decode(json: String) = parseMirrorWindowList(json.toByteArray())
      assertEquals(0xffff_ffffL, decode(approved.replace(":71", ":4294967295"))?.windows?.single()?.id)
      for (invalid in listOf("0", "-1", "4294967296", "71.0", "\"71\"", "true")) {
        assertNull(decode(approved.replace(":71", ":" + invalid)))
      }
      for (field in listOf("pointerTilt", "scopedViewport", "scopedWindowSwitch", "clipboard", "scopedAudio",
        "macTerminal", "uploadGrant", "siblingWindowPreviews")) {
        assertNull(decode(JSONObject(approved).put(field, 1).toString()))
      }
      assertNull(decode(approved.replace("\"_0\":71", "\"_0\":72")))
      assertNull(decode(approved.replace("\"version\":1", "\"version\":true")))
      assertNull(decode(approved.replace("\"version\":1", "\"version\":1,\"control\":false")))
      assertNull(decode(approved.replace(packets.scope, packets.requestId)))
      assertNull(decode(approved.replace("\"active\":\"windows\"", "\"active\":\"windows\",\"mirror\":null")))
      assertNull(decode(approved + "{}"))
      assertNull(decode(approved.replace("\"windowId\":71", "\"windowId\":72,\"windowId\":71")))
      if (packets.scope != packets.scope.uppercase()) {
        for (id in listOf(packets.scope, packets.requestId, packets.launch, packets.generation)) {
          assertNull(decode(approved.replace(id, id.uppercase())))
        }
        val legacy = JSONObject(packets.offer).put("launchID", packets.launch.uppercase())
          .put("pointerTilt", 1).put("scopedViewport", 1)
        legacy.getJSONObject("viewerModes").remove("singleWindow")
        assertTrue(requireNotNull(decode(legacy.toString())).viewerModes!!.offersMirror)
      }

      val a = WindowViewer()
      Peer().use { old ->
        Peer().use { fresh ->
          try {
            a.open(old, packets)
            val start = requestWindow(a, old, packets)
            val ack = a.approve(old, packets)
            val grant = requireNotNull(a.session.pictureAccess.ingress)
            val ingress = requireNotNull(a.session.capturePictureIngress(grant.owner))
            val packet = MirrorLivePicture(ingress, MirrorInbound(grant.owner, MirrorWireKind.FRAME, byteArrayOf(8)))
            val presentation = requireNotNull(a.binding.presentation)
            val oldOwner = a.owner
            a.session.releaseRoute(oldOwner)
            assertTrue(start.await().isFailure)
            a.open(fresh, packets, packets.freshOffer)
            a.session.stopSharingRoute(oldOwner)
            assertEquals(a.owner, a.session.ownerToken)
            a.binding.pictureSink.accept(packet)
            a.sink.onRendered!!.deliver(ack)
            a.session.acceptRendered(grant, presentation, 2L, ack)
            fresh.send(2, approved.toByteArray())
            a.closed.await()
            assertTrue(a.sink.submitted.tryReceive().isFailure)
            assertNull(a.session.lastFrame)
            assertFalse(a.notice.isCompleted)
            assertFalse(a.shown)
          } finally {
            a.session.disconnect()
          }
        }
      }

      for (end in listOf("cancel", "blur", "expired", "scope", "sibling", "noPending", "wrongRequest")) {
        Peer().use { peer ->
          val viewer = WindowViewer()
          try {
            viewer.open(peer, packets)
            val start = requestWindow(viewer, peer, packets, waiting = end != "noPending")
            when (end) {
              "cancel" -> viewer.session.stopSharingRoute(viewer.owner)
              "noPending" -> peer.send(2, approved.toByteArray())
              "wrongRequest" -> peer.send(2, approved.replace(packets.requestId, packets.launch).toByteArray())
              else -> {
                val ack = viewer.approve(peer, packets)
                val grant = requireNotNull(viewer.session.pictureAccess.ingress)
                val held = requireNotNull(viewer.session.capturePictureIngress(grant.owner))
                val presentation = requireNotNull(viewer.binding.presentation)
                viewer.session.acceptRendered(grant.copy(scope = packets.launch), presentation, 1L, ack)
                viewer.session.acceptRendered(grant.copy(owner = grant.owner + 1), presentation, 2L, ack)
                when (end) {
                  "blur" -> {
                    viewer.lifetime.endRouteFocus(viewer.module, viewer.focus.id)
                    assertNull(viewer.session.pictureAccess.ingress)
                    viewer.session.retireRouteFocus(viewer.focus)
                  }
                  "expired" -> {
                    viewer.now.set(65_000_000_000L)
                    assertNull(viewer.session.pictureGrant(grant.owner))
                    viewer.sink.onRendered!!.deliver(ack)
                    peer.send(2, approved.toByteArray())
                  }
                  "scope" -> peer.send(2, approved.replace(packets.scope, packets.launch).toByteArray())
                  "sibling" -> peer.send(2, approved.replace(":71", ":72").toByteArray())
                }
                viewer.closed.await()
                assertFalse(held.submitIfCurrent { true })
                viewer.sink.onRendered!!.deliver(ack)
              }
            }
            viewer.closed.await()
            assertTrue(start.await().isFailure)
            assertFalse(viewer.notice.isCompleted)
            assertNull(viewer.session.lastFrame)
          } finally {
            viewer.session.disconnect()
          }
        }
      }
    }
  }

  @Test
  fun deniedWindowLookupSettlesWithoutWaitingForTheDeadline() = onMain {
    val packets = windowPackets.first()
    Peer().use { peer ->
      val viewer = WindowViewer(revisionBound = true, helloVersion = 2)
      try {
        viewer.open(peer, packets, offer = packets.v2Offer, hello = packets.v2Hello)
        val start = async { runCatching { viewer.session.shareMacWindowRoute(viewer.owner, viewer.focus) } }
        assertPacket(packets.v2Request, withContext(Dispatchers.IO) { peer.read(216) })
        val refusal = JSONObject(packets.v2Waiting)
        val modes = refusal.getJSONObject("viewerModes")
        modes.put("note", "permission:screenRecording")
        assertNull(parseMirrorWindowList(refusal.toString().toByteArray()))
        modes.getJSONObject("singleWindow").put("choices", org.json.JSONArray())
        peer.send(2, refusal.toString().toByteArray())
        assertTrue(start.await().isFailure)
        assertEquals("screenRecording", viewer.session.sources.deniedPermission)
        assertNull(viewer.session.sources.windowOffer)
        assertNull(viewer.session.pictureAccess.ingress)
      } finally {
        viewer.session.disconnect()
      }
      assertNull(viewer.session.sources.deniedPermission)
    }
  }

  @Test
  fun v2ChoiceArmsScopedWindowControlOnlyAfterTheShownFrame() = onMain {
    val packets = windowPackets.first()
    Peer().use { peer ->
      // The real view's hide path clears the shown frame and withdraws that
      // surface; settlement must not retire the lease it just armed.
      val viewer = WindowViewer(revisionBound = true, helloVersion = 2, withdrawOnHide = true)
      try {
        viewer.open(peer, packets, offer = packets.v2Offer, hello = packets.v2Hello)
        val start = async { runCatching { viewer.session.shareMacWindowRoute(viewer.owner, viewer.focus) } }
        assertPacket(packets.v2Request, withContext(Dispatchers.IO) { peer.read(216) })
        assertNull(viewer.session.pictureAccess.ingress)
        val choicesReady = CompletableDeferred<Unit>()
        viewer.session.onSources = { if (it.windowOffer != null) choicesReady.complete(Unit) }
        peer.send(2, packets.v2Waiting.toByteArray())
        choicesReady.await()
        val offer = requireNotNull(viewer.session.sources.windowOffer)
        assertEquals(packets.requestId, offer.offerId)
        assertEquals(listOf(packets.choiceId), offer.choices.map { it.id })
        val choose = async {
          viewer.session.shareWindowChoiceRoute(
            viewer.owner, viewer.focus, packets.requestId, packets.choiceId,
          )
        }
        withContext(Dispatchers.IO) { peer.readArtworkAsk() }
        val sent = withContext(Dispatchers.IO) { peer.read(202) }
        assertEquals(setOf("action", "offer", "id"), sent.keys().asSequence().toSet())
        assertEquals("choose", sent.getString("action"))
        assertEquals(packets.requestId, sent.getString("offer"))
        assertEquals(packets.choiceId, sent.getString("id"))
        // The choice is committed: the pending offer is no longer available.
        assertNull(viewer.session.sources.windowOffer)
        peer.send(2, packets.v2Approved.toByteArray())
        choose.await()
        val grant = requireNotNull(viewer.session.pictureAccess.ingress)
        assertEquals(packets.choiceId, grant.scope)
        assertEquals(true, grant.window?.control)
        // A frame under the grant settles the share; control waits for the shown frame.
        peer.send(1, byteArrayOf(9))
        assertEquals(9, viewer.sink.submitted.receive())
        val observer = requireNotNull(viewer.sink.onRendered)
        val ack = MirrorRendered(
          requireNotNull(viewer.sink.token), viewer.attachment, MirrorGeometry.Size(640.0, 480.0),
          observer.ingressGeneration(),
        ) { true }
        viewer.sink.onRendered!!.deliver(ack)
        start.await().getOrThrow()
        val notice = viewer.notice.await()
        assertNull(viewer.session.sources.controlState)
        val active = CompletableDeferred<Unit>()
        viewer.session.onSources = { if (it.controlState == "active") active.complete(Unit) }
        notice.presentation.visible = true
        notice.presentation.focused = true
        notice.presentation.displayedFrameId = notice.frameId
        notice.presentation.displayedReadiness = notice.readiness
        viewer.session.pictureDisplayed(notice.presentation, notice.frameId)
        active.await()
        // The queued withdrawal ran before this publish and kept the lease:
        // the settled frame, not the hide that preceded it, owns control.
        assertTrue(viewer.withdraws.get() > 0)
        assertEquals("active", viewer.session.sources.controlState)
        val lease = requireNotNull(viewer.session.controlLease)
        assertEquals(packets.choiceId, lease.scope)
        val event = MirrorControlEvent.Pointer("move", 0.5, 0.5).payload(lease.scope)
        assertEquals(
          packets.choiceId,
          JSONObject(event.toString(Charsets.UTF_8)).getString(MirrorControlEvent.SCOPED_WINDOW_SWITCH),
        )
      } finally {
        viewer.session.disconnect()
      }
    }
  }

  @Test
  fun installedAppsAskTheLiveOfferAndOpenByOpaqueIds() = onMain {
    val packets = windowPackets.first()
    val installed = "90000000-0000-4000-8000-000000000009"
    Peer().use { peer ->
      val viewer = WindowViewer(revisionBound = true, helloVersion = 2)
      var start: Deferred<Result<Unit>>? = null
      try {
        viewer.open(peer, packets, offer = packets.v2Offer, hello = packets.v2Hello)
        start = async { runCatching { viewer.session.shareMacWindowRoute(viewer.owner, viewer.focus) } }
        withContext(Dispatchers.IO) { peer.read(216) }
        val choicesReady = CompletableDeferred<Unit>()
        viewer.session.onSources = { if (it.windowOffer != null) choicesReady.complete(Unit) }
        peer.send(2, packets.v2Waiting.toByteArray())
        choicesReady.await()
        withContext(Dispatchers.IO) { peer.readArtworkAsk() }

        // The catalog ask is exactly action and allApps: no offer, id or page.
        val rows = async { viewer.session.requestInstalledApps(packets.requestId) }
        val catalogAsk = withContext(Dispatchers.IO) { peer.read(202) }
        assertEquals(setOf("action", "allApps"), catalogAsk.keys().asSequence().toSet())
        assertEquals("request", catalogAsk.getString("action"))
        assertEquals(true, catalogAsk.getBoolean("allApps"))
        // A stale or other offer sends nothing and returns nothing.
        assertEquals(emptyList<MirrorInstalledApp>(), viewer.session.requestInstalledApps(packets.generation))
        peer.send(
          202,
          """{"catalog":"installed","offer":"${packets.requestId}",
            "choices":[{"id":"$installed","app":"Fixture","title":"Fixture","iconPNG":"aGVsbG8="}]}"""
            .toByteArray(),
        )
        assertEquals(listOf(MirrorInstalledApp(installed, "Fixture", "aGVsbG8=")), rows.await())

        // The open ask is exactly action, offer and id; its answer settles it.
        val open = async { viewer.session.openInstalledApp(packets.requestId, installed) }
        val openAsk = withContext(Dispatchers.IO) { peer.read(202) }
        assertEquals(setOf("action", "offer", "id"), openAsk.keys().asSequence().toSet())
        assertEquals("open", openAsk.getString("action"))
        assertEquals(packets.requestId, openAsk.getString("offer"))
        assertEquals(installed, openAsk.getString("id"))
        peer.send(
          202,
          """{"version":1,"offer":"${packets.requestId}","id":"$installed","result":"opened","note":"Started."}"""
            .toByteArray(),
        )
        assertEquals(MirrorInstalledOpenReply(packets.requestId, installed, "opened", "Started."), open.await())

        // A malformed answer is couldNotOpen, never a hung call.
        val refused = async { viewer.session.openInstalledApp(packets.requestId, installed) }
        withContext(Dispatchers.IO) { peer.read(202) }
        peer.send(
          202,
          """{"version":1,"offer":"${packets.requestId}","id":"$installed","result":"maybe"}""".toByteArray(),
        )
        assertEquals("couldNotOpen", refused.await().outcome)
      } finally {
        viewer.session.disconnect()
        start?.await()
      }
    }
  }

  /**
   * A full-display Mirror share driven to an armed, shown control lease in
   * Touchpad mode. Shared by the focus-loss tests below.
   */
  private class DesktopControl(
    val viewer: WindowViewer,
    val packets: WindowPackets,
    val lease: MirrorControlLease,
    val presentation: MirrorPresentation,
  ) {
    val session get() = viewer.session
  }

  private suspend fun armedDesktopControl(peer: Peer, spaces: Boolean = false): DesktopControl =
    coroutineScope {
    val packets = windowPackets.first()
    val viewer = WindowViewer(revisionBound = true, helloVersion = 2)
    val session = viewer.session
    val sink = viewer.sink
    val display = "22222222-2222-4222-8222-222222222222"
    fun catalog(phase: String, generation: String) {
      val consent = JSONObject().put("version", 1).put("phase", phase)
      if (phase != "offered") consent.put("request", packets.waitingId)
      val scope = if (phase == "granted") """"controlScope":"${packets.choiceId}",""" else ""
      // The Mac marks this viewer for desktop switching in the same grant.
      val spacesOffer = if (spaces && phase == "granted") """
        "spaces":{"revision":"44444444-4444-4444-8444-444444444444","current":"1",
        "ids":["1","2","3"],"consentSwitch":1},""" else ""
      peer.send(2, """
        {"macName":"Fixture","windows":[],"scopedWindow":true,"active":{"desktop":{}},
         "viewerModes":{"generation":"$generation","offered":["mirror"],"active":"mirror",
         "mirror":{"display":"$display","displays":[{"id":"$display","name":"Built-in"}],
         "pictureScope":"${packets.scope}","canControl":true,${scope}${spacesOffer}"controlConsent":$consent}}}
      """.toByteArray())
    }
    suspend fun render(width: Double) {
      peer.send(1, byteArrayOf(1))
      sink.submitted.receive()
      val observer = requireNotNull(sink.onRendered)
      observer.deliver(MirrorRendered(
        requireNotNull(sink.token), viewer.attachment, MirrorGeometry.Size(width, 720.0),
        observer.ingressGeneration(), observer.controlRevision(), sink.readinessGeneration,
      ) { true })
    }
    suspend fun confirm() {
      val notice = viewer.notice.await()
      val surface = notice.presentation
      surface.visible = true
      surface.focused = true
      surface.displayedFrameId = notice.frameId
      surface.displayedReadiness = notice.readiness
      session.pictureDisplayed(surface, notice.frameId)
      settle()
    }
    viewer.open(peer, packets, packets.v2Offer, packets.v2Hello)
    val start = async { session.shareScreenRoute(viewer.owner, viewer.focus, null, stream) }
    withContext(Dispatchers.IO) { peer.read(216) }
    catalog("offered", packets.waitingId)
    render(1280.0)
    start.await()
    confirm()
    session.requestControlRoute(viewer.owner, viewer.focus, requireNotNull(session.sources.controlRevision))
    withContext(Dispatchers.IO) { peer.read(216) }
    catalog("pending", packets.generation)
    catalog("granted", packets.fresh)
    render(1280.0)
    settle()
    val lease = requireNotNull(session.controlLease)
    session.setInputModeRoute(
      viewer.owner, viewer.focus, MirrorInputMode.TOUCHPAD,
      requireNotNull(session.sources.controlRevision),
    )
    assertEquals(MirrorInputMode.TOUCHPAD, session.controlInputMode)
    DesktopControl(viewer, packets, lease, requireNotNull(viewer.binding.presentation))
  }

  /**
   * A desktop tap is written even though the coroutine that admitted it ends
   * at once: the write's own route and lease checks are the authority, not the
   * caller's lifetime. The Mac receives kind 28 with its own field names.
   */
  @Test
  fun aDesktopTapLeavesThePhoneAsKind28AfterItsCallerReturns() = onMain {
    Peer().use { peer ->
      val control = armedDesktopControl(peer, spaces = true)
      val session = control.session
      val viewer = control.viewer
      try {
        val ownership = requireNotNull(session.sources.spacesOwnership)
        val offer = requireNotNull(session.sources.spaces)
        assertTrue(session.sources.canSelectSpaces)
        // The caller is a child that is already finished when the write runs.
        val admission = async {
          session.selectSpace(viewer.owner, viewer.focus, ownership, offer.revision, "3")
        }
        assertEquals(MirrorSpaceAdmission.SENT, admission.await())
        val gesture = JSONObject(
          withContext(Dispatchers.IO) { peer.raw(MirrorWireKind.TRACKPAD_GESTURE.value) }
            .second.toString(Charsets.UTF_8),
        )
        assertEquals("selectSpace", gesture.getString("gesture"))
        assertEquals("3", gesture.getString("space"))
        assertEquals(offer.revision, gesture.getString("spaceRevision"))
        assertEquals(control.lease.scope, gesture.getString("scopedWindowSwitch"))
      } finally {
        session.disconnect()
      }
    }
  }

  /**
   * Begin one desktop switch from an armed lease and let the Mac suspend the
   * grant: kind 28 is read off the wire first, then a pending catalog with the
   * same request, display and picture and no scope. Returns the pending
   * generation. Needs the test's Main scope for the tap's async write.
   */
  private suspend fun kotlinx.coroutines.CoroutineScope.startDesktopSwitch(
    peer: Peer,
    control: DesktopControl,
  ): String {
    val session = control.session
    val lease = control.lease
    val offer = requireNotNull(session.sources.spaces)
    val ownership = requireNotNull(session.sources.spacesOwnership)
    val admission = async {
      session.selectSpace(control.viewer.owner, control.viewer.focus, ownership, offer.revision, "3")
    }
    assertEquals(MirrorSpaceAdmission.SENT, admission.await())
    withContext(Dispatchers.IO) { peer.read(28) }
    val pending = "99999999-9999-4999-8999-999999999998"
    peer.send(2, """
      {"macName":"Fixture","windows":[],"scopedWindow":true,"active":{"desktop":{}},
       "viewerModes":{"generation":"$pending","offered":["mirror"],"active":"mirror",
       "mirror":{"display":"${lease.display}","displays":[{"id":"${lease.display}","name":"Built-in"}],
       "pictureScope":"${lease.picture.scope}","canControl":true,
       "controlConsent":{"version":1,"phase":"pending","request":"${lease.request}"}}}}
    """.toByteArray())
    withTimeout(5_000) { while (session.sources.switchingSpace == null) yield() }
    return pending
  }

  /**
   * Stop during our switch cancels the pending generation on the wire and
   * keeps the picture: the old code compared the held grant with the pending
   * list and closed the link.
   */
  @Test
  fun stopDuringASwitchCancelsThePendingGeneration() = onMain {
    Peer().use { peer ->
      val control = armedDesktopControl(peer, spaces = true)
      val session = control.session
      val viewer = control.viewer
      try {
        val pending = startDesktopSwitch(peer, control)
        session.stopControlRoute(
          viewer.owner, viewer.focus, requireNotNull(session.sources.controlRevision),
        )
        val stop = JSONObject(
          withContext(Dispatchers.IO) { peer.raw(216) }.second.toString(Charsets.UTF_8),
        )
        assertEquals(pending, stop.getString("generation"))
        assertTrue(session.connection is MirrorSession.Connection.Connected)
      } finally {
        session.disconnect()
      }
    }
  }

  /**
   * A shade pulled down during our switch is a short focus loss, not a
   * control loss: the switch stays, the renewal that arrives while unfocused
   * is recorded awaiting its frame instead of closing the link, and input
   * waits for focus.
   */
  @Test
  fun aSwitchSurvivesAShortFocusLoss() = onMain {
    Peer().use { peer ->
      val control = armedDesktopControl(peer, spaces = true)
      val session = control.session
      val presentation = control.presentation
      val lease = control.lease
      try {
        startDesktopSwitch(peer, control)
        session.focusLost(presentation)
        settle()
        // The Mac renews while the shade is down.
        peer.send(2, """
          {"macName":"Fixture","windows":[],"scopedWindow":true,"active":{"desktop":{}},
           "viewerModes":{"generation":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
           "offered":["mirror"],"active":"mirror",
           "mirror":{"display":"${lease.display}","displays":[{"id":"${lease.display}","name":"Built-in"}],
           "pictureScope":"${lease.picture.scope}","canControl":true,
           "controlScope":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
           "controlConsent":{"version":1,"phase":"granted","request":"${lease.request}"}}}}
        """.toByteArray())
        withTimeout(5_000) {
          while (session.controlLease?.scope == lease.scope) yield()
        }
        assertTrue(
          "the picture stays",
          session.connection is MirrorSession.Connection.Connected,
        )
        assertFalse("input waits for focus and the frame", session.controlInputArmed)
        assertEquals("3", session.sources.switchingSpace)
      } finally {
        session.disconnect()
      }
    }
  }

  /**
   * A finger held when the Mac starts our desktop switch: C dies, so the Mac
   * releases it and the phone must forget its own release instead of writing
   * one under the suspended lease, which would be refused and close the
   * picture. An ordinary release after the suspension is not a picture loss
   * either.
   */
  @Test
  fun aHeldTouchDuringASwitchDoesNotCloseThePicture() = onMain {
    Peer().use { peer ->
      val control = armedDesktopControl(peer, spaces = true)
      val session = control.session
      val viewer = control.viewer
      val lease = control.lease
      try {
        session.sendControlPointer("leftDown", MirrorGeometry.Point(0.5, 0.5), lease)
        withContext(Dispatchers.IO) { peer.read(8) }
        val admission = async {
          session.selectSpace(
            viewer.owner, viewer.focus, requireNotNull(session.sources.spacesOwnership),
            requireNotNull(session.sources.spaces).revision, "3",
          )
        }
        assertEquals(MirrorSpaceAdmission.SENT, admission.await())
        withContext(Dispatchers.IO) { peer.read(28) }
        // The Mac suspends the grant: same R, no scope, a new generation.
        peer.send(2, """
          {"macName":"Fixture","windows":[],"scopedWindow":true,"active":{"desktop":{}},
           "viewerModes":{"generation":"99999999-9999-4999-8999-999999999998",
           "offered":["mirror"],"active":"mirror",
           "mirror":{"display":"${lease.display}","displays":[{"id":"${lease.display}","name":"Built-in"}],
           "pictureScope":"${lease.picture.scope}","canControl":true,
           "controlConsent":{"version":1,"phase":"pending","request":"${lease.request}"}}}}
        """.toByteArray())
        withTimeout(5_000) { while (session.sources.switchingSpace == null) yield() }
        assertFalse(session.controlInputArmed)
        // The old lease's release, arriving after the suspension.
        session.sendControlPointer("leftUp", MirrorGeometry.Point(0.5, 0.5), lease)
        settle()
        assertTrue(
          "the picture stays",
          session.connection is MirrorSession.Connection.Connected,
        )
      } finally {
        session.disconnect()
      }
    }
  }

  /**
   * A short window-focus loss (shade, dialog, split screen, call banner) is not
   * a control loss. The grant, the lease and the chosen Touchpad mode stay, a
   * held key is released exactly once, new input is dropped instead of queued,
   * the mode survives the keyboard's pane changes, and a real hide during the
   * loss still withdraws with its Stop.
   */
  @Test
  fun focusLossKeepsTheGrantReleasesHeldKeysAndDropsInput() = onMain {
    Peer().use { peer ->
      val control = armedDesktopControl(peer)
      val session = control.session
      val lease = control.lease
      val presentation = control.presentation
      suspend fun key(usage: Int, down: Boolean): JSONObject {
        session.sendControlKey(usage, down, 0L, lease)
        return withContext(Dispatchers.IO) { peer.read(8) }.getJSONObject("key")
      }
      try {
        // A key is held when the window loses focus to the shade.
        assertTrue(key(0x04, down = true).getBoolean("down"))
        session.focusLost(presentation)
        settle()
        // Nothing is sent by the loss itself: no Stop, no new ask.
        peer.expectQuiet()
        assertSame("the grant and its lease are kept", lease, session.controlLease)
        // The held key is released under its own lease.
        assertFalse(key(0x04, down = false).getBoolean("down"))

        // The keyboard's pane change keeps the chosen mode.
        session.paneDidChange(MirrorGeometry.Size(1280.0, 420.0), stream, localCursor = true)
        withContext(Dispatchers.IO) { peer.read(9) }
        assertEquals(MirrorInputMode.TOUCHPAD, session.controlInputMode)

        // A new input during the loss is dropped at its commit, not queued.
        session.sendControlKey(0x05, true, 0L, lease)
        settle()

        session.focusRegained(presentation)
        settle()
        assertEquals("active", session.sources.controlState)
        assertSame("the same lease re-arms", lease, session.controlLease)
        assertEquals(MirrorInputMode.TOUCHPAD, session.controlInputMode)
        // Closing the keyboard keeps it too.
        session.paneDidChange(MirrorGeometry.Size(1280.0, 720.0), stream, localCursor = true)
        withContext(Dispatchers.IO) { peer.read(9) }
        assertEquals(MirrorInputMode.TOUCHPAD, session.controlInputMode)

        // The dropped key never reached the wire: the first key after the
        // regain is the new one, not the queued 0x05.
        val after = key(0x06, down = true)
        assertEquals(0x06, after.getInt("hidUsage"))
        assertFalse(key(0x06, down = false).getBoolean("down"))

        // A real hide during a later loss still retires control at once: the
        // suspension never blocks the ordinary withdrawal or its Stop.
        session.focusLost(presentation)
        settle()
        presentation.visible = false
        presentation.displayedFrameId = null
        presentation.displayedReadiness = 0
        session.withdrawControlForSurface(presentation, ControlStopReason.VIEW_HIDDEN)
        val stop = withContext(Dispatchers.IO) { peer.read(216) }
        assertEquals(ControlStopReason.VIEW_HIDDEN, session.lastControlStopReason)
        assertEquals(control.packets.fresh, stop.getString("generation"))
        assertFalse(stop.getBoolean("control"))
        assertNull(session.controlLease)
      } finally {
        session.disconnect()
      }
    }
  }

  /**
   * A key-row tap during a committed string joins its queue: its down and up
   * can never land between two pieces, where a Backspace would delete from the
   * middle of the paste and an arrow would move the rest elsewhere.
   */
  @Test
  fun keyRowTapDuringAPasteWaitsBehindIt() = onMain {
    Peer().use { peer ->
      val control = armedDesktopControl(peer)
      val session = control.session
      val lease = control.lease
      try {
        val paste = (0..<20).joinToString("") { "line $it\n" }
        val events = MirrorCommittedText.events(paste)
        session.sendCommittedText(events, lease)
        session.sendControlKeyTap(MirrorHid.ESCAPE, lease)
        val packets = withContext(Dispatchers.IO) {
          List(events.size + 2) { peer.readUntil(8) }
        }
        val tap = packets.takeLast(2).map { it.getJSONObject("key") }
        assertEquals(MirrorHid.ESCAPE, tap[0].getInt("hidUsage"))
        assertTrue(tap[0].getBoolean("down"))
        assertEquals(MirrorHid.ESCAPE, tap[1].getInt("hidUsage"))
        assertFalse(tap[1].getBoolean("down"))
        assertTrue(
          "the tap waits behind the paste",
          packets.dropLast(2).none { it.optJSONObject("key")?.optInt("hidUsage") == MirrorHid.ESCAPE },
        )
        val texts = packets.dropLast(2).mapNotNull { it.optJSONObject("text")?.optString("_0") }
        assertEquals(paste.replace("\n", ""), texts.joinToString(""))
      } finally {
        session.disconnect()
      }
    }
  }

  /**
   * The suspension never outlives the foreground: a pause during the loss
   * retires the lease through the ordinary hide path instead of keeping an
   * armed grant alive.
   */
  @Test
  fun pauseDuringAFocusLossStillEndsControl() = onMain {
    Peer().use { peer ->
      val control = armedDesktopControl(peer)
      val session = control.session
      val presentation = control.presentation
      try {
        session.focusLost(presentation)
        settle()
        assertSame(control.lease, session.controlLease)
        // The person leaves the app from the shade: the suspension must not
        // keep authority alive.
        control.viewer.lifetime.pause(control.viewer.module)
        presentation.visible = false
        presentation.displayedFrameId = null
        presentation.displayedReadiness = 0
        session.withdrawControlForSurface(presentation, ControlStopReason.VIEW_HIDDEN)
        settle()
        assertNull("the pause ends the suspended lease", session.controlLease)
      } finally {
        session.disconnect()
      }
    }
  }

  /**
   * A withdrawal posted from the view's hide while a rehost resize still holds
   * the session lock must not retire the control decision a later accepted
   * render re-arms. The withdrawal captures the ready epoch, waits on the
   * lock, and its body runs after the render advanced that epoch; the same
   * presentation must not let it through anyway.
   */
  @Test
  fun lateSurfaceWithdrawalKeepsTheControlDecisionAFreshRenderJustArmed() = onMain {
    Peer().use { peer ->
      val packets = windowPackets.first()
      val viewer = WindowViewer(revisionBound = true, helloVersion = 2)
      val session = viewer.session
      val sink = viewer.sink
      val display = "22222222-2222-4222-8222-222222222222"
      fun catalog(phase: String, generation: String) {
        val consent = JSONObject().put("version", 1).put("phase", phase)
        if (phase != "offered") consent.put("request", packets.waitingId)
        val scope = if (phase == "granted") """"controlScope":"${packets.choiceId}",""" else ""
        peer.send(2, """
          {"macName":"Fixture","windows":[],"scopedWindow":true,"active":{"desktop":{}},
           "viewerModes":{"generation":"$generation","offered":["mirror"],"active":"mirror",
           "mirror":{"display":"$display","displays":[{"id":"$display","name":"Built-in"}],
           "pictureScope":"${packets.scope}","canControl":true,${scope}"controlConsent":$consent}}}
        """.toByteArray())
      }
      suspend fun render(width: Double) {
        peer.send(1, byteArrayOf(1))
        sink.submitted.receive()
        val observer = requireNotNull(sink.onRendered)
        observer.deliver(MirrorRendered(
          requireNotNull(sink.token), viewer.attachment, MirrorGeometry.Size(width, 720.0),
          observer.ingressGeneration(), observer.controlRevision(), sink.readinessGeneration,
        ) { true })
      }
      suspend fun confirm() {
        val notice = viewer.notice.await()
        val surface = notice.presentation
        surface.visible = true
        surface.focused = true
        surface.displayedFrameId = notice.frameId
        surface.displayedReadiness = notice.readiness
        session.pictureDisplayed(surface, notice.frameId)
        settle()
      }
      try {
        viewer.open(peer, packets, packets.v2Offer, packets.v2Hello)
        val start = async { session.shareScreenRoute(viewer.owner, viewer.focus, null, stream) }
        withContext(Dispatchers.IO) { peer.read(216) }
        catalog("offered", packets.waitingId)
        render(1280.0)
        start.await()
        confirm()
        session.requestControlRoute(viewer.owner, viewer.focus, requireNotNull(session.sources.controlRevision))
        withContext(Dispatchers.IO) { peer.read(216) }
        catalog("pending", packets.generation)
        catalog("granted", packets.fresh)
        render(1280.0)
        settle()
        val initial = requireNotNull(session.controlLease)
        val presentation = requireNotNull(viewer.binding.presentation)
        // This rehost resize publishes under the session lock. From that
        // section queue one more render, then the view's withdrawal: the
        // withdrawal captures the ready epoch before the render advances it
        // and its body runs after that render re-arms the decision.
        sink.readinessGeneration = 1
        var hooked = false
        session.onShare = {
          if (!hooked) {
            hooked = true
            sink.readinessGeneration = 2
            val observer = requireNotNull(sink.onRendered)
            observer.deliver(MirrorRendered(
              requireNotNull(sink.token), viewer.attachment, MirrorGeometry.Size(1280.0, 720.0),
              observer.ingressGeneration(), observer.controlRevision(), sink.readinessGeneration,
            ) { true })
            presentation.visible = false
            presentation.displayedFrameId = null
            presentation.displayedReadiness = 0
            session.withdrawControlForSurface(presentation)
          }
        }
        render(1920.0)
        settle()
        session.onShare = null
        assertTrue("the resize share ran the hook", hooked)
        // The accepted render re-armed the decision; the stale withdrawal retires nothing.
        assertNotNull("a late surface withdrawal keeps the re-armed decision", session.controlLease)
        assertEquals(initial.scope, session.controlLease?.scope)
      } finally {
        session.disconnect()
      }
    }
  }

  /**
   * The transport gate is part of the shipping build: a live armed lease
   * still mints no host-focus subscription unless a test double opens it.
   */
  @Test
  fun hostFocusTransportIsClosedByDefault() = onMain {
    val packets = windowPackets.first()
    Peer().use { peer ->
      val viewer = WindowViewer(revisionBound = true, helloVersion = 2)
      try {
        viewer.armWindowControl(peer, packets)
        assertNotNull("the control lease is armed", viewer.session.controlLease)
        assertNull("no shipping transport admits host focus", viewer.session.hostFocusSubscription())
      } finally {
        viewer.session.disconnect()
      }
    }
  }

  /** One editable report opens the IME; repeats keep it, and notEditable closes it. */
  @Test
  fun hostFocusShowsOnceAndNotEditableHides() = onMain {
    val packets = windowPackets.first()
    Peer().use { peer ->
      val viewer = WindowViewer(
        revisionBound = true, helloVersion = 2, focusTransport = MirrorHostFocusTransport { true },
      )
      try {
        val lease = viewer.armWindowControl(peer, packets)
        val subscription = requireNotNull(viewer.session.hostFocusSubscription())
        assertEquals(MirrorFocusScope(viewer.owner, "${lease.scope}:${lease.generation}"), subscription.scope)
        viewer.session.engageHostFocus(subscription)
        viewer.session.receiveHostFocus(subscription, viewer.focusReport("editable", seq = 1, generation = 7))
        assertTrue(viewer.keyboard.receive())
        viewer.session.receiveHostFocus(subscription, viewer.focusReport("editable", seq = 2, generation = 7))
        settle()
        assertTrue("the same editor never reopens", viewer.keyboard.tryReceive().isFailure)
        viewer.session.receiveHostFocus(subscription, viewer.focusReport("notEditable", seq = 3, generation = 7))
        assertFalse(viewer.keyboard.receive())
      } finally {
        viewer.session.disconnect()
      }
    }
  }

  /** Manual Hide binds to the editor: repeats stay hidden, a distinct epoch reopens. */
  @Test
  fun hostFocusManualHideHoldsUntilADistinctEditor() = onMain {
    val packets = windowPackets.first()
    Peer().use { peer ->
      val viewer = WindowViewer(
        revisionBound = true, helloVersion = 2, focusTransport = MirrorHostFocusTransport { true },
      )
      try {
        viewer.armWindowControl(peer, packets)
        val subscription = requireNotNull(viewer.session.hostFocusSubscription())
        viewer.session.engageHostFocus(subscription)
        viewer.session.receiveHostFocus(subscription, viewer.focusReport("editable", seq = 1, generation = 7))
        assertTrue(viewer.keyboard.receive())
        val revision = requireNotNull(viewer.session.sources.controlRevision)
        viewer.session.setControlKeyboardRoute(viewer.owner, viewer.focus, false, revision)
        assertFalse(viewer.keyboard.receive())
        viewer.session.receiveHostFocus(subscription, viewer.focusReport("editable", seq = 2, generation = 7))
        settle()
        assertTrue("the same field never clears Hide", viewer.keyboard.tryReceive().isFailure)
        viewer.session.receiveHostFocus(subscription, viewer.focusReport("editable", seq = 3, generation = 8))
        assertTrue("a distinct editable epoch is a new focus", viewer.keyboard.receive())
      } finally {
        viewer.session.disconnect()
      }
    }
  }

  /**
   * Hiding the phone's IME is local: it outlives the grant and the revision
   * that carried it, and it never reopens control.
   */
  @Test
  fun keyboardHideOutlivesItsGrant() = onMain {
    val packets = windowPackets.first()
    Peer().use { peer ->
      val viewer = WindowViewer(revisionBound = true, helloVersion = 2)
      try {
        viewer.armWindowControl(peer, packets)
        val revision = requireNotNull(viewer.session.sources.controlRevision)
        viewer.session.setControlKeyboardRoute(viewer.owner, viewer.focus, true, revision)
        assertTrue(viewer.keyboard.receive())
        val stranger = runCatching {
          viewer.session.setControlKeyboardRoute("another-owner", viewer.focus, false, revision)
        }
        assertTrue("a replaced connection cannot hide", stranger.isFailure)
        assertTrue(viewer.keyboard.tryReceive().isFailure)
        viewer.session.stopControlRoute(viewer.owner, viewer.focus, revision)
        assertFalse("the grant's own hide", viewer.keyboard.receive())
        assertNull(viewer.session.controlLease)
        // The revision is spent, yet Hide still reaches the IME.
        viewer.session.setControlKeyboardRoute(viewer.owner, viewer.focus, false, revision)
        assertFalse("a spent revision still hides", viewer.keyboard.receive())
        assertNull("hiding never reopens control", viewer.session.controlLease)
      } finally {
        viewer.session.disconnect()
      }
    }
  }

  /**
   * A view that refuses the show is an answer, not a silence: the wanted
   * state does not survive it and the route rejects with a code the chrome can
   * name, instead of the press seeming to do nothing.
   */
  @Test
  fun refusedKeyboardShowIsReported() = onMain {
    val packets = windowPackets.first()
    Peer().use { peer ->
      val viewer = WindowViewer(revisionBound = true, helloVersion = 2)
      try {
        viewer.armWindowControl(peer, packets)
        val revision = requireNotNull(viewer.session.sources.controlRevision)
        // The mounted view cannot take the IME (a stale presentation, say).
        var explicit: Boolean? = null
        viewer.session.onControlKeyboard = { _, pressedByThePerson ->
          explicit = pressedByThePerson
          false
        }
        val refused = runCatching {
          viewer.session.setControlKeyboardRoute(viewer.owner, viewer.focus, true, revision)
        }
        val failure = refused.exceptionOrNull()
        assertTrue("a refused show rejects", failure is MirrorModuleError)
        assertEquals("keyboardUnavailable", (failure as MirrorModuleError).code)
        assertEquals("the route press is the person's own", true, explicit)
        assertFalse("the wanted state does not survive", viewer.session.controlKeyboardWanted)
        assertFalse("the drawn keyboard stays down", viewer.session.sources.controlKeyboard)
        // Hiding stays local and repeatable, refused show or not.
        viewer.session.setControlKeyboardRoute(viewer.owner, viewer.focus, false, revision)
        assertFalse(viewer.session.controlKeyboardWanted)
      } finally {
        viewer.session.disconnect()
      }
    }
  }

  /**
   * A subscription belongs to one connection epoch: after reconnect the old
   * one can neither engage nor deliver, even with an otherwise matching
   * session scope string.
   */
  @Test
  fun hostFocusSubscriptionFromPriorConnectionIsRefused() = onMain {
    val packets = windowPackets.first()
    Peer().use { first ->
      Peer().use { second ->
        val viewer = WindowViewer(
          revisionBound = true, helloVersion = 2, focusTransport = MirrorHostFocusTransport { true },
        )
        try {
          viewer.armWindowControl(first, packets)
          val stale = requireNotNull(viewer.session.hostFocusSubscription())
          viewer.session.engageHostFocus(stale)
          viewer.session.receiveHostFocus(stale, viewer.focusReport("editable", seq = 1, generation = 7))
          assertTrue(viewer.keyboard.receive())
          viewer.session.disconnect()
          assertFalse("retirement hides the keyboard", viewer.keyboard.receive())
          viewer.open(second, packets, offer = packets.v2Offer, hello = packets.v2Hello)
          assertNull("a reconnect has no armed lease to subscribe", viewer.session.hostFocusSubscription())
          viewer.session.engageHostFocus(stale)
          viewer.session.receiveHostFocus(stale, viewer.focusReport("editable", seq = 2, generation = 7))
          settle()
          assertTrue("the prior connection's report never reaches the new one", viewer.keyboard.tryReceive().isFailure)
        } finally {
          viewer.session.disconnect()
        }
      }
    }
  }

  /**
   * Focus traffic is its own lane: it never ends the share, closes the link,
   * retires the route or the lease, or touches Terminal admission.
   */
  @Test
  fun hostFocusLeavesShareRouteAndTerminalAlone() = onMain {
    val packets = windowPackets.first()
    val module = Any()
    Peer().use { peer ->
      val viewer = WindowViewer(
        revisionBound = true, helloVersion = 2, focusTransport = MirrorHostFocusTransport { true },
      )
      try {
        viewer.armWindowControl(peer, packets)
        val share = viewer.session.share
        val connection = viewer.session.connection
        val owner = viewer.session.ownerToken
        val lease = requireNotNull(viewer.session.controlLease)
        var ended = 0
        viewer.session.onShareEnded = { ended++ }
        HomeTerminalRegistry.bindModule(module, true)
        assertTrue(HomeTerminalRegistry.acceptsStart(module))
        val subscription = requireNotNull(viewer.session.hostFocusSubscription())
        viewer.session.engageHostFocus(subscription)
        viewer.session.receiveHostFocus(subscription, viewer.focusReport("editable", seq = 1, generation = 7))
        assertTrue(viewer.keyboard.receive())
        viewer.session.receiveHostFocus(subscription, viewer.focusReport("notEditable", seq = 2, generation = 7))
        assertFalse(viewer.keyboard.receive())
        viewer.session.receiveHostFocus(subscription, viewer.focusReport("unknown", seq = 3, generation = 7))
        viewer.session.receiveHostFocus(
          subscription, viewer.focusReport("editable", seq = 4, generation = 7, scope = "other-session"),
        )
        settle()
        assertEquals(share, viewer.session.share)
        assertSame(connection, viewer.session.connection)
        assertEquals(owner, viewer.session.ownerToken)
        assertSame(lease, viewer.session.controlLease)
        assertEquals("no share ended", 0, ended)
        assertTrue(viewer.focus.isCurrent)
        assertTrue("Terminal admission is untouched", HomeTerminalRegistry.acceptsStart(module))
      } finally {
        HomeTerminalRegistry.destroy(module)
        viewer.session.disconnect()
      }
    }
  }

  /**
   * The focus bridge lives exactly as long as its lease and its route: an
   * explicit Stop retires it with the lease, and ending the route retires it
   * even when no Stop is placed.
   */
  @Test
  fun hostFocusRetiresWithItsLeaseAndWithItsRoute() = onMain {
    val packets = windowPackets.first()
    Peer().use { peer ->
      val viewer = WindowViewer(
        revisionBound = true, helloVersion = 2, focusTransport = MirrorHostFocusTransport { true },
      )
      try {
        viewer.armWindowControl(peer, packets)
        val subscription = requireNotNull(viewer.session.hostFocusSubscription())
        viewer.session.engageHostFocus(subscription)
        viewer.session.receiveHostFocus(subscription, viewer.focusReport("editable", seq = 1, generation = 7))
        assertTrue(viewer.keyboard.receive())
        val revision = requireNotNull(viewer.session.sources.controlRevision)
        viewer.session.stopControlRoute(viewer.owner, viewer.focus, revision)
        assertNull("the lease is gone", viewer.session.controlLease)
        assertNull("so is its focus subscription", viewer.session.hostFocusSubscription())
        assertFalse("and the IME intent is hidden", viewer.keyboard.receive())
      } finally {
        viewer.session.disconnect()
      }
    }
    Peer().use { peer ->
      val viewer = WindowViewer(
        revisionBound = true, helloVersion = 2, focusTransport = MirrorHostFocusTransport { true },
      )
      try {
        viewer.armWindowControl(peer, packets)
        val subscription = requireNotNull(viewer.session.hostFocusSubscription())
        viewer.session.engageHostFocus(subscription)
        viewer.session.receiveHostFocus(subscription, viewer.focusReport("editable", seq = 1, generation = 7))
        assertTrue(viewer.keyboard.receive())
        viewer.session.retireRouteFocus(viewer.focus)
        assertNull("route retirement retires the focus subscription", viewer.session.hostFocusSubscription())
        assertFalse(viewer.keyboard.receive())
      } finally {
        viewer.session.disconnect()
      }
    }
  }

  @Test
  fun v2WindowChoicesAndControlAreStrict() = onMain {
    val packets = windowPackets.first()
    fun decode(json: String) = parseMirrorWindowList(json.toByteArray())
    assertNotNull(decode(packets.v2Waiting))
    assertNotNull(decode(packets.v2Approved))
    val choice = """{"id":"${packets.choiceId}","app":"Fixture","title":"Approved sample"}"""
    val named = { id: String -> """{"id":"$id","app":"Fixture","title":"Approved sample"}""" }
    // A choice is never the request or the pending generation, and ids are unique.
    assertNull(decode(packets.v2Waiting.replace(choice, named(packets.requestId))))
    assertNull(decode(packets.v2Waiting.replace(choice, named(packets.waitingId))))
    assertNull(decode(packets.v2Waiting.replace(choice, "$choice,$choice")))
    // An empty app is not a choice.
    assertNull(decode(packets.v2Waiting.replace("\"app\":\"Fixture\"", "\"app\":\"\"")))
    // Control is present only when available, never false, and never beside choices.
    assertNull(decode(packets.v2Approved.replace("\"control\":true", "\"control\":false")))
    assertNull(decode(packets.v2Approved.replace("\"control\":true", "\"control\":true,\"choices\":[]")))
    // The fourth pending field is choices and the sixth grant field is control:
    // no arbitrary extra key is admitted under their names.
    assertNull(decode(packets.v2Waiting.replace("\"choices\":[$choice]", "\"pid\":1")))
    assertNull(decode(packets.v2Approved.replace("\"control\":true", "\"pid\":1")))
    // A version 2 client never asks a version 1 catalog for its window picker.
    Peer().use { peer ->
      val viewer = WindowViewer(revisionBound = true, helloVersion = 2)
      try {
        viewer.open(peer, packets, offer = packets.offer, hello = packets.v2Hello, expectPicker = false)
        assertFalse(viewer.session.sources.devicePicker)
        assertFalse(viewer.session.sources.windowOffered)
      } finally {
        viewer.session.disconnect()
      }
    }
  }

  /**
   * A network change that kills the socket retries through the one bounded
   * reconnect owner: exactly one Reconnecting(1), one fresh dial to the same
   * peer, the old link closed once, and no share or input leaking forward.
   */
  @Test
  fun networkChangeRetriesOnceWithAFreshDialAndNoSecondSession() = onMain {
    Peer().use { first ->
      Peer().use { second ->
        val firstTicket = Ticket(first)
        val secondTicket = Ticket(second)
        val tickets = ArrayDeque(listOf(firstTicket, secondTicket))
        val captures = mutableListOf<String>()
        val source = object : MirrorHomeRouteSource {
          override fun captureTicket(
            macId: String, revision: String?, deadlineNanos: Long, isCurrent: () -> Boolean,
          ): MirrorHomeRouteSource.Ticket =
            synchronized(tickets) { tickets.removeFirst() }.also { captures += macId }
          override fun canRetry(macId: String, revision: String?) = true
        }
        val session = makeSession(source = source)
        session.reconnect = MirrorReconnectPolicy(delay = { Duration.ZERO })
        val lifetime = MirrorModuleLifetime { _, _ -> }
        val module = Any()
        lifetime.create(module, resumed = true)
        val foreground = lifetime.foreground(module)
        val focus = lifetime.routeFocus(module, requireNotNull(lifetime.beginRouteFocus(module, "saved")))
        try {
          val attempt = session.prepareRoute("saved", foreground)
          session.connectRoute("saved", attempt, foreground)
          withContext(Dispatchers.IO) { first.read(23) }
          assertEquals(attempt, session.ownerToken)

          val offered = CompletableDeferred<Unit>()
          val reoffered = CompletableDeferred<Unit>()
          session.onSources = {
            if (it.screenOffered) {
              if (!offered.isCompleted) offered.complete(Unit) else reoffered.complete(Unit)
            }
          }
          first.list(granted = false)
          offered.await()

          // A share request is on the wire when the network change kills the socket.
          val share = async { runCatching { session.shareScreenRoute(attempt, focus, null, stream) } }
          withContext(Dispatchers.IO) { first.read(216) }

          val events = mutableListOf<MirrorSession.Connection>()
          val reconnecting = CompletableDeferred<MirrorSession.Connection.Reconnecting>()
          val connected = CompletableDeferred<MirrorSession.Connection.Connected>()
          session.onConnection = {
            events += it
            if (it is MirrorSession.Connection.Reconnecting) reconnecting.complete(it)
            if (it is MirrorSession.Connection.Connected) connected.complete(it)
          }

          first.close()
          assertEquals(1, reconnecting.await().attempt)

          // The retry retired everything the dead link held: no share, no
          // offer and no armed input survive onto the fresh dial.
          assertEquals(MirrorSession.Share.None, session.share)
          assertFalse(session.sources.screenOffered)
          assertNull(session.controlLease)

          // One fresh dial to the same peer, carrying only its hello.
          withContext(Dispatchers.IO) { second.read(23) }
          assertEquals(listOf("saved", "saved"), captures)
          withContext(Dispatchers.IO) { second.expectQuiet() }
          second.list(granted = false)
          reoffered.await()
          val reconnected = withTimeout(2_000) { connected.await() }
          assertEquals("saved", reconnected.macId)
          assertEquals(attempt, session.ownerToken)

          // Exactly one bounded retry, the old link closed once, no duplicate socket.
          assertEquals(1, events.filterIsInstance<MirrorSession.Connection.Reconnecting>().size)
          assertEquals(2, captures.size)
          firstTicket.closed.await()
          assertEquals(1, firstTicket.closes.get())
          assertEquals(0, secondTicket.closes.get())
          assertTrue(share.await().isFailure)
        } finally {
          session.disconnect()
        }
      }
    }
  }

  /** A manual Stop while the retry waits cancels it: no fresh dial follows. */
  @Test
  fun manualStopDuringRetryCancelsWithoutAFreshDial() = onMain {
    Peer().use { first ->
      Peer().use { second ->
        val tickets = ArrayDeque(listOf(Ticket(first), Ticket(second)))
        val captures = mutableListOf<String>()
        val source = object : MirrorHomeRouteSource {
          override fun captureTicket(
            macId: String, revision: String?, deadlineNanos: Long, isCurrent: () -> Boolean,
          ): MirrorHomeRouteSource.Ticket =
            synchronized(tickets) { tickets.removeFirst() }.also { captures += macId }
          override fun canRetry(macId: String, revision: String?) = true
        }
        val session = makeSession(source = source)
        session.reconnect = MirrorReconnectPolicy(delay = { 60.seconds })
        val lifetime = MirrorModuleLifetime { _, _ -> }
        val module = Any()
        lifetime.create(module, resumed = true)
        val foreground = lifetime.foreground(module)
        val focus = lifetime.routeFocus(module, requireNotNull(lifetime.beginRouteFocus(module, "saved")))
        try {
          val attempt = session.prepareRoute("saved", foreground)
          session.connectRoute("saved", attempt, foreground)
          withContext(Dispatchers.IO) { first.read(23) }

          val offered = CompletableDeferred<Unit>()
          session.onSources = { if (it.screenOffered) offered.complete(Unit) }
          first.list(granted = false)
          offered.await()
          val share = async { runCatching { session.shareScreenRoute(attempt, focus, null, stream) } }
          withContext(Dispatchers.IO) { first.read(216) }

          val reconnecting = CompletableDeferred<MirrorSession.Connection.Reconnecting>()
          val closed = CompletableDeferred<MirrorSession.Connection.Closed>()
          session.onConnection = {
            if (it is MirrorSession.Connection.Reconnecting) reconnecting.complete(it)
            if (it is MirrorSession.Connection.Closed) closed.complete(it)
          }

          first.close()
          assertEquals(1, reconnecting.await().attempt)

          session.stopSharingRoute(attempt)
          val terminal = withTimeout(2_000) { closed.await() }
          assertEquals("userDisconnected", terminal.reason)

          // The armed retry never dials: one capture, no second opening.
          settle()
          assertEquals(listOf("saved"), captures)
          assertFalse(tickets[0].opening.isCompleted)
          assertNull(session.ownerToken)
          assertTrue(share.await().isFailure)
        } finally {
          session.disconnect()
        }
      }
    }
  }

  /**
   * An old host without the retry capability keeps the plain closed state:
   * a transport loss is terminal, never a Reconnecting, with no fresh dial.
   */
  @Test
  fun transportLossWithoutRetryCapabilityKeepsThePlainClosedState() = onMain {
    Peer().use { first ->
      val ticket = Ticket(first)
      val captures = mutableListOf<String>()
      // The default source admits no retry: canRetry stays false.
      val source = MirrorHomeRouteSource { macId, _, _, _ ->
        captures += macId
        ticket
      }
      val session = makeSession(source = source)
      session.reconnect = MirrorReconnectPolicy(delay = { Duration.ZERO })
      val lifetime = MirrorModuleLifetime { _, _ -> }
      val module = Any()
      lifetime.create(module, resumed = true)
      val foreground = lifetime.foreground(module)
      try {
        val attempt = session.prepareRoute("saved", foreground)
        session.connectRoute("saved", attempt, foreground)
        withContext(Dispatchers.IO) { first.read(23) }

        val offered = CompletableDeferred<Unit>()
        session.onSources = { if (it.screenOffered) offered.complete(Unit) }
        first.list(granted = false)
        offered.await()

        val events = mutableListOf<MirrorSession.Connection>()
        val closed = CompletableDeferred<MirrorSession.Connection.Closed>()
        session.onConnection = {
          events += it
          if (it is MirrorSession.Connection.Closed) closed.complete(it)
        }

        first.close()
        val terminal = withTimeout(2_000) { closed.await() }
        assertEquals("networkLost", terminal.reason)
        assertNull(terminal.message)

        settle()
        assertTrue(events.none { it is MirrorSession.Connection.Reconnecting })
        assertEquals(listOf("saved"), captures)
        assertNull(session.ownerToken)
        ticket.closed.await()
        assertEquals(1, ticket.closes.get())
      } finally {
        session.disconnect()
      }
    }
  }

  @Test
  fun releasedRepeatCannotFollowTheNextTapOntoTheWire() = onMain {
    Peer().use { peer ->
      val viewer = WindowViewer(revisionBound = true, helloVersion = 2)
      val session = viewer.session
      try {
        val lease = viewer.armWindowControl(peer, windowPackets.first())
        session.controlKeyLease = { lease }
        val revision = requireNotNull(session.sources.controlRevision)
        var held = true
        // Hold Main until after release: the pair was admitted but cannot commit yet.
        val repeat = async(start = CoroutineStart.UNDISPATCHED) {
          runCatching { session.sendControlKeyRoute(viewer.owner, viewer.focus, 76, 0, revision) { held } }
        }
        assertFalse("enqueue is not delivery", repeat.isCompleted)
        held = false
        assertTrue(repeat.await().isFailure)
        session.sendControlKeyRoute(viewer.owner, viewer.focus, 80, 0, revision) { true }
        session.sendControlPointer("move", MirrorGeometry.Point(0.5, 0.5), lease)
        suspend fun next() = withContext(Dispatchers.IO) { peer.read(8) }
        assertTrue(next().getJSONObject("key").getBoolean("down"))
        assertFalse(next().getJSONObject("key").getBoolean("down"))
        assertTrue(next().has("pointer"))
        assertFalse(lease.owesRelease)
      } finally {
        session.disconnect()
      }
    }
  }

  @Test
  fun queuedMotionKeepsTheLatestPositionOnEachSideOfEveryButtonEdge() = onMain {
    Peer().use { peer ->
      val viewer = WindowViewer(revisionBound = true, helloVersion = 2)
      val session = viewer.session
      try {
        val lease = viewer.armWindowControl(peer, windowPackets.first())
        fun pointer(action: String, x: Double) {
          session.sendControlPointer(action, MirrorGeometry.Point(x, 0.5), lease)
        }
        // One Main turn, before any of the queued writes can start.
        repeat(50) { pointer("move", (it + 1) / 100.0) }
        pointer("leftDown", 0.5)
        pointer("move", 0.6)
        pointer("move", 0.7)
        pointer("leftUp", 0.7)
        pointer("move", 0.8)
        session.sendControlKeyTap(4, lease)
        pointer("move", 0.9)
        suspend fun next(): JSONObject = withContext(Dispatchers.IO) { peer.read(8) }.also {
          assertEquals(lease.scope, it.getString("scopedWindowSwitch"))
        }
        suspend fun expect(action: String, x: Double) {
          val event = next().getJSONObject("pointer")
          assertEquals(action, event.getString("_0"))
          assertEquals(x, event.getDouble("x"), 0.0)
        }
        expect("move", 0.5)
        expect("leftDown", 0.5)
        expect("move", 0.7)
        expect("leftUp", 0.7)
        expect("move", 0.8)
        assertTrue(next().getJSONObject("key").getBoolean("down"))
        assertFalse(next().getJSONObject("key").getBoolean("down"))
        expect("move", 0.9)
        assertFalse(lease.owesRelease)
      } finally {
        session.disconnect()
      }
    }
  }

  @Test
  fun approvedDesktopWaitsForFreshPixelsAcrossFormatChangesButStopsOnSyncLoss() =
    desktopChangeBeforeFirstAck(syncLoss = false)

  @Test
  fun approvedDesktopStopsOnSyncLossBeforeItsFirstAck() =
    desktopChangeBeforeFirstAck(syncLoss = true)

  @Test
  fun pendingDesktopWaitsForFreshPixelsWhetherGrantOrResizeCallbackArrivesFirst() {
    desktopChangeBeforeFirstAck(syncLoss = false, resize = Resize.BEFORE_GRANT)
    desktopChangeBeforeFirstAck(syncLoss = false, resize = Resize.DELAYED_CALLBACK)
  }

  @Test
  fun pendingDesktopStopsOnSyncLossAfterCleanResize() =
    desktopChangeBeforeFirstAck(syncLoss = true, resize = Resize.BEFORE_GRANT)

  @Test
  fun desktopViewportKeepsControlUntilThePaneActuallyHides() =
    desktopChangeBeforeFirstAck(syncLoss = false, end = ControlStopReason.PANE_COLLAPSED)

  @Test
  fun cleanDesktopResizeWithAHeldKeyOwesRelease() =
    desktopChangeBeforeFirstAck(syncLoss = false, end = ControlStopReason.OWED_RELEASE)

  private enum class Resize { AFTER_GRANT, BEFORE_GRANT, DELAYED_CALLBACK }

  private fun desktopChangeBeforeFirstAck(
    syncLoss: Boolean, resize: Resize = Resize.AFTER_GRANT, end: ControlStopReason = ControlStopReason.DECODER_LOSS,
  ) = onMain {
    Peer().use { peer ->
      val packets = windowPackets.first()
      val viewer = WindowViewer(revisionBound = true, helloVersion = 2)
      val session = viewer.session
      val sink = viewer.sink
      val display = "fbdc8d6e-97a2-4d23-9401-0d3a77bb7231"
      fun catalog(phase: String, generation: String, onlyDisplay: Boolean? = false) {
        val consent = JSONObject().put("version", 1).put("phase", phase)
        if (phase != "offered") consent.put("request", packets.waitingId)
        val scope = if (phase == "granted") """"controlScope":"${packets.choiceId}","fieldTap":1,""" else ""
        val flag = onlyDisplay?.let { """"onlyDisplay":$it,""" }.orEmpty()
        peer.send(2, """
          {"macName":"Fixture","windows":[],"scopedWindow":true,"active":{"desktop":{}},
           "viewerModes":{"generation":"$generation","offered":["mirror"],"active":"mirror",
           "mirror":{"display":"$display","displays":[{"id":"$display","name":"Match"}],
           "pictureScope":"${packets.scope}","canControl":true,${scope}${flag}"controlConsent":$consent}}}
        """.toByteArray())
      }
      suspend fun tap(lease: MirrorControlLease): String {
        val point = MirrorGeometry.Point(0.5, 0.5)
        session.sendControlPointer("leftDown", point, lease)
        session.sendControlPointer("leftUp", point, lease, tap = true)
        val down = withContext(Dispatchers.IO) { peer.read(8) }.getJSONObject("pointer")
        assertFalse(down.has("fieldTap") || down.has("fieldTapScope"))
        val up = withContext(Dispatchers.IO) { peer.read(8) }.getJSONObject("pointer")
        assertEquals(lease.scope, up.getString("fieldTapScope"))
        return up.getString("fieldTap")
      }
      fun hint(seq: Int, state: String, token: String? = null, scope: String = packets.choiceId) {
        val body = JSONObject().put("scope", scope).put("seq", seq).put("state", state).put("fieldTap", token)
        peer.send(207, body.toString().toByteArray())
      }
      suspend fun render(width: Double, revision: Long? = null) {
        peer.send(1, byteArrayOf(1))
        sink.submitted.receive()
        val observer = requireNotNull(sink.onRendered)
        observer.deliver(MirrorRendered(
          requireNotNull(sink.token), viewer.attachment, MirrorGeometry.Size(width, width * 9 / 16),
          observer.ingressGeneration(), revision ?: observer.controlRevision(), sink.readinessGeneration,
        ) { true })
      }
      suspend fun confirm() {
        val notice = viewer.notice.await()
        val surface = notice.presentation
        surface.visible = true
        surface.focused = true
        surface.displayedFrameId = notice.frameId
        surface.displayedReadiness = notice.readiness
        session.pictureDisplayed(surface, notice.frameId)
        settle()
      }
      try {
        viewer.open(peer, packets, packets.v2Offer, packets.v2Hello)
        val start = async { session.shareScreenRoute(viewer.owner, viewer.focus, null, stream) }
        val selection = withContext(Dispatchers.IO) { peer.read(216) }
        assertFalse(selection.has("maxStreamLongEdge") || selection.has("autoFPS"))
        assertEquals(60, selection.getInt("fps"))
        catalog("offered", packets.waitingId)
        render(1280.0)
        start.await()
        confirm()
        assertNull(session.sources.onlyDisplay)
        session.requestControlRoute(viewer.owner, viewer.focus, requireNotNull(session.sources.controlRevision))
        val ask = withContext(Dispatchers.IO) { peer.read(216) }
        assertFalse(ask.has("fps") || ask.has("autoFPS") || ask.has("maxStreamLongEdge"))
        val beforeGrant = session.controlRenderRevision
        catalog("pending", packets.generation)
        suspend fun holdFrame() {
          // Drain preceding catalogs through the wire reader without delivering a render.
          peer.send(1, byteArrayOf(1))
          sink.submitted.receive()
        }
        suspend fun grant() {
          catalog("granted", packets.fresh)
          holdFrame()
          assertTrue(session.controlRenderRevision > beforeGrant)
          assertNull(session.controlLease)
        }
        viewer.notice = CompletableDeferred()
        if (resize == Resize.AFTER_GRANT) {
          grant()
        } else {
          holdFrame()
          val displaced = sink.readinessGeneration++
          if (resize == Resize.DELAYED_CALLBACK) grant()
          sink.onSyncLoss!!.invoke(displaced)
          settle()
          assertEquals("pending", session.sources.controlState)
          assertNull(session.controlLease)
          if (resize == Resize.BEFORE_GRANT && !syncLoss) grant()
        }
        if (syncLoss || resize == Resize.AFTER_GRANT) {
          if (syncLoss) sink.uninterruptedSince = sink.readinessGeneration + 1
          sink.onSyncLoss!!.invoke(sink.readinessGeneration++)
        }
        settle()
        assertNull(session.controlLease)
        if (syncLoss) {
          val stop = withContext(Dispatchers.IO) { peer.read(216) }
          val expected = if (resize == Resize.AFTER_GRANT) packets.fresh else packets.generation
          assertEquals(ControlStopReason.DECODER_LOSS, session.lastControlStopReason)
          assertEquals(expected, stop.getString("generation"))
          assertFalse(stop.getBoolean("control"))
          render(5120.0)
          settle()
          assertNull(session.controlLease)
          return@use
        }
        assertEquals("pending", session.sources.controlState)
        catalog("granted", packets.fresh)
        render(5120.0, beforeGrant)
        confirm()
        assertNull(session.controlLease)
        render(5120.0)
        settle()
        val initial = requireNotNull(session.controlLease)
        assertEquals(packets.choiceId, initial.scope)
        assertEquals(sink.readinessGeneration, initial.readiness)
        val revision = requireNotNull(session.sources.controlRevision)
        expectError("superseded") { session.setOnlyDisplay(viewer.owner, viewer.focus, packets.scope, true) }
        for (enabled in listOf(true, false)) {
          assertEquals(!enabled, session.sources.onlyDisplay)
          session.setOnlyDisplay(viewer.owner, viewer.focus, revision, enabled)
          val request = withContext(Dispatchers.IO) { peer.read(216) }
          assertPacket(
            """{"generation":"${packets.fresh}","mode":"mirror","display":"$display","scope":"${initial.scope}","onlyDisplay":$enabled}""",
            request,
          )
          assertTrue(request.toString().toByteArray().size <= 256)
          assertEquals(!enabled, session.sources.onlyDisplay)
          catalog("granted", packets.fresh, onlyDisplay = enabled)
          render(1280.0)
          assertEquals(enabled, session.sources.onlyDisplay)
        }
        catalog("granted", packets.fresh, onlyDisplay = null)
        render(1280.0)
        assertNull(session.sources.onlyDisplay)
        expectError("notOffered") { session.setOnlyDisplay(viewer.owner, viewer.focus, revision, true) }
        session.setInputModeRoute(viewer.owner, viewer.focus, MirrorInputMode.TOUCHPAD, revision)
        assertEquals(MirrorInputMode.TOUCHPAD, session.controlInputMode)
        val retiredTap = tap(initial)
        viewer.notice = CompletableDeferred()
        // The key has reached the wire queue, the tap only Main. Neither
        // down commits before the decoder advances ahead of its callback.
        session.sendControlKey(0x04, true, 0L, initial)
        session.sendControlKey(0x04, false, 0L, initial)
        yield()
        val point = MirrorGeometry.Point(0.4, 0.5)
        session.sendControlPointer("leftDown", point, initial)
        session.sendControlPointer("leftUp", point, initial, tap = true)
        val displaced = sink.readinessGeneration++
        settle()
        sink.onSyncLoss!!.invoke(displaced)
        assertNull(session.controlLease)
        settle()
        assertEquals("an unsent tap owes no release", "pending", session.sources.controlState)
        assertEquals(MirrorInputMode.DIRECT_TOUCH, session.controlInputMode)
        session.sendControlText("stale", initial)
        catalog("granted", packets.fresh)
        render(1920.0)
        confirm()
        val renewed = requireNotNull(session.controlLease)
        assertTrue(initial !== renewed)
        assertEquals(initial.scope, renewed.scope)
        assertEquals(revision, session.sources.controlRevision)
        assertEquals(MirrorInputMode.TOUCHPAD, session.controlInputMode)
        hint(1, "text", retiredTap)
        hint(2, "text")
        val expired = tap(renewed)
        viewer.now.addAndGet(1_000_000_000L)
        hint(3, "text", expired)
        val secure = tap(renewed)
        hint(4, "secure")
        hint(5, "text", secure)
        render(1920.0)
        assertTrue(viewer.keyboard.tryReceive().isFailure)
        val token = tap(renewed)
        hint(6, "text", token, scope = packets.scope)
        hint(6, "none")
        hint(5, "text", token)
        render(1920.0)
        assertTrue(viewer.keyboard.tryReceive().isFailure)
        hint(7, "text", token)
        assertTrue(viewer.keyboard.receive())
        if (end == ControlStopReason.PANE_COLLAPSED) {
          val surface = requireNotNull(renewed.presentation)
          for (height in listOf(720.0, 360.0)) {
            session.presentationStateChanged(surface)
            session.paneDidChange(MirrorGeometry.Size(1280.0, height), stream, localCursor = true)
            val viewport = withContext(Dispatchers.IO) { peer.read(9) }
            assertEquals(height, viewport.getDouble("height"), 0.0)
            assertSame(renewed, session.controlLease)
            assertNull(session.lastControlStopReason)
          }
          surface.visible = false
          surface.displayedFrameId = null
          surface.displayedReadiness = 0
          session.withdrawControlForSurface(surface, ControlStopReason.PANE_COLLAPSED)
          val stop = withContext(Dispatchers.IO) { peer.read(216) }
          assertEquals(end, session.lastControlStopReason)
          assertEquals(packets.fresh, stop.getString("generation"))
          assertFalse(stop.getBoolean("control"))
          assertNull(session.controlLease)
          return@use
        }
        session.controlKeyboardHidden()
        hint(8, "text", token)
        render(1920.0)
        assertTrue(viewer.keyboard.tryReceive().isFailure)
        // An obsolete lease with the same wire scope cannot replace a queued live position.
        session.sendControlPointer("move", MirrorGeometry.Point(0.2, 0.5), renewed)
        session.sendControlPointer("move", MirrorGeometry.Point(0.8, 0.5), initial)
        session.sendControlText("old", initial)
        session.sendControlText("fresh", renewed)
        val moved = withContext(Dispatchers.IO) { peer.read(8) }.getJSONObject("pointer")
        assertEquals(0.2, moved.getDouble("x"), 0.0)
        val input = withContext(Dispatchers.IO) { peer.read(8) }
        assertEquals("fresh", input.getJSONObject("text").getString("_0"))
        assertEquals(initial.scope, input.getString("scopedWindowSwitch"))
        val delayedLoss = resize == Resize.DELAYED_CALLBACK
        if (end == ControlStopReason.OWED_RELEASE || delayedLoss) {
          session.sendControlKey(0x04, true, 0L, renewed)
          withContext(Dispatchers.IO) { peer.read(8) }
        }
        if (end == ControlStopReason.DECODER_LOSS) {
          sink.uninterruptedSince = sink.readinessGeneration + 1
          // Only the later resize callback arrives after the reference chain broke.
          if (delayedLoss) sink.readinessGeneration++
        }
        sink.onSyncLoss!!.invoke(sink.readinessGeneration++)
        assertNull(session.controlLease)
        val stop = withContext(Dispatchers.IO) { peer.read(216) }
        assertEquals(MirrorInputMode.DIRECT_TOUCH, session.controlInputMode)
        assertEquals(end, session.lastControlStopReason)
        assertEquals(packets.fresh, stop.getString("generation"))
        assertFalse(stop.getBoolean("control"))
        assertFalse(stop.has("fps") || stop.has("autoFPS") || stop.has("maxStreamLongEdge"))
      } finally {
        session.disconnect()
      }
    }
  }

  /**
   * While another device has control the list only names the hold: no offer, so
   * nothing asks by itself. The person's own touch answers that one list once,
   * with no ask left behind, and losing control to a device keeps the link.
   */
  @Test
  fun aTakenHoldIsClaimedOnceAndNeverBecomesAnOffer() = onMain {
    Peer().use { peer ->
      val packets = windowPackets.first()
      val viewer = WindowViewer(revisionBound = true, helloVersion = 2)
      val session = viewer.session
      val sink = viewer.sink
      val display = "22222222-2222-4222-8222-2222222222aa"
      fun generation(index: Int) = "11111111-1111-4111-8111-1111111111a$index"
      fun catalog(index: Int, state: String) = peer.send(2, """
        {"macName":"Fixture","windows":[],"scopedWindow":true,"active":{"desktop":{}},
         "viewerModes":{"generation":"${generation(index)}","offered":["mirror"],"active":"mirror",
         "mirror":{"display":"$display","displays":[{"id":"$display","name":"Built-in"}],
         "pictureScope":"${packets.scope}",$state}}}
      """.toByteArray())
      fun held(code: String) = """"canControl":false,"controlHold":"$code" """
      fun consent(phase: String, request: Int) =
        """"canControl":true,"controlConsent":{"version":1,"phase":"$phase","request":"${generation(request)}"}"""
      suspend fun frame(): Unit { peer.send(1, byteArrayOf(1)); sink.submitted.receive(); settle() }
      suspend fun claim() = session.takeControlRoute(viewer.owner, viewer.focus)
      try {
        viewer.open(peer, packets, packets.v2Offer, packets.v2Hello)
        val start = async { session.shareScreenRoute(viewer.owner, viewer.focus, null, stream) }
        withContext(Dispatchers.IO) { peer.read(216) }
        catalog(1, held("taken"))
        peer.send(1, byteArrayOf(1))
        sink.submitted.receive()
        val observer = requireNotNull(sink.onRendered)
        observer.deliver(MirrorRendered(
          requireNotNull(sink.token), viewer.attachment, MirrorGeometry.Size(1280.0, 720.0),
          observer.ingressGeneration(), observer.controlRevision(), sink.readinessGeneration,
        ) { true })
        start.await()
        val notice = viewer.notice.await()
        notice.presentation.visible = true
        notice.presentation.focused = true
        notice.presentation.displayedFrameId = notice.frameId
        notice.presentation.displayedReadiness = notice.readiness
        session.pictureDisplayed(notice.presentation, notice.frameId)
        settle()
        assertEquals("taken", session.sources.controlHold)
        assertNull("a hold is never an offer", session.sources.controlState)

        claim()
        assertPacket(
          """{"generation":"${generation(1)}","mode":"mirror","display":"$display","control":false,"mirrorControlConsent":1}""",
          withContext(Dispatchers.IO) { peer.read(216) },
        )
        expectError("notOffered") { claim() }
        assertNull("a claim leaves no ask behind", session.sources.controlState)
        // The same list may come again before the Mac answers.
        catalog(1, held("taken"))
        frame()
        assertTrue(session.connection is MirrorSession.Connection.Connected)

        catalog(2, held("stopped"))
        frame()
        assertEquals("stopped", session.sources.controlHold)
        expectError("notOffered") { claim() }
        catalog(3, held("later"))
        frame()
        assertNull("an unknown code is no hold", session.sources.controlHold)
        expectError("notOffered") { claim() }

        catalog(4, """"canControl":true,"controlConsent":{"version":1,"phase":"offered"}""")
        frame()
        assertEquals("available", session.sources.controlState)
        assertNull(session.sources.controlHold)
        session.requestControlRoute(viewer.owner, viewer.focus, requireNotNull(session.sources.controlRevision))
        withContext(Dispatchers.IO) { peer.read(216) }
        catalog(5, consent("pending", 4))
        catalog(6, """"controlScope":"44444444-4444-4444-8444-4444444444aa",${consent("granted", 4)}""")
        frame()
        assertEquals("pending", session.sources.controlState)
        assertNull(session.sources.controlHold)
        catalog(7, held("taken"))
        frame()
        assertTrue("another device's turn keeps the link", session.connection is MirrorSession.Connection.Connected)
        assertEquals("taken", session.sources.controlHold)
        assertNull(session.sources.controlState)
      } finally {
        session.disconnect()
      }
    }
  }

  @Test
  fun primaryAudioNeedsItsOwnGrantAndMicWaitsForInUse() = onMain {
    Peer().use { peer ->
      val packets = windowPackets.first()
      val viewer = WindowViewer(revisionBound = true, helloVersion = 2)
      val session = viewer.session
      val played = CompletableDeferred<Int>()
      val captures = AtomicInteger()
      val stopped = CompletableDeferred<Unit>()
      var permission = false
      session.audioDevice = object : MirrorAudioDevice {
        override fun permitted() = permission
        override fun acquire(interrupted: () -> Unit) = AutoCloseable {}
        override suspend fun play(
          scope: String, id: String, data: kotlinx.coroutines.channels.ReceiveChannel<ByteArray>, current: () -> Boolean,
        ) {
          val format = requireNotNull(MirrorAudioWire.soundFormat(data.receive(), scope, id))
          val frame = MirrorAudioWire.soundPackets(data.receive())
          if (current() && frame.epoch == format.epoch) played.complete(frame.packets.single().size)
          kotlinx.coroutines.awaitCancellation()
        }
        override suspend fun record(current: () -> Boolean, send: suspend (ByteArray, Double) -> Unit) {
          try {
            if (current()) captures.incrementAndGet()
            send(ByteArray(960), 1234.5)
            kotlinx.coroutines.awaitCancellation()
          } finally { stopped.complete(Unit) }
        }
      }
      val scope = packets.scope
      fun catalog(sound: String? = null, mic: String? = null) {
        val audio = JSONObject().put("version", 1).put("scope", scope)
          .put("sound", if (sound == null) "off" else "on").put("soundRequest", sound)
          .put("mic", if (mic == null) "off" else "on").put("micRequest", mic)
        val body = JSONObject("""
          {"macName":"Fixture","windows":[],"scopedWindow":true,"active":{"desktop":{}},
           "viewerModes":{"generation":"${packets.waitingId}","offered":["mirror"],"active":"mirror",
           "mirror":{"display":"${packets.fresh}","displays":[{"id":"${packets.fresh}","name":"Screen"}],
           "pictureScope":"$scope","canControl":false}}}
        """).put("mirrorAudio", audio)
        if (sound != null) body.put("scopedAudio", scope)
        if (mic != null) body.put("microphone", 1).put("scopedMic", mic)
        peer.send(2, body.toString().toByteArray())
      }
      suspend fun barrier() {
        peer.send(1, byteArrayOf(1))
        viewer.sink.submitted.receive()
      }
      suspend fun read(kind: Int) = withContext(Dispatchers.IO) { peer.read(kind) }
      suspend fun microphone(id: String): ByteArray {
        val (time, bytes) = withContext(Dispatchers.IO) { peer.raw(48) }
        assertEquals(id, bytes.decodeToString(0, 36))
        assertTrue(time > 0)
        if (bytes[36].toInt() == 2) assertEquals(1234.5, time, 0.0)
        return bytes.copyOfRange(36, bytes.size)
      }
      try {
        viewer.open(peer, packets, packets.v2Offer, packets.v2Hello)
        val start = async { session.shareScreenRoute(viewer.owner, viewer.focus, null, stream) }
        read(216)
        catalog()
        barrier()
        val sink = viewer.sink
        val observer = requireNotNull(sink.onRendered)
        observer.deliver(MirrorRendered(
          requireNotNull(sink.token), viewer.attachment, MirrorGeometry.Size(1280.0, 720.0),
          observer.ingressGeneration(), observer.controlRevision(), sink.readinessGeneration,
        ) { true })
        start.await()
        val notice = viewer.notice.await()
        val surface = notice.presentation
        surface.visible = true
        surface.focused = true
        surface.displayedFrameId = notice.frameId
        surface.displayedReadiness = notice.readiness
        session.pictureDisplayed(surface, notice.frameId)
        settle()
        assertNull(session.controlLease)
        val status = requireNotNull(session.sources.mirrorAudio)
        assertEquals("off", status.sound)
        assertEquals("off", status.mic)
        assertFalse(status.revision == scope)
        suspend fun set(feature: String, enabled: Boolean, allow: Boolean = true) =
          session.setMirrorAudio(viewer.owner, viewer.focus, status.revision, feature, enabled) { permission = allow }
        val permissionReply = CompletableDeferred<Unit>()
        val enable = async(start = CoroutineStart.UNDISPATCHED) {
          expectError("superseded") {
            session.setMirrorAudio(viewer.owner, viewer.focus, status.revision, "mic", true) {
              permissionReply.await()
              permission = true
            }
          }
        }
        assertEquals("pending", session.sources.mirrorAudio?.mic)
        set("mic", false)
        permissionReply.complete(Unit)
        enable.await()
        assertEquals("off", session.sources.mirrorAudio?.mic)
        permission = false
        expectError("denied") { set("mic", true, allow = false) }
        assertEquals("denied", session.sources.mirrorAudio?.mic)
        assertEquals(0, captures.get())
        set("sound", true)
        val sound = read(223).getString("request")
        catalog(sound)
        assertPacket("""{"grant":"$scope","subscription":"$sound","listen":true}""", read(204))
        val format = """{"grant":"$scope","subscription":"$sound","source":"desktop","codec":"aac-eld","sampleRate":48000,"channels":2,"epoch":1,"framesPerPacket":480,"primingFrames":0,"cookie":"+OZQAA=="}"""
        peer.send(43, byteArrayOf(1) + format.toByteArray())
        peer.send(43, byteArrayOf(2,0,1,0,0,0,0,1,1,0,1,42))
        assertEquals(1, played.await())
        set("mic", true)
        val mic = read(223).getString("request")
        assertFalse(mic == sound)
        catalog(sound, mic)
        assertTrue(microphone(mic).contentEquals(byteArrayOf(1) + """{"claim":true}""".toByteArray()))
        fun state(value: String) = peer.send(16,
          """{"scopedMic":"$mic","microphone":{"state":"$value","codecs":["pcm-s16le"]}}""".toByteArray())
        state("idle")
        barrier()
        assertEquals(0, captures.get())
        state("inUse")
        val config = JSONObject(microphone(mic).decodeToString(1))
        assertEquals("pcm-s16le", config.getString("codec"))
        assertEquals(48000, config.getInt("sampleRate"))
        assertEquals(960, MirrorAudioWire.soundPackets(microphone(mic)).packets.single().size)
        assertEquals(1, captures.get())
        state("idle")
        stopped.await()
        set("sound", false)
        assertPacket("""{"grant":"$scope","subscription":"$sound","listen":false}""", read(204))
        assertPacket("""{"scope":"$scope","request":"$sound","feature":"sound","enabled":false}""", read(223))
        surface.focused = false
        session.presentationStateChanged(surface)
        assertTrue(microphone(mic).contentEquals(byteArrayOf(3)))
        assertPacket("""{"scope":"$scope","request":"$mic","feature":"mic","enabled":false}""", read(223))
        state("inUse")
        barrier()
        assertNull(session.sources.mirrorAudio)
        assertEquals(1, captures.get())
      } finally { session.disconnect() }
    }
  }

  private suspend fun CoroutineScope.requestWindow(
    viewer: WindowViewer, peer: Peer, packets: WindowPackets, waiting: Boolean = true,
  ): Deferred<Result<Unit>> {
    val start = async { runCatching { viewer.session.shareMacWindowRoute(viewer.owner, viewer.focus) } }
    val request = withContext(Dispatchers.IO) { peer.read(216) }
    assertPacket(packets.request, request)
    assertFalse(viewer.session.sources.devicePicker)
    assertFalse(viewer.session.sources.windowOffered)
    assertNull(viewer.session.pictureAccess.ingress)
    if (waiting) peer.send(2, packets.waiting.toByteArray())
    return start
  }

  private companion object {
    fun assertPacket(json: String, actual: JSONObject) {
      val expected = JSONObject(json)
      assertEquals(expected.length(), actual.length())
      for (key in expected.keys()) assertEquals(expected.get(key), actual.get(key))
    }
  }

  private class WindowViewer(
    private val revisionBound: Boolean = false,
    private val helloVersion: Int = 1,
    private val withdrawOnHide: Boolean = false,
    focusTransport: MirrorHostFocusTransport = MirrorHostFocusTransport.Closed,
  ) {
    val sink = TestDecoder()
    val now = AtomicLong()
    val session = MirrorSession(sink, now::get, focusTransport)
    val binding = MirrorPictureBinding(session, sink)
    val lifetime = MirrorModuleLifetime { _, _ -> }
    val module = Any()
    val attachment = Any()
    val keyboard = Channel<Boolean>(Channel.UNLIMITED)
    var notice = CompletableDeferred<MirrorPictureNotice>()
    val withdraws = AtomicInteger()
    var shown = false
    lateinit var owner: String
    lateinit var focus: MirrorModuleLifetime.RouteFocus
    lateinit var closed: CompletableDeferred<Unit>
    private lateinit var peer: Peer

    init {
      lifetime.create(module, resumed = true)
      val mount = MirrorMount(
        deliver = {
          shown = true
          notice.complete(it)
        },
        hide = {
          shown = false
          if (withdrawOnHide) {
            binding.presentation?.let { presentation ->
              presentation.visible = false
              presentation.displayedFrameId = null
              presentation.displayedReadiness = 0
              withdraws.incrementAndGet()
              session.withdrawControlForSurface(presentation)
            }
          }
        },
      )
      binding.mount(mount)
      binding.borrowChanged(mount, attachment, true)
      session.onControlKeyboard = { visible, _ -> check(keyboard.trySend(visible).isSuccess); true }
      session.homeTransport = MirrorHomeTransport(
        object : MirrorHomeRouteSource {
          override fun captureTicket(
            macId: String, revision: String?, deadlineNanos: Long, isCurrent: () -> Boolean,
          ): MirrorHomeRouteSource.Ticket = Ticket(peer)

          override val requiresRevision: Boolean get() = revisionBound
        },
        MirrorNegotiatedHello(
          "0.7.0", "1", 1, "Fixture",
          singleWindow = helloVersion,
          mirrorControlConsent = MirrorControlConsent.VERSION.takeIf { revisionBound },
        ),
        binding.pictureSink, 8_000,
      )
    }

    suspend fun open(
      next: Peer, packets: WindowPackets, offer: String = packets.offer, hello: String = packets.hello,
      expectPicker: Boolean = true,
    ) {
      peer = next
      closed = CompletableDeferred()
      notice = CompletableDeferred()
      val offered = CompletableDeferred<Unit>()
      session.onConnection = { if (it is MirrorSession.Connection.Closed) closed.complete(Unit) }
      session.onSources = {
        if (expectPicker) {
          if (it.devicePicker) offered.complete(Unit)
        } else if (it.screenOffered) {
          offered.complete(Unit)
        }
      }
      val foreground = lifetime.foreground(module)
      focus = lifetime.routeFocus(module, requireNotNull(lifetime.beginRouteFocus(module, "saved")))
      owner = if (revisionBound) {
        session.prepareRoute("saved", foreground, "revision-1")
      } else {
        session.prepareRoute("saved", foreground)
      }
      session.connectRoute("saved", owner, foreground)
      assertPacket(hello, peer.read(23))
      peer.send(2, offer.toByteArray())
      offered.await()
      if (expectPicker) {
        assertTrue(session.sources.devicePicker)
      } else {
        assertFalse(session.sources.devicePicker)
      }
      assertTrue(session.sources.screenOffered)
      assertFalse(session.sources.windowOffered)
      assertFalse(session.sources.canControl)
    }

    /**
     * Drives the version 2 single-window flow to an armed control lease and a
     * shown frame, exactly as the picker test does. Returns the lease.
     */
    suspend fun armWindowControl(peer: Peer, packets: WindowPackets): MirrorControlLease = coroutineScope {
      open(peer, packets, offer = packets.v2Offer, hello = packets.v2Hello)
      val start = async { runCatching { session.shareMacWindowRoute(owner, focus) } }
      withContext(Dispatchers.IO) { peer.read(216) }
      val choicesReady = CompletableDeferred<Unit>()
      session.onSources = { if (it.windowOffer != null) choicesReady.complete(Unit) }
      peer.send(2, packets.v2Waiting.toByteArray())
      choicesReady.await()
      val ask = withContext(Dispatchers.IO) { peer.readArtworkAsk() }
      assertEquals(packets.requestId, ask.getString("offer"))
      assertEquals(packets.waitingId, ask.getString("generation"))
      // One bounded icon reaches the session, and the choose clears it.
      val iconArrived = CompletableDeferred<Unit>()
      session.onWindowArtwork = { iconArrived.complete(Unit) }
      session.artworkDecoder = { true }
      peer.send(
        MirrorWireKind.WINDOW_ARTWORK.value,
        packets.requestId.toByteArray(Charsets.US_ASCII) +
          packets.choiceId.toByteArray(Charsets.US_ASCII) +
          MirrorWindowArtworkStore.PNG_SIGNATURE + ByteArray(64),
      )
      iconArrived.await()
      assertEquals(1, session.windowArtworkSnapshot().size)
      val choose = async { session.shareWindowChoiceRoute(owner, focus, packets.requestId, packets.choiceId) }
      withContext(Dispatchers.IO) { peer.read(202) }
      peer.send(2, packets.v2Approved.toByteArray())
      choose.await()
      assertEquals("choose clears the icons", 0, session.windowArtworkSnapshot().size)
      peer.send(1, byteArrayOf(9))
      sink.submitted.receive()
      val observer = requireNotNull(sink.onRendered)
      val ack = MirrorRendered(
        requireNotNull(sink.token), attachment, MirrorGeometry.Size(640.0, 480.0), observer.ingressGeneration(),
      ) { true }
      sink.onRendered!!.deliver(ack)
      start.await().getOrThrow()
      val notice = notice.await()
      val active = CompletableDeferred<Unit>()
      session.onSources = { if (it.controlState == "active") active.complete(Unit) }
      notice.presentation.visible = true
      notice.presentation.focused = true
      notice.presentation.displayedFrameId = notice.frameId
      notice.presentation.displayedReadiness = notice.readiness
      session.pictureDisplayed(notice.presentation, notice.frameId)
      active.await()
      requireNotNull(session.controlLease)
    }

    /** One host focus report shaped exactly like the wire payload. */
    fun focusReport(
      state: String, seq: Long, generation: Long, scope: String = owner,
    ): Map<String, Any?> = mapOf("scope" to scope, "seq" to seq, "generation" to generation, "state" to state)

    suspend fun approve(peer: Peer, packets: WindowPackets): MirrorRendered {
      peer.send(2, packets.approved.toByteArray())
      peer.send(1, byteArrayOf(9))
      assertEquals(9, sink.submitted.receive())
      val observer = requireNotNull(sink.onRendered)
      return MirrorRendered(requireNotNull(sink.token), attachment, MirrorGeometry.Size(640.0, 480.0),
        observer.ingressGeneration()) { true }
    }
  }

  private val windowPackets = listOf(
    WindowPackets(
      requestId = "10000000-0000-4000-8000-000000000001",
      launch = "70000000-0000-4000-8000-000000000007",
      waitingId = "20000000-0000-4000-8000-000000000002",
      generation = "30000000-0000-4000-8000-000000000003",
      scope = "40000000-0000-4000-8000-000000000004",
      fresh = "50000000-0000-4000-8000-000000000005",
      choiceId = "60000000-0000-4000-8000-000000000006",
    ),
    WindowPackets(
      requestId = "a0000000-0000-4000-8000-000000000001",
      launch = "f0000000-0000-4000-8000-000000000007",
      waitingId = "b0000000-0000-4000-8000-000000000002",
      generation = "c0000000-0000-4000-8000-000000000003",
      scope = "d0000000-0000-4000-8000-000000000004",
      fresh = "e0000000-0000-4000-8000-000000000005",
      choiceId = "a6000000-0000-4000-8000-000000000006",
    ),
  )

  private class WindowPackets(
    val requestId: String, val launch: String, val waitingId: String,
    val generation: String, val scope: String, val fresh: String, val choiceId: String,
  ) {
    val hello = """{"appVersion":"0.7.0","build":"1","protocol":1,"device":"Fixture","viewerModes":1,"singleWindow":1}"""
    val v2Hello =
      """{"appVersion":"0.7.0","build":"1","protocol":1,"device":"Fixture","viewerModes":1,"singleWindow":2,"mirrorControlConsent":1}"""
    val request = """{"mode":"windows","generation":"$requestId","singleWindow":1}"""
    val v2Request = """{"mode":"windows","generation":"$requestId","singleWindow":2}"""
    private val mac = """"macName":"Fixture Mac","protocol":1,"scopedWindow":true,"launchID":"$launch""""
    private val idle = """$mac,"active":{"none":{}},"windows":[]"""
    val offer = """
      {$idle,"viewerModes":{"generation":"$requestId","offered":["mirror","windows"],
        "singleWindow":{"version":1,"phase":"offered"}}}
    """
    val v2Offer = offer.replace("\"version\":1", "\"version\":2")
    val freshOffer = offer.replace(requestId, fresh)
    val waiting = """
      {$idle,"viewerModes":{"generation":"$waitingId","offered":["windows"],
        "singleWindow":{"version":1,"phase":"pending","request":"$requestId"}}}
    """
    val v2Waiting = """
      {$idle,"viewerModes":{"generation":"$waitingId","offered":["windows"],
        "singleWindow":{"version":2,"phase":"pending","request":"$requestId",
          "choices":[{"id":"$choiceId","app":"Fixture","title":"Approved sample"}]}}}
    """
    private val app = """"appName":"Fixture","bundleID":"example.fixture","width":640,"height":480"""
    val sibling = """{"id":72,"title":"Sibling sample",$app}"""
    val approved = """
      {$mac,"active":{"window":{"_0":71}},"windows":[{"id":71,"title":"Approved sample",$app}],
       "viewerModes":{"generation":"$generation","offered":["windows"],
        "singleWindow":{"version":1,"phase":"granted","request":"$requestId",
          "windowId":71,"pictureScope":"$scope"},"active":"windows"}}
    """
    val v2Approved = """
      {$mac,"active":{"window":{"_0":71}},"windows":[{"id":71,"title":"Approved sample",$app}],
       "viewerModes":{"generation":"$generation","offered":["windows"],
        "singleWindow":{"version":2,"phase":"granted","request":"$requestId",
          "windowId":71,"pictureScope":"$choiceId","control":true},"active":"windows"}}
    """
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

  /** Runs every Main task queued before the call, so an absent event is absent. */
  private suspend fun settle() {
    repeat(8) { yield() }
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

  private class TestDecoder : MirrorSink, MirrorReadinessSink, MirrorSyncLossSink,
    MirrorFrameDecoder by UnavailableFrameDecoder() {
    override var readinessGeneration = 0L
    override var uninterruptedSince = 0L
    override var onSyncLoss: ((Long) -> Unit)? = null
    override val attachmentLedger = MirrorAttachmentLedger()
    override var onRendered: MirrorRenderObserver? = null
    override var onKeyframeRequest: (() -> Unit)? = null
    override var onTerminalError: ((MirrorDecoderError) -> Unit)? = null
    val submitted = Channel<Int>(Channel.UNLIMITED)

    override fun shutdown(onReleased: ((Boolean) -> Unit)?) = true
    @Volatile var token: Any? = null
    override fun beginShare(share: Any) { token = share }
    override fun endShare(share: Any): Boolean {
      if (token !== share) return false
      token = null
      return true
    }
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

    fun read(kind: Int): JSONObject = JSONObject(raw(kind).second.toString(Charsets.UTF_8))

    /** Reads the automatic artwork ask that follows a published choices list. */
    fun readArtworkAsk(): JSONObject {
      val ask = read(202)
      assertEquals(setOf("action", "kind", "offer", "generation"), ask.keys().asSequence().toSet())
      assertEquals("artwork", ask.getString("action"))
      assertEquals("icon", ask.getString("kind"))
      return ask
    }

    /** Reads and drops packets until [kind], for probes that may race a ping. */
    fun readUntil(kind: Int): JSONObject {
      while (true) {
        val header = ByteArray(14)
        input.readFully(header)
        val payload = ByteArray(ByteBuffer.wrap(header).getInt(10))
        input.readFully(payload)
        if (header[0].toInt() and 255 == kind) return JSONObject(payload.toString(Charsets.UTF_8))
      }
    }

    fun raw(kind: Int): Pair<Double, ByteArray> {
      val header = ByteArray(14)
      input.readFully(header)
      assertEquals(kind, header[0].toInt() and 255)
      val payload = ByteArray(ByteBuffer.wrap(header).getInt(10))
      input.readFully(payload)
      return ByteBuffer.wrap(header).getDouble(1) to payload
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

    /**
     * Nothing more crosses this socket within the window: no second dial and
     * no leaked share or input write on the fresh link.
     */
    fun expectQuiet(timeoutMillis: Int = 300) {
      val previous = host.soTimeout
      host.soTimeout = timeoutMillis
      try {
        val header = ByteArray(14)
        input.readFully(header)
        error("expected a quiet socket but received kind ${header[0].toInt() and 255}")
      } catch (_: SocketTimeoutException) {
        // The fresh socket carried only what the test already read.
      } finally {
        host.soTimeout = previous
      }
    }

    override fun close() {
      client.close()
      host.close()
    }
  }
}
