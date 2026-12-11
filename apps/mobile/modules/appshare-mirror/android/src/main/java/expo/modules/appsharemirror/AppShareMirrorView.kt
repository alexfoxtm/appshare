package expo.modules.appsharemirror

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.MotionEvent
import expo.modules.kotlin.AppContext
import expo.modules.kotlin.viewevent.EventDispatcher
import expo.modules.kotlin.views.ExpoView
import kotlin.math.abs
import kotlin.math.hypot

/**
 * The native view that draws the picture and takes touches (§4.4). Its
 * bounds are the pane. The native side owns the pinch: JavaScript is not in
 * the gesture loop, it hears the result in `onViewportChange`.
 *
 * Touches: one finger is the Mac's (tap, hold, drag). Two fingers are a
 * pinch when their spacing changes more than their midpoint moves, and the
 * Mac's scroll otherwise — decided once per stroke, and the stroke stays
 * classified until the last finger lifts. Three fingers cancel the pinch,
 * put the zoom back where the stroke found it, and stay latched until every
 * finger lifts. Every touch that goes to the Mac is mapped back through the
 * zoom and pan first.
 */
class AppShareMirrorView(context: Context, appContext: AppContext) : ExpoView(context, appContext) {
  private val onViewportChange by EventDispatcher()
  private val onPictureReady by EventDispatcher()

  var startAt: String = "fit"
    set(value) {
      field = if (value == "cover") "cover" else "fit"
    }
  var pinchEnabled: Boolean = true

  private val session: MirrorSession get() = MirrorSessionStore.session
  private val mainHandler = Handler(Looper.getMainLooper())

  private var pane = MirrorGeometry.Size.ZERO
  private var picture: MirrorGeometry.Size? = null
  private var target = MirrorSession.ShareTarget.SCREEN
  private var zoom = MirrorGeometry.MIN_ZOOM
  private var pan = MirrorGeometry.Point.ZERO
  private var gesture = "idle"

  private var didDeliverInitial = false
  private var appliedFrameId = -1
  private var strokeMode = StrokeMode.NONE
  private var strokeZoom = MirrorGeometry.MIN_ZOOM
  private var strokePan = MirrorGeometry.Point.ZERO
  private var strokeSpacing = 0.0
  private var strokeMidX = 0.0
  private var strokeMidY = 0.0
  private var lastSpacing = 0.0
  private var lastMidX = 0.0
  private var lastMidY = 0.0
  private var lastMoveEmit = 0L
  private var holdRunnable: Runnable? = null
  private var holdFired = false
  private var downX = 0.0
  private var downY = 0.0

  private enum class StrokeMode { NONE, POINTER, PINCH, SCROLL, CANCELLED }

  private val density: Float get() = resources.displayMetrics.density

  private val coverZoom: Double get() {
    val picture = picture ?: return 1.0
    return MirrorGeometry.coverZoom(pane, picture)
  }
  private val ceilingZoom: Double get() = MirrorGeometry.maxZoom(coverZoom)

  // MARK: - Attach

  fun attach() {
    // Registration only. Nothing is applied or emitted here: the pane can
    // still be 0×0, and a cover computed now would stick at 1 under the
    // fit-first rule. The first real layout delivers once, in order.
    session.onFirstFrame = { id, size, target ->
      if (pane.width > 0 && pane.height > 0) applyFirstFrame(id, size, target)
    }
    session.onPictureSizeChanged = { id, size -> applyPictureSizeChanged(id, size) }
    session.onShareEnded = { clearPicture() }
  }

  fun detach() {
    session.onFirstFrame = null
    session.onPictureSizeChanged = null
    session.onShareEnded = null
  }

  override fun onAttachedToWindow() {
    super.onAttachedToWindow()
    attach()
  }

  override fun onDetachedFromWindow() {
    detach()
    super.onDetachedFromWindow()
  }

  // MARK: - State

  private fun applyFirstFrame(id: Int, size: MirrorGeometry.Size, target: MirrorSession.ShareTarget) {
    // Discarded when the share ended or was replaced while this callback was
    // queued: the session no longer holds this frame.
    if (session.lastFrame?.first != id) return
    if (!MirrorGeometry.isDrawable(pane, size)) return
    appliedFrameId = id
    picture = size
    this.target = target
    // A window share always starts at fit and ignores `startAt`; a screen
    // share starts at `startAt`. Read once here, never on rotation (§5.5).
    zoom = if (target == MirrorSession.ShareTarget.WINDOW || startAt == "fit") {
      MirrorGeometry.MIN_ZOOM
    } else {
      MirrorGeometry.coverZoom(pane, size)
    }
    pan = MirrorGeometry.Point.ZERO
    gesture = "idle"
    sendViewportChange()
    post {
      onPictureReady(
        mapOf("picture" to mapOf("width" to size.width, "height" to size.height)),
      )
    }
  }

  /**
   * A later frame of the same share changed size (§5.5): the current zoom
   * and pan are kept under the new range. The new size is published with
   * the viewport; readiness is not replayed.
   */
  fun applyPictureSizeChanged(id: Int, size: MirrorGeometry.Size) {
    if (session.lastFrame?.first != id || picture == null) return
    val resolved = resolveGeometry(pane, size, coverZoom, pane)
    picture = size
    zoom = resolved.zoom
    pan = resolved.pan
    sendViewportChange()
  }

  private fun clearPicture() {
    picture = null
    zoom = MirrorGeometry.MIN_ZOOM
    pan = MirrorGeometry.Point.ZERO
    gesture = "idle"
    strokeMode = StrokeMode.NONE
    cancelHold()
    post { sendViewportChange() }
  }

  // MARK: - Viewport

  fun currentViewport(): Map<String, Any> {
    val picture = picture
    if (picture == null || !MirrorGeometry.isDrawable(pane, picture)) {
      return mapOf(
        "pictureReady" to false, "zoom" to 1.0, "minZoom" to 1,
        "coverZoom" to 1.0, "maxZoom" to MirrorGeometry.MAGNIFY,
        "canZoom" to false, "pan" to mapOf("x" to 0.0, "y" to 0.0),
        "pane" to mapOf("width" to pane.width, "height" to pane.height),
        "picture" to mapOf("width" to 0.0, "height" to 0.0),
        "fitted" to mapOf("width" to 0.0, "height" to 0.0),
        "visible" to mapOf("x" to 0.0, "y" to 0.0, "width" to 0.0, "height" to 0.0),
        "isFit" to false, "isCover" to false, "fitAvailable" to false,
        "gesture" to gesture,
      )
    }
    val cover = MirrorGeometry.coverZoom(pane, picture)
    val ceiling = MirrorGeometry.maxZoom(cover)
    val clamped = MirrorGeometry.clampZoom(zoom, ceiling)
    val fitted = MirrorGeometry.fittedSize(pane, picture)
    val settledPan = if (clamped == MirrorGeometry.MIN_ZOOM) {
      MirrorGeometry.Point.ZERO
    } else {
      MirrorGeometry.clampPan(pan, MirrorGeometry.panLimits(pane, fitted, clamped))
    }
    val drawnWidth = fitted.width * clamped
    val drawnHeight = fitted.height * clamped
    val left = pane.width / 2 - drawnWidth / 2 + settledPan.x
    val top = pane.height / 2 - drawnHeight / 2 + settledPan.y
    val shownLeft = maxOf(0.0, left)
    val shownTop = maxOf(0.0, top)
    val shownRight = minOf(pane.width, left + drawnWidth)
    val shownBottom = minOf(pane.height, top + drawnHeight)
    return mapOf(
      "pictureReady" to true, "zoom" to clamped, "minZoom" to 1,
      "coverZoom" to cover, "maxZoom" to ceiling, "canZoom" to true,
      "pan" to mapOf("x" to settledPan.x, "y" to settledPan.y),
      "pane" to mapOf("width" to pane.width, "height" to pane.height),
      "picture" to mapOf("width" to picture.width, "height" to picture.height),
      "fitted" to mapOf("width" to fitted.width, "height" to fitted.height),
      "visible" to mapOf(
        "x" to ((shownLeft - left) / drawnWidth).coerceIn(0.0, 1.0),
        "y" to ((shownTop - top) / drawnHeight).coerceIn(0.0, 1.0),
        "width" to ((shownRight - shownLeft) / drawnWidth).coerceIn(0.0, 1.0),
        "height" to ((shownBottom - shownTop) / drawnHeight).coerceIn(0.0, 1.0),
      ),
      "isFit" to (clamped == MirrorGeometry.MIN_ZOOM),
      "isCover" to (clamped == cover),
      // No threshold in it: the pan limits at zoom 1 are zero on both axes,
      // so `zoom > 1` covers every moved picture too (§4.4).
      "fitAvailable" to (clamped > MirrorGeometry.MIN_ZOOM),
      "gesture" to gesture,
    )
  }

  private fun sendViewportChange() {
    onViewportChange(currentViewport())
  }

  /**
   * Intermediate pinch moves go out at most 30 times a second (§4.4).
   * Classification and settle events stay immediate.
   */
  private fun sendViewportChangeThrottled() {
    val now = SystemClock.uptimeMillis()
    if (now - lastMoveEmit < 1000 / 30) return
    lastMoveEmit = now
    sendViewportChange()
  }

  // MARK: - Commands

  fun fit(): Map<String, Any> {
    if (picture == null) return currentViewport()
    zoom = MirrorGeometry.MIN_ZOOM
    pan = MirrorGeometry.Point.ZERO
    gesture = "idle"
    sendViewportChange()
    return currentViewport()
  }

  fun setZoom(zoom: Double, anchor: MirrorGeometry.Point?): Map<String, Any> {
    val picture = picture
    if (picture == null || !MirrorGeometry.isDrawable(pane, picture)) {
      throw MirrorModuleError("noPicture", "There is no picture to zoom.")
    }
    val ceiling = MirrorGeometry.maxZoom(coverZoom)
    val next = MirrorGeometry.clampZoom(zoom, ceiling)
    if (next == MirrorGeometry.MIN_ZOOM) {
      this.zoom = next
      pan = MirrorGeometry.Point.ZERO
    } else {
      val fitted = MirrorGeometry.fittedSize(pane, picture)
      val at = anchor ?: MirrorGeometry.Point(pane.width / 2, pane.height / 2)
      // A set about an anchor is a pinch whose midpoint never moved (§5.4).
      val step = MirrorGeometry.pinchStep(
        this.zoom, pan, pane, fitted, ceiling, from = at, to = at, factor = next / this.zoom,
      )
      this.zoom = next
      pan = step.pan
    }
    sendViewportChange()
    return currentViewport()
  }

  fun zoomBy(factor: Double, anchor: MirrorGeometry.Point?): Map<String, Any> {
    if (picture == null) throw MirrorModuleError("noPicture", "There is no picture to zoom.")
    return setZoom(zoom * factor, anchor)
  }

  // MARK: - Layout (§5.5)

  override fun onSizeChanged(width: Int, height: Int, oldWidth: Int, oldHeight: Int) {
    super.onSizeChanged(width, height, oldWidth, oldHeight)
    val next = MirrorGeometry.Size(width / density.toDouble(), height / density.toDouble())
    if (next != pane) paneDidChange(next)
    maybeDeliverInitial()
  }

  /**
   * The initial delivery, once and in order: the viewport, then the picture
   * event when a frame of the current share is already drawn — with no new
   * frame needed. Waits for real bounds: a cached frame applied to a 0×0
   * pane would compute a cover of 1, and the fit-first rule would keep it.
   */
  private fun maybeDeliverInitial() {
    if (didDeliverInitial) return
    if (pane.width <= 0 || pane.height <= 0) return
    didDeliverInitial = true
    val last = session.lastFrame
    if (last != null && last.first != appliedFrameId) {
      applyFirstFrame(last.first, last.second, last.third)
    } else {
      sendViewportChange()
    }
  }

  private fun paneDidChange(next: MirrorGeometry.Size) {
    val picture = picture
    val oldCover = picture?.let { MirrorGeometry.coverZoom(pane, it) }
    val oldPane = pane
    pane = next
    if (picture == null || !MirrorGeometry.isDrawable(next, picture)) {
      // No drawable picture: keep the zoom and pan untouched. A pane change
      // still goes out when connected (§6); the composer drops empty panes.
      if (picture == null) {
        session.paneDidChange(next, fps = 60, localCursor = true)
      }
      sendViewportChange()
      return
    }
    val resolved = resolveGeometry(next, picture, oldCover, oldPane)
    zoom = resolved.zoom
    pan = resolved.pan
    sendViewportChange()
    // A pane change sends the Mac its new size and nothing else (§6).
    session.paneDidChange(next, fps = 60, localCursor = true)
  }

  /**
   * §5.5 for a new pane, a new picture, or both. Fit first: a view at zoom
   * 1 stays fitted, even when the shapes matched and zoom 1 was also the
   * cover. Cover only from above fit. Anything else keeps its value, held
   * to the new range. The pan scales with the pane and is held to the new
   * limits.
   */
  private fun resolveGeometry(
    pane: MirrorGeometry.Size,
    picture: MirrorGeometry.Size,
    oldCover: Double?,
    oldPane: MirrorGeometry.Size,
  ): MirrorGeometry.ZoomStep {
    val cover = MirrorGeometry.coverZoom(pane, picture)
    val ceiling = MirrorGeometry.maxZoom(cover)
    val fitted = MirrorGeometry.fittedSize(pane, picture)
    val scaleX = if (oldPane.width > 0) pane.width / oldPane.width else 1.0
    val scaleY = if (oldPane.height > 0) pane.height / oldPane.height else 1.0
    val scaled = MirrorGeometry.Point(pan.x * scaleX, pan.y * scaleY)
    if (zoom == MirrorGeometry.MIN_ZOOM) {
      return MirrorGeometry.ZoomStep(MirrorGeometry.MIN_ZOOM, MirrorGeometry.Point.ZERO)
    }
    if (oldCover != null && zoom == oldCover) {
      return MirrorGeometry.ZoomStep(
        cover,
        MirrorGeometry.clampPan(scaled, MirrorGeometry.panLimits(pane, fitted, cover)),
      )
    }
    val kept = MirrorGeometry.clampZoom(zoom, ceiling)
    if (kept == MirrorGeometry.MIN_ZOOM) {
      return MirrorGeometry.ZoomStep(kept, MirrorGeometry.Point.ZERO)
    }
    return MirrorGeometry.ZoomStep(
      kept,
      MirrorGeometry.clampPan(scaled, MirrorGeometry.panLimits(pane, fitted, kept)),
    )
  }

  // MARK: - Touches

  override fun onTouchEvent(event: MotionEvent): Boolean {
    when (event.actionMasked) {
      MotionEvent.ACTION_DOWN -> {
        if (strokeMode == StrokeMode.CANCELLED) return true // latched until every finger lifts
        strokeMode = StrokeMode.POINTER
        strokeZoom = zoom
        strokePan = pan
        beginPointer(event.getX(0) / density.toDouble(), event.getY(0) / density.toDouble())
      }
      MotionEvent.ACTION_POINTER_DOWN -> {
        if (strokeMode == StrokeMode.CANCELLED) return true
        if (event.pointerCount == 2) {
          if (strokeMode != StrokeMode.PINCH) {
            strokeMode = StrokeMode.NONE // decided on the first move
            strokeZoom = zoom
            strokePan = pan
          }
          // A second finger back down mid-pinch re-baselines the spacing and
          // midpoint. The stroke stays classified; no new began event.
          rebaselineTwoFinger(event)
        } else {
          cancelStroke()
        }
      }
      MotionEvent.ACTION_MOVE -> when {
        event.pointerCount == 2 && strokeMode == StrokeMode.NONE -> {
          // Classify, then apply the first step from the landing baseline
          // so the classifying move already zooms.
          if (classifyTwoFinger(event) == StrokeMode.PINCH && strokeSpacing > 0) {
            val (spacingNow, midX, midY) = twoFinger(event)
            applyPinchStep(strokeMidX, strokeMidY, midX, midY, spacingNow / strokeSpacing)
            lastSpacing = spacingNow
            lastMidX = midX
            lastMidY = midY
          }
        }
        event.pointerCount == 2 && strokeMode == StrokeMode.PINCH -> applyTwoFingerMove(event)
        event.pointerCount == 2 && strokeMode == StrokeMode.SCROLL -> sendTwoFingerScroll(event)
        event.pointerCount == 1 && strokeMode == StrokeMode.POINTER -> movePointer(
          event.getX(0) / density.toDouble(), event.getY(0) / density.toDouble(),
        )
        // CANCELLED, or the single finger of a stroke that stays classified
        // as a pinch: ignored until the second finger returns or lifts.
        else -> Unit
      }
      MotionEvent.ACTION_UP -> liftTransition(
        remaining = 0,
        liftedX = event.getX(0) / density.toDouble(),
        liftedY = event.getY(0) / density.toDouble(),
      )
      MotionEvent.ACTION_CANCEL -> liftTransition(remaining = 0, liftedX = null, liftedY = null)
      MotionEvent.ACTION_POINTER_UP -> liftTransition(
        remaining = event.pointerCount - 1,
        liftedX = null,
        liftedY = null,
      )
    }
    return true
  }

  private fun pointerIndex(event: MotionEvent, index: Int): MirrorGeometry.Point =
    MirrorGeometry.Point(event.getX(index) / density.toDouble(), event.getY(index) / density.toDouble())

  private fun rebaselineTwoFinger(event: MotionEvent) {
    val (spacing, midX, midY) = twoFinger(event)
    strokeSpacing = spacing
    strokeMidX = midX
    strokeMidY = midY
    lastSpacing = spacing
    lastMidX = midX
    lastMidY = midY
  }

  private fun classifyTwoFinger(event: MotionEvent): StrokeMode {
    val (spacingNow, midX, midY) = twoFinger(event)
    val moved = hypot(midX - strokeMidX, midY - strokeMidY)
    val spread = abs(spacingNow - strokeSpacing)
    // Two fingers are a pinch when their spacing changes more than their
    // midpoint moves, and the Mac's scroll otherwise — decided once per
    // stroke (§4.4).
    strokeMode = if (spread > moved && pinchEnabled) StrokeMode.PINCH else StrokeMode.SCROLL
    lastSpacing = spacingNow
    lastMidX = midX
    lastMidY = midY
    if (strokeMode == StrokeMode.PINCH) {
      gesture = "pinching"
      sendViewportChange()
    }
    return strokeMode
  }

  private fun applyPinchStep(fromX: Double, fromY: Double, toX: Double, toY: Double, factor: Double) {
    val fitted = picture?.let { MirrorGeometry.fittedSize(pane, it) }
      ?: MirrorGeometry.Size.ZERO
    val step = MirrorGeometry.pinchStep(
      zoom, pan, pane, fitted, ceilingZoom,
      from = MirrorGeometry.Point(fromX, fromY),
      to = MirrorGeometry.Point(toX, toY),
      factor = factor,
    )
    zoom = step.zoom
    pan = step.pan
    sendViewportChangeThrottled()
  }

  private fun applyTwoFingerMove(event: MotionEvent) {
    if (strokeMode != StrokeMode.PINCH || lastSpacing <= 0) return
    val (spacingNow, midX, midY) = twoFinger(event)
    applyPinchStep(lastMidX, lastMidY, midX, midY, spacingNow / lastSpacing)
    lastSpacing = spacingNow
    lastMidX = midX
    lastMidY = midY
  }

  private fun sendTwoFingerScroll(event: MotionEvent) {
    val (spacingNow, midX, midY) = twoFinger(event)
    sendScroll(lastMidX, lastMidY, midX, midY)
    lastSpacing = spacingNow
    lastMidX = midX
    lastMidY = midY
  }

  private fun twoFinger(event: MotionEvent): Triple<Double, Double, Double> {
    val first = pointerIndex(event, 0)
    val second = pointerIndex(event, 1)
    return Triple(hypot(second.x - first.x, second.y - first.y), (first.x + second.x) / 2, (first.y + second.y) / 2)
  }

  private fun liftTransition(remaining: Int, liftedX: Double?, liftedY: Double?) {
    if (remaining == 0) {
      if (strokeMode == StrokeMode.POINTER && liftedX != null && liftedY != null) {
        // A tap is down + up with no drag, so a stationary tap sends input.
        endPointer(liftedX, liftedY)
      }
      endStroke()
      return
    }
    if (remaining == 1) {
      when (strokeMode) {
        StrokeMode.PINCH -> Unit // Stays classified until the last lift,
        // then settles once. No reset: at 1.01 a one-finger lift must not
        // return the zoom to 1.
        StrokeMode.SCROLL, StrokeMode.NONE -> {
          endStroke()
          strokeMode = StrokeMode.POINTER
          strokeZoom = zoom
          strokePan = pan
        }
        StrokeMode.POINTER, StrokeMode.CANCELLED -> Unit
      }
    }
  }

  /**
   * Three fingers cancel the pinch, put the zoom back where the stroke found
   * it, and latch until every finger lifts (§5.4).
   */
  private fun cancelStroke() {
    zoom = strokeZoom
    pan = strokePan
    gesture = "idle"
    strokeMode = StrokeMode.CANCELLED
    cancelHold()
    sendViewportChange()
  }

  private fun endStroke() {
    val mode = strokeMode
    strokeMode = StrokeMode.NONE
    if (mode != StrokeMode.PINCH) {
      if (gesture != "idle") {
        gesture = "idle"
        sendViewportChange()
      }
      return
    }
    // Settle: below 1.02 to fit, 2% above the cover to the cover (§5.4).
    val settled = MirrorGeometry.settleZoom(zoom, coverZoom)
    zoom = settled
    val picture = picture
    if (settled == MirrorGeometry.MIN_ZOOM) {
      pan = MirrorGeometry.Point.ZERO
    } else if (picture != null) {
      val fitted = MirrorGeometry.fittedSize(pane, picture)
      pan = MirrorGeometry.clampPan(pan, MirrorGeometry.panLimits(pane, fitted, settled))
    }
    gesture = "idle"
    sendViewportChange()
  }

  // MARK: - Input (mapped back through zoom and pan; the caller converts nothing)

  private fun picturePixel(x: Double, y: Double): MirrorGeometry.Point? {
    val picture = picture ?: return null
    val fitted = MirrorGeometry.fittedSize(pane, picture)
    val drawnWidth = fitted.width * zoom
    val drawnHeight = fitted.height * zoom
    if (drawnWidth <= 0 || drawnHeight <= 0) return null
    val left = pane.width / 2 - drawnWidth / 2 + pan.x
    val top = pane.height / 2 - drawnHeight / 2 + pan.y
    return MirrorGeometry.Point(
      (x - left) / drawnWidth * picture.width,
      (y - top) / drawnHeight * picture.height,
    )
  }

  /** Positions in picture pixels per dp: the inverse picture transform for deltas. */
  private fun picturePerDp(): Double? {
    val picture = picture ?: return null
    val fit = MirrorGeometry.fitScale(pane, picture)
    if (fit <= 0 || zoom <= 0) return null
    return 1 / (fit * zoom)
  }

  private fun beginPointer(x: Double, y: Double) {
    downX = x
    downY = y
    holdFired = false
    cancelHold()
    val pixel = picturePixel(x, y) ?: return
    session.sendInput(MirrorInput.Pointer("down", pixel.x, pixel.y).payload())
    holdRunnable = Runnable {
      if (strokeMode == StrokeMode.POINTER && !holdFired) {
        holdFired = true
        picturePixel(x, y)?.let { at ->
          session.sendInput(MirrorInput.Pointer("hold", at.x, at.y).payload())
        }
      }
    }
    mainHandler.postDelayed(holdRunnable!!, 500)
  }

  private fun movePointer(x: Double, y: Double) {
    if (hypot(x - downX, y - downY) <= 8 && !holdFired) return
    cancelHold()
    val pixel = picturePixel(x, y) ?: return
    session.sendInput(MirrorInput.Pointer("drag", pixel.x, pixel.y).payload())
  }

  private fun endPointer(x: Double, y: Double) {
    cancelHold()
    val pixel = picturePixel(x, y) ?: return
    session.sendInput(MirrorInput.Pointer("up", pixel.x, pixel.y).payload())
  }

  private fun sendScroll(fromX: Double, fromY: Double, toX: Double, toY: Double) {
    val scale = picturePerDp() ?: return
    session.sendInput(
      MirrorInput.Scroll((toX - fromX) * scale, (toY - fromY) * scale).payload(),
    )
  }

  private fun cancelHold() {
    holdRunnable?.let { mainHandler.removeCallbacks(it) }
    holdRunnable = null
  }
}

/** One connection at a time, one mirror view attached to it at a time (§2). */
object MirrorSessionStore {
  val session = MirrorSession()
}
