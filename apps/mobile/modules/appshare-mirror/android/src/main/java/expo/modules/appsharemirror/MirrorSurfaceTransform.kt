package expo.modules.appsharemirror

/**
 * The numbers behind the mirror surface's TextureView matrix, kept pure so
 * the per-sample path is testable off device. One instance is reused: a
 * sample writes its values and allocates nothing.
 *
 * [compute] also answers whether the transform actually changed. The pinch
 * runs at the touch rate, often several samples inside one display frame:
 * applying an identical matrix again would only invalidate the surface a
 * second time for the same pixels.
 */
internal class MirrorSurfaceTransform {
  enum class Change { UNCHANGED, CHANGED, INVALID }

  var scaleX = 1f
    private set
  var scaleY = 1f
    private set
  var centerX = 0f
    private set
  var centerY = 0f
    private set
  var translateX = 0f
    private set
  var translateY = 0f
    private set
  private var valid = false

  fun compute(
    pane: MirrorGeometry.Size,
    picture: MirrorGeometry.Size?,
    zoom: Double,
    panX: Double,
    panY: Double,
    density: Float,
  ): Change {
    if (picture == null || !MirrorGeometry.isDrawable(pane, picture)) {
      val wasValid = valid
      valid = false
      return if (wasValid) Change.INVALID else Change.UNCHANGED
    }
    val fit = MirrorGeometry.fitScale(pane, picture)
    // TextureView stretches the picture to the view by default; scale that
    // default by the drawn size in dp over the pane.
    val nextScaleX = (picture.width * fit * zoom / pane.width).toFloat()
    val nextScaleY = (picture.height * fit * zoom / pane.height).toFloat()
    // The parent receives its new size before the match-parent TextureView.
    // Both the scale and its pivot must use the new pane.
    val nextCenterX = (pane.width * density / 2).toFloat()
    val nextCenterY = (pane.height * density / 2).toFloat()
    val nextTranslateX = (panX * density).toFloat()
    val nextTranslateY = (panY * density).toFloat()
    val changed = !valid || nextScaleX != scaleX || nextScaleY != scaleY ||
      nextCenterX != centerX || nextCenterY != centerY ||
      nextTranslateX != translateX || nextTranslateY != translateY
    scaleX = nextScaleX
    scaleY = nextScaleY
    centerX = nextCenterX
    centerY = nextCenterY
    translateX = nextTranslateX
    translateY = nextTranslateY
    valid = true
    return if (changed) Change.CHANGED else Change.UNCHANGED
  }
}
