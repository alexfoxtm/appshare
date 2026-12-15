package expo.modules.appsharenetwork

import expo.modules.appsharenetwork.HomeMirrorRoute.OpenError
import expo.modules.appsharenetwork.HomeMirrorRoute.OpenError.Reason
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.DeviceIdentity
import sill.protocol.MacId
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
  private val mac = LanOwner(MacId.make(fingerprint), "Mac", fingerprint, ByteArray(32) { 4 })
  private val store = FakeLanOwners(mac) { error("capture must not refresh") }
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
    var reads = 0
    var readOn: Thread? = null
    val owned = FakeLanOwners {
      reads += 1
      readOn = Thread.currentThread()
      mac
    }
    val prepared = checkNotNull(HomeMirrorRoute.prepare(34) {
      assertTrue(owned.currentOwners().isEmpty())
      HomeMirrorRoute(owned, { true }, { error("preparation or stale ticket started discovery") }, timer, { now })
    })
    assertTrue(readOn != null && readOn !== caller)
    val ticket = prepared.captureTicket(mac.macID, deadline) { true }
    assertEquals(1, reads)

    owned.publish(null)
    owned.publish(mac.copy())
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
  fun linkClearsItsPathRecordBeforeBlockingDisposalFinishes() {
    HomePathStatus.resetForProof()
    val disposing = CountDownLatch(1)
    val release = CountDownLatch(1)
    val socket = SSLContext.getInstance("TLS").apply { init(emptyArray(), emptyArray(), null) }
      .socketFactory.createSocket() as SSLSocket
    val blockingSession = LanAuthenticatedSession(socket, { true }) {
      disposing.countDown()
      await(release)
      socket.close()
    }
    val attempt = FakeAttempt(
      { blockingSession },
      observedPath = HomePathFacts.local("wifi", "10.0.0.5", "10.0.0.20"),
    )
    val selected = lease { attempt }
    val browser = FakeBrowse { _, deliver -> deliver(listOf(selected)) }
    val link = route { browser }.captureTicket(mac.macID, deadline) { true }.open()
    assertEquals("10.0.0.20", HomePathStatus.payload(currentGeneration = 0)?.get("peerAddress"))
    val closing = CompletableFuture.runAsync(link::close)
    try {
      await(disposing)
      assertNull(HomePathStatus.payload(currentGeneration = 0))
    } finally {
      release.countDown()
    }
    closing.get(5, SECONDS)
    assertNull(HomePathStatus.payload(currentGeneration = 0))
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
  fun retryPreflightUsesTheExactCurrentOwnerAndRevisionWithoutTheOverlay() {
    val fallback = FakeFallback(running = false)
    val route = route(fallback = fallback) { error("preflight must not browse") }
    // The overlay's engine is not a condition of the local route: a current
    // saved row may retry over LAN whether or not the overlay runs.
    assertTrue(route.canRetry(mac.macID, null))
    assertFalse(route.canRetry("another", null))
    assertFalse(route.canRetry(mac.macID, "revision"))
    assertFalse(route(supported = false) { error("unsupported preflight browsed") }.canRetry(mac.macID, null))
    store.publish(null)
    assertFalse(route.canRetry(mac.macID, null))
  }

  @Test
  fun stoppedOverlayRetriesOverLanFirst() {
    val fallback = FakeFallback(running = false)
    val attempts = AtomicInteger()
    val sessions = AtomicInteger()
    val selected = lease { current ->
      attempts.incrementAndGet()
      FakeAttempt({ session(current, sessions) })
    }
    val browser = FakeBrowse { _, deliver -> deliver(listOf(selected)) }
    val route = route(fallback = fallback) { browser }
    assertTrue(route.canRetry(mac.macID, null))
    route.captureTicket(mac.macID, deadline) { true }.open().use { link ->
      assertNotNull(link.socketIfCurrent())
    }
    assertEquals(1, attempts.get())
    assertEquals(1, sessions.get())
    // The stopped overlay is never dialed while the LAN lease works.
    assertEquals(0, fallback.begins)
    assertEquals(1, browser.closes.get())
  }

  @Test
  fun stoppedOverlayWithoutLanEndsAtTheFallbacksUnavailable() {
    val fallback = FakeFallback(running = false)
    val browser = FakeBrowse(terminal = true) { _, deliver -> deliver(emptyList()) }
    val route = route(fallback = fallback) { browser }
    // The preflight reads memory only: it admits the bounded retry, and the
    // attempt itself is where a stopped overlay and absent LAN end it.
    assertTrue(route.canRetry(mac.macID, null))
    assertFailure(Reason.UNAVAILABLE) { route.captureTicket(mac.macID, deadline) { true }.open() }
    assertEquals(1, fallback.begins)
    assertEquals(1, fallback.opens)
    assertEquals(1, browser.closes.get())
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
    val ticket = route.captureTicket(mac.macID, deadline) { true }

    val original = store.currentOwners().single()
    store.publish(null)
    store.publish(mac.copy())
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
      val original = store.currentOwners().single()
      store.publish(null)
      store.publish(mac.copy())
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

  @Test
  fun awayFallbackOpensOnlyAfterTheBrowserSawNothing() {
    for (exhausted in listOf(false, true)) {
      now = 0
      val tls = SSLContext.getInstance("TLS").apply { init(emptyArray(), emptyArray(), null) }
      val socket = tls.socketFactory.createSocket() as SSLSocket
      var pairedCloses = 0
      val paired = object : HomePairedFallback.PairedSession {
        override fun socketIfCurrent() = socket
        override fun close() {
          pairedCloses += 1
          socket.close()
        }
      }
      val fallback = object : HomePairedFallback {
        override fun begin(
          owner: LanOwner,
          pin: ByteArray,
          nodeID: String?,
          identity: DeviceIdentity,
          deadlineNanos: Long,
          isCurrent: () -> Boolean,
        ): HomePairedFallback.Attempt = object : HomePairedFallback.Attempt {
          override fun open() = paired
          override fun close() {}
        }
      }
      val browser = FakeBrowse(terminal = exhausted) { _, deliver ->
        if (!exhausted) now = SECONDS.toNanos(3)
        deliver(emptyList())
      }
      val link = route(fallback = fallback) { browser }.captureTicket(mac.macID, deadline) { true }.open()
      try {
        assertEquals(1, browser.snapshots.get())
        assertEquals(1, browser.closes.get())
        assertSame(socket, link.socketIfCurrent())
      } finally {
        link.close()
      }
      assertEquals(1, pairedCloses)
      assertEquals(1, browser.closes.get())
    }
  }

  @Test
  fun fallbackIsInertAfterAFailedLocalAttempt() {
    var begins = 0
    val fallback = object : HomePairedFallback {
      override fun begin(
        owner: LanOwner,
        pin: ByteArray,
        nodeID: String?,
        identity: DeviceIdentity,
        deadlineNanos: Long,
        isCurrent: () -> Boolean,
      ): HomePairedFallback.Attempt {
        begins += 1
        error("fallback started after a failed local attempt")
      }
    }
    val failing = lease { FakeAttempt({ throw LanSessionOpenError(LanSessionOpenError.Reason.PIN) }) }
    val browser = FakeBrowse { _, deliver -> deliver(listOf(failing)) }
    assertFailure(Reason.AUTHENTICATION_UNAVAILABLE) {
      route(fallback = fallback) { browser }.captureTicket(mac.macID, deadline) { true }.open()
    }
    assertEquals(0, begins)
  }

  private fun route(supported: Boolean = true, fallback: HomePairedFallback? = null, start: () -> FakeBrowse) =
    HomeMirrorRoute(store, { supported }, start, timer, { now }, fallback) { DeviceIdentity.generate() }

  /** Delivers one script per browse snapshot; the last script repeats. */
  private fun scriptedBrowse(vararg scripts: List<HomeMirrorRoute.Lease>): FakeBrowse =
    FakeBrowse { number, deliver -> deliver(scripts.getOrElse(number - 1) { scripts.last() }) }

  private fun lease(
    candidateMacId: String = mac.macID,
    saved: LanOwner = store.currentOwners().single(),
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
    private val terminal: Boolean = false,
    private val read: (Int, (List<HomeMirrorRoute.Lease>) -> Unit) -> Unit,
  ) : HomeMirrorRoute.Browse {
    val snapshots = AtomicInteger()
    val closes = AtomicInteger()
    override fun snapshot(deliver: (List<HomeMirrorRoute.Lease>) -> Unit) =
      read(snapshots.incrementAndGet(), deliver)
    override fun exhausted() = terminal
    override fun close() { closes.incrementAndGet() }
  }

  private class FakeAttempt(
    private val dial: () -> LanAuthenticatedSession,
    private val abort: () -> Unit = {},
    private val observedPath: HomePathFacts = HomePathFacts.OVERLAY,
  ) : HomeMirrorRoute.Attempt {
    val closes = AtomicInteger()
    override fun open() = dial()
    override fun close() {
      closes.incrementAndGet()
      abort()
    }
    override val path get() = observedPath
  }

  /** A fallback whose availability the row can change between retries. */
  private class FakeFallback(
    override var running: Boolean = true,
    override var generation: Long = 0,
    private val dial: () -> HomePairedFallback.PairedSession? = { null },
  ) : HomePairedFallback {
    var begins = 0
    var opens = 0
    var closes = 0
    val attempts = mutableListOf<HomePairedFallback.Attempt>()

    override fun begin(
      owner: LanOwner,
      pin: ByteArray,
      nodeID: String?,
      identity: DeviceIdentity,
      deadlineNanos: Long,
      isCurrent: () -> Boolean,
    ): HomePairedFallback.Attempt {
      begins += 1
      return object : HomePairedFallback.Attempt {
        override fun open() = dial().also { opens += 1 }
        override fun close() {
          closes += 1
        }
      }.also { attempts += it }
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
