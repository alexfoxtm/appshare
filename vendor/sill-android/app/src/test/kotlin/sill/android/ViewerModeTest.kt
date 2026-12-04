package sill.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.Source
import sill.protocol.ViewerModes
import sill.protocol.WindowList

class ViewerModeTest {
    private fun list(extra: String) = requireNotNull(WindowList.parse(
        """{"macName":"Fixture Mac","windows":[],"active":{"none":{}},$extra}""".toByteArray(),
    ))

    @Test fun pairedLandingOffersModesFromTheMacOrTheScopedLegacyPicker() {
        val modern = list(""""scopedWindow":true,"viewerModes":{
            "generation":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","offered":["mirror","terminal"]}""")
        val legacy = list(""""scopedWindow":true,"windowPicker":{"version":1,"state":"available"}""")
        assertEquals(setOf(ViewerMode.MIRROR, ViewerMode.TERMINAL),
            offeredViewerModes(modern, paired = true, negotiated = true))
        assertEquals(setOf(ViewerMode.WINDOWS), offeredViewerModes(legacy, paired = true, negotiated = false))
        assertTrue(offeredViewerModes(legacy, paired = true, negotiated = true).isEmpty())
    }

    @Test fun missingPairingLockAndLegacyDesktopCannotExposeMirrorOrTerminal() {
        val legacyDesktop = list(""""scopedWindow":false""")
        val locked = list(""""scopedWindow":true,"locked":true,"viewerModes":{
            "generation":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","offered":["mirror","terminal"]}""")
        assertTrue(offeredViewerModes(legacyDesktop, paired = true, negotiated = false).isEmpty())
        assertTrue(offeredViewerModes(locked, paired = true, negotiated = true).isEmpty())
        assertTrue(offeredViewerModes(locked.copy(locked = false), paired = false, negotiated = true).isEmpty())
        assertTrue(offeredViewerModes(locked.copy(locked = false, scopedWindow = false),
            paired = true, negotiated = true).isEmpty())
    }

    @Test fun appInputAndClipboardGateFollowTheCurrentAcknowledgedWindowsMode() {
        val windows = list(""""scopedWindow":true""").copy(active = Source.Window(1))
        val offer = ViewerModes.State("aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa", setOf("windows", "mirror"), "windows", null)
        assertTrue(permitsAppWindowInput(ViewerMode.WINDOWS, windows, pending = false, negotiated = false))
        val acknowledged = windows.copy(viewerModes = offer)
        assertTrue(permitsAppWindowInput(ViewerMode.WINDOWS, acknowledged, pending = false, negotiated = true))
        assertFalse(permitsAppWindowInput(ViewerMode.WINDOWS, acknowledged, pending = true, negotiated = true))
        val mirror = acknowledged.copy(active = Source.Desktop, viewerModes = offer.copy(active = "mirror"))
        assertFalse(permitsAppWindowInput(ViewerMode.WINDOWS, mirror, pending = false, negotiated = true))
        assertFalse(permitsAppWindowInput(ViewerMode.MIRROR, mirror, pending = false, negotiated = true))
        assertFalse(permitsAppWindowInput(ViewerMode.WINDOWS, windows, pending = false, negotiated = true))
    }
}
