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
import sill.protocol.PairedMac
import sill.protocol.Tls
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
  private val pair = PairedMac(MacId.make(mac.fingerprint), "Fixture Mac", mac.fingerprint, ByteArray(32))
  private val loopback = InetAddress.getByAddress(byteArrayOf(127, 0, 0, 1))

  @Test fun transfersOnlyPinnedMutualTlsThenClosesOnSameIdPinChange() {
    TlsFixture(mac, phone, Tls.SESSION_ALPN, bridgePreamble = false).use { door ->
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
          assertEquals(Tls.SESSION_ALPN, remote.get(10, TimeUnit.SECONDS))
        }
      }
    }
  }

  @Test fun refusesWrongPinMissingAlpnStaleRouteAndCancelledAttempt() {
    val other = DeviceIdentity.generate()
    for ((server, protocol, reason) in listOf(
      Triple(other, Tls.SESSION_ALPN, Reason.PIN),
      Triple(mac, null, Reason.ALPN),
      Triple(mac, Tls.PAIRING_ALPN, Reason.TRANSPORT),
    )) {
      TlsFixture(server, phone, protocol, bridgePreamble = false).use { door ->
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
    TlsFixture(mac, phone, Tls.SESSION_ALPN, bridgePreamble = false).use { door ->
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
    val prefs = MapStore()
    val store = PairedMacs(prefs)
    store.save(pair)
    val old = store.currentAuthorizations().single()
    TlsFixture(mac, phone, Tls.SESSION_ALPN, bridgePreamble = false).use { door ->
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
          val reset = CompletableFuture.supplyAsync { store.forgetAll() }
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
            assertTrue(reset.get(10, TimeUnit.SECONDS))
            mirrorClose.get(10, TimeUnit.SECONDS)
            assertNull(staleBorrow.get(10, TimeUnit.SECONDS))
            assertEquals(true, original?.isClosed)
            assertEquals(1, abortCalls.get())

            store.save(pair)
            val replacement = store.currentAuthorizations().single()
            assertTrue(replacement !== old && replacement.isCurrent)
            session.close()
            assertTrue(replacement.isCurrent)
          } finally {
            allowAbort.countDown()
          }
        }
      }
    }

    val pending = store.currentAuthorizations().single()
    var raw: Socket? = null
    val heldRead = CountDownLatch(1)
    val allowRead = CountDownLatch(1)
    LanSessionAttempt(route(1, bind = { raw = it }), pair, {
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
        store.save(pair.copy(name = "Updated"))
        assertEquals(true, raw?.isClosed)
        assertFalse(pending.isCurrent)
      } finally {
        allowRead.countDown()
      }
      assertEquals(Reason.STALE, opening.get(10, TimeUnit.SECONDS))
    }
    val changed = store.currentAuthorizations().single()
    prefs.values.remove(PairedMacs.KEY)
    store.refreshAuthorizations()
    assertFalse(changed.isCurrent)
    assertTrue(store.currentAuthorizations().isEmpty())
  }

  private fun attempt(
    route: LanSessionRoute,
    saved: PairedMac,
    readSaved: () -> PairedMac?,
    isCurrent: () -> Boolean,
    identity: () -> DeviceIdentity?,
    schedule: DeadlineScheduler = DeadlineScheduler.default,
  ) = LanSessionAttempt(route, saved, {
    isCurrent() && readSaved()?.let(saved::exactlyMatches) == true && isCurrent()
  }, identity, schedule)

  private fun route(port: Int, bind: (Socket) -> Unit = {}, current: () -> Boolean = { true }): LanSessionRoute =
    object : LanSessionRoute {
      override val endpoint = InetSocketAddress(loopback, port)
      override fun bind(socket: Socket) = bind(socket)
      override fun isCurrent(source: InetAddress?) = current() && (source == null || source == loopback)
    }
}
