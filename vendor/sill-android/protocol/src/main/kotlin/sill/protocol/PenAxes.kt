package sill.protocol

/** A stylus's angles from Android's axes into the frame the Mac reads them in. */
object PenAxes {
    /**
     * The azimuth in the Mac's frame, from a stylus's AXIS_ORIENTATION. Android measures it from
     * "up": 0 points up, +π/2 right, ±π down. `PenTablet.tilt` reads azimuth from +x: 0 is right and
     * +π/2 toward the user, so the angle turns by −π/2. Up stays up (−π/2), right stays right (0).
     */
    fun azimuth(orientation: Double): Double = orientation - Math.PI / 2
}
