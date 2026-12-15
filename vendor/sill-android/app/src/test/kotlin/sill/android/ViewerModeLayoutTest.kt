package sill.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE)
class ViewerModeLayoutTest {
    @Test fun tabsDefaultToTilesAndRememberAListPreferenceAcrossPickers() {
        val context = RuntimeEnvironment.getApplication()
        val first = Store(context)
        assertTrue(first.viewerModeTiles)

        first.viewerModeTiles = false
        val reopened = Store(context)
        assertFalse(reopened.viewerModeTiles)
        reopened.viewerModeTiles = true
        assertTrue(Store(context).viewerModeTiles)
    }

    @Test fun narrowRailsKeepTheTileMinimumRatherThanSqueezingTitles() {
        assertEquals(144, viewerModeTileWidth(448, minimum = 132, gap = 8))
        assertEquals(132, viewerModeTileWidth(310, minimum = 132, gap = 8))
        assertEquals(198, viewerModeTileWidth(448, minimum = 198, gap = 8))
    }
}
