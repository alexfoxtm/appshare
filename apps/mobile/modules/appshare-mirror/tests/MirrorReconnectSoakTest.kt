package expo.modules.appsharemirror

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import java.io.IOException
import kotlin.random.Random
import kotlin.time.Duration.Companion.milliseconds
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Galaxy reconnect soak: 50 Wi-Fi/Tailscale-like path loss/restore cycles
 * through the real [MirrorSession] reconnect owner, on virtual time.
 *
 * Odd cycles drop the link with a host-authorized goodbye
 * (`mayReconnect`, a Tailscale restart/sleep shape); even cycles drop it with
 * a transport loss (a Wi-Fi loss shape, retried only while the route
 * preflight still admits it). Every cycle ends with a stable window so the
 * next drop restarts the attempt budget at 1, exactly like a link that stayed
 * up. Two seeded probe cycles fail the first retry open to force attempt 2.
 * A seeded stop cycle ends the soak with a manual Stop mid-backoff.
 *
 * After every cycle the fixture asserts: exactly one live link, no extra
 * dial (open count is exact, so no duplicate session/socket), the retired
 * link closed exactly once before the next open, the replacement inherited
 * no writes or attempts (no input carried over), and every Reconnecting
 * attempt stayed within the policy budget. At the end it asserts a terminal
 * Close, zero live links, and no leaked timers.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class MirrorReconnectSoakTest {
  companion object {
    const val CYCLES = 50
    /** Deterministic seed: the stop/probe draw is random but reproducible. */
    const val SEED = 2026_12_15
    /** Stable window plus margin: a link up this long resets the budget. */
    const val STABLE_MILLIS = 31_000L
  }

  private class SoakLink(
    val owner: Int,
    val receive: suspend (MirrorInbound) -> Unit,
    val onClose: suspend (MirrorGoodbye) -> Unit,
  ) : MirrorLink {
    val writes = mutableListOf<Pair<MirrorWireKind, ByteArray?>>()
    val attempts = mutableListOf<MirrorWireKind>()
    var closeStarts = 0
    var closes = 0

    override suspend fun send(kind: MirrorWireKind, payload: ByteArray?, authorize: suspend () -> Boolean) {
      attempts += kind
      val authorized = authorize()
      if (authorized && closeStarts == 0) writes += kind to payload
    }

    override suspend fun close() {
      closeStarts += 1
      currentCoroutineContext().ensureActive()
      closes += 1
    }
  }

  private class SoakTransport : MirrorTransport {
    val links = mutableListOf<SoakLink>()
    /** Open calls made, including the failed ones (a retry row counts attempts). */
    var openCount = 0
    /** How many of the next opens throw instead of returning a link. */
    var failNext = 0
    /** Each open's snapshot of the earlier links' completed closes, in order. */
    val closesAtOpen = mutableListOf<List<Int>>()

    override suspend fun open(
      macId: String, owner: Int,
      onMessage: suspend (MirrorInbound) -> Unit,
      onClose: suspend (MirrorGoodbye) -> Unit,
    ): MirrorLink {
      openCount += 1
      closesAtOpen += links.map { it.closes }
      if (failNext > 0) {
        failNext -= 1
        throw IOException("soak open failure")
      }
      return SoakLink(owner, onMessage, onClose).also { links += it }
    }
  }

  @Test
  fun galaxyReconnectSoakFiftyPathLosses() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val rng = Random(SEED)
      val stopCycle = rng.nextInt(35, CYCLES)
      val probeCycles = mutableSetOf<Int>()
      while (probeCycles.size < 2) probeCycles += rng.nextInt(1, stopCycle)

      val transport = SoakTransport()
      val session = MirrorSession().also { it.transport = transport }
      session.reconnect = MirrorReconnectPolicy(delay = { attempt -> (attempt * 1_000).milliseconds })
      var preflightCalls = 0
      session.canReconnect = { macId, _ ->
        preflightCalls += 1
        assertEquals("A", macId)
        true
      }
      session.connect("A", "A")
      val events = mutableListOf<MirrorSession.Connection>()
      session.onConnection = { events += it }

      var expectedOpens = 1
      var maxAttemptSeen = 0
      var reconnectEvents = 0
      var wifiCycles = 0
      var hostCycles = 0

      for (cycle in 1..CYCLES) {
        if (cycle == stopCycle) {
          // Manual Stop mid-backoff ends everything: the random cycle drops,
          // the owner Stops before the backoff fires, and nothing redials.
          val doomed = transport.links.last()
          doomed.onClose(MirrorGoodbye(null, mayReconnect = true, transportLost = false))
          runCurrent()
          assertEquals(MirrorSession.Connection.Reconnecting("A", 1), session.connection)
          session.sendInput(byteArrayOf(9))
          session.disconnect()
          runCurrent()
          val terminal = session.connection as MirrorSession.Connection.Closed
          assertEquals("userDisconnected", terminal.reason)
          assertEquals(terminal, events.last())

          advanceTimeBy(120_000)
          runCurrent()
          assertEquals("stop must freeze dialling", expectedOpens, transport.openCount)
          assertEquals(terminal, session.connection)
          assertTrue("no live link survives Stop", transport.links.all { it.closes == 1 })
          assertTrue(
            "every retired link closed exactly once",
            transport.links.all { it.closeStarts == 1 && it.closes == 1 },
          )
          val terminalTime = testScheduler.currentTime
          advanceUntilIdle()
          assertEquals("no leaked timer survives Stop", terminalTime, testScheduler.currentTime)

          println(
            "RECONNECT SOAK: cycles=$cycle stopAt=$stopCycle probes=$probeCycles " +
              "opens=${transport.openCount} links=${transport.links.size} " +
              "maxAttempt=$maxAttemptSeen wifi=$wifiCycles host=$hostCycles " +
              "preflights=$preflightCalls terminal=userDisconnected LEAKS=none",
          )
          return@runTest
        }

        val link = transport.links.last()
        assertTrue("cycle $cycle starts with one live link", link.closes == 0)
        if (cycle % 2 == 0) {
          wifiCycles += 1
          link.onClose(MirrorGoodbye(null, mayReconnect = false, transportLost = true))
        } else {
          hostCycles += 1
          link.onClose(MirrorGoodbye(null, mayReconnect = true, transportLost = false))
        }
        runCurrent()

        val firstAttempt = (session.connection as MirrorSession.Connection.Reconnecting).attempt
        assertEquals("cycle $cycle restarts at attempt 1 after the stable window", 1, firstAttempt)
        // No input may be inherited by the replacement link.
        session.sendInput(byteArrayOf(cycle.toByte()))
        if (cycle in probeCycles) transport.failNext = 1

        // Settle the window attempt by attempt on the policy's own delays.
        var guard = 0
        while (session.connection is MirrorSession.Connection.Reconnecting) {
          val attempt = (session.connection as MirrorSession.Connection.Reconnecting).attempt
          maxAttemptSeen = maxOf(maxAttemptSeen, attempt)
          assertTrue(
            "cycle $cycle attempt $attempt exceeds policy budget ${session.reconnect.maxAttempts}",
            attempt in 1..session.reconnect.maxAttempts,
          )
          reconnectEvents += 1
          advanceTimeBy(attempt * 1_000L)
          runCurrent()
          guard += 1
          assertTrue("cycle $cycle retry did not settle", guard <= session.reconnect.maxAttempts + 1)
        }
        expectedOpens += if (cycle in probeCycles) 2 else 1

        assertEquals(
          "cycle $cycle must be Connected",
          MirrorSession.Connection.Connected("A", "A", "nearby"),
          session.connection,
        )
        assertEquals("cycle $cycle dialled exactly its attempts", expectedOpens, transport.openCount)
        val live = transport.links.filter { it.closes == 0 }
        assertEquals("cycle $cycle leaves exactly one live link", 1, live.size)
        assertTrue("cycle $cycle live link is the newest", live.single() === transport.links.last())
        assertTrue(
          "cycle $cycle retired every older link exactly once",
          transport.links.dropLast(1).all { it.closes == 1 && it.closeStarts == 1 },
        )
        assertTrue(
          "cycle $cycle old link closed before the next open",
          transport.closesAtOpen.last().all { it == 1 },
        )
        val replacement = transport.links.last()
        assertTrue(
          "cycle $cycle replacement inherits no input",
          replacement.writes.isEmpty() && replacement.attempts.isEmpty(),
        )

        // A stable link resets the budget; the stable timer itself dials nothing.
        advanceTimeBy(STABLE_MILLIS)
        runCurrent()
        assertEquals(
          "cycle $cycle stable window keeps the link",
          MirrorSession.Connection.Connected("A", "A", "nearby"),
          session.connection,
        )
        assertEquals("cycle $cycle stable timer dials nothing", expectedOpens, transport.openCount)
      }
      throw AssertionError("soak ran all $CYCLES cycles without reaching stopAt=$stopCycle")
    } finally {
      Dispatchers.resetMain()
    }
  }
}
