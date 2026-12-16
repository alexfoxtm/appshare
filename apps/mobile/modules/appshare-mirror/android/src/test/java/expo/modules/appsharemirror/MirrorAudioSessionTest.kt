package expo.modules.appsharemirror

import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.channels.ReceiveChannel
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MirrorAudioSessionTest {
  private class FakeDevice : MirrorAudioDevice {
    var permission = true
    var interrupted: (() -> Unit)? = null
    val captures = AtomicInteger()
    val started = CompletableDeferred<Unit>()
    val cancelled = CompletableDeferred<Unit>()

    override fun permitted() = permission

    override fun acquire(interrupted: () -> Unit): AutoCloseable {
      this.interrupted = interrupted
      return AutoCloseable { this.interrupted = null }
    }

    override suspend fun play(
      scope: String, id: String, data: ReceiveChannel<ByteArray>, current: () -> Boolean,
    ) = awaitCancellation()

    override suspend fun record(current: () -> Boolean, send: suspend (ByteArray, Double) -> Unit) {
      captures.incrementAndGet()
      started.complete(Unit)
      try {
        awaitCancellation()
      } finally {
        cancelled.complete(Unit)
      }
    }
  }

  private val scope = "40000000-0000-4000-8000-000000000004"
  private val display = "50000000-0000-4000-8000-000000000005"
  private val stranger = "60000000-0000-4000-8000-000000000006"

  private class Harness(
    val scope: String, val device: FakeDevice, val writes: MutableList<MirrorAudioWrite>,
    val session: MirrorAudioSession,
  ) {
    fun offer(mic: String, request: String?) = MirrorAudioOffer(scope, "off", mic, null, request)

    fun update(mic: String, request: String?) = session.update(offer(mic, request))

    /** The last mic ask written, as (request, enabled). */
    fun lastAsk(): Pair<String, Boolean> {
      val message = writes.last { it.kind == MirrorWireKind.MIRROR_AUDIO }
      val ask = JSONObject(message.bytes.decodeToString())
      return ask.getString("request") to ask.getBoolean("enabled")
    }

    fun enable(): String {
      session.set("mic", true)
      return lastAsk().first
    }
  }

  private fun harness(test: TestScope, device: FakeDevice = FakeDevice()): Harness {
    // The recording worker writes from Dispatchers.IO while the test reads.
    val writes = CopyOnWriteArrayList<MirrorAudioWrite>()
    val foreground = MirrorModuleLifetime.Foreground()
    val focus = MirrorModuleLifetime.RouteFocus("focus", "mac", foreground)
    foreground.replaceFocus(focus)
    val session = MirrorAudioSession(
      MirrorSession.PictureGrant(owner = 1, generation = 1, scope = scope, display = display),
      focus,
      MirrorPresentation(Any(), MirrorMount(deliver = {}, hide = {})),
      0,
      device,
      test,
      live = { true },
      dispatch = { it() },
      write = { message ->
        writes += message
        // The live transport commits an accepted message and always finishes it,
        // including after a failure, so a worker waiting on the write resumes.
        if (message.allowed()) message.commit() else message.failed()
        message.finished()
      },
    )
    return Harness(scope, device, writes, session)
  }

  /**
   * A quick audio interruption retires the live mic ask. The catalog the Mac
   * last published still names that ask as on; it must not stop the ask the
   * re-enable created while that ask is unacknowledged. Once the Mac names the
   * new ask as pending, the same retired echo is an ownership mismatch and must
   * stop it. A revoke of the live ask and Stop still land, and no microphone
   * starts without an inUse settings message.
   */
  @Test
  fun quickInterruptionAndReEnableIgnoresTheStaleMicCatalog() = runTest {
    val h = harness(test = this)
    h.update("off", null)
    val first = h.enable()
    // The Mac confirms the first ask. The claim is written, but no inUse
    // settings arrive, so the microphone stays closed.
    h.update("on", first)
    assertEquals("on", h.session.status.mic)
    assertEquals(0, h.device.captures.get())
    assertFalse(h.device.started.isCompleted)

    // The system interrupts audio: the ask is retired and the Mac is told.
    assertNotNull(h.device.interrupted)
    h.device.interrupted!!.invoke()
    assertEquals("off", h.session.status.mic)

    // Quick re-enable: a catalog that still shows the retired ask as on is
    // older than the new ask and can neither approve nor stop it.
    val second = h.enable()
    assertTrue(second != first)
    h.update("on", first)
    assertEquals("pending", h.session.status.mic)
    assertEquals(0, h.device.captures.get())

    // Pending retry: the Mac acknowledged the new ask, so the retired echo now
    // stops it and the stop is told to the Mac.
    h.update("pending", second)
    assertEquals("pending", h.session.status.mic)
    h.update("on", first)
    assertEquals("off", h.session.status.mic)
    assertEquals(second to false, h.lastAsk())

    // A revoke names the live ask and still stops it.
    val third = h.enable()
    h.update("on", third)
    h.update("denied", third)
    assertEquals("denied", h.session.status.mic)

    // Stop still stops a live ask.
    h.enable()
    h.session.set("mic", false)
    assertEquals("off", h.session.status.mic)
    assertEquals(0, h.device.captures.get())
    assertFalse(h.device.started.isCompleted)
  }

  /** A retired echo cannot excuse a microphone whose permission is gone. */
  @Test
  fun aRetiredEchoDoesNotHideLostPermission() = runTest {
    val h = harness(test = this)
    h.update("off", null)
    val first = h.enable()
    h.session.set("mic", false)
    h.enable()
    h.device.permission = false
    h.update("on", first)
    assertEquals("off", h.session.status.mic)
  }

  /**
   * An ownership mismatch during an active recording stops the ask and the
   * capture. The transport finishes the accepted format message, so the test
   * waits for the real record startup instead of assuming it, then waits for
   * the cancellation the retired echo caused.
   */
  @Test
  fun aRetiredEchoStopsActiveRecording() = runTest {
    val h = harness(test = this)
    h.update("off", null)
    val first = h.enable()
    h.session.set("mic", false)
    val second = h.enable()
    h.update("on", second)
    h.session.settings(
      """{"scopedMic":"$second","microphone":{"state":"inUse","codecs":["pcm-s16le"]}}""".toByteArray(),
    )
    // The worker resumed past the finished format write and record is running.
    h.device.started.await()
    assertEquals(1, h.device.captures.get())
    assertFalse(h.device.cancelled.isCompleted)

    h.update("on", first)
    assertEquals("off", h.session.status.mic)
    // The retired echo cancelled the recording itself, not just the status.
    h.device.cancelled.await()
    assertEquals(second to false, h.lastAsk())
  }

  /** A stranger ask that was never retired stops the unacknowledged ask. */
  @Test
  fun anUnknownOwnerStopsTheUnacknowledgedAsk() = runTest {
    val h = harness(test = this)
    h.update("off", null)
    h.enable()
    h.update("on", stranger)
    assertEquals("off", h.session.status.mic)
  }

  /** Unavailable is preserved and a later off catalog clears it. */
  @Test
  fun unavailableIsPreserved() = runTest {
    val h = harness(test = this)
    h.update("off", null)
    val request = h.enable()
    h.update("unavailable", request)
    assertEquals("unavailable", h.session.status.mic)
    h.update("off", null)
    assertEquals("off", h.session.status.mic)
  }
}
