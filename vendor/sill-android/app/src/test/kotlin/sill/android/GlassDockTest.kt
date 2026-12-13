package sill.android

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The glass dock renders for an app window and not for full-screen or full-window. */
class GlassDockTest {
    @Test fun fullScreenMirrorHidesTheDock() {
        assertFalse(GlassDock.renders(fullScreenMirror = true, appWindow = false))
        assertFalse(GlassDock.renders(fullScreenMirror = true, appWindow = true))
    }

    @Test fun appWindowKeepsTheDock() {
        assertTrue(GlassDock.renders(fullScreenMirror = false, appWindow = true))
    }

    @Test fun aDesktopThatIsNotAnAppWindowHasNoDock() {
        assertFalse(GlassDock.renders(fullScreenMirror = false, appWindow = false))
    }
}
