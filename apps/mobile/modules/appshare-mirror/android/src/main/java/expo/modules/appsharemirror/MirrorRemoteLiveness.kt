package expo.modules.appsharemirror

import java.nio.ByteBuffer
import java.util.ArrayDeque

/**
 * Liveness for one Mirror link over any route.
 *
 * The embedded AppShare Network bridge hands the app a loopback socket, so a
 * TCP keepalive there only probes the phone's own loopback: a remote whose
 * path died stays invisible and the reader waits forever. The host echoes
 * kind 10 as kind 11 on every route, so a ping round trip is the one signal
 * that proves the far end. A valid idle Mirror sends no frames but still
 * answers; a silent remote answers nothing.
 *
 * A dedicated Terminal link is never probed: the host revokes it on any ping,
 * so it has no liveness of its own and this policy is never consulted there.
 */
internal class MirrorRemoteLiveness(
  nowMillis: Long,
  val timing: Timing = Timing(),
) {
  data class Timing(
    /** One probe a second. The legacy Sill client used 0.25 s. */
    val pingIntervalMillis: Long = 1_000,
    /** Silence bound before any round trip has been measured. */
    val floorMillis: Long = 8_000,
    /** The bound is this many worst recent round trips when that is larger. */
    val rttFactor: Long = 4,
    /** A round trip older than this stops widening the bound. */
    val rttLifetimeMillis: Long = 30_000,
    /**
     * A probe loop that wakes later than this was not scheduled: the process
     * was backgrounded, frozen or reconnecting. That gap is not host silence.
     */
    val schedulingSlackMillis: Long = 2_000,
  )

  private class Probe(val payload: ByteArray, val sentAt: Long)

  private class Sample(val at: Long, val rtt: Long)

  private var lastInbound = nowMillis
  private val samples = ArrayDeque<Sample>()
  private val pending = ArrayDeque<Probe>()
  private var nextPayload = 0L

  /** Any bytes read from the host prove it is still there, frames or not. */
  @Synchronized
  fun received(at: Long) {
    lastInbound = at
  }

  /** Starts one probe and returns its payload; the host echoes it in its pong. */
  @Synchronized
  fun ping(at: Long): ByteArray {
    nextPayload += 1
    val payload = ByteBuffer.allocate(PAYLOAD_BYTES).putLong(nextPayload).array()
    pending.addLast(Probe(payload, at))
    while (pending.size > MAX_PENDING) pending.removeFirst()
    return payload
  }

  /**
   * One kind 11 frame. Only a payload this link sent measures a round trip,
   * but any pong is inbound proof of the far end. Every measured sample keeps
   * its own timestamp, so each stops widening the bound exactly one lifetime
   * after it was measured; a later, faster pong never extends an older one.
   * Returns the measured round trip in ms, or null when this pong matched no
   * probe of this link.
   */
  @Synchronized
  fun pong(payload: ByteArray, at: Long): Long? {
    received(at)
    var index = 0
    var sentAt: Long? = null
    for (probe in pending) {
      if (probe.payload.contentEquals(payload)) {
        sentAt = probe.sentAt
        break
      }
      index += 1
    }
    val sent = sentAt ?: return null
    repeat(index + 1) { pending.removeFirst() }
    while (samples.isNotEmpty() && at - samples.first().at > timing.rttLifetimeMillis) {
      samples.removeFirst()
    }
    samples.addLast(Sample(at, at - sent))
    return at - sent
  }

  /**
   * The probe loop woke this late only because it was not scheduled. Restart
   * the stamp so the gap is never read as host silence; true when the gap was
   * too long to judge.
   */
  @Synchronized
  fun resumeGap(expectedAt: Long, at: Long): Boolean {
    if (at - expectedAt <= timing.schedulingSlackMillis) return false
    lastInbound = at
    return true
  }

  /** The longest silence that still counts as an idle link, not a lost one. */
  @Synchronized
  fun silenceLimit(at: Long): Long {
    var recent = 0L
    for (sample in samples) {
      if (at - sample.at <= timing.rttLifetimeMillis) recent = maxOf(recent, sample.rtt)
    }
    return maxOf(timing.floorMillis, timing.rttFactor * recent)
  }

  @Synchronized
  fun isLost(at: Long): Boolean = at - lastInbound > silenceLimit(at)

  private companion object {
    const val PAYLOAD_BYTES = 8
    const val MAX_PENDING = 8
  }
}
