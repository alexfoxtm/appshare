package expo.modules.appsharemirror

import kotlin.math.roundToInt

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

  /** False while there is no picture: the matrix to draw is the identity. */
  var valid = false
    private set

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

/**
 * Keeps the SurfaceTexture's default buffer at the decoder's presentation
 * rect, the size of the picture in stream pixels.
 *
 * TextureView is match-parent here, so the framework drives that default to
 * its own pixel size when the surface is created and again on every size
 * change - a fold or unfold, a rotation, a split-screen move. The mirror
 * transform assumes the opposite: the texture is exactly the picture, because
 * [MirrorSurfaceTransform] maps picture pixels onto the pane. A pane-sized
 * buffer leaves the picture inside a larger texture, so Fill draws bars and
 * every touch fraction is off by the same ratio.
 *
 * Pure and stateful only to answer whether a platform call is needed:
 * [next] returns null for a repeated state, so the per-sample transform path
 * never touches the SurfaceTexture twice for the same size.
 */
internal class MirrorPresentationBuffer {
  data class Size(val width: Int, val height: Int)

  private var applied: Size? = null

  /** The presentation rect of [picture], or null when it is not drawable. */
  fun presentationSize(picture: MirrorGeometry.Size?): Size? {
    if (picture == null) return null
    if (!picture.width.isFinite() || !picture.height.isFinite()) return null
    if (picture.width < 1.0 || picture.height < 1.0) return null
    if (picture.width > Int.MAX_VALUE || picture.height > Int.MAX_VALUE) return null
    val width = picture.width.roundToInt()
    val height = picture.height.roundToInt()
    if (width < 1 || height < 1) return null
    return Size(width, height)
  }

  /**
   * The size to set now, or null for no call. [viewResized] is true right
   * after TextureView reset the default to the view's pixel size: the same
   * presentation size must be written again or the reset wins.
   */
  fun next(picture: MirrorGeometry.Size?, viewResized: Boolean): Size? {
    val wanted = presentationSize(picture)
    val changed = wanted != applied
    applied = wanted
    if (wanted == null) return null
    return if (changed || viewResized) wanted else null
  }
}

/**
 * Where a changed transform goes: the TextureView in production, a counter in
 * tests. A duplicate never reaches it - [MirrorTransformDriver] decides first.
 */
internal interface MirrorTransformTarget {
  /** Draws [transform], already known to differ from the last drawn one. */
  fun draw(transform: MirrorSurfaceTransform)

  /** Marks the surface dirty so the drawn transform reaches the next frame. */
  fun invalidate()
}

/**
 * The per-sample draw decision: compute, then draw and invalidate only when
 * the transform changed. A sample repeating the shown transform is a no-op,
 * and losing the picture draws identity exactly once.
 */
internal class MirrorTransformDriver(private val target: MirrorTransformTarget) {
  private val transform = MirrorSurfaceTransform()

  fun apply(
    pane: MirrorGeometry.Size,
    picture: MirrorGeometry.Size?,
    zoom: Double,
    panX: Double,
    panY: Double,
    density: Float,
  ) {
    when (transform.compute(pane, picture, zoom, panX, panY, density)) {
      MirrorSurfaceTransform.Change.UNCHANGED -> Unit
      MirrorSurfaceTransform.Change.CHANGED,
      MirrorSurfaceTransform.Change.INVALID,
      -> {
        target.draw(transform)
        // setTransform only invalidates the parent; the surface itself is
        // marked dirty here so the new matrix is never left waiting.
        target.invalidate()
      }
    }
  }
}
