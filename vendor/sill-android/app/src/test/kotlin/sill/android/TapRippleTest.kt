package sill.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class TapRippleTest {
    @Test fun ringStartsSmallAndFadesOut() {
        assertEquals(0f, TapRipple.progress(0), 0f)
        assertEquals(0.5f, TapRipple.progress(TapRipple.DURATION_MS / 2), 0.001f)
        assertEquals(1f, TapRipple.progress(TapRipple.DURATION_MS), 0f)
        assertEquals(1f, TapRipple.progress(TapRipple.DURATION_MS + 40), 0f)
        assertTrue(TapRipple.radiusPx(0, 2f) < TapRipple.radiusPx(TapRipple.DURATION_MS / 2, 2f))
        assertEquals(12f, TapRipple.radiusPx(0, 2f), 0.01f)
        assertTrue(TapRipple.alpha(0) > TapRipple.alpha(TapRipple.DURATION_MS / 2))
        assertEquals(0, TapRipple.alpha(TapRipple.DURATION_MS))
    }
}
