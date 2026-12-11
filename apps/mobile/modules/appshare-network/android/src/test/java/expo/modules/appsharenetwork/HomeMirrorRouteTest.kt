package expo.modules.appsharenetwork

import expo.modules.appsharenetwork.HomeMirrorRoute.OpenError
import expo.modules.appsharenetwork.HomeMirrorRoute.OpenError.Reason
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.Json
import sill.protocol.MacId
import sill.protocol.PairedMac
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutionException
import java.util.concurrent.TimeUnit.MILLISECONDS
import java.util.concurrent.TimeUnit.SECONDS
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicInteger
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSocket

class HomeMirrorRouteTest {
  private val fingerprint = ByteArray(32) { 3 }
  private val mac = PairedMac(MacId.make(fingerprint), "Mac", fingerprint, ByteArray(32) { 4 })
  private val prefs = MapStore()
  private val store = PairedMacs(prefs).apply { save(mac) }
  private val deadline = SECONDS.toNanos(8)
  private val timer = ManualDeadline()
  @Volatile private var now = 0L

  @Test
  fun preparationBelowApi34DoesNotResolveTheRuntime() = runBlocking {
    assertNull(HomeMirrorRoute.prepare(33) { error("unsupported preparation resolved the runtime") })
  }

  @Test
  fun preparationLoadsTheOwnedStoreOnIoBeforeMemoryOnlyCapture() = runBlocking {
    val caller = Thread.currentThread()
    val disk = MapStore(mapOf(PairedMacs.KEY to Json.write(listOf(mac.toJson()))))
    var reads = 0
    var readOn: Thread? = null
    val owned = PairedMacs(object : KeyValueStore by disk {
      override fun getString(key: String): String? {
        reads += 1
        readOn = Thread.currentThread()
        return disk.getString(key)
      }
    })
    val prepared = checkNotNull(HomeMirrorRoute.prepare(34) {
      assertTrue(owned.currentAuthorizations().isEmpty())
      HomeMirrorRoute(owned, { true }, { error("preparation or stale ticket started discovery") }, timer, { now })
    })
    assertTrue(readOn != null && readOn !== caller)
    val ticket = prepared.captureTicket(mac.macID, deadline) { true }
    assertEquals(1, reads)

    assertTrue(owned.forgetAll())
    owned.save(mac)
    assertFailure(Reason.UNAVAILABLE, ticket::open)
    prepared.captureTicket(mac.macID, deadline) { true }.close()
  }

  @Test
  fun coldBrowseTransfersTheExactSessionUntilLinkDisposal() {
    val opens = AtomicInteger()
    val sessionCloses = AtomicInteger()
    val identity = Any()
    val browser = FakeBrowse { number, deliver ->
      if (number == 1) deliver(emptyList())
      else deliver(listOf(
        lease(candidateMacId = "other") { error("different candidate was selected") },
        lease(saved = mac.copy(name = "replaced")) { error("different saved record was selected") },
        lease(current = false) { error("stale lease was selected") },
        lease(identity = identity) { current ->
          opens.incrementAndGet()
          FakeAttempt({ session(current, sessionCloses) })
        },
      ))
    }
    val route = route { browser }
    val link = route.captureTicket(mac.macID, deadline) { true }.open()
    try {
      assertEquals(3, browser.snapshots.get())
      assertEquals(1, opens.get())
      assertEquals(8_000L, timer.delayMillis)
      assertEquals(1, timer.cancellations.get())
      now = deadline + 1
      timer.fire()
      assertNotNull(link.socketIfCurrent())
      assertEquals(0, browser.closes.get())
    } finally {
      link.close()
      link.close()
    }
    assertEquals(1, sessionCloses.get())
    assertEquals(1, browser.closes.get())
    assertNull(link.socketIfCurrent())
  }

  @Test
  fun unsupportedMissingAndAmbiguousRoutesCannotStartAnAttempt() {
    val unsupported = route(supported = false) { error("browser started below API 34") }
    assertFailure(Reason.UNAVAILABLE) { unsupported.captureTicket(mac.macID, deadline) { true }.open() }
    val missing = FakeBrowse { _, deliver ->
      now = SECONDS.toNanos(5)
      deliver(emptyList())
    }
    assertFailure(Reason.UNAVAILABLE) { route { missing }.captureTicket(mac.macID, deadline) { true }.open() }
    assertEquals(1, missing.closes.get())

    now = 0
    val first = lease { error("first ambiguous route was selected") }
    val second = lease { error("second ambiguous route was selected") }
    val ambiguous = FakeBrowse { _, deliver -> deliver(listOf(first, second)) }
    assertFailure(Reason.AMBIGUOUS) { route { ambiguous }.captureTicket(mac.macID, deadline) { true }.open() }
    assertEquals(1, ambiguous.closes.get())
  }

  @Test
  fun cancellationBeforeAttemptAttachmentCannotStartTheDial() {
    val unused = route { error("cancelled ticket started discovery") }.captureTicket(mac.macID, deadline) { true }
    unused.cancel()
    assertFailure(Reason.CANCELLED, unused::open)

    val creating = CountDownLatch(1)
    val release = CountDownLatch(1)
    val dial = FakeAttempt({ error("cancelled attempt opened") })
    val browser = FakeBrowse { _, deliver ->
      deliver(listOf(lease {
        creating.countDown()
        await(release)
        dial
      }))
    }
    val ticket = route { browser }.captureTicket(mac.macID, deadline) { true }
    val opening = CompletableFuture.supplyAsync(ticket::open)
    try {
      await(creating)
      ticket.close()
      assertEquals(1, browser.closes.get())
    } finally {
      release.countDown()
    }
    assertAsyncFailure(Reason.CANCELLED, opening)
    assertEquals(1, dial.closes.get())
  }

  @Test
  fun cancellingABlockedDialRejectsLateSuccessWithoutDisposingItsReplacement() {
    val dialing = CountDownLatch(1)
    val release = CountDownLatch(1)
    val aborting = CountDownLatch(1)
    val releaseAbort = CountDownLatch(1)
    val oldSession = AtomicInteger()
    val newSession = AtomicInteger()
    val oldDial = FakeAttempt({
      dialing.countDown()
      await(release)
      session({ true }, oldSession)
    }, {
      aborting.countDown()
      await(releaseAbort)
    })
    val oldBrowser = FakeBrowse { _, deliver -> deliver(listOf(lease { oldDial })) }
    val newLease = lease { current -> FakeAttempt({ session(current, newSession) }) }
    val newBrowser = FakeBrowse { _, deliver -> deliver(listOf(newLease)) }
    val starts = AtomicInteger()
    val route = route { if (starts.getAndIncrement() == 0) oldBrowser else newBrowser }
    val original = route.captureTicket(mac.macID, deadline) { true }
    val opening = CompletableFuture.supplyAsync(original::open)
    try {
      await(dialing)
      original.cancel()
      await(aborting)
      val closing = CompletableFuture.runAsync(original::close)
      assertThrows(TimeoutException::class.java) { closing.get(100, MILLISECONDS) }
      assertEquals(0, oldBrowser.closes.get())
      releaseAbort.countDown()
      closing.get(5, SECONDS)
      assertFalse(opening.isDone)
      assertEquals(1, oldDial.closes.get())
      assertEquals(1, oldBrowser.closes.get())
      route.captureTicket(mac.macID, deadline) { true }.open().use { replacement ->
        release.countDown()
        assertAsyncFailure(Reason.CANCELLED, opening)
        assertEquals(1, oldSession.get())
        assertEquals(0, newSession.get())
        assertEquals(0, newBrowser.closes.get())
        assertNotNull(replacement.socketIfCurrent())
      }
    } finally {
      releaseAbort.countDown()
      release.countDown()
    }
    assertEquals(1, newSession.get())
    assertEquals(1, newBrowser.closes.get())
  }

  @Test
  fun originalDeadlineAbortsABlockedOpening() {
    val dialing = CountDownLatch(1)
    val aborted = CountDownLatch(1)
    val release = CountDownLatch(1)
    val sessionCloses = AtomicInteger()
    val dial = FakeAttempt({
      dialing.countDown()
      await(release)
      session({ true }, sessionCloses)
    }, { aborted.countDown() })
    val browser = FakeBrowse { _, deliver ->
      now = SECONDS.toNanos(3)
      deliver(listOf(lease { current ->
        assertTrue(current())
        dial
      }))
    }
    val ticket = route { browser }.captureTicket(mac.macID, deadline) { true }
    val opening = CompletableFuture.supplyAsync(ticket::open)
    try {
      await(dialing)
      assertEquals(8_000L, timer.delayMillis)
      now = deadline
      timer.fire()
      await(aborted)
      assertFalse(opening.isDone)
    } finally {
      release.countDown()
    }
    assertAsyncFailure(Reason.TIMEOUT, opening)
    assertEquals(1, dial.closes.get())
    assertEquals(1, sessionCloses.get())
    assertEquals(1, browser.closes.get())
  }

  @Test
  fun captureIsMemoryOnlyAndAQueuedTicketCannotTargetAnIdenticalRePair() {
    val route = route { error("queued stale ticket started discovery") }
    prefs.unreadable = true
    val ticket = route.captureTicket(mac.macID, deadline) { true }
    prefs.unreadable = false

    val original = store.currentAuthorizations().single()
    assertTrue(store.forgetAll())
    store.save(mac)
    assertFalse(original.isCurrent)
    assertFailure(Reason.UNAVAILABLE, ticket::open)
  }

  @Test
  fun reinsertedSavedRecordCannotTakeOverAPendingBrowse() {
    val lookup = CompletableFuture<(List<HomeMirrorRoute.Lease>) -> Unit>()
    val browser = FakeBrowse { _, deliver -> lookup.complete(deliver) }
    val ticket = route { browser }.captureTicket(mac.macID, deadline) { true }
    val opening = CompletableFuture.supplyAsync(ticket::open)
    try {
      val callback = lookup.get(5, SECONDS)
      val original = store.currentAuthorizations().single()
      assertTrue(store.forgetAll())
      store.save(mac)
      assertFalse(original.isCurrent)
      callback(listOf(lease { error("replacement record took over the old ticket") }))
      assertAsyncFailure(Reason.UNAVAILABLE, opening)
      assertEquals(1, browser.closes.get())
    } finally {
      ticket.close()
    }
  }

  @Test
  fun transferRefusesANewlyVisibleCompetitorOrReplacementOfTheSelectedLease() {
    for (originalStillVisible in listOf(true, false)) {
      val sessionCloses = AtomicInteger()
      val selected = lease { current -> FakeAttempt({ session(current, sessionCloses) }) }
      val other = lease { error("attempted a fallback dial") }
      val browser = FakeBrowse { number, deliver ->
        deliver(when {
          number == 1 -> listOf(selected)
          originalStillVisible -> listOf(selected, other)
          else -> listOf(other)
        })
      }
      val reason = if (originalStillVisible) Reason.AMBIGUOUS else Reason.UNAVAILABLE
      assertFailure(reason) { route { browser }.captureTicket(mac.macID, deadline) { true }.open() }
      assertEquals(2, browser.snapshots.get())
      assertEquals(1, sessionCloses.get())
      assertEquals(1, browser.closes.get())
    }
  }

  @Test
  fun providerFailuresKeepSafeTypedReasonsAndRespectTheOriginalDeadline() {
    val reasons = listOf(
      LanSessionOpenError.Reason.TIMEOUT to Reason.TIMEOUT,
      LanSessionOpenError.Reason.NO_PATH to Reason.UNAVAILABLE,
      LanSessionOpenError.Reason.IDENTITY_UNAVAILABLE to Reason.AUTHENTICATION_UNAVAILABLE,
      LanSessionOpenError.Reason.PIN to Reason.AUTHENTICATION_UNAVAILABLE,
      LanSessionOpenError.Reason.ALPN to Reason.AUTHENTICATION_UNAVAILABLE,
      LanSessionOpenError.Reason.CANCELLED to Reason.UNAVAILABLE,
      LanSessionOpenError.Reason.STALE to Reason.TIMEOUT,
      LanSessionOpenError.Reason.TRANSPORT to Reason.UNAVAILABLE,
    )
    for ((providerReason, reason) in reasons) {
      now = 0
      val selected = lease {
        if (providerReason == LanSessionOpenError.Reason.NO_PATH) throw LanSessionOpenError(providerReason)
        FakeAttempt({
          if (providerReason == LanSessionOpenError.Reason.STALE) now = deadline
          if (providerReason == LanSessionOpenError.Reason.TRANSPORT) error("provider-private detail")
          throw LanSessionOpenError(providerReason)
        })
      }
      val browser = FakeBrowse { _, deliver -> deliver(listOf(selected)) }
      assertFailure(reason) { route { browser }.captureTicket(mac.macID, deadline) { true }.open() }
      assertEquals(1, browser.closes.get())
    }
  }

  private fun route(supported: Boolean = true, start: () -> FakeBrowse) =
    HomeMirrorRoute(store, { supported }, start, timer, { now })

  private fun lease(
    candidateMacId: String = mac.macID,
    saved: PairedMac = mac,
    current: Boolean = true,
    identity: Any = Any(),
    attempt: (() -> Boolean) -> HomeMirrorRoute.Attempt,
  ) = HomeMirrorRoute.Lease(candidateMacId, saved, { current }, identity, attempt)

  private fun session(current: () -> Boolean, closes: AtomicInteger): LanAuthenticatedSession {
    val context = SSLContext.getInstance("TLS").apply { init(emptyArray(), emptyArray(), null) }
    val socket = context.socketFactory.createSocket() as SSLSocket
    return LanAuthenticatedSession(socket, current) {
      if (!socket.isClosed) {
        socket.close()
        closes.incrementAndGet()
      }
    }
  }

  private fun assertFailure(reason: Reason, open: () -> HomeMirrorRoute.Link) {
    val failure = assertThrows(OpenError::class.java) { open() }
    assertEquals(reason, failure.reason)
    assertEquals(reason.name, failure.message)
    assertNull(failure.cause)
  }

  private fun assertAsyncFailure(reason: Reason, open: CompletableFuture<HomeMirrorRoute.Link>) {
    val failure = assertThrows(ExecutionException::class.java) { open.get(5, SECONDS) }
    assertEquals(reason, (failure.cause as OpenError).reason)
  }

  private fun await(latch: CountDownLatch) = check(latch.await(5, SECONDS))

  private class FakeBrowse(
    private val read: (Int, (List<HomeMirrorRoute.Lease>) -> Unit) -> Unit,
  ) : HomeMirrorRoute.Browse {
    val snapshots = AtomicInteger()
    val closes = AtomicInteger()
    override fun snapshot(deliver: (List<HomeMirrorRoute.Lease>) -> Unit) =
      read(snapshots.incrementAndGet(), deliver)
    override fun close() { closes.incrementAndGet() }
  }

  private class FakeAttempt(
    private val dial: () -> LanAuthenticatedSession,
    private val abort: () -> Unit = {},
  ) : HomeMirrorRoute.Attempt {
    val closes = AtomicInteger()
    override fun open() = dial()
    override fun close() {
      closes.incrementAndGet()
      abort()
    }
  }

  private class ManualDeadline : DeadlineScheduler {
    private lateinit var task: () -> Unit
    var delayMillis = 0L
      private set
    val cancellations = AtomicInteger()
    override fun schedule(delayMs: Long, task: () -> Unit): AutoCloseable {
      delayMillis = delayMs
      this.task = task
      return AutoCloseable { cancellations.incrementAndGet() }
    }
    fun fire() = task()
  }
}
