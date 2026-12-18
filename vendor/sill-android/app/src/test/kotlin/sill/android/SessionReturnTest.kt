package sill.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.PairedMac
import sill.protocol.Target

/** The session state an Android recreation hands to the next MainActivity. */
class SessionReturnTest {
    private val mac = PairedMac("mac-1", "Studio", ByteArray(32) { 7 }, null)
    private val target = Target("192.168.1.20", 7455, mac.fingerprint)

    private fun returned(
        sessionActive: Boolean = true,
        userEnded: Boolean = false,
        viewerMode: ViewerMode? = ViewerMode.MIRROR,
        holdStartedAt: Long = 0L,
        now: Long = 0L,
        paired: PairedMac? = mac,
        nodeID: String? = null,
    ) = SessionReturn.of(
        sessionActive = sessionActive,
        userEnded = userEnded,
        name = "Studio",
        target = target,
        mac = paired,
        nodeID = nodeID,
        viewerMode = viewerMode,
        holdStartedAt = holdStartedAt,
        now = now,
        holdMs = 300_000L,
        autoHold = false,
    )

    @Test
    fun liveSessionKeepsItsTargetViewerModeAndRemainingHold() {
        val carried = returned(holdStartedAt = 1_000L, now = 61_000L)!!
        assertEquals("Studio", carried.name)
        assertSame(target, carried.target)
        assertEquals(301_000L, carried.holdDeadline)
        assertFalse("the hold still has time", carried.expired(300_999L))
        assertTrue("the hold ended", carried.expired(301_000L))
        assertEquals(mac to ViewerMode.MIRROR, carried.viewerModeToResume())
    }

    @Test
    fun recreationBeforeABackgroundHoldStartsAFullOne() {
        assertEquals(350_000L, returned(holdStartedAt = 0L, now = 50_000L)!!.holdDeadline)
    }

    @Test
    fun endedOrAbsentSessionIsNotCarried() {
        assertNull(returned(sessionActive = false))
        assertNull("a session the person ended must not dial again", returned(userEnded = true))
    }

    @Test
    fun expiredHoldIsCarriedOnlySoTheConnectScreenCanSaySo() {
        val carried = returned(holdStartedAt = 1_000L, now = 301_000L)!!
        assertTrue(carried.expired(301_000L))
    }

    @Test
    fun embeddedSessionKeepsItsStableNode() {
        assertEquals("node-42", returned(nodeID = "node-42")!!.nodeID)
    }

    @Test
    fun viewerModeNeedsAPairedMac() {
        assertNull(returned(paired = null, viewerMode = ViewerMode.WINDOWS)!!.viewerModeToResume())
        assertNull(returned(viewerMode = null)!!.viewerModeToResume())
    }
}
