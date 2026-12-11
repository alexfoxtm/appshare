package expo.modules.appsharemirror

import android.content.Context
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
 * Mac's scroll otherwise — decided once per stroke. Three fingers cancel the
 * pinch and put the zoom back where the stroke found it. Every touch that
 * goes to the Mac is mapped back through the zoom and pan first.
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

  private var pane = MirrorGeometry.Size.ZERO
  private var picture: MirrorGeometry.Size? = null
  private var target = MirrorSession.ShareTarget.SCREEN
  private var zoom = MirrorGeometry.MIN_ZOOM
  private var pan = MirrorGeometry.Point.ZERO
  private var gesture = "idle"

  private var didEmitMount = false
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

  private enum class StrokeMode { NONE, POINTER, PINCH, SCROLL }

  private val density: Float get() = resources.displayMetrics.density

  private val coverZoom: Double get() {
    val picture = picture ?: return 1.0
    return MirrorGeometry.coverZoom(pane, picture)
  }
  private val maxZoom: Double get() = MirrorGeometry.maxZoom(coverZoom)

  // MARK: - Attach

  fun attach() {
    session.onFirstFrame = { id, size, target -> applyFirstFrame(id, size, target) }
    session.onShareEnded = { clearPicture() }
    // A view that mounts onto a running share gets both without waiting for
    // a new frame (§4.4, check 13). The frame id keeps a re-attach from
    // replaying a share the view already drew.
    val last = session.lastFrame
    if (last != null && last.first != appliedFrameId) {
      applyFirstFrame(last.first, last.second, last.third)
    }
  }

  fun detach() {
    if (session.onFirstFrame != null) {
      session.onFirstFrame = null
      session.onShareEnded = null
    }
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
    post { sendViewportChange() }
    post {
      onPictureReady(
        mapOf("picture" to mapOf("width" to size.width, "height" to size.height)),
      )
    }
  }

  private fun clearPicture() {
    picture = null
    zoom = MirrorGeometry.MIN_ZOOM
    pan = MirrorGeometry.Point.ZERO
    gesture = "idle"
    strokeMode = StrokeMode.NONE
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
    val max = MirrorGeometry.maxZoom(cover)
    val clamped = MirrorGeometry.clampZoom(zoom, max)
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
      "coverZoom" to cover, "maxZoom" to max, "canZoom" to true,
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
    val max = MirrorGeometry.maxZoom(coverZoom)
    val next = MirrorGeometry.clampZoom(zoom, max)
    if (next == MirrorGeometry.MIN_ZOOM) {
      this.zoom = next
      pan = MirrorGeometry.Point.ZERO
    } else {
      val fitted = MirrorGeometry.fittedSize(pane, picture)
      val at = anchor ?: MirrorGeometry.Point(pane.width / 2, pane.height / 2)
      // A set about an anchor is a pinch whose midpoint never moved (§5.4).
      val step = MirrorGeometry.pinchStep(
        this.zoom, pan, pane, fitted, max, from = at, to = at, factor = next / this.zoom,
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
    if (!didEmitMount) {
      didEmitMount = true
      // Mount delivery: the current viewport once. When a frame of the
      // current share is already drawn, `attach()` has emitted the picture
      // event right after it.
      sendViewportChange()
    }
  }

  private fun paneDidChange(next: MirrorGeometry.Size) {
    val picture = picture
    val oldCover = picture?.let { MirrorGeometry.coverZoom(pane, it) }
    val oldPane = pane
    pane = next
    if (picture == null) {
      session.paneDidChange(next, fps = 60, localCursor = true)
      return
    }
    val cover = MirrorGeometry.coverZoom(next, picture)
    val max = MirrorGeometry.maxZoom(cover)
    val fitted = MirrorGeometry.fittedSize(next, picture)
    val scaleX = if (oldPane.width > 0) next.width / oldPane.width else 1.0
    val scaleY = if (oldPane.height > 0) next.height / oldPane.height else 1.0
    val scaled = MirrorGeometry.Point(pan.x * scaleX, pan.y * scaleY)
    if (zoom == MirrorGeometry.MIN_ZOOM) {
      // Fit first: a view at zoom 1 stays fitted, even when the shapes
      // matched and zoom 1 was also the cover (§5.5).
      pan = MirrorGeometry.Point.ZERO
    } else if (oldCover != null && zoom == oldCover) {
      // Cover only from above fit.
      zoom = cover
      pan = MirrorGeometry.clampPan(scaled, MirrorGeometry.panLimits(next, fitted, cover))
    } else {
      val kept = MirrorGeometry.clampZoom(zoom, max)
      zoom = kept
      pan = if (kept == MirrorGeometry.MIN_ZOOM) {
        MirrorGeometry.Point.ZERO
      } else {
        MirrorGeometry.clampPan(scaled, MirrorGeometry.panLimits(next, fitted, kept))
      }
    }
    sendViewportChange()
    // A pane change sends the Mac its new size and nothing else (§6).
    session.paneDidChange(next, fps = 60, localCursor = true)
  }

  // MARK: - Touches

  override fun onTouchEvent(event: MotionEvent): Boolean {
    when (event.actionMasked) {
      MotionEvent.ACTION_DOWN -> {
        strokeMode = StrokeMode.POINTER
        strokeZoom = zoom
        strokePan = pan
      }
      MotionEvent.ACTION_POINTER_DOWN -> {
        if (event.pointerCount == 2) {
          strokeMode = StrokeMode.NONE // decided on the first move
          strokeZoom = zoom
          strokePan = pan
          val (spacing, midX, midY) = twoFinger(event)
          strokeSpacing = spacing
          strokeMidX = midX
          strokeMidY = midY
          lastSpacing = spacing
          lastMidX = midX
          lastMidY = midY
        } else {
          // Three fingers cancel the pinch and put the zoom back where the
          // stroke found it (§5.4).
          zoom = strokeZoom
          pan = strokePan
          gesture = "idle"
          strokeMode = StrokeMode.NONE
          sendViewportChange()
          return true
        }
      }
      MotionEvent.ACTION_MOVE -> {
        if (event.pointerCount == 2) {
          val (spacing, midX, midY) = twoFinger(event)
          if (strokeMode == StrokeMode.NONE) {
            val moved = hypot(midX - strokeMidX, midY - strokeMidY)
            val spread = abs(spacing - strokeSpacing)
            // Two fingers are a pinch when their spacing changes more than
            // their midpoint moves, and the Mac's scroll otherwise — decided
            // once per stroke (§4.4).
            strokeMode = if (spread > moved && pinchEnabled) StrokeMode.PINCH else StrokeMode.SCROLL
            if (strokeMode == StrokeMode.PINCH) {
              gesture = "pinching"
              sendViewportChange()
            }
          }
          if (strokeMode == StrokeMode.PINCH && lastSpacing > 0) {
            val fitted = picture?.let { MirrorGeometry.fittedSize(pane, it) }
              ?: MirrorGeometry.Size.ZERO
            val step = MirrorGeometry.pinchStep(
              zoom, pan, pane, fitted, maxZoom,
              from = MirrorGeometry.Point(lastMidX, lastMidY),
              to = MirrorGeometry.Point(midX, midY),
              factor = spacing / lastSpacing,
            )
            zoom = step.zoom
            pan = step.pan
            sendViewportChange()
          } else if (strokeMode == StrokeMode.SCROLL) {
            sendScroll(lastMidX, lastMidY, midX, midY)
          }
          lastSpacing = spacing
          lastMidX = midX
          lastMidY = midY
        } else if (event.pointerCount == 1 && strokeMode == StrokeMode.POINTER) {
          sendPointerTouch(event.getX(0) / density.toDouble(), event.getY(0) / density.toDouble())
        }
      }
      MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> endStroke()
      MotionEvent.ACTION_POINTER_UP -> {
        endStroke()
        if (event.pointerCount - 1 == 1) {
          // The pinch or scroll is over; the finger left down is the Mac's again.
          strokeMode = StrokeMode.POINTER
          strokeZoom = zoom
          strokePan = pan
        }
      }
    }
    return true
  }

  private fun twoFinger(event: MotionEvent): Triple<Double, Double, Double> {
    val x0 = event.getX(0) / density.toDouble()
    val y0 = event.getY(0) / density.toDouble()
    val x1 = event.getX(1) / density.toDouble()
    val y1 = event.getY(1) / density.toDouble()
    return Triple(hypot(x1 - x0, y1 - y0), (x0 + x1) / 2, (y0 + y1) / 2)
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

  private fun sendPointerTouch(x: Double, y: Double) {
    val pixel = picturePixel(x, y) ?: return
    session.sendInput("{\"x\":${pixel.x},\"y\":${pixel.y}}".toByteArray())
  }

  private fun sendScroll(fromX: Double, fromY: Double, toX: Double, toY: Double) {
    session.sendInput(
      "{\"fromX\":$fromX,\"fromY\":$fromY,\"toX\":$toX,\"toY\":$toY}".toByteArray(),
    )
  }
}

/** One connection at a time, one mirror view attached to it at a time (§2). */
object MirrorSessionStore {
  val session = MirrorSession()
}
