package sill.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.Source
import sill.protocol.ViewerModes
import sill.protocol.WindowList

class MirrorCaptureTest {
    private val physical = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
    private val virtual = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
    private val scope = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
    private val generation = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
    private val viewing = MirrorCapture(generation, "fixture-launch", physical, null)

    @Test fun controlAndDisplayChangesRequireTheExactAcknowledgedOutcome() {
        val granted = viewing.copy(controlScope = scope)
        val selected = viewing.copy(display = virtual)
        assertTrue(granted.acknowledges(viewing, physical, control = true))
        assertTrue(selected.acknowledges(granted, virtual, control = false))
        assertFalse(viewing.acknowledges(viewing, physical, control = true))
        assertFalse(granted.acknowledges(granted, physical, control = true))
        assertFalse(granted.acknowledges(viewing, virtual, control = true))
        assertFalse(granted.copy(launchID = "replacement").acknowledges(viewing, physical, control = true))
    }

    @Test fun presentationCannotSurviveDisplayGrantCodecOrForegroundChanges() {
        val mirror = ViewerModes.Mirror(listOf(ViewerModes.Display(physical, "Main"),
            ViewerModes.Display(virtual, "Virtual")), physical, true, scope)
        val state = ViewerModes.State(generation, setOf("mirror"), "mirror", null, mirror)
        val list = requireNotNull(WindowList.parse("""{"macName":"Fixture Mac","windows":[],
            "active":{"none":{}},"scopedWindow":true}""".toByteArray())).copy(
            active = Source.Desktop, viewerModes = state, launchID = viewing.launchID,
        )
        val presented = viewing.copy(controlScope = scope)
        assertEquals(presented, MirrorCapture.from(list))
        assertTrue(acceptsMirrorPresentation(presented, presented, codecCurrent = true, foreground = true))
        assertFalse(acceptsMirrorPresentation(presented, presented, codecCurrent = false, foreground = true))
        assertFalse(acceptsMirrorPresentation(presented, presented, codecCurrent = true, foreground = false))
        assertFalse(acceptsMirrorPresentation(viewing, viewing, codecCurrent = true, foreground = true))
        val nextSpace = presented.copy(space = "2")
        assertTrue(presented.sameControlGrant(nextSpace))
        for (next in listOf(presented.copy(display = virtual), presented.copy(generation = "replacement"), viewing, nextSpace)) {
            assertFalse(acceptsMirrorPresentation(presented, next, codecCurrent = true, foreground = true))
        }
        assertNull(MirrorCapture.from(list.copy(locked = true)))
        assertNull(MirrorCapture.from(list.copy(offConsole = true)))
    }
}
