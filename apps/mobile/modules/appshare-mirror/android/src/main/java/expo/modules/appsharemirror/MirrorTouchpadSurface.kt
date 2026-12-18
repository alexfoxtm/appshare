package expo.modules.appsharemirror

/**
 * The Flex control surface's sample mapping: touchpad-local dp to frame
 * fractions. Pure, so the JVM suite holds the geometry without a view.
 */
object MirrorTouchpadSurface {
  /**
   * One relative sample: both axes divide by the surface's width, so a
   * diagonal stroke moves the pointer the same distance whatever the
   * surface's shape, and a full-width swipe is one frame.
   */
  fun relative(point: MirrorGeometry.Point, width: Double): MirrorGeometry.Point? {
    if (!width.isFinite() || width <= 0.0) return null
    if (!point.x.isFinite() || !point.y.isFinite()) return null
    return MirrorGeometry.Point(point.x / width, point.y / width)
  }
}
