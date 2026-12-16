package expo.modules.appsharemirror

import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

internal class MirrorAudioWrite(
  val kind: MirrorWireKind, val bytes: ByteArray, val sampleTime: Double? = null,
  val stop: Boolean = false, val allowed: () -> Boolean = { true },
  val commit: () -> Unit = {}, val failed: () -> Unit = {},
  val finished: () -> Unit = {},
)

/** One displayed desktop. The Mac can confirm a local ask, but can never create one. */
internal class MirrorAudioSession(
  val picture: MirrorSession.PictureGrant,
  val focus: MirrorModuleLifetime.RouteFocus,
  val presentation: MirrorPresentation,
  val readiness: Long,
  private val device: MirrorAudioDevice,
  private val jobs: CoroutineScope,
  private val live: () -> Boolean,
  private val dispatch: (() -> Unit) -> Unit,
  private val write: (MirrorAudioWrite) -> Unit,
) {
  private class Request(val feature: String) {
    val id = UUID.randomUUID().toString()
    var confirmed = false
    var pendingSeen = false
    var sent = false
    var subscribed = false
    var timeout: Job? = null
    @Volatile var active = true
    @Volatile var worker: Job? = null
    var packets: Channel<ByteArray>? = null
  }

  val revision = UUID.randomUUID().toString()
  private val scope = picture.scope
  private val requests = mutableMapOf<String, Request>()
  private var audioFocus: AutoCloseable? = null
  private var focusValid = AtomicBoolean(false)
  private var nextEpoch = 0
  private var micUnavailable = false
  private var permissionTicket: Any? = null
  private val denied = mutableSetOf<String>()
  private val retiredMic = ArrayDeque<String>()
  private var lastOffer: MirrorAudioOffer? = null

  val status: MirrorAudioStatus
    get() = MirrorAudioStatus(revision, state("sound"), state("mic"))

  private fun state(feature: String) = when {
    feature == "mic" && micUnavailable -> "unavailable"
    feature == "mic" && permissionTicket != null -> "pending"
    feature in denied -> "denied"
    requests[feature]?.confirmed == true -> "on"
    feature in requests -> "pending"
    else -> "off"
  }

  fun accepts(feature: String, enabled: Boolean): Boolean {
    if (feature != "sound" && feature != "mic") return false
    if (feature == "mic" && permissionTicket != null) return !enabled
    return if (enabled) feature !in requests && state(feature) != "unavailable" else feature in requests
  }

  fun awaitPermission(ticket: Any) {
    permissionTicket = ticket
  }

  fun finishPermission(ticket: Any, refused: Boolean): Boolean {
    if (permissionTicket !== ticket) return false
    permissionTicket = null
    if (refused) denied.add("mic")
    return true
  }

  fun set(feature: String, enabled: Boolean) {
    if (!enabled) {
      if (feature == "mic") permissionTicket = null
      requests[feature]?.let { stop(it, tellMac = true) }
      return
    }
    denied.remove(feature)
    val request = Request(feature)
    requests[feature] = request
    request.timeout = jobs.launch {
      delay(65_000)
      dispatch {
        if (request.active && !request.confirmed) {
          stop(request, tellMac = true)
          denied.add(feature)
        }
      }
    }
    write(MirrorAudioWrite(
      MirrorWireKind.MIRROR_AUDIO, MirrorAudioWire.permission(scope, request.id, feature, true),
      allowed = { request.active && (feature != "mic" || device.permitted()) },
      commit = { request.sent = true }, failed = { stop(request, tellMac = true) },
    ))
  }

  fun update(offer: MirrorAudioOffer) {
    if (lastOffer === offer) return
    lastOffer = offer
    micUnavailable = offer.mic == "unavailable"
    if (micUnavailable) permissionTicket = null
    if (offer.sound == "denied" && "sound" !in requests) denied.add("sound")
    if (offer.mic == "denied" && "mic" !in requests) denied.add("mic")
    for (request in requests.values.toList()) {
      if (!request.active) continue
      val mic = request.feature == "mic"
      val state = if (mic) offer.mic else offer.sound
      val id = if (mic) offer.micRequest else offer.soundRequest
      if (state == "unavailable" || mic && !device.permitted()) {
        stop(request, tellMac = true)
      } else if (id != request.id || !request.sent) {
        // A catalog that still names a retired mic ask predates the re-enable:
        // the Mac has not applied our stop yet. It can neither approve nor stop
        // the ask that replaced it, so only a still-unacknowledged ask with no
        // active recording ignores it. A revoke names the live ask or no ask.
        if (mic && id != null && id != request.id && id in retiredMic &&
          !request.pendingSeen && !request.confirmed && request.worker == null &&
          state != "denied"
        ) continue
        // Other settings may publish the old off catalog while this ask is still in flight.
        if (request.pendingSeen || request.confirmed || state != "off" || id != null) stop(request, tellMac = true)
      } else when (state) {
        "on" -> if (!request.confirmed) start(request)
        "pending" -> if (request.confirmed) stop(request, tellMac = true) else request.pendingSeen = true
        else -> {
          stop(request, tellMac = false)
          if (state == "denied") denied.add(request.feature)
        }
      }
    }
  }

  private fun start(request: Request) {
    request.timeout?.cancel()
    if (audioFocus == null) {
      val valid = AtomicBoolean(true)
      focusValid = valid
      audioFocus = try {
        device.acquire {
          valid.set(false)
          dispatch { if (focusValid === valid) close(tellMac = true) }
        }
      } catch (_: Exception) {
        close(tellMac = true)
        return
      }
    }
    request.confirmed = true
    val mic = request.feature == "mic"
    if (!mic) {
      val channel = Channel<ByteArray>(16)
      request.packets = channel
      worker(request) { current -> device.play(scope, request.id, channel, current) }
    }
    write(MirrorAudioWrite(
      if (mic) MirrorWireKind.MICROPHONE else MirrorWireKind.AUDIO_LISTEN,
      if (mic) MirrorAudioWire.claim(request.id) else MirrorAudioWire.listen(scope, request.id, true),
      allowed = { request.active && focusValid.get() && (!mic || device.permitted()) },
      commit = { request.subscribed = true }, failed = { stop(request, tellMac = true) },
    ))
  }

  fun sound(data: ByteArray) {
    val request = requests["sound"] ?: return
    if (request.subscribed && request.packets?.trySend(data)?.isFailure == true) stop(request, tellMac = true)
  }

  fun settings(data: ByteArray) {
    val request = requests["mic"] ?: return
    if (!request.subscribed) return
    if (!device.permitted()) {
      denied.add("mic")
      stop(request, tellMac = true)
      return
    }
    when (MirrorAudioWire.micState(data, request.id)) {
      "idle" -> {
        request.worker?.cancel()
        request.worker = null
      }
      "inUse" -> if (request.worker == null) {
        val epoch = nextEpoch++ and 65535
        worker(request) { current ->
          sendMic(request, MirrorAudioWire.format(request.id, epoch), null, current)
          var sequence = 0
          device.record(current) { samples, timestamp ->
            val packet = MirrorAudioWire.pcm(request.id, epoch, sequence, samples)
            sendMic(request, packet, timestamp, current)
            sequence += samples.size / MirrorAudioWire.PACKET_BYTES
          }
        }
      }
      else -> {
        micUnavailable = true
        stop(request, tellMac = true)
      }
    }
  }

  /** One write in flight bounds mic latency. An idle transition also fences any queued samples. */
  private suspend fun sendMic(request: Request, data: ByteArray, time: Double?, current: () -> Boolean) {
    val done = CompletableDeferred<Unit>()
    dispatch {
      if (current() && request.active && device.permitted()) {
        write(MirrorAudioWrite(
          MirrorWireKind.MICROPHONE, data, time,
          allowed = { current() && device.permitted() },
          failed = { if (current()) stop(request, tellMac = true) },
          finished = { done.complete(Unit) },
        ))
      } else done.cancel()
    }
    done.await()
  }

  private fun worker(request: Request, run: suspend (() -> Boolean) -> Unit) {
    val valid = focusValid
    request.worker = jobs.launch(Dispatchers.IO) {
      val task = requireNotNull(currentCoroutineContext()[Job])
      try {
        run { task.isActive && request.active && valid.get() && live() }
      } catch (_: CancellationException) {
        // Stopped below unless this exact worker was superseded.
      } catch (_: Exception) {
        // Device, codec or permission loss ends the exact subscription.
      } finally {
        dispatch { if (request.worker === task) stop(request, tellMac = true) }
      }
    }
  }

  private fun stop(request: Request, tellMac: Boolean) {
    if (!request.active) return
    request.active = false
    requests.remove(request.feature)
    request.timeout?.cancel()
    request.worker?.cancel()
    request.worker = null
    request.packets?.cancel()
    if (request.feature == "mic") retireMic(request.id)
    if (tellMac && request.sent) {
      if (request.subscribed) {
        val mic = request.feature == "mic"
        write(MirrorAudioWrite(
          if (mic) MirrorWireKind.MICROPHONE else MirrorWireKind.AUDIO_LISTEN,
          if (mic) MirrorAudioWire.end(request.id) else MirrorAudioWire.listen(scope, request.id, false),
          stop = true,
        ))
      }
      write(MirrorAudioWrite(
        MirrorWireKind.MIRROR_AUDIO, MirrorAudioWire.permission(scope, request.id, request.feature, false),
        stop = true,
      ))
    }
    if (requests.values.none { it.confirmed }) {
      focusValid.set(false)
      runCatching { audioFocus?.close() }
      audioFocus = null
    }
  }

  fun close(tellMac: Boolean) {
    permissionTicket = null
    for (request in requests.values.toList()) stop(request, tellMac)
  }

  /** Bounded: only the most recent retired asks can still echo in a catalog. */
  private fun retireMic(id: String) {
    retiredMic.remove(id)
    retiredMic.addLast(id)
    while (retiredMic.size > 8) retiredMic.removeFirst()
  }
}
