package expo.modules.appsharemirror

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import java.io.IOException
import kotlin.time.Duration.Companion.seconds
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The fast-return rules of one retry window on virtual time: a stable link's
 * first drop is immediate, a path change is held to the floor, a return to
 * the app is immediate, and the Mac's own answer or a metered path is never
 * hurried past its existing rule.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class MirrorFastReturnTest {
  private class FakeLink(
    val owner: Int,
    val onClose: suspend (MirrorGoodbye) -> Unit,
  ) : MirrorLink {
    override suspend fun send(kind: MirrorWireKind, payload: ByteArray?, authorize: suspend () -> Boolean) {}
    override suspend fun close() {}
    suspend fun goodbye(
      mayReconnect: Boolean = true,
      transportLost: Boolean = false,
      hostReason: String? = null,
    ) = onClose(MirrorGoodbye(null, mayReconnect, transportLost = transportLost, hostReason = hostReason))
  }

  private class FakeTransport : MirrorTransport {
    val links = mutableListOf<FakeLink>()
    var openCount = 0
    var failNext = 0

    override suspend fun open(
      macId: String, owner: Int,
      onMessage: suspend (MirrorInbound) -> Unit,
      onClose: suspend (MirrorGoodbye) -> Unit,
    ): MirrorLink {
      openCount += 1
      if (failNext > 0) {
        failNext -= 1
        throw IOException("fixture open failure")
      }
      return FakeLink(owner, onClose).also { links += it }
    }
  }

  private fun kotlinx.coroutines.test.TestScope.fastSession(): Triple<MirrorSession, FakeTransport, MutableList<MirrorSession.Connection>> {
    val transport = FakeTransport()
    val session = MirrorSession(UnavailableFrameDecoder(), { testScheduler.currentTime * 1_000_000 })
    session.transport = transport
    session.reconnect = MirrorReconnectPolicy(delay = { attempt -> attempt.seconds })
    val events = mutableListOf<MirrorSession.Connection>()
    session.onConnection = { events += it }
    return Triple(session, transport, events)
  }

  private suspend fun Triple<MirrorSession, FakeTransport, MutableList<MirrorSession.Connection>>.connect() {
    first.connect("A", "A")
    assertEquals(1, second.openCount)
  }

  @Test
  fun aStableLinkRetriesAtOnce() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val made = fastSession()
      val (session, transport, _) = made
      made.connect()
      // The whole stable window passes without a drop.
      advanceTimeBy(30_000)
      runCurrent()
      transport.links.single().goodbye()
      runCurrent()
      // No backoff: the next dial is due now, not after 1 s.
      assertEquals(2, transport.openCount)
      assertEquals(MirrorSession.Connection.Connected("A", "A", "nearby"), session.connection)
      session.disconnect()
      advanceUntilIdle()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun anUnstableLinkKeepsTheBackoff() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val made = fastSession()
      val (session, transport, _) = made
      made.connect()
      // Five seconds up is not a stable link.
      advanceTimeBy(5_000)
      runCurrent()
      transport.links.single().goodbye()
      runCurrent()
      assertEquals(MirrorSession.Connection.Reconnecting("A", 1), session.connection)
      assertEquals(1, transport.openCount)
      advanceTimeBy(1_000)
      runCurrent()
      assertEquals(2, transport.openCount)
      session.disconnect()
      advanceUntilIdle()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun aPathChangeFiresOneFastRetryPerFloor() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val made = fastSession()
      val (session, transport, _) = made
      made.connect()
      advanceTimeBy(5_000)
      runCurrent()
      transport.links.single().goodbye()
      runCurrent()
      assertEquals(MirrorSession.Connection.Reconnecting("A", 1), session.connection)
      // A path change 100 ms into the 1 s wait dials at once.
      advanceTimeBy(100)
      runCurrent()
      session.onNetworkPathChanged()
      runCurrent()
      assertEquals(2, transport.openCount)
      // The replacement drops inside its own stable window: attempt 2 waits 2 s.
      transport.links[1].goodbye()
      runCurrent()
      assertEquals(MirrorSession.Connection.Reconnecting("A", 2), session.connection)
      // A second change 100 ms later is inside the floor: still no dial.
      advanceTimeBy(100)
      runCurrent()
      session.onNetworkPathChanged()
      runCurrent()
      assertEquals(2, transport.openCount)
      // Past the floor the next change dials at once.
      advanceTimeBy(1_900)
      runCurrent()
      session.onNetworkPathChanged()
      runCurrent()
      assertEquals(3, transport.openCount)
      session.disconnect()
      advanceUntilIdle()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun returningToTheAppRetriesAtOnce() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val made = fastSession()
      val (session, transport, _) = made
      made.connect()
      transport.links.single().goodbye()
      runCurrent()
      assertEquals(MirrorSession.Connection.Reconnecting("A", 1), session.connection)
      advanceTimeBy(200)
      runCurrent()
      session.onAppReturnedToForeground()
      runCurrent()
      assertEquals(2, transport.openCount)
      session.disconnect()
      advanceUntilIdle()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun theMacsOwnAnswerIsNeverHurried() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val made = fastSession()
      val (session, transport, _) = made
      made.connect()
      // Even a stable link does not hurry the Mac's own answer.
      advanceTimeBy(30_000)
      runCurrent()
      transport.links.single().goodbye(hostReason = "busy")
      runCurrent()
      assertEquals(MirrorSession.Connection.Reconnecting("A", 1), session.connection)
      assertEquals(1, transport.openCount)
      session.onNetworkPathChanged()
      session.onAppReturnedToForeground()
      runCurrent()
      assertEquals(1, transport.openCount)
      // The plain backoff still runs and the Mac's reason survives the close.
      advanceTimeBy(1_000)
      runCurrent()
      assertEquals(2, transport.openCount)
      session.disconnect()
      advanceUntilIdle()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun aMeteredPathStillDeniesTheRetry() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val made = fastSession()
      val (session, transport, events) = made
      made.connect()
      session.canReconnect = { _, _ -> true }
      session.reconnect.overlayCost = { MirrorOverlayCost.METERED }
      transport.links.single().goodbye(transportLost = true)
      runCurrent()
      assertEquals(
        MirrorSession.Connection.Closed("A", "refused", METERED_RETRY_MESSAGE, false),
        session.connection,
      )
      advanceTimeBy(120_000)
      runCurrent()
      assertEquals(1, transport.openCount)
      assertTrue(events.none { it is MirrorSession.Connection.Reconnecting })
      session.disconnect()
      advanceUntilIdle()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun aStormCannotDialBeyondTheAttemptCap() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val made = fastSession()
      val (session, transport, _) = made
      made.connect()
      transport.failNext = 100
      transport.links.single().goodbye()
      runCurrent()
      // A change every 2 s (the floor) pulls each armed wait forward.
      repeat(10) {
        advanceTimeBy(2_000)
        runCurrent()
        session.onNetworkPathChanged()
        session.onAppReturnedToForeground()
        runCurrent()
      }
      // Initial dial plus the five bounded retries: never more.
      assertEquals(6, transport.openCount)
      advanceTimeBy(120_000)
      runCurrent()
      assertEquals(6, transport.openCount)
      session.disconnect()
      advanceUntilIdle()
    } finally {
      Dispatchers.resetMain()
    }
  }
}
