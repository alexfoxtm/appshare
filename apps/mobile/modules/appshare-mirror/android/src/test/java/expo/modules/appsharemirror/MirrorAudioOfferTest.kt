package expo.modules.appsharemirror

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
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
  ) = JSONObject().put(
    "mirrorAudio",
    JSONObject().put("version", 1).put("scope", scope).put("sound", sound).put("mic", mic).apply {
      soundRequest?.let { put("soundRequest", it) }
      micRequest?.let { put("micRequest", it) }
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
}
