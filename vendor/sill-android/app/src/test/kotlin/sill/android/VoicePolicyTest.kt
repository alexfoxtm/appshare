package sill.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.MicCodec
import sill.protocol.MicSnapshot
import sill.protocol.MicState
import sill.protocol.Source
import sill.protocol.WindowList

/** Scoped microphone consent, voice audio mode ownership and the Settings voice labels. */
class VoicePolicyTest {
    private val mic = "11111111-1111-4111-8111-111111111111"
    private val mic2 = "22222222-2222-4222-8222-222222222222"
    private val sound = "33333333-3333-4333-8333-333333333333"
    private val session = Any()

    private fun list(
        window: Long = 7, launch: String? = "L1", microphone: Int? = 1, scoped: Boolean? = true,
        locked: Boolean? = null, scopedMic: String? = mic, scopedAudio: String? = sound,
    ) = WindowList("Mac", emptyList(), Source.Window(window), launch, null, null, null, null,
        microphone = microphone, scopedWindow = scoped, locked = locked, scopedAudio = scopedAudio, scopedMic = scopedMic)

    @Test fun standaloneScopeBindsSessionLaunchWindowAndMicGrant() {
        val scope = assertNotNull(MicScope.arm(session, list(), null, 1))
        assertFalse(scope.combined)
        assertTrue(scope.matches(session, list()))
        assertTrue("app audio changes do not touch a mic-only scope", scope.matches(session, list(scopedAudio = null)))
        assertFalse(scope.matches(Any(), list()))
        assertFalse(scope.matches(session, list(window = 8)))
        assertFalse(scope.matches(session, list(launch = "L2")))
        assertFalse(scope.matches(session, list(scopedMic = mic2)))
        assertFalse(scope.matches(session, list(scopedMic = null)))
        assertFalse(scope.matches(session, list(locked = true)))
        assertFalse(scope.matches(session, list(microphone = 0)))
        assertFalse(scope.matches(session, null))
    }

    @Test fun combinedScopeAlsoNeedsTheSameAudioGrant() {
        val scope = assertNotNull(MicScope.arm(session, list(), sound, 2))
        assertTrue(scope.combined)
        assertTrue(scope.matches(session, list()))
        assertFalse(scope.matches(session, list(scopedAudio = null)))
        assertFalse(scope.matches(session, list(scopedAudio = mic2)))
        assertFalse(scope.matches(session, list(scopedMic = null)))
        assertNull("audio grant must be live when arming", MicScope.arm(session, list(), mic2, 3))
    }

    @Test fun scopedHostWithoutScopedMicFailsClosed() {
        assertNull(MicScope.arm(session, list(scopedMic = null), null, 1))
        assertNull(MicScope.arm(session, list(scopedMic = null), sound, 1))
        assertNull(MicScope.arm(session, list(locked = true), null, 1))
        assertNull(MicScope.arm(session, list(microphone = null), null, 1))
        assertNull(MicScope.arm(session, null, null, 1))
        val desktop = list().copy(active = Source.Desktop)
        assertNull(MicScope.arm(session, desktop, null, 1))
        assertFalse(MicScopes.sendAllowed(null, session, list(), ending = false))
        assertTrue("end always goes", MicScopes.sendAllowed(null, session, list(), ending = true))
    }

    @Test fun stockHostKeepsUpstreamRule() {
        val stock = list(scoped = null, scopedMic = null, scopedAudio = null)
        assertTrue(MicScopes.unscoped(stock))
        assertTrue(MicScopes.sendAllowed(null, session, stock, ending = false))
        assertFalse(MicScopes.unscoped(list()))
        assertFalse(MicScopes.unscoped(null))
    }

    @Test fun sendFollowsTheScope() {
        val scope = assertNotNull(MicScope.arm(session, list(), null, 1))
        assertTrue(MicScopes.sendAllowed(scope, session, list(), ending = false))
        assertFalse(MicScopes.sendAllowed(scope, Any(), list(), ending = false))
        assertFalse(MicScopes.sendAllowed(scope, session, list(window = 9), ending = false))
    }

    @Test fun communicationModeIsEnteredOnlyFromNormalAndRestoredOnlyIfStillOurs() {
        assertTrue(VoiceAudioMode.mayEnter(VoiceAudioMode.NORMAL))
        assertFalse("ringtone", VoiceAudioMode.mayEnter(1))
        assertFalse("phone call", VoiceAudioMode.mayEnter(2))
        assertFalse("another app's call", VoiceAudioMode.mayEnter(VoiceAudioMode.IN_COMMUNICATION))
        assertFalse("call screening", VoiceAudioMode.mayEnter(4))
        assertEquals(VoiceAudioMode.NORMAL, VoiceAudioMode.restoreTo(true, VoiceAudioMode.IN_COMMUNICATION))
        assertNull("a call took the mode: leave it", VoiceAudioMode.restoreTo(true, 2))
        assertNull("not ours", VoiceAudioMode.restoreTo(false, VoiceAudioMode.IN_COMMUNICATION))
    }

    @Test fun settingsShowStartStopAndAnIndependentMute() {
        assertEquals(emptyList<String>(), VoiceUi(null, false, false, false).labels(true))
        assertEquals(listOf(VoiceUi.START_VOICE, VoiceUi.HEAR), VoiceUi(sound, false, false, false).labels(true))
        assertEquals(listOf(VoiceUi.START_VOICE, VoiceUi.MUTE), VoiceUi(sound, true, false, false).labels(true))
        assertEquals("no mic grant: hear-only baseline", listOf(VoiceUi.HEAR), VoiceUi(sound, false, false, false).labels(false))
        assertEquals(listOf(VoiceUi.STOP_VOICE, VoiceUi.MUTE), VoiceUi(sound, true, true, false).labels(true))
        assertEquals(listOf(VoiceUi.STOP_VOICE, VoiceUi.UNMUTE), VoiceUi(sound, true, true, true).labels(true))
    }

    @Test fun recorderSilenceGuardMatchesExactRecorderAndGeneration() {
        val guard = RecorderSilenceGuard()
        val gen1 = guard.bind(audioSessionId = 42)
        assertEquals(true, guard.onRecordingConfigs(gen1, listOf(99 to false, 42 to true)))
        assertTrue(guard.isSilenced)
        assertNull("duplicate silenced state is ignored", guard.onRecordingConfigs(gen1, listOf(42 to true)))
        assertEquals(false, guard.onRecordingConfigs(gen1, listOf(42 to false)))
        assertFalse(guard.isSilenced)
    }

    @Test fun recorderSilenceGuardDropsStaleRecordersAndPreventsHiddenRearm() {
        val guard = RecorderSilenceGuard()
        val gen1 = guard.bind(audioSessionId = 42)
        assertNull("unrelated recorder session ignored", guard.onRecordingConfigs(gen1, listOf(77 to true)))
        assertEquals(true, guard.onRecordingConfigs(gen1, listOf(42 to true)))
        assertTrue("unbind clears silenced", guard.unbind())
        assertFalse(guard.isSilenced)
        assertNull("callback after stop/unbind ignored", guard.onRecordingConfigs(gen1, listOf(42 to false)))
        val gen2 = guard.bind(audioSessionId = 55)
        assertNull("old generation ignored after rebind", guard.onRecordingConfigs(gen1, listOf(55 to true)))
        assertEquals(true, guard.onRecordingConfigs(gen2, listOf(55 to true)))

        val live = MicSnapshot(
            consent = true, sessionActive = true, permissionGranted = true, foreground = true,
            microphoneBusy = true, microphoneGeneration = MicCodec.GENERATION,
            host = MicState(MicState.IN_USE, listOf(MicCodec.PCM_S16LE), null),
        )
        assertTrue(MicBusyPolicy.keepSilencedRecorder(live, externalBusy = false, recorderSilenced = true))
        assertFalse(MicBusyPolicy.keepSilencedRecorder(live, externalBusy = true, recorderSilenced = true))
        assertFalse(MicBusyPolicy.keepSilencedRecorder(live.copy(consent = false), externalBusy = false, recorderSilenced = true))
        assertFalse(MicBusyPolicy.keepSilencedRecorder(live.copy(foreground = false), externalBusy = false, recorderSilenced = true))
        assertFalse(MicBusyPolicy.keepSilencedRecorder(live.copy(sessionActive = false), externalBusy = false, recorderSilenced = true))
        assertFalse(MicBusyPolicy.keepSilencedRecorder(live.copy(host = MicState(MicState.IDLE, listOf(MicCodec.PCM_S16LE), null)), externalBusy = false, recorderSilenced = true))
    }

    private fun <T> assertNotNull(value: T?): T {
        org.junit.Assert.assertNotNull(value)
        return value!!
    }
}
