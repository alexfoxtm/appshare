package expo.modules.appsharemirror

import android.media.MediaRecorder
import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.channels.ReceiveChannel
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The Mac's audio catalog as the Android parser and session read it: one
 * direction can be unavailable without dropping the other, and a bogus phase
 * is still rejected. No connection, codec or device is involved.
 */
class MirrorAudioOfferTest {
  private val scope = "0f8fad5b-d9cb-469f-a165-70867728950e"
  private val request = "1c9e2b90-6a2f-4a2e-9c39-4a3a1d5c3b21"

  private fun catalog(
    sound: String,
    mic: String,
    soundRequest: String? = null,
    micRequest: String? = null,
    micNotice: String? = null,
  ) = JSONObject().put(
    "mirrorAudio",
    JSONObject().put("version", 1).put("scope", scope).put("sound", sound).put("mic", mic).apply {
      soundRequest?.let { put("soundRequest", it) }
      micRequest?.let { put("micRequest", it) }
      micNotice?.let { put("micNotice", it) }
    },
  )

  @Test
  fun anUnavailableSoundKeepsTheMicrophoneOffer() {
    val offer = MirrorAudioOffer.parse(catalog("unavailable", "off"))
    assertNotNull("an unavailable direction must not drop the whole row", offer)
    assertEquals("unavailable", offer!!.sound)
    assertEquals("off", offer.mic)
  }

  @Test
  fun anUnavailableMicrophoneIsStillAccepted() {
    assertEquals("unavailable", MirrorAudioOffer.parse(catalog("off", "unavailable"))?.mic)
  }

  @Test
  fun anUnknownPhaseIsRejected() {
    assertNull(MirrorAudioOffer.parse(catalog("bogus", "off")))
    assertNull(MirrorAudioOffer.parse(catalog("off", "bogus")))
  }

  @Test
  fun anUnavailableSoundNeedsNoOutstandingRequest() {
    assertNotNull(MirrorAudioOffer.parse(catalog("unavailable", "off", soundRequest = request)))
  }

  @Test
  fun aReplacedNoticeSurvivesTheParse() {
    assertEquals("replaced", MirrorAudioOffer.parse(catalog("off", "off", micNotice = "replaced"))?.micNotice)
    assertNull(MirrorAudioOffer.parse(catalog("off", "off"))?.micNotice)
  }

  @Test
  fun theVoiceEffectsChooseTheVoicePathAndTheirAbsenceKeepsThePlainMic() {
    assertEquals(
      MediaRecorder.AudioSource.VOICE_COMMUNICATION,
      captureSource(echoCancel = true, noiseSuppress = true),
    )
    assertEquals(MediaRecorder.AudioSource.MIC, captureSource(echoCancel = false, noiseSuppress = true))
    assertEquals(MediaRecorder.AudioSource.MIC, captureSource(echoCancel = true, noiseSuppress = false))
    assertEquals(MediaRecorder.AudioSource.MIC, captureSource(echoCancel = false, noiseSuppress = false))
  }

  private fun session(device: MirrorAudioDevice = object : MirrorAudioDevice {
    override fun permitted() = true
    override fun acquire(interrupted: () -> Unit): AutoCloseable = AutoCloseable {}
    override suspend fun play(
      scope: String,
      id: String,
      data: ReceiveChannel<ByteArray>,
      current: () -> Boolean,
    ) {}

    override suspend fun record(
      current: () -> Boolean,
      send: suspend (ByteArray, Double) -> Unit,
    ) {}
  }): MirrorAudioSession {
    val foreground = MirrorModuleLifetime.Foreground()
    val focus = MirrorModuleLifetime.RouteFocus("focus", "mac", foreground)
    val presentation = MirrorPresentation(Any(), MirrorMount({}, {}))
    return MirrorAudioSession(
      MirrorSession.PictureGrant(1, 1, scope), focus, presentation, 0, device,
      CoroutineScope(Dispatchers.Unconfined), { true }, { it() }, {},
    )
  }

  /**
   * A catalog that still names the ask a denial retired is the state before a
   * "Try again", not an answer to it: it must not stop the new ask. A catalog
   * that names another ask as on is an answer (this one cannot win) and still
   * stops it.
   */
  @Test
  fun aRetiredAskEchoDoesNotStopTheNextOne() {
    val session = session()
    session.update(requireNotNull(MirrorAudioOffer.parse(catalog("off", "denied", micRequest = request))))
    assertEquals("denied", session.status.mic)

    session.set("mic", true)
    assertEquals("pending", session.status.mic)

    // The Mac's last published catalog names the retired ask as denied.
    session.update(requireNotNull(MirrorAudioOffer.parse(catalog("off", "denied", micRequest = request))))
    assertEquals("pending", session.status.mic)
    assertTrue(session.accepts("mic", false))

    // Another live ask is not a stale echo: it ends this one.
    session.set("mic", false)
    session.set("mic", true)
    session.update(requireNotNull(MirrorAudioOffer.parse(catalog("off", "pending", micRequest = request))))
    assertEquals("off", session.status.mic)
  }

  /**
   * A burst past the playback queue drops the oldest payload instead of ending
   * the sound: the worker resyncs on the sequence gap, so the lag stays bounded.
   */
  @Test
  fun aFullSoundQueueDropsTheOldestPayloadInsteadOfEndingTheSound() {
    val writes = CopyOnWriteArrayList<MirrorAudioWrite>()
    val device = object : MirrorAudioDevice {
      override fun permitted() = true
      override fun acquire(interrupted: () -> Unit): AutoCloseable = AutoCloseable {}
      override suspend fun play(
        scope: String,
        id: String,
        data: ReceiveChannel<ByteArray>,
        current: () -> Boolean,
      ) {
        // Never drains the queue, as a codec stuck behind a route change would not.
        awaitCancellation()
      }

      override suspend fun record(
        current: () -> Boolean,
        send: suspend (ByteArray, Double) -> Unit,
      ) {}
    }
    val foreground = MirrorModuleLifetime.Foreground()
    val focus = MirrorModuleLifetime.RouteFocus("focus", "mac", foreground)
    foreground.replaceFocus(focus)
    val session = MirrorAudioSession(
      MirrorSession.PictureGrant(1, 1, scope), focus, MirrorPresentation(Any(), MirrorMount({}, {})), 0,
      device, CoroutineScope(Dispatchers.Unconfined), { true }, { it() },
      write = { message ->
        writes += message
        if (message.allowed()) message.commit()
        message.finished()
      },
    )
    session.set("sound", true)
    val ask = JSONObject(
      writes.last { it.kind == MirrorWireKind.MIRROR_AUDIO }.bytes.decodeToString(),
    ).getString("request")
    session.update(MirrorAudioOffer(scope, "on", "off", ask, null))
    assertEquals("on", session.status.sound)

    // 20 payloads into a 16-slot queue: the oldest are dropped, none ends it.
    repeat(20) { session.sound(byteArrayOf(2, 0, 7, 0, 0, 0, 0, 0, 1, 0, 1, 9)) }
    assertEquals("on", session.status.sound)
    assertTrue(session.accepts("sound", false))
  }

  @Test
  fun theSessionPublishesAnUnavailableSoundAndStillAcceptsTheMicrophone() {
    val foreground = MirrorModuleLifetime.Foreground()
    val focus = MirrorModuleLifetime.RouteFocus("focus", "mac", foreground)
    val presentation = MirrorPresentation(Any(), MirrorMount({}, {}))
    val device = object : MirrorAudioDevice {
      override fun permitted() = true
      override fun acquire(interrupted: () -> Unit): AutoCloseable = AutoCloseable {}
      override suspend fun play(
        scope: String,
        id: String,
        data: ReceiveChannel<ByteArray>,
        current: () -> Boolean,
      ) {}

      override suspend fun record(
        current: () -> Boolean,
        send: suspend (ByteArray, Double) -> Unit,
      ) {}
    }
    val session = MirrorAudioSession(
      MirrorSession.PictureGrant(1, 1, scope), focus, presentation, 0, device,
      CoroutineScope(Dispatchers.Unconfined), { true }, { it() }, {},
    )
    session.update(requireNotNull(MirrorAudioOffer.parse(catalog("unavailable", "off"))))
    assertEquals("unavailable", session.status.sound)
    assertEquals("off", session.status.mic)
    assertFalse(session.accepts("sound", true))
    assertTrue(session.accepts("mic", true))

    // A later catalog that offers sound again clears the retired direction.
    session.update(requireNotNull(MirrorAudioOffer.parse(catalog("off", "off"))))
    assertEquals("off", session.status.sound)
    assertTrue(session.accepts("sound", true))
  }

  @Test
  fun aReplacedNoticeRidesTheOffStatus() {
    val session = session()
    session.update(requireNotNull(MirrorAudioOffer.parse(catalog("off", "off", micNotice = "replaced"))))
    assertEquals("off", session.status.mic)
    assertEquals("replaced", session.status.micNotice)

    // A notice never outlives the off state it was sent with.
    session.update(
      requireNotNull(MirrorAudioOffer.parse(catalog("off", "pending", micRequest = request, micNotice = "replaced"))),
    )
    assertEquals("off", session.status.mic)
    assertNull(session.status.micNotice)
  }

  @Test
  fun onlyAReplacedNoticeIsPublished() {
    val session = session()
    fun published(): Map<String, Any?> = MirrorAudioWire.statusPayload(session.status)

    session.update(requireNotNull(MirrorAudioOffer.parse(catalog("off", "off", micNotice = "replaced"))))
    assertEquals("replaced", published()["micNotice"])

    // A plain off stays plain off: no key at all.
    session.update(requireNotNull(MirrorAudioOffer.parse(catalog("off", "off"))))
    assertFalse(published().containsKey("micNotice"))
    assertEquals(setOf("revision", "sound", "mic"), published().keys)

    session.update(requireNotNull(MirrorAudioOffer.parse(catalog("off", "off", micNotice = "taken"))))
    assertFalse(published().containsKey("micNotice"))
  }
}
