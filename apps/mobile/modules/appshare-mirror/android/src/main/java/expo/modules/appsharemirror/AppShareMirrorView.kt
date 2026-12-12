package expo.modules.appsharemirror

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.MotionEvent
import expo.modules.kotlin.AppContext
import expo.modules.kotlin.viewevent.EventDispatcher
import expo.modules.kotlin.views.ExpoView
import java.lang.ref.WeakReference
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

  private val session: MirrorSession get() = MirrorSessionStore.get(context)
  private val mainHandler = Handler(Looper.getMainLooper())

  private var pane = MirrorGeometry.Size.ZERO
  private var picture: MirrorGeometry.Size? = null
  private var target = MirrorSession.ShareTarget.SCREEN
  private var zoom = MirrorGeometry.MIN_ZOOM
  private var pan = MirrorGeometry.Point.ZERO
  private var gesture = "idle"
  /**
   * The last drawable pane with its cover. A zero pane never forgets them:
   * when the pane becomes positive again the cover and the pan scale are
   * preserved the way §5.5 says. Null until the first drawable pane.
   */
  private data class LastDrawable(val pane: MirrorGeometry.Size, val cover: Double)
  private var lastDrawable: LastDrawable? = null

  private var didDeliverInitial = false
  private var pendingFrame: Triple<Int, MirrorGeometry.Size, MirrorSession.ShareTarget>? = null
  private var surfaceController: MirrorSurfaceController? = null
  private var pictureMount: MirrorMount? = null
  private val readiness = MirrorReadinessStage()
  private var presentedFrameId: Int? = null
  private var announcedPresentation: MirrorPresentation? = null
  /** The callbacks this view installed, so a stale teardown clears only its own. */
  private var installedFirstFrame: ((Int, MirrorGeometry.Size, MirrorSession.ShareTarget) -> Unit)? = null
  private var installedSizeChanged: ((Int, MirrorGeometry.Size) -> Unit)? = null
  private var installedShareEnded: (() -> Unit)? = null
  private var installedPointerRelease: (() -> ByteArray?)? = null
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
  private var trailingEmit: Runnable? = null
  private var holdRunnable: Runnable? = null
  private var holdFired = false
  private var downX = 0.0
  private var downY = 0.0
  private var press = MirrorPress()
  private var scrollInFrame = false

  private enum class StrokeMode { NONE, POINTER, UNDECIDED, PINCH, SCROLL, CANCELLED }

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
    val firstFrame: (Int, MirrorGeometry.Size, MirrorSession.ShareTarget) -> Unit = { id, size, target ->
      if (pane.width > 0 && pane.height > 0) {
        pendingFrame = null
        applyFirstFrame(id, size, target)
      } else {
        // Remember only this view's own frame, never session.lastFrame: a
        // replacement view must not replay an old Surface's picture.
        pendingFrame = Triple(id, size, target)
      }
    }
    if (pictureMount == null) {
      installedFirstFrame = firstFrame
      session.onFirstFrame = firstFrame
      val sizeChanged: (Int, MirrorGeometry.Size) -> Unit = { id, size -> applyPictureSizeChanged(id, size) }
      installedSizeChanged = sizeChanged
      session.onPictureSizeChanged = sizeChanged
    }
    val shareEnded: () -> Unit = { clearPicture() }
    installedShareEnded = shareEnded
    session.onShareEnded = shareEnded
    val pointerRelease: () -> ByteArray? = { capturePointerRelease() }
    installedPointerRelease = pointerRelease
    session.onCapturePointerRelease = pointerRelease
    // A re-attach with unchanged bounds runs no layout: consume here what
    // the layout pass would, emitting at most once.
    deliverForLayout(paneChanged = false)
  }

  fun detach() {
    pendingFrame = null
    readiness.clear()
    // A stale view teardown must not clear a newer view's callbacks.
    if (session.onFirstFrame === installedFirstFrame) session.onFirstFrame = null
    if (session.onPictureSizeChanged === installedSizeChanged) session.onPictureSizeChanged = null
    if (session.onShareEnded === installedShareEnded) session.onShareEnded = null
    if (session.onCapturePointerRelease === installedPointerRelease) session.onCapturePointerRelease = null
    installedFirstFrame = null
    installedSizeChanged = null
    installedShareEnded = null
    installedPointerRelease = null
  }

  override fun onAttachedToWindow() {
    super.onAttachedToWindow()
    val binding = session.pictureBinding
    if (binding != null && MirrorLiveActivation.enabled(context)) {
      val view = WeakReference(this)
      val mount = MirrorMount(
        deliver = { notice -> view.get()?.receiveBoundPicture(notice) },
        hide = { view.get()?.hideBoundPicture() },
      )
      val controller = binding.surfaceHost(this, mount)
      if (controller != null) {
        pictureMount = mount
        surfaceController = controller
        binding.mount(mount)
        controller.start()
      }
    }
    attach()
  }

  override fun onDetachedFromWindow() {
    pictureMount?.let { session.pictureBinding?.unmount(it) }
    pictureMount = null
    announcedPresentation = null
    detach()
    surfaceController?.stop()
    surfaceController = null
    super.onDetachedFromWindow()
  }

  private fun receiveBoundPicture(notice: MirrorPictureNotice) {
    if (pictureMount !== notice.presentation.mount || !isAttachedToWindow) return
    readiness.offer(notice)
    deliverBoundPicture()
  }

  private fun hideBoundPicture() {
    readiness.clear()
    surfaceController?.showPicture(false)
  }

  private fun deliverBoundPicture(): Boolean {
    val binding = session.pictureBinding ?: return false
    val notice = readiness.take(pane) {
      pictureMount === it.presentation.mount && isAttachedToWindow && binding.isCurrent(it)
    } ?: return false
    val newFrame = presentedFrameId != notice.frameId
    if (notice.kind == MirrorPictureNotice.Kind.FIRST || newFrame) {
      setFirstPicture(notice.size, notice.target)
      sendViewportChange()
    } else if (picture != notice.size) {
      applyPictureSizeChanged(notice.frameId, notice.size)
    } else if (notice.kind == MirrorPictureNotice.Kind.REHOST) {
      sendViewportChange()
    }
    presentedFrameId = notice.frameId
    if (binding.isCurrent(notice)) {
      surfaceController?.showPicture(true)
      if (notice.kind != MirrorPictureNotice.Kind.RESIZE &&
        (newFrame || announcedPresentation !== notice.presentation)
      ) {
        announcedPresentation = notice.presentation
        announcePicture(notice.size)
      }
    }
    return true
  }

  private fun applyFirstFrame(id: Int, size: MirrorGeometry.Size, target: MirrorSession.ShareTarget) {
    // Discarded when the share ended or was replaced while this callback was
    // queued, or when the view is not attached: the session no longer holds
    // this frame, or nobody can see it.
    if (session.lastFrame?.first != id) return
    if (!isAttachedToWindow) return
    if (!MirrorGeometry.isDrawable(pane, size)) return
    setFirstPicture(size, target)
    sendViewportChange()
    post {
      if (session.lastFrame?.first == id && isAttachedToWindow) announcePicture(size)
    }
  }

  private fun setFirstPicture(size: MirrorGeometry.Size, target: MirrorSession.ShareTarget) {
    picture = size
    this.target = target
    // A window share always starts at fit and ignores startAt.
    zoom = if (target == MirrorSession.ShareTarget.WINDOW || startAt == "fit") {
      MirrorGeometry.MIN_ZOOM
    } else {
      MirrorGeometry.coverZoom(pane, size)
    }
    lastDrawable = LastDrawable(pane, MirrorGeometry.coverZoom(pane, size))
    pan = MirrorGeometry.Point.ZERO
    gesture = "idle"
  }

  private fun announcePicture(size: MirrorGeometry.Size) {
    onPictureReady(mapOf("picture" to mapOf("width" to size.width, "height" to size.height)))
  }

  /**
   * A later frame of the same share changed size (§5.5): the current zoom
   * and pan are kept under the new range. The new size is published with
   * the viewport; readiness is not replayed.
   */
  fun applyPictureSizeChanged(id: Int, size: MirrorGeometry.Size) {
    val current = picture
    if (session.lastFrame?.first != id || current == null) return
    picture = size
    if (!MirrorGeometry.isDrawable(pane, size)) {
      // No drawable pane: keep the zoom and the remembered pane untouched.
      // The next positive layout resolves under §5.5. Still announce.
      sendViewportChange()
      return
    }
    val oldCover = if (MirrorGeometry.isDrawable(pane, current)) {
      MirrorGeometry.coverZoom(pane, current)
    } else {
      lastDrawable?.cover
    }
    updateViewportGeometry(pane, size, oldCover, pane)
    sendViewportChange()
  }

  private fun clearPicture() {
    // The release goes first: a stop or disconnect with a finger down sends
    // one leftUp at the cached point before the view clears.
    releasePointer(null, null)
    pendingFrame = null
    readiness.clear()
    presentedFrameId = null
    announcedPresentation = null
    surfaceController?.showPicture(false)
    picture = null
    zoom = MirrorGeometry.MIN_ZOOM
    pan = MirrorGeometry.Point.ZERO
    gesture = "idle"
    strokeMode = StrokeMode.NONE
    scrollInFrame = false
    strokeMidX = 0.0
    strokeMidY = 0.0
    cancelHold()
    cancelTrailingDelivery()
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
    surfaceController?.applyTransform(pane, picture, zoom, pan, density)
    onViewportChange(currentViewport())
  }

  /**
   * Intermediate pinch moves go out at most 30 times a second (§4.4), with
   * one trailing delivery of the latest state so the newest move is never
   * dropped. Classification and settle events stay immediate.
   */
  private fun sendViewportChangeThrottled() {
    val now = SystemClock.uptimeMillis()
    if (now - lastMoveEmit >= 34) {
      lastMoveEmit = now
      cancelTrailingDelivery()
      sendViewportChange()
      return
    }
    if (trailingEmit != null) return
    val delay = maxOf(0L, 34 - (now - lastMoveEmit))
    trailingEmit = Runnable {
      trailingEmit = null
      lastMoveEmit = SystemClock.uptimeMillis()
      sendViewportChange()
    }
    mainHandler.postDelayed(trailingEmit!!, delay)
  }

  private fun cancelTrailingDelivery() {
    trailingEmit?.let { mainHandler.removeCallbacks(it) }
    trailingEmit = null
  }

  // MARK: - Commands

  fun fit(): Map<String, Any> {
    val picture = picture ?: return currentViewport()
    if (strokeMode != StrokeMode.NONE || !MirrorGeometry.isDrawable(pane, picture)) return currentViewport()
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
    // The rollback snapshot is live even before classification and during scroll.
    if (strokeMode != StrokeMode.NONE) return currentViewport()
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
    val paneChanged = next != pane
    if (paneChanged) {
      updatePane(next)
    }
    deliverForLayout(paneChanged = paneChanged)
    if (paneChanged) {
      // A pane change sends the Mac its new size and nothing else (§6).
      session.paneDidChange(next, fps = 60, localCursor = true)
    }
  }

  /** §5.5 state update without emission: the layout pass emits exactly once below. */
  private fun updatePane(next: MirrorGeometry.Size) {
    val picture = picture
    val oldPane = pane
    val oldCover = if (picture != null && MirrorGeometry.isDrawable(oldPane, picture)) {
      MirrorGeometry.coverZoom(oldPane, picture)
    } else {
      // The pane collapsed earlier: compare against the remembered cover,
      // not a cover computed on the zero pane.
      lastDrawable?.cover
    }
    // A collapsed old pane scales the pan from the remembered pane, not
    // from the zero pane with a scale of 1.
    val scalePane = if (oldPane.width > 0 && oldPane.height > 0) {
      oldPane
    } else {
      lastDrawable?.pane ?: oldPane
    }
    pane = next
    if (picture == null || !MirrorGeometry.isDrawable(next, picture)) {
      // No drawable picture: keep the zoom and pan untouched.
      return
    }
    updateViewportGeometry(next, picture, oldCover, scalePane)
  }

  /**
   * One emission per layout pass. A pending current frame is consumed first
   * (viewport, then the picture event); otherwise a single viewport goes out
   * when the pane changed or the initial delivery is still due.
   */
  private fun deliverForLayout(paneChanged: Boolean) {
    if (deliverBoundPicture()) {
      didDeliverInitial = true
      return
    }
    val pending = pendingFrame
    if (pending != null && MirrorGeometry.isDrawable(pane, pending.second)) {
      pendingFrame = null
      didDeliverInitial = true
      applyFirstFrame(pending.first, pending.second, pending.third)
    } else if (paneChanged || !didDeliverInitial) {
      didDeliverInitial = true
      sendViewportChange()
    }
  }

  private fun updateViewportGeometry(
    pane: MirrorGeometry.Size,
    picture: MirrorGeometry.Size,
    oldCover: Double?,
    oldPane: MirrorGeometry.Size,
  ) {
    val resolved = resolveGeometry(zoom, pan, pane, picture, oldCover, oldPane)
    zoom = resolved.zoom
    pan = resolved.pan
    if (strokeMode != StrokeMode.NONE && strokeMode != StrokeMode.CANCELLED) {
      val rollback = resolveGeometry(strokeZoom, strokePan, pane, picture, oldCover, oldPane)
      strokeZoom = rollback.zoom
      strokePan = rollback.pan
    }
    lastDrawable = LastDrawable(pane, MirrorGeometry.coverZoom(pane, picture))
  }

  /**
   * §5.5 for a new pane, a new picture, or both. Fit first: a view at zoom
   * 1 stays fitted, even when the shapes matched and zoom 1 was also the
   * cover. Cover only from above fit. Anything else keeps its value, held
   * to the new range. The pan scales with the pane and is held to the new
   * limits.
   */
  private fun resolveGeometry(
    zoom: Double,
    pan: MirrorGeometry.Point,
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
          if (strokeMode != StrokeMode.PINCH && strokeMode != StrokeMode.SCROLL) {
            // A second finger takes over: balance the pointer already sent,
            // then the stroke is undecided until the first move.
            releasePointer(null, null)
            strokeMode = StrokeMode.UNDECIDED
            strokeZoom = zoom
            strokePan = pan
          }
          // A finger back down mid-stroke re-baselines the spacing and
          // midpoint. A classified stroke stays classified; no new began.
          rebaselineTwoFinger(event)
        } else {
          cancelStroke()
        }
      }
      MotionEvent.ACTION_MOVE -> when {
        event.pointerCount == 2 && strokeMode == StrokeMode.UNDECIDED -> {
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
      MotionEvent.ACTION_CANCEL -> {
        // System cancellation takes over: release what the press still holds.
        releasePointer(null, null)
        liftTransition(remaining = 0, liftedX = null, liftedY = null)
      }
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
    } else {
      // A scroll sends only when its landing midpoint started on the
      // frame. A later re-baseline does not change this.
      val fraction = picture?.let {
        MirrorGeometry.frameFraction(
          MirrorGeometry.Point(strokeMidX, strokeMidY), pane, it, zoom, pan,
        )
      }
      scrollInFrame = fraction?.let(MirrorGeometry::isInsideFrame) ?: false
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
        releasePointer(liftedX, liftedY)
      }
      endStroke()
      return
    }
    // Otherwise the stroke stays classified until the last lift: no settle,
    // no reclassification, and no pointer for the finger left down. A scroll
    // is not a pointer; at 1.01 a one-finger lift must not reset zoom to 1.
  }

  /**
   * Three fingers cancel the pinch, put the zoom back where the stroke found
   * it, and latch until every finger lifts (§5.4). Finger identities are
   * retained: the latch holds with fingers still down, and the next lift
   * never ends a stroke that is not over.
   */
  private fun cancelStroke() {
    releasePointer(null, null)
    zoom = strokeZoom
    pan = strokePan
    gesture = "idle"
    strokeMode = StrokeMode.CANCELLED
    scrollInFrame = false
    strokeMidX = 0.0
    strokeMidY = 0.0
    cancelHold()
    cancelTrailingDelivery()
    sendViewportChange()
  }

  private fun endStroke() {
    val mode = strokeMode
    strokeMode = StrokeMode.NONE
    scrollInFrame = false
    strokeMidX = 0.0
    strokeMidY = 0.0
    cancelTrailingDelivery()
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

  // MARK: - Input (mapped back through zoom and pan, then normalized to
  // frame fractions; the caller converts nothing)

  private fun beginPointer(x: Double, y: Double) {
    releasePointer(null, null)
    downX = x
    downY = y
    holdFired = false
    cancelHold()
    val picture = picture ?: return
    val raw = MirrorGeometry.frameFraction(
      MirrorGeometry.Point(x, y), pane, picture, zoom, pan,
    )
    val frac = press.begin(raw) ?: return
    session.sendInput(MirrorInput.Pointer("leftDown", frac.x, frac.y).payload())
    holdRunnable = Runnable {
      if (strokeMode == StrokeMode.POINTER && press.isDown && !holdFired) {
        holdFired = true
        // Local only: the down stays held on the Mac; no wire message.
      }
    }
    mainHandler.postDelayed(holdRunnable!!, 500)
  }

  private fun movePointer(x: Double, y: Double) {
    if (!press.isDown) return
    val picture = picture ?: return
    val raw = MirrorGeometry.frameFraction(
      MirrorGeometry.Point(x, y), pane, picture, zoom, pan,
    )
    // Every move updates the cache, before the slop test: a nil conversion
    // sends nothing and keeps the cache.
    val frac = press.move(raw) ?: return
    if (hypot(x - downX, y - downY) <= 8 && !holdFired) return
    cancelHold()
    session.sendInput(MirrorInput.Pointer("move", frac.x, frac.y).payload())
  }

  /**
   * The release: cancel the hold, then send `leftUp` with what the press
   * returns — the clamped point, or the cached fraction when the point is
   * nil. The only place the press is cleared, besides the connect flush
   * below (which uses the same cached fraction and also clears).
   */
  private fun releasePointer(x: Double?, y: Double?) {
    cancelHold()
    val picture = picture
    val raw = if (x != null && y != null && picture != null) {
      MirrorGeometry.frameFraction(MirrorGeometry.Point(x, y), pane, picture, zoom, pan)
    } else {
      null
    }
    val frac = press.release(raw) ?: return
    session.sendInput(MirrorInput.Pointer("leftUp", frac.x, frac.y).payload())
  }

  /**
   * Synchronously takes the held pointer's release, if any, as a wire
   * payload. `connect` captures this together with the epoch bump, before
   * any suspension, so an overlapping replacement cannot miss it. The press
   * clears here; the matching release moment above is the only other place.
   */
  fun capturePointerRelease(): ByteArray? {
    cancelHold()
    val frac = press.release(null) ?: return null
    return MirrorInput.Pointer("leftUp", frac.x, frac.y).payload()
  }

  /** Convenience for a lift at a known point. */
  private fun releasePointer(x: Double, y: Double) {
    releasePointer(x as Double?, y as Double?)
  }

  private fun sendScroll(fromX: Double, fromY: Double, toX: Double, toY: Double) {
    if (!scrollInFrame) return
    val picture = picture ?: return
    val fromFrac = MirrorGeometry.frameFraction(
      MirrorGeometry.Point(fromX, fromY), pane, picture, zoom, pan,
    ) ?: return
    val toFrac = MirrorGeometry.frameFraction(
      MirrorGeometry.Point(toX, toY), pane, picture, zoom, pan,
    ) ?: return
    val scroll = MirrorGeometry.frameScroll(fromFrac, toFrac)
    session.sendInput(
      MirrorInput.Scroll(scroll.x, scroll.y, scroll.dx, scroll.dy).payload(),
    )
  }

  private fun cancelHold() {
    holdRunnable?.let { mainHandler.removeCallbacks(it) }
    holdRunnable = null
  }
}
