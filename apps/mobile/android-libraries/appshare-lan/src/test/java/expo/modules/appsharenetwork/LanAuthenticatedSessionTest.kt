package expo.modules.appsharenetwork

import expo.modules.appsharenetwork.LanSessionOpenError.Reason
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.DeviceIdentity
import sill.protocol.MacId
import sill.protocol.LanTlsConstants
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicInteger

class LanAuthenticatedSessionTest {
  private val phone = DeviceIdentity.generate()
  private val mac = DeviceIdentity.generate()
  private val pair = LanOwner(MacId.make(mac.fingerprint), "Fixture Mac", mac.fingerprint, ByteArray(32))
  private val loopback = InetAddress.getByAddress(byteArrayOf(127, 0, 0, 1))

  @Test fun transfersOnlyPinnedMutualTlsThenClosesOnSameIdPinChange() {
    LanTlsFixture(mac, phone, LanTlsConstants.SESSION_ALPN).use { door ->
      val remote = door.serve { it.applicationProtocol }
      var saved = pair
      val attempt = attempt(route(door.port), pair, { saved }, { true }, { phone })
      attempt.use {
        attempt.open().use { session ->
          val socket = session.socketIfCurrent()
          assertNotNull(socket)
          val differentPin = pair.fingerprint.copyOf().apply { this[31] = (this[31].toInt() xor 1).toByte() }
          saved = saved.copy(fingerprint = differentPin)
          assertNull(session.socketIfCurrent())
          assertEquals(true, socket?.isClosed)
          assertEquals(LanTlsConstants.SESSION_ALPN, remote.get(10, TimeUnit.SECONDS))
        }
      }
    }
  }

  @Test fun refusesWrongPinMissingAlpnStaleRouteAndCancelledAttempt() {
    val other = DeviceIdentity.generate()
    for ((server, protocol, reason) in listOf(
      Triple(other, LanTlsConstants.SESSION_ALPN, Reason.PIN),
      Triple(mac, null, Reason.ALPN),
      Triple(mac, LanTlsConstants.PAIRING_ALPN, Reason.TRANSPORT),
    )) {
      LanTlsFixture(server, phone, protocol).use { door ->
        door.serve { }
        attempt(route(door.port), pair, { pair }, { true }, { phone }).use { attempt ->
          assertEquals(reason, assertThrows(LanSessionOpenError::class.java) { attempt.open() }.reason)
        }
      }
    }

    // The observation expires during native preparation, before TCP.
    lateinit var attempt: LanSessionAttempt
    var bound: Socket? = null
    val route = route(1, bind = { socket -> bound = socket; attempt.close() })
    attempt = attempt(route, pair, { pair }, { true }, { phone })
    assertEquals(Reason.CANCELLED, assertThrows(LanSessionOpenError::class.java) { attempt.open() }.reason)
    assertEquals(true, bound?.isClosed)
    attempt.close()

    ServerSocket(0, 1, loopback).use { stalled ->
      attempt(route(stalled.localPort), pair, { pair }, { true }, { phone }).use { stalledAttempt ->
        val result = CompletableFuture.supplyAsync {
          assertThrows(LanSessionOpenError::class.java) { stalledAttempt.open() }.reason
        }
        stalled.accept().use {
          stalledAttempt.close()
          assertEquals(Reason.CANCELLED, result.get())
        }
      }
    }

    lateinit var expire: () -> Unit
    val timer = DeadlineScheduler { _, fire -> expire = fire; AutoCloseable {} }
    val timed = route(1, bind = { expire() })
    attempt(timed, pair, { pair }, { true }, { phone }, timer).use {
      assertEquals(Reason.TIMEOUT, assertThrows(LanSessionOpenError::class.java) { it.open() }.reason)
    }

    attempt(route(1, current = { false }), pair, { pair }, { true }, { phone }).use {
      assertEquals(Reason.NO_PATH, assertThrows(LanSessionOpenError::class.java) { it.open() }.reason)
    }
  }

  @Test fun deadlineClosesTheSocketWhileFinalSavedReadIsBlocked() {
    LanTlsFixture(mac, phone, LanTlsConstants.SESSION_ALPN).use { door ->
      // Locate the final read through the public open path so this exercises
      // the same interleaving even when the earlier validation stages change.
      var finalRead = 0
      door.serve { }
      attempt(route(door.port), pair, { finalRead++; pair }, { true }, { phone })
        .open().close()

      door.serve { }
      val reading = CountDownLatch(1)
      val allowReturn = CountDownLatch(1)
      val deadline = CompletableFuture<() -> Unit>()
      val timer = DeadlineScheduler { _, fire -> deadline.complete(fire); AutoCloseable {} }
      var raw: Socket? = null
      val bound = route(door.port, bind = { raw = it })
      var reads = 0
      val readSaved = {
        if (++reads == finalRead) {
          reading.countDown()
          allowReturn.await()
        }
        pair
      }
      attempt(bound, pair, readSaved, { true }, { phone }, timer).use { attempt ->
        val result = CompletableFuture.supplyAsync {
          assertThrows(LanSessionOpenError::class.java) { attempt.open().close() }.reason
        }
        try {
          assertTrue("open reached its final saved-record read", reading.await(10, TimeUnit.SECONDS))
          deadline.get().invoke()
          attempt.close()
          assertEquals("deadline closed the pending TCP socket during the store read", true, raw?.isClosed)
        } finally {
          allowReturn.countDown()
        }
        assertEquals(Reason.TIMEOUT, result.get(10, TimeUnit.SECONDS))
      }
    }
  }

  @Test fun aHeldExpiryAbortDoesNotDelayTheNextAttempt() = assertIndependentDeadlines(firstExplicit = false)

  @Test fun expiryDoesNotJoinAConcurrentExplicitAbortOnTheTimerThread() =
    assertIndependentDeadlines(firstExplicit = true)

  private fun assertIndependentDeadlines(firstExplicit: Boolean) {
    val timerThread = Executors.newSingleThreadExecutor()
    val openers = Executors.newCachedThreadPool()
    val releaseIdentity = CountDownLatch(1)
    val releaseFirstAbort = CountDownLatch(1)
    val firstAborting = CountDownLatch(1)
    val secondAborting = CountDownLatch(1)
    val inIdentity = CountDownLatch(2)
    val firstTimer = CompletableFuture<() -> Unit>()
    val secondTimer = CompletableFuture<() -> Unit>()
    val heldIdentity = {
      inIdentity.countDown()
      check(releaseIdentity.await(10, TimeUnit.SECONDS))
      phone
    }
    fun pending(timer: CompletableFuture<() -> Unit>, onAbort: () -> Unit) =
      LanSessionAttempt(route(1), pair, { true }, heldIdentity,
        schedule = DeadlineScheduler { _, callback -> timer.complete(callback); AutoCloseable {} },
        beforeRawAbort = onAbort)
    val first = pending(firstTimer) {
      firstAborting.countDown()
      check(releaseFirstAbort.await(10, TimeUnit.SECONDS))
    }
    val second = pending(secondTimer) { secondAborting.countDown() }
    fun open(attempt: LanSessionAttempt) = openers.submit<Reason> {
      assertThrows(LanSessionOpenError::class.java) { attempt.open() }.reason
    }

    val firstResult = open(first)
    val secondResult = open(second)
    try {
      assertTrue(inIdentity.await(10, TimeUnit.SECONDS))
      if (firstExplicit) openers.submit { first.close() }
      else timerThread.submit { firstTimer.get().invoke() }
      assertTrue(firstAborting.await(10, TimeUnit.SECONDS))
      timerThread.submit {
        if (firstExplicit) firstTimer.get().invoke()
        secondTimer.get().invoke()
      }
      assertTrue("second deadline progresses during the first raw abort",
        secondAborting.await(2, TimeUnit.SECONDS))
      releaseIdentity.countDown()
      assertEquals(Reason.TIMEOUT, secondResult.get(10, TimeUnit.SECONDS))
      assertFalse(firstResult.isDone)
      releaseFirstAbort.countDown()
      assertEquals(if (firstExplicit) Reason.CANCELLED else Reason.TIMEOUT,
        firstResult.get(10, TimeUnit.SECONDS))
    } finally {
      releaseIdentity.countDown()
      releaseFirstAbort.countDown()
      first.close()
      second.close()
      timerThread.shutdownNow()
      openers.shutdownNow()
    }
  }

  @Test fun storeReplacementAndOverlappingBorrowShareTheOwningRawAbort() {
    val store = FakeLanOwners(pair)
    val old = store.currentOwners().single()
    LanTlsFixture(mac, phone, LanTlsConstants.SESSION_ALPN).use { door ->
      door.serve { it.applicationProtocol }
      val rawAborting = CountDownLatch(1)
      val allowAbort = CountDownLatch(1)
      val abortCalls = AtomicInteger()
      LanSessionAttempt(route(door.port), pair, { old.isCurrent }, { phone },
        observeRevocation = old::observeRevocation, beforeRawAbort = {
          abortCalls.incrementAndGet()
          rawAborting.countDown()
          assertTrue(allowAbort.await(10, TimeUnit.SECONDS))
        }).use { live ->
        live.open().use { session ->
          val original = session.socketIfCurrent()
          assertNotNull(original)
          val reset = CompletableFuture.supplyAsync { store.publish(null) }
          try {
            assertTrue(rawAborting.await(10, TimeUnit.SECONDS))
            assertFalse(old.isCurrent)
            val closing = CountDownLatch(2)
            val mirrorClose = CompletableFuture.runAsync { closing.countDown(); session.close() }
            val staleBorrow = CompletableFuture.supplyAsync { closing.countDown(); session.socketIfCurrent() }
            assertTrue(closing.await(10, TimeUnit.SECONDS))
            assertThrows(TimeoutException::class.java) { mirrorClose.get(50, TimeUnit.MILLISECONDS) }
            assertThrows(TimeoutException::class.java) { staleBorrow.get(50, TimeUnit.MILLISECONDS) }
            allowAbort.countDown()
            reset.get(10, TimeUnit.SECONDS)
            mirrorClose.get(10, TimeUnit.SECONDS)
            assertNull(staleBorrow.get(10, TimeUnit.SECONDS))
            assertEquals(true, original?.isClosed)
            assertEquals(1, abortCalls.get())

            store.publish(pair.copy())
            val replacement = store.currentOwners().single()
            assertTrue(replacement !== old && replacement.isCurrent)
            session.close()
            assertTrue(replacement.isCurrent)
          } finally {
            allowAbort.countDown()
          }
        }
      }
    }

    val pending = store.currentOwners().single()
    var raw: Socket? = null
    val heldRead = CountDownLatch(1)
    val allowRead = CountDownLatch(1)
    LanSessionAttempt(route(1, bind = { raw = it }), pending, {
      if (raw != null) {
        heldRead.countDown()
        assertTrue(allowRead.await(10, TimeUnit.SECONDS))
      }
      pending.isCurrent
    }, { phone }, observeRevocation = pending::observeRevocation).use { attempt ->
      val opening = CompletableFuture.supplyAsync {
        assertThrows(LanSessionOpenError::class.java) { attempt.open() }.reason
      }
      try {
        assertTrue(heldRead.await(10, TimeUnit.SECONDS))
        store.publish(pair.copy(name = "Updated"))
        // The owning abort closes the raw socket on the abort worker, so join
        // it before reading the socket; the blocked saved-record read must not
        // be what lets the close happen.
        CompletableFuture.runAsync { attempt.close() }.get(10, TimeUnit.SECONDS)
        assertEquals(true, raw?.isClosed)
        assertFalse(pending.isCurrent)
      } finally {
        allowRead.countDown()
      }
      assertEquals(Reason.STALE, opening.get(10, TimeUnit.SECONDS))
    }
    val changed = store.currentOwners().single()
    store.publish(null)
    assertFalse(changed.isCurrent)
    assertTrue(store.currentOwners().isEmpty())
  }

  @Test fun openedSocketEnablesBoundedKeepalive() {
    LanTlsFixture(mac, phone, LanTlsConstants.SESSION_ALPN).use { door ->
      door.serve { }
      var raw: Socket? = null
      attempt(route(door.port, bind = { raw = it }), pair, { pair }, { true }, { phone }).use { attempt ->
        attempt.open().use { session ->
          assertNotNull(session.socketIfCurrent())
          assertEquals("a silent peer must not hold the reads forever", true, raw?.keepAlive)
        }
      }
    }
  }

  @Test fun keepaliveTimersBoundASilentPeer() {
    val options = LinkedHashMap<Int, Int>()
    LanKeepalive.tune { name, value -> options[name] = value }
    // Literal tcp(7) values: keepalive idle and interval in seconds, probe
    // count, and the user timeout in milliseconds (15 s).
    assertEquals(mapOf(4 to 5, 5 to 2, 6 to 3, 18 to 15_000), options)
    assertEquals("the liveness bound is the 15 s drop window", 15, LanKeepalive.BOUND_SECONDS)
  }

  private fun attempt(
    route: LanSessionRoute,
    saved: LanOwner,
    readSaved: () -> LanOwner?,
    isCurrent: () -> Boolean,
    identity: () -> DeviceIdentity?,
    schedule: DeadlineScheduler = DeadlineScheduler.default,
  ) = LanSessionAttempt(route, saved, {
    isCurrent() && readSaved() === saved && isCurrent()
  }, identity, schedule)

  private fun route(port: Int, bind: (Socket) -> Unit = {}, current: () -> Boolean = { true }): LanSessionRoute =
    object : LanSessionRoute {
      override val endpoint = InetSocketAddress(loopback, port)
      override fun bind(socket: Socket) = bind(socket)
      override fun isCurrent(source: InetAddress?) = current() && (source == null || source == loopback)
    }
}
