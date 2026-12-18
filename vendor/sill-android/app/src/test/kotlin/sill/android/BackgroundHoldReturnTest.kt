package sill.android

import android.os.Bundle
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** The held session process death may carry, and the rules that keep it honest. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE)
class BackgroundHoldReturnTest {
    private val started = 1_000L
    private val hold = 300_000L

    @Test
    fun aHeldSessionSurvivesTheSavedStateRoundTrip() {
        val held = BackgroundHoldReturn.capture(
            macID = "mac-1",
            embedded = true,
            viewerMode = "mirror",
            startedAt = started,
            holdMs = hold,
            userEnded = false,
            autoHold = false,
        )!!
        val restored = BackgroundHoldReturn.fromBundle(held.toBundle())
        assertEquals(held, restored)
        assertEquals(started + hold, restored!!.deadline)
    }

    @Test
    fun theHoldIsLiveOnlyBetweenItsStartAndDeadline() {
        val held = BackgroundHoldReturn("mac-1", false, null, started, started + hold)
        assertFalse(held.liveAt(started - 1)) // a reboot reset elapsed realtime
        assertTrue(held.liveAt(started))
        assertTrue(held.liveAt(started + hold - 1))
        assertFalse(held.liveAt(started + hold))
    }

    @Test
    fun anEndedOrHeldReconnectIsNeverCarried() {
        fun capture(userEnded: Boolean = false, autoHold: Boolean = false, startedAt: Long = started) =
            BackgroundHoldReturn.capture("mac-1", false, null, startedAt, hold, userEnded, autoHold)
        assertNull(capture(userEnded = true))
        assertNull(capture(autoHold = true))
        assertNull(capture(startedAt = 0L))
        assertNull(BackgroundHoldReturn.capture(null, false, null, started, hold, false, false))
    }

    @Test
    fun aMissingOrMalformedBundleCarriesNothing() {
        assertNull(BackgroundHoldReturn.fromBundle(null))
        assertNull(BackgroundHoldReturn.fromBundle(Bundle()))
        val backwards = Bundle().apply {
            putString("mac", "mac-1")
            putLong("started", started)
            putLong("deadline", started - 1)
        }
        assertNull(BackgroundHoldReturn.fromBundle(backwards))
    }
}
