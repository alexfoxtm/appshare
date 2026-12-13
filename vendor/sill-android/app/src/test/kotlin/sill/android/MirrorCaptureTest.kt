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
        assertTrue(selected.acknowledges(granted, virtual, control = null))
        assertTrue(selected.copy(controlScope = generation).acknowledges(granted, virtual, control = null))
        assertFalse(selected.copy(controlScope = scope).acknowledges(granted, virtual, control = null))
        assertFalse(selected.copy(pictureScope = generation).acknowledges(
            granted.copy(pictureScope = generation), virtual, control = null))
        assertFalse(granted.acknowledges(granted, physical, control = null))
        assertFalse(viewing.acknowledges(viewing, physical, control = true))
        assertFalse(granted.acknowledges(granted, physical, control = true))
        assertFalse(granted.acknowledges(viewing, virtual, control = true))
        assertFalse(granted.copy(launchID = "replacement").acknowledges(viewing, physical, control = true))
    }

    @Test fun thumbnailFocusKeepsMirrorAcrossItsIntermediateWaitingList() {
        val mirror = ViewerModes.Mirror(listOf(ViewerModes.Display(physical, "Main"),
            ViewerModes.Display(virtual, "Virtual")), physical, true, scope)
        val state = ViewerModes.State(generation, setOf("mirror", "windows"), "mirror", null, mirror)
        val shown = requireNotNull(WindowList.parse("""{"macName":"Fixture Mac","windows":[],
            "active":{"desktop":{}},"scopedWindow":true}""".toByteArray())).copy(
                viewerModes = state, launchID = viewing.launchID)
        val before = requireNotNull(MirrorCapture.from(shown))
        val wait = MirrorFocusWait(before)
        assertTrue(wait.retain(shown)) // The host clears a prior note before it retargets.
        assertFalse(wait.waiting)
        val paused = shown.copy(active = Source.None, viewerModes = state.copy(active = null, mirror = null))
        assertTrue(wait.retain(paused))
        assertTrue(wait.waiting)
        assertNull(MirrorCapture.from(paused))
        val destination = shown.copy(viewerModes = state.copy(mirror = mirror.copy(display = virtual)))
        assertFalse(wait.retain(destination))
        val after = requireNotNull(MirrorCapture.from(destination))
        assertFalse(acceptsMirrorPresentation(before.picture, after, 10, 10, codecCurrent = true, foreground = true))
        assertTrue(acceptsMirrorPresentation(after.picture, after, 10, 10, codecCurrent = true, foreground = true))
    }

    @Test fun thumbnailWaitEndsOnFailureLockPeerReplacementOrAnotherMode() {
        val state = ViewerModes.State(generation, setOf("mirror", "windows", "terminal"), null, null)
        val pending = requireNotNull(WindowList.parse("""{"macName":"Fixture Mac","windows":[],
            "active":{"none":{}},"scopedWindow":true}""".toByteArray())).copy(
                viewerModes = state, launchID = viewing.launchID)
        for (replacement in listOf(pending.copy(locked = true), pending.copy(offConsole = true),
            pending.copy(launchID = "replacement"), pending.copy(scopedWindow = false),
            pending.copy(viewerModes = state.copy(note = "Window unavailable")),
            pending.copy(viewerModes = state.copy(active = "windows")),
            pending.copy(viewerModes = state.copy(active = "terminal")),
            pending.copy(viewerModes = state.copy(offered = setOf("windows"))))) {
            val wait = MirrorFocusWait(viewing)
            assertTrue(wait.retain(pending))
            assertFalse(wait.retain(replacement))
        }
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
        assertTrue(acceptsMirrorPresentation(presented.picture, presented, 10, 10, codecCurrent = true, foreground = true))
        assertFalse(acceptsMirrorPresentation(presented.picture, presented, 10, 10, codecCurrent = false, foreground = true))
        assertFalse(acceptsMirrorPresentation(presented.picture, presented, 10, 10, codecCurrent = true, foreground = false))
        assertFalse(acceptsMirrorPresentation(viewing.picture, viewing, 10, 10, codecCurrent = true, foreground = true))
        val nextSpace = presented.copy(space = "2")
        assertTrue(presented.sameControlGrant(nextSpace))
        for (next in listOf(presented.copy(display = virtual), presented.copy(generation = "replacement"), viewing, nextSpace)) {
            assertFalse(acceptsMirrorPresentation(presented.picture, next, 10, 10, codecCurrent = true, foreground = true))
        }
        val stableViewing = viewing.copy(pictureScope = "ffffffff-ffff-4fff-8fff-ffffffffffff")
        val stableControl = requireNotNull(MirrorCapture.from(list.copy(viewerModes = state.copy(generation = "replacement",
            mirror = mirror.copy(pictureScope = stableViewing.pictureScope)))))
        assertEquals(stableViewing.picture, stableControl.picture)
        assertTrue(stableControl.acknowledges(stableViewing, physical, control = true))
        assertFalse(acceptsMirrorPresentation(stableViewing.picture, stableControl, 9, 10, codecCurrent = true, foreground = true))
        assertTrue(acceptsMirrorPresentation(stableViewing.picture, stableControl, 10, 10, codecCurrent = true, foreground = true))
        assertFalse(stableControl.sameControlGrant(stableControl.copy(controlScope = generation)))
        assertTrue(stableControl.sameControlGrant(stableControl.copy(generation = generation)))
        assertTrue(stableControl.canCarryPresentation(stableControl.copy(generation = generation)))
        assertFalse(stableControl.canCarryPresentation(stableControl.copy(space = "2")))
        assertFalse(stableControl.canCarryPresentation(stableControl.copy(controlScope = generation)))
        val paused = stableControl.copy(generation = generation, inputPaused = true)
        assertTrue(stableControl.canCarryPresentation(paused))
        assertTrue(paused.canCarryPresentation(paused.copy(generation = "replacement")))
        assertFalse(paused.canCarryPresentation(stableControl))
        assertNull(MirrorCapture.from(list.copy(locked = true)))
        assertNull(MirrorCapture.from(list.copy(offConsole = true)))
    }
}
