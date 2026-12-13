package sill.protocol

import kotlin.math.PI
import kotlin.test.Test
import kotlin.test.assertEquals

/** A stylus's Android orientation in the Mac's azimuth frame. */
class PenAxesTest {
    @Test fun azimuthStatesBothFrames() {
        // Android measures from "up": 0 is up, π/2 right, π down, -π/2 left. The Mac measures from
        // +x: 0 is right, π/2 toward the user (down), -π/2 away (up).
        assertEquals(-PI / 2, PenAxes.azimuth(0.0), 1e-12, "Android up (0) is up in the Mac's frame (-π/2)")
        assertEquals(0.0, PenAxes.azimuth(PI / 2), 1e-12, "Android right (π/2) is +x (0)")
        assertEquals(PI / 2, PenAxes.azimuth(PI), 1e-12, "Android down (π) is toward the user (π/2)")
        assertEquals(-PI, PenAxes.azimuth(-PI / 2), 1e-12, "Android left (-π/2) is -x (-π)")
    }
}
