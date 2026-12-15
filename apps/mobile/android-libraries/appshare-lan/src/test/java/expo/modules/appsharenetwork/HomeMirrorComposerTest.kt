package expo.modules.appsharenetwork

import expo.modules.appsharemirror.MirrorHomeRouteSource
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSocket
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.DeviceIdentity
import sill.protocol.MacId

class HomeMirrorComposerTest {
  private fun expectReason(reason: MirrorHomeRouteSource.Reason, operation: () -> Unit) {
    val error = assertThrows(MirrorHomeRouteSource.OpenError::class.java) { operation() }
    assertEquals(reason, error.reason)
    assertNull(error.cause)
  }
  @Test
  fun installsTheRouteAndKeepsTheExactTicketDeadlineOwnerAndLink() = runBlocking {
    val fingerprint = ByteArray(32) { 3 }
    val mac = LanOwner(MacId.make(fingerprint), "Fixture", fingerprint, ByteArray(32) { 4 })
    val saved = FakeLanOwners(mac)
    val tls = SSLContext.getInstance("TLS").apply { init(emptyArray(), emptyArray(), null) }
    val socket = tls.socketFactory.createSocket() as SSLSocket
    var current = true
    var now = 100L
    var browses = 0
    var closes = 0
    val lease = HomeMirrorRoute.Lease(mac.macID, mac, { true }) { owner ->
      object : HomeMirrorRoute.Attempt {
        override fun open() = LanAuthenticatedSession(socket, owner, socket::close)
        override fun close() = socket.close()
      }
    }
    var leases = listOf(lease)
    val route = HomeMirrorRoute(saved, { true }, {
      browses += 1
      object : HomeMirrorRoute.Browse {
        override fun snapshot(deliver: (List<HomeMirrorRoute.Lease>) -> Unit) = deliver(leases)
        override fun close() { closes += 1 }
      }
    }, nowNanos = { now })

    var installed: MirrorHomeRouteSource? = null
    try {
      withTimeout(5_000) {
        composeHomeSource(this, 2_000, install = { installed = it }, decline = { error("declined a successful install") }) { route }.join()
      }
      val source = checkNotNull(installed)
      val deadline = now + 1_000_000_000
      expectReason(MirrorHomeRouteSource.Reason.UNAVAILABLE) {
        source.captureTicket("missing", deadline) { current }
      }
      val cancelled = source.captureTicket(mac.macID, deadline) { current }
      cancelled.cancel()
      expectReason(MirrorHomeRouteSource.Reason.CANCELLED) { cancelled.open() }
      val expired = source.captureTicket(mac.macID, deadline) { current }
      now = deadline
      expectReason(MirrorHomeRouteSource.Reason.TIMEOUT) { expired.open() }
      assertEquals(0, browses)

      val laterDeadline = now + 1_000_000_000
      leases = listOf(lease, lease)
      expectReason(MirrorHomeRouteSource.Reason.AMBIGUOUS) {
        source.captureTicket(mac.macID, laterDeadline) { current }.open()
      }
      leases = listOf(HomeMirrorRoute.Lease(mac.macID, mac, { true }) {
        object : HomeMirrorRoute.Attempt {
          override fun open(): LanAuthenticatedSession =
            throw LanSessionOpenError(LanSessionOpenError.Reason.IDENTITY_UNAVAILABLE)

          override fun close() {}
        }
      })
      expectReason(MirrorHomeRouteSource.Reason.AUTHENTICATION_UNAVAILABLE) {
        source.captureTicket(mac.macID, laterDeadline) { current }.open()
      }

      leases = listOf(lease)
      val link = source.captureTicket(mac.macID, laterDeadline) { current }.open()
      try {
        assertSame(socket, link.socketIfCurrent())
        assertEquals(3, browses)
        current = false
        assertNull(link.socketIfCurrent())
      } finally {
        link.close()
      }
      assertTrue(socket.isClosed)
      assertEquals(3, closes)
    } finally {
      socket.close()
    }
  }

  @Test
  fun installedSourceForwardsTheRoutesRetryPreflight() = runBlocking {
    val fingerprint = ByteArray(32) { 5 }
    val mac = LanOwner(MacId.make(fingerprint), "Fixture", fingerprint, ByteArray(32) { 6 })
    val saved = FakeLanOwners(mac)
    val fallback = object : HomePairedFallback {
      override fun begin(
        owner: LanOwner,
        pin: ByteArray,
        nodeID: String?,
        identity: DeviceIdentity,
        deadlineNanos: Long,
        isCurrent: () -> Boolean,
      ): HomePairedFallback.Attempt = error("retry preflight must not dial")
    }
    val route = HomeMirrorRoute(saved, { true }, { error("retry preflight must not browse") }, fallback = fallback)

    var installed: MirrorHomeRouteSource? = null
    withTimeout(5_000) {
      composeHomeSource(this, 2_000, install = { installed = it }, decline = { error("declined a successful install") }) {
        route
      }.join()
    }
    val source = checkNotNull(installed)
    // A transport loss retries only through this admission: the production
    // binding must forward the route's answer instead of the interface default.
    assertTrue(route.canRetry(mac.macID, null))
    assertTrue(source.canRetry(mac.macID, null))
    assertFalse(source.canRetry("another", null))
    assertFalse(source.canRetry(mac.macID, "revision"))
  }

  @Test
  fun declinesExactlyOnceOnMissingDependenciesAndStillReportsUnexpectedErrors() = runBlocking {
    withTimeout(5_000) {
      val failures = listOf(
        NoClassDefFoundError() to false,
        UnsatisfiedLinkError() to false,
        AssertionError() to true,
      )
      for ((failure, propagate) in failures) {
        val reported = mutableListOf<Throwable>()
        val scope = CoroutineScope(
          coroutineContext + SupervisorJob() + CoroutineExceptionHandler { _, error -> reported.add(error) },
        )
        try {
          var installs = 0
          var declines = 0
          val composition = composeHomeSource(scope, 2_000, install = { installs++ }, decline = { declines++ }) {
            throw failure
          }
          composition.join()
          assertEquals(0, installs)
          assertEquals(1, declines)
          assertEquals(if (propagate) listOf(failure) else emptyList(), reported)
          assertEquals(propagate, composition.isCancelled)
        } finally {
          scope.cancel()
        }
      }
    }
  }

  @Test
  fun declinesOnTimeoutBeforeUncooperativePreparationReturns() = runBlocking {
    withTimeout(5_000) {
      val entered = CompletableDeferred<Unit>()
      val release = CompletableDeferred<Unit>()
      val declined = CompletableDeferred<Unit>()
      val lateRoute = HomeMirrorRoute(FakeLanOwners(), { true }, { error("Must not browse") })
      var installs = 0
      val composition = composeHomeSource(this, 100, install = { installs += 1 }, decline = {
        declined.complete(Unit)
      }) {
        withContext(NonCancellable) {
          entered.complete(Unit)
          release.await()
          lateRoute
        }
      }
      try {
        entered.await()
        declined.await()
        assertFalse(composition.isCompleted)
        assertEquals(0, installs)
      } finally {
        release.complete(Unit)
      }
      composition.join()
      assertEquals(0, installs)
    }
  }
}
