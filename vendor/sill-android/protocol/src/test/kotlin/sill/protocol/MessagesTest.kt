package sill.protocol

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

/** Kind 8's pen fields and the host's pointer-tilt advertisement. */
class MessagesTest {
    @Test fun pointerWithoutPenIsUnchanged() {
        assertEquals("""{"pointer":{"_0":"move","x":0.5,"y":0.25}}""",
            Json.write(Input.pointer(PointerAction.MOVE, 0.5, 0.25)))
    }

    @Test fun pointerWithPen() {
        val pen = Input.pen(pressure = 0.4, altitude = 1.2, azimuth = 0.3)
        assertEquals("""{"pointer":{"_0":"leftDown","x":0.5,"y":0.25,"pen":{"p":0.4,"alt":1.2,"az":0.3}}}""",
            Json.write(Input.pointer(PointerAction.LEFT_DOWN, 0.5, 0.25, pen)))
    }

    @Test fun penOmitsWhatTheDeviceDidNotReport() {
        assertEquals("""{"p":0.5}""", Json.write(Input.pen(0.5, null, null)))
        assertEquals("""{}""", Json.write(Input.pen(null, null, null)))
    }

    @Test fun windowListPointerTilt() {
        val list = WindowList.parse("""{"macName":"Mac","windows":[],"active":{"desktop":{}},"pointerTilt":1}""".toByteArray())
        assertEquals(PointerTilt.GENERATION, list?.pointerTilt)
        val old = WindowList.parse("""{"macName":"Mac","windows":[],"active":{"desktop":{}}}""".toByteArray())
        assertNull(old?.pointerTilt)
    }
}
