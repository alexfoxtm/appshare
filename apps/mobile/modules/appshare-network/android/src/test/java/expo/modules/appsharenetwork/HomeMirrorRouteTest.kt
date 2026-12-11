package expo.modules.appsharenetwork

import expo.modules.appsharenetwork.HomeMirrorRoute.OpenError
import expo.modules.appsharenetwork.HomeMirrorRoute.OpenError.Reason
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.MacId
import sill.protocol.PairedMac
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutionException
import java.util.concurrent.TimeUnit.SECONDS
import java.util.concurrent.atomic.AtomicInteger
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSocket

class HomeMirrorRouteTest {
  private val fingerprint = ByteArray(32) { 3 }
  private val mac = PairedMac(MacId.make(fingerprint), "Mac", fingerprint, ByteArray(32) { 4 })
  private val store = PairedMacs(MapStore()).apply { save(mac) }
  private val deadline = SECONDS.toNanos(8)
  private val timer = ManualDeadline()
  @Volatile private var now = 0L

  @Test
  fun coldBrowseTransfersTheExactSessionUntilLinkDisposal() {
    val opens = AtomicInteger()
    val sessionCloses = AtomicInteger()
    val browser = FakeBrowse { number, deliver ->
      if (number == 1) deliver(emptyList())
      else deliver(listOf(
        lease(candidateMacId = "other") { error("different candidate was selected") },
        lease(saved = mac.copy(name = "replaced")) { error("different saved record was selected") },
        lease(current = false) { error("stale lease was selected") },
        lease { current ->
          opens.incrementAndGet()
          FakeAttempt({ session(current, sessionCloses) })
        },
      ))
    }
    val route = route { browser }
    val link = route.ticket(mac.macID, deadline) { true }.open()
    try {
      assertEquals(2, browser.snapshots.get())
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
    assertFailure(Reason.UNAVAILABLE) { unsupported.ticket(mac.macID, deadline) { true }.open() }
    val missing = FakeBrowse { _, deliver ->
      now = SECONDS.toNanos(5)
      deliver(emptyList())
    }
    assertFailure(Reason.UNAVAILABLE) { route { missing }.ticket(mac.macID, deadline) { true }.open() }
    assertEquals(1, missing.closes.get())

    now = 0
    val first = lease { error("first ambiguous route was selected") }
    val second = lease { error("second ambiguous route was selected") }
    val ambiguous = FakeBrowse { _, deliver -> deliver(listOf(first, second)) }
    assertFailure(Reason.AMBIGUOUS) { route { ambiguous }.ticket(mac.macID, deadline) { true }.open() }
    assertEquals(1, ambiguous.closes.get())
  }

  @Test
  fun cancellationBeforeAttemptAttachmentCannotStartTheDial() {
    val unused = route { error("cancelled ticket started discovery") }.ticket(mac.macID, deadline) { true }
    unused.close()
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
    val ticket = route { browser }.ticket(mac.macID, deadline) { true }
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
    val oldSession = AtomicInteger()
    val newSession = AtomicInteger()
    val oldDial = FakeAttempt({
      dialing.countDown()
      await(release)
      session({ true }, oldSession)
    })
    val oldBrowser = FakeBrowse { _, deliver -> deliver(listOf(lease { oldDial })) }
    val newBrowser = FakeBrowse { _, deliver ->
      deliver(listOf(lease { current -> FakeAttempt({ session(current, newSession) }) }))
    }
    val starts = AtomicInteger()
    val route = route { if (starts.getAndIncrement() == 0) oldBrowser else newBrowser }
    val original = route.ticket(mac.macID, deadline) { true }
    val opening = CompletableFuture.supplyAsync(original::open)
    try {
      await(dialing)
      original.close()
      assertEquals(1, oldDial.closes.get())
      assertEquals(1, oldBrowser.closes.get())
      route.ticket(mac.macID, deadline) { true }.open().use { replacement ->
        release.countDown()
        assertAsyncFailure(Reason.CANCELLED, opening)
        assertEquals(1, oldSession.get())
        assertEquals(0, newSession.get())
        assertEquals(0, newBrowser.closes.get())
        assertNotNull(replacement.socketIfCurrent())
      }
    } finally {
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
    val ticket = route { browser }.ticket(mac.macID, deadline) { true }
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
  fun reinsertedSavedRecordCannotTakeOverAPendingBrowse() {
    val lookup = CompletableFuture<(List<HomeMirrorRoute.Lease>) -> Unit>()
    val browser = FakeBrowse { _, deliver -> lookup.complete(deliver) }
    val ticket = route { browser }.ticket(mac.macID, deadline) { true }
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

  private fun route(supported: Boolean = true, start: () -> FakeBrowse) =
    HomeMirrorRoute(store, { supported }, start, timer, { now })

  private fun lease(
    candidateMacId: String = mac.macID,
    saved: PairedMac = mac,
    current: Boolean = true,
    attempt: (() -> Boolean) -> HomeMirrorRoute.Attempt,
  ) = HomeMirrorRoute.Lease(candidateMacId, saved, { current }, attempt)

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
    assertEquals(reason, assertThrows(OpenError::class.java) { open() }.reason)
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
