package expo.modules.appsharemirror

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Rect
import android.hardware.display.DisplayManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.text.InputType
import android.util.Log
import android.view.Choreographer
import android.view.DragEvent
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.PointerIcon
import android.view.View
import android.view.ViewConfiguration
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputMethodManager
import expo.modules.kotlin.AppContext
import expo.modules.kotlin.viewevent.EventDispatcher
import expo.modules.kotlin.views.ExpoView
import java.lang.ref.WeakReference
import kotlin.math.hypot

/**
 * The native view that draws the picture and takes touches (§4.4). Its
 * bounds are the pane. The native side owns the pinch: JavaScript is not in
 * the gesture loop, it hears the result in `onViewportChange`.
 *
 * Touches: one finger is the Mac's (tap, hold, drag). Two fingers are a
 * pinch when their spacing changes, and the Mac's scroll when their midpoint
 * moves — decided once per stroke, and a sample that does not clearly say
 * which waits instead of locking the wrong one. The stroke stays classified
 * until the last finger lifts. Three fingers cancel the pinch, put the zoom
 * back where the stroke found it, and stay latched until every finger lifts.
 * Every touch that goes to the Mac is mapped back through the zoom and pan
 * first.
 */
class AppShareMirrorView(context: Context, appContext: AppContext) : ExpoView(context, appContext) {
  private val onViewportChange by EventDispatcher()
  private val onPictureReady by EventDispatcher()
  private val onTakeControl by EventDispatcher()
  private val onDropFiles by EventDispatcher()
  private val onNotice by EventDispatcher()
  private val onTextSelectionChange by EventDispatcher()

  var startAt: String = "fit"
    set(value) {
      field = if (value == "cover" || value == "auto") value else "fit"
    }
  var pinchEnabled: Boolean = true

  var maxFrameRate: Int? = null
  var maxStreamLongEdge: Int? = null
  /** The resting picture slot from JS. It sizes a fresh Match display only. */
  var matchRequestSize: MirrorGeometry.Size? = null

  /** React Native may reuse this view, and sets only the props the next component has. */
  internal fun resetForRecycle() {
    maxFrameRate = null
    maxStreamLongEdge = null
    matchRequestSize = null
  }

  private val displayListener = object : DisplayManager.DisplayListener {
    override fun onDisplayAdded(displayId: Int) = Unit
    override fun onDisplayRemoved(displayId: Int) = Unit
    override fun onDisplayChanged(displayId: Int) {
      if (displayId == display?.displayId) sendStreamPreferences()
    }
  }

  private val powerListener = object : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
      if (maxFrameRate == 0) sendStreamPreferences()
    }
  }

  internal fun sendStreamPreferences() {
    if (!isAttachedToWindow) return
    val preferences = MirrorStreamPreferences.resolve(
      maxFrameRate, maxStreamLongEdge, display?.refreshRate,
      context.getSystemService(PowerManager::class.java)?.isPowerSaveMode == true,
    )
    session.paneDidChange(pane, preferences, localCursor = true)
  }

  internal fun sendMatchRequestSize() {
    if (!isAttachedToWindow) return
    session.matchRequestSizeDidChange(matchRequestSize)
  }

  private val session: MirrorSession get() = MirrorSessionStore.get(context)
  private val mainHandler = Handler(Looper.getMainLooper())
  /** The Recents-preview share held while this view is attached; see [RecentsProtection]. */
  private var recentsHold: RecentsProtection.Hold? = null

  private var pane = MirrorGeometry.Size.ZERO
  private var picture: MirrorGeometry.Size? = null
  private var target = MirrorSession.ShareTarget.SCREEN
  private var zoom = MirrorGeometry.MIN_ZOOM
  /**
   * The pan as two primitives: the per-sample pinch path writes them in
   * place, so a sample allocates no [MirrorGeometry.Point]. [pan] is the same
   * state for the call sites that take one value; reading it builds one.
   */
  private var panX = 0.0
  private var panY = 0.0
  private var pan: MirrorGeometry.Point
    get() = MirrorGeometry.Point(panX, panY)
    set(value) {
      panX = value.x
      panY = value.y
    }
  /**
   * The base scale is a mode, never a reading of the zoom: Fit draws at the
   * whole frame, Fill at the cover. A pinch freezes it for the stroke and
   * never toggles it; only the switch (fit/fill), a new share and a resize
   * move it, and every move re-derives the limits. Matches the iOS
   * scroll-view port, where the base is the zooming view's size.
   */
  private var base = MirrorBaseScale.FIT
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
  /** The scroll stroke's previous sample; the pinch keeps its own in [pinch]. */
  private var lastSpacing = 0.0
  private var lastMidX = 0.0
  private var lastMidY = 0.0
  /** The two-finger classification of the current stroke; null outside one. */
  private var twoFinger: MirrorTwoFingerGesture? = null
  /** The classified pinch's arithmetic; null outside one. */
  private var pinch: MirrorPinchStroke? = null
  /** Double-tap state: the second of two quick, close taps resets to Fit. */
  private var doubleTap = MirrorDoubleTap()
  /** The JS event cadence only: the native transform is never behind it. */
  private val emitCadence = MirrorEmitCadence()
  /** Pinch-path cost counters: integers only, reported once per stroke. */
  private val frameStats = MirrorFrameStats()
  private var trailingPending = false
  /** One instance: the cadence posts at most one trailing delivery. */
  private val trailingEmit = Runnable {
    trailingPending = false
    emitCadence.delivered(SystemClock.uptimeMillis())
    frameStats.emitted()
    emitViewportChange()
  }
  /**
   * The native transform's one frame: samples update zoom and pan, this
   * applies the newest state once per display frame. One action instance is
   * reused, so a sample allocates nothing.
   */
  private val transformFrames = MirrorFrameCoalescer<Runnable>()
  private var transformFrameToken = 0L
  private val applyTransformAction = Runnable { applyTransform() }
  private val applyTransformFrame = Choreographer.FrameCallback {
    val token = transformFrameToken
    transformFrameToken = 0L
    val apply = transformFrames.frame(token)
    if (apply != null) {
      val startedAt = SystemClock.elapsedRealtimeNanos()
      apply.run()
      if (strokeMode == StrokeMode.PINCH) {
        frameStats.applied(SystemClock.elapsedRealtimeNanos() - startedAt)
      }
    }
  }
  /** The zoom command's frame sequence; null when no command is moving. */
  private var zoomAnimation: MirrorZoomAnimation? = null
  private var zoomAnimationStartNanos = 0L
  private val zoomAnimationFrame = Choreographer.FrameCallback { frameTimeNanos ->
    stepZoomAnimation(frameTimeNanos)
  }
  /** The one keyframe ask after a pinch settles sharper than fit. */
  private val liftAsk = MirrorLiftAsk()
  private val liftAskRunnable = Runnable { runLiftAsk() }
  private var holdRunnable: Runnable? = null
  private var holdFired = false
  private var downX = 0.0
  private var downY = 0.0
  private var press = MirrorPress()
  private var scrollInFrame = false
  private var controlStroke: ControlStroke? = null
  private var scrollLease: MirrorControlLease? = null
  /** The lease at two-finger contact: a stroke never upgrades to a newer grant. */
  private var strokeLease: MirrorControlLease? = null
  private val hardware = MirrorHardwarePointer<MirrorControlLease>()
  private var secondaryTouch = false
  private var hoverScheduled = false
  private val hoverFrame = Choreographer.FrameCallback {
    hoverScheduled = false
    val lease = currentLease()
    val at = hardware.take(lease)
    if (at != null && lease != null && !densityChanged && !canStartTrackpad) {
      session.sendControlPointer("move", at, lease, hover = true)
    }
  }
  /** The light overlay that shows where a sent touch landed; never the picture itself. */
  private val feedback = MirrorTouchFeedbackPainter(this)
  /** A drag over the picture: offered, then highlighted only when it may carry a file. */
  private var dropArmed = false
  private var dropHighlight = false
  private val dropTint = Paint().apply { color = 0x2EFFFFFF }
  private val dropEdge = Paint().apply {
    color = 0xB3FFFFFF.toInt()
    style = Paint.Style.STROKE
  }
  private var installedKeyboard: ((Boolean, Boolean) -> Boolean)? = null
  private var installedControlKey: (() -> MirrorControlLease?)? = null
  /** The live IME editor and the keys it holds down, each bound to its lease. */
  private var editor: MirrorControlInputConnection? = null
  /** Bumped whenever the live editor retires: queued work of an older one is dropped. */
  @Volatile private var editorGeneration = 0L
  private val heldKeys = HashMap<Int, Pair<MirrorControlLease, Long>>()
  /** The last IME inset state: a dismissal is reported only after a real show. */
  private var imeInsetVisible = false
  /** The last IME show asked; a posted retry from an older one is dropped. */
  private var keyboardShowAttempt = 0
  /** True only while this view's surface actually shows the session's picture. */
  private var pictureShown = false
  /** True while a hardware pointer hovers inside the Mac picture. */
  private var pointerInFrame = false
  /** The Mac's cursor as a platform icon; null before one arrives. */
  private var cursorIcon: PointerIcon? = null
  /** The shape [cursorIcon] was built from, so a repeat is not decoded again. */
  private var cursorShape: MirrorCursorShape? = null
  private var installedCursorShape: ((MirrorCursorShape?) -> Unit)? = null
  /** The Select text still over the picture, and the recognition behind it. */
  private var textSelectionView: MirrorTextSelectionView? = null
  private var textSelection: MirrorTextSelection? = null

  // Touchpad mode (relative pointer): the pure interpreter owns the cursor
  // and the button bookkeeping; this view owns the hold timer and the lease.
  private var trackpad = MirrorTrackpadInterpreter()
  private var trackpadActive = false
  private var trackpadLease: MirrorControlLease? = null
  private var trackpadHold: Runnable? = null
  private var installedInputMode: ((String) -> Unit)? = null

  private enum class StrokeMode { NONE, POINTER, UNDECIDED, PINCH, SCROLL, CANCELLED }

  /** A one-finger touch on the Mac: nothing is sent before lift, slop or hold. */
  private class ControlStroke(
    val lease: MirrorControlLease,
    val down: MirrorGeometry.Point,
    val mouse: Boolean,
    var dragged: Boolean = false,
    var committed: Boolean = false,
  )

  // Use one density for the pane, transforms and touch coordinates until layout commits.
  private var density = resources.displayMetrics.density
  private val densityChanged get() = density != resources.displayMetrics.density

  /**
   * This exact view still shows the session's current presentation: attached,
   * visible, with a drawable pane and the owned picture displayed from the
   * mount this view installed. Input never resolves a lease against another
   * mount's grant.
   */
  private fun presentationCurrent(): Boolean {
    if (!isAttachedToWindow || !isShown || !hasWindowFocus() || !pictureShown) return false
    if (picture == null || pane.width <= 0 || pane.height <= 0) return false
    val presentation = controlPresentation() ?: return false
    return presentation.focused && presentation.visible &&
      presentation.displayedFrameId != null && presentation.displayedFrameId == presentedFrameId
  }

  private fun currentLease(): MirrorControlLease? =
    session.controlLease?.takeIf { it.presentation === controlPresentation() && presentationCurrent() }

  private val coverZoom: Double get() {
    val picture = picture ?: return 1.0
    return MirrorGeometry.coverZoom(pane, picture)
  }
  private val ceilingZoom: Double get() = MirrorGeometry.maxZoom(coverZoom)
  /**
   * The drawing's floor: gesture zoom 1 for Fit, the cover for Fill. A Fill
   * drawing never drops under the cover — not from a pinch, a command or a
   * resize — so it can never report fit.
   */
  private val baseFloor: Double get() =
    if (base == MirrorBaseScale.FILL) coverZoom else MirrorGeometry.MIN_ZOOM

  /**
   * Fill's base is a floor even when a touch stops its animation: the drawing
   * lands on the cover instead of resting letterboxed while still reporting
   * Fill. Fit is not held, so a Fit animation still stops where it is.
   */
  private fun holdBaseFloor() {
    if (base != MirrorBaseScale.FILL) return
    val picture = picture ?: return
    if (!MirrorGeometry.isDrawable(pane, picture)) return
    val floor = baseFloor
    if (zoom >= floor) return
    zoom = floor
    val fitted = MirrorGeometry.fittedSize(pane, picture)
    pan = MirrorGeometry.clampPan(pan, MirrorGeometry.panLimits(pane, fitted, floor))
  }

  init {
    // The JavaScript chrome replaces this with its translated label when it
    // mounts; the native fallback keeps the picture from being an unnamed stop.
    contentDescription = MirrorControl.PICTURE.contentDescription
  }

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
    val keyboard: (Boolean, Boolean) -> Boolean = { visible, explicit ->
      if (visible) {
        showKeyboard(explicit)
      } else {
        hideKeyboard(force = true)
        true
      }
    }
    installedKeyboard = keyboard
    session.onControlKeyboard = keyboard
    val controlKey = ::currentLease
    installedControlKey = controlKey
    session.controlKeyLease = controlKey
    val inputMode: (String) -> Unit = { mode -> applyInputMode(mode) }
    installedInputMode = inputMode
    session.onControlInputMode = inputMode
    val cursor: (MirrorCursorShape?) -> Unit = { shape -> applyCursorShape(shape) }
    installedCursorShape = cursor
    session.onCursorShape = cursor
    applyCursorShape(session.cursorShape)
    // A re-attach with unchanged bounds runs no layout: consume here what
    // the layout pass would, emitting at most once.
    deliverForLayout(paneChanged = false)
  }

  fun detach() {
    endTextSelection()
    pendingFrame = null
    parent?.requestDisallowInterceptTouchEvent(false)
    readiness.clear()
    pictureShown = false
    // A stale view teardown must not clear a newer view's callbacks.
    if (session.onFirstFrame === installedFirstFrame) session.onFirstFrame = null
    if (session.onPictureSizeChanged === installedSizeChanged) session.onPictureSizeChanged = null
    if (session.onShareEnded === installedShareEnded) session.onShareEnded = null
    if (session.onCapturePointerRelease === installedPointerRelease) session.onCapturePointerRelease = null
    // Balance a held press on the still-live lease; an uncommitted tap sends nothing.
    releasePointer(null, null, tap = false)
    discardTrackpad()
    feedback.clear()
    dropArmed = false
    dropHighlight = false
    doubleTap.cancel()
    // Nothing of this view outlives it: the classified stroke's pane, picture
    // and ceiling are frozen to the old surface, and the queued delivery would
    // target a detached view. The next attach starts clean.
    cancelTrailingDelivery()
    cancelScheduledTransform()
    cancelZoomAnimation()
    cancelLiftAsk()
    pinch = null
    twoFinger = null
    strokeMode = StrokeMode.NONE
    surfaceController?.requestHighRefresh(false)
    scrollLease = null
    strokeLease = null
    hardware.cancel()
    // The keyboard still owns held key edges and the live editor: retire it
    // before this view drops its callback, and only when it is still ours.
    hideKeyboard()
    if (session.onControlKeyboard === installedKeyboard) session.onControlKeyboard = null
    if (session.controlKeyLease === installedControlKey) session.controlKeyLease = null
    if (session.onControlInputMode === installedInputMode) session.onControlInputMode = null
    if (session.onCursorShape === installedCursorShape) session.onCursorShape = null
    installedFirstFrame = null
    installedSizeChanged = null
    installedShareEnded = null
    installedPointerRelease = null
    installedKeyboard = null
    installedControlKey = null
    installedInputMode = null
    installedCursorShape = null
    pointerInFrame = false
    pointerIcon = null
    cursorIcon = null
    cursorShape = null
  }

  override fun dispatchDraw(canvas: Canvas) {
    super.dispatchDraw(canvas)
    feedback.draw(canvas)
    drawDropHighlight(canvas)
  }

  // MARK: - Drag and drop

  /**
   * A file dragged from another app in split screen is a send. The drop opens
   * every URI while its grant is live and stages them; the event hands the
   * send run its token, and text-only items are never files.
   */
  override fun onDragEvent(event: DragEvent): Boolean = when (event.action) {
    DragEvent.ACTION_DRAG_STARTED -> {
      dropArmed = MirrorDrop.accepts(event.mimeTypes())
      setDropHighlight(false)
      dropArmed
    }
    DragEvent.ACTION_DRAG_ENTERED -> {
      setDropHighlight(dropArmed && MirrorDrop.highlights(event.mimeTypes()))
      dropArmed
    }
    DragEvent.ACTION_DRAG_LOCATION -> dropArmed
    DragEvent.ACTION_DRAG_EXITED -> {
      setDropHighlight(false)
      dropArmed
    }
    DragEvent.ACTION_DROP -> {
      dropArmed = false
      setDropHighlight(false)
      dropFiles(event)
    }
    DragEvent.ACTION_DRAG_ENDED -> {
      dropArmed = false
      setDropHighlight(false)
      true
    }
    else -> super.onDragEvent(event)
  }

  /** A drag's MIME types; a drag without a description offers none. */
  private fun DragEvent.mimeTypes(): List<String> {
    val description = clipDescription ?: return emptyList()
    return MirrorDrop.mimeTypes(description.mimeTypeCount, description::getMimeType)
  }

  private fun dropFiles(event: DragEvent): Boolean {
    val clip = event.clipData ?: return false
    val uris = (0 until clip.itemCount).map { index -> clip.getItemAt(index).uri?.toString() }
    val files = MirrorDrop.fileUris(uris)
    if (files.isEmpty()) return false
    // A cross-app drag grants read only for the drop: keep that grant while
    // the files are opened, as the composer does, and give it back after.
    val permissions = try {
      appContext.currentActivity?.requestDragAndDropPermissions(event)
    } catch (_: Exception) {
      null
    }
    val sources = if (permissions == null) {
      emptyList()
    } else {
      try {
        files.mapNotNull { uri ->
          try {
            AndroidHomeFileSource.open(context, Uri.parse(uri))
          } catch (_: Exception) {
            null
          }
        }
      } finally {
        runCatching { permissions.release() }
      }
    }
    if (sources.isEmpty()) {
      // The drag carried files, so silence would read as a lost drop.
      onDropFiles(mapOf("failed" to true))
      return false
    }
    val token = MirrorDropStaging.stage(sources)
    onDropFiles(mapOf("token" to token))
    return true
  }

  private fun setDropHighlight(on: Boolean) {
    if (dropHighlight == on) return
    dropHighlight = on
    invalidate()
  }

  private fun drawDropHighlight(canvas: Canvas) {
    if (!dropHighlight) return
    val edge = 2 * resources.displayMetrics.density
    dropEdge.strokeWidth = edge
    canvas.drawRect(0f, 0f, width.toFloat(), height.toFloat(), dropTint)
    canvas.drawRect(edge, edge, width - edge, height - edge, dropEdge)
  }

  override fun onAttachedToWindow() {
    super.onAttachedToWindow()
    liveView = WeakReference(this)
    // The Mac's picture is on this view from the next frame: the app switcher
    // must not keep a copy of it (Android 13+ hides only the Recents picture).
    protectRecents()
    context.getSystemService(DisplayManager::class.java)?.registerDisplayListener(displayListener, mainHandler)
    context.registerReceiver(powerListener, IntentFilter(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED))
    refreshDensity()
    sendStreamPreferences()
    sendMatchRequestSize()
    val binding = session.pictureBinding
    if (binding != null && MirrorLiveActivation.enabled(context)) {
      val view = WeakReference(this)
      val mount = MirrorMount(
        deliver = { notice -> view.get()?.receiveBoundPicture(notice) },
        hide = { view.get()?.hideBoundPicture() },
        hold = { remainingNanos -> view.get()?.hideBoundPicture(holdNanos = remainingNanos) },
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
    if (liveView?.get() === this) liveView = null
    endTextSelection()
    pictureMount?.let { session.pictureBinding?.unmount(it) }
    pictureMount = null
    // A retained picture is not presented until a new mount delivers it.
    pictureShown = false
    announcedPresentation = null
    detach()
    surfaceController?.stop()
    surfaceController = null
    removeOnLayoutChangeListener(densityLayout)
    context.getSystemService(DisplayManager::class.java)?.unregisterDisplayListener(displayListener)
    context.unregisterReceiver(powerListener)
    unprotectRecents()
    super.onDetachedFromWindow()
  }

  private fun protectRecents() {
    if (recentsHold != null) return
    recentsHold = RecentsProtection.acquire(appContext.currentActivity)
  }

  private fun unprotectRecents() {
    recentsHold?.release()
    recentsHold = null
  }

  /**
   * A short focus loss (shade, dialog, split screen, call banner) ends this
   * view's input but not its control: the session keeps the grant and its
   * picture, what is held is released exactly once, and the same presentation
   * re-arms when focus returns. A real hide, pause or surface loss still
   * withdraws through [markPictureHidden].
   */
  override fun onWindowFocusChanged(hasWindowFocus: Boolean) {
    super.onWindowFocusChanged(hasWindowFocus)
    // The attach path can run before the Activity exists; a window focus is
    // the next chance to take the Recents-preview share.
    if (hasWindowFocus) protectRecents()
    // A held frame is the old picture: leaving the front never keeps it.
    if (!hasWindowFocus) {
      endTextSelection()
      session.pictureBinding?.releaseHeldPicture()
    }
    val presentation = controlPresentation() ?: return
    if (!hasWindowFocus) {
      session.focusLost(presentation)
      releaseInputForFocusLoss()
    } else {
      session.focusRegained(presentation)
    }
  }

  /** Lets go of held keys, buttons, strokes and repeats without losing the picture. */
  private fun releaseInputForFocusLoss() {
    cancelLiftAsk()
    discardTrackpad()
    feedback.clear()
    if (strokeMode != StrokeMode.NONE && strokeMode != StrokeMode.CANCELLED) cancelStroke()
    hardware.cancel()
    balanceHeldKeys()
    invalidateEditor()
  }

  override fun onVisibilityChanged(changedView: View, visibility: Int) {
    super.onVisibilityChanged(changedView, visibility)
    if (pictureMount == null) return
    if (visibility != View.VISIBLE || !isShown) {
      // Hidden means nobody can see the frame: a held one goes now.
      session.pictureBinding?.releaseHeldPicture()
      markPictureHidden(ControlStopReason.VIEW_HIDDEN)
    } else {
      session.presentationStateChanged(controlPresentation())
    }
  }

  private fun receiveBoundPicture(notice: MirrorPictureNotice) {
    if (pictureMount !== notice.presentation.mount || !isAttachedToWindow || !isShown) return
    readiness.offer(notice)
    deliverBoundPicture()
  }

  /**
   * The owned surface is gone: nothing it showed may authorize input. The
   * touch is cancelled, held key edges are balanced and queued editor text is
   * dropped; a teardown of an older mount only clears this view's own state.
   *
   * With [holdNanos] the picture is being replaced on the same live
   * connection: the last drawn frame stays, dimmed and never interactive, for
   * that many nanoseconds at most - until the next frame draws or the
   * opening's own deadline passes. Input is withdrawn exactly as on a real
   * hide; only the pixels stay.
   */
  private fun hideBoundPicture(holdNanos: Long? = null) {
    readiness.clear()
    val wasPresented = pictureShown && picture != null
    pictureShown = false
    if (wasPresented && isAttachedToWindow) sendViewportChange()
    if (holdNanos != null) surfaceController?.holdPicture(holdNanos / 1_000_000)
    else surfaceController?.showPicture(false)
    markPictureHidden(ControlStopReason.SURFACE_LOSS)
  }

  /**
   * The exact presentation this view owns: the binding's current one, mounted
   * by this view. A cached picture from another mount never authorizes input.
   */
  internal fun controlPresentation(): MirrorPresentation? {
    val mount = pictureMount ?: return null
    val presentation = session.pictureBinding?.presentation ?: return null
    return presentation.takeIf { it.mount === mount }
  }

  /** Clears the shown state the session reads; republishing is deferred. */
  private fun markPictureHidden(reason: ControlStopReason) {
    // No picture is presented any more: the still cannot outlive it.
    endTextSelection()
    cancelLiftAsk()
    val presentation = controlPresentation() ?: return
    presentation.visible = false
    presentation.displayedFrameId = null
    presentation.drawnOwner = null
    presentation.displayedReadiness = 0
    session.withdrawControlForSurface(presentation, reason)
    discardTrackpad()
    feedback.clear()
    if (strokeMode != StrokeMode.NONE && strokeMode != StrokeMode.CANCELLED) cancelStroke()
    hardware.cancel()
    balanceHeldKeys()
    invalidateEditor()
  }

  /**
   * Whether the picture is actually presented right now. A live surface that
   * is hidden, detached or no longer owned has lost its pixels even while
   * the cached geometry stays ready. Without a surface path there is nothing
   * to lose, so only attachment matters.
   */
  private fun picturePresented(): Boolean {
    if (!isAttachedToWindow) return false
    if (surfaceController == null) return true
    val mount = pictureMount ?: return false
    return pictureShown && session.pictureBinding?.ownsMount(mount) == true
  }

  private fun deliverBoundPicture(): Boolean {
    val binding = session.pictureBinding ?: return false
    val notice = readiness.take(pane) {
      pictureMount === it.presentation.mount && isAttachedToWindow && isShown && binding.isCurrent(it)
    } ?: return false
    val newFrame = presentedFrameId != notice.frameId
    // A current delivery is the picture presented again. Restore readiness
    // before any viewport goes out, so a rehost is reported ready with its
    // prior zoom instead of as a loss.
    val surface = surfaceController ?: return false
    if (!binding.isCurrent(notice)) return false
    surface.showPicture(true)
    pictureShown = true
    // A held old frame is replaced here: the hold is over, the new pixels stay.
    binding.drawnHeldPicture()
    if (notice.kind == MirrorPictureNotice.Kind.FIRST || newFrame) {
      setFirstPicture(notice.size, notice.target)
      sendViewportChange()
    } else if (picture != notice.size) {
      applyPictureSizeChanged(notice.frameId, notice.size)
    } else if (notice.kind == MirrorPictureNotice.Kind.REHOST) {
      sendViewportChange()
    }
    if (!binding.isCurrent(notice)) {
      if (controlPresentation() === notice.presentation) hideBoundPicture()
      return false
    }
    presentedFrameId = notice.frameId
    if (notice.kind != MirrorPictureNotice.Kind.RESIZE &&
      (newFrame || announcedPresentation !== notice.presentation)
    ) {
      announcedPresentation = notice.presentation
      announcePicture(notice.size)
    }
    // Confirm only after the owned texture is actually shown: readiness and
    // input wait for this exact mount, frame and decoder generation.
    val presentation = notice.presentation
    presentation.visible = MirrorGeometry.isDrawable(pane, notice.size) && isShown
    presentation.focused = hasWindowFocus()
    presentation.displayedFrameId = notice.frameId
    presentation.drawnOwner = notice.grant.owner
    presentation.displayedReadiness = notice.readiness
    session.pictureDisplayed(presentation, notice.frameId)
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
    discardTrackpad()
    doubleTap.cancel()
    // A new share replaces the drawing: nothing of the old stroke may survive
    // into it. The stroke froze its pane, picture and ceiling, and its pending
    // delivery describes the old picture, so both go before the swap. A
    // committed press is balanced once; fingers still down stay latched out
    // until they lift, as iOS discardGesture does.
    releasePointer(null, null, tap = false)
    cancelTrailingDelivery()
    cancelScheduledTransform()
    cancelZoomAnimation()
    cancelLiftAsk()
    feedback.clear()
    pinch = null
    twoFinger = null
    scrollLease = null
    strokeLease = null
    scrollInFrame = false
    if (strokeMode != StrokeMode.NONE && strokeMode != StrokeMode.CANCELLED) {
      strokeMode = StrokeMode.CANCELLED
    }
    picture = size
    this.target = target
    // A window share always starts at fit and ignores startAt.
    base = if (
      target == MirrorSession.ShareTarget.WINDOW || !MirrorGeometry.startsFilled(startAt, pane, size)
    ) {
      MirrorBaseScale.FIT
    } else {
      MirrorBaseScale.FILL
    }
    zoom = if (base == MirrorBaseScale.FIT) {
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
   *
   * A proportional resolution adaptation (4K to 1080p) is not a geometry
   * change: the fitted size, the cover and every pan limit read only the
   * shape, so a live stroke's frozen picture still describes the drawing and
   * it is kept. Retiring it here snapped zoom and pan back to the stroke's
   * start. A real shape change still retires it; an owner change is a
   * different presentation and is dropped by the mount before this.
   */
  fun applyPictureSizeChanged(id: Int, size: MirrorGeometry.Size) {
    val current = picture
    if (session.lastFrame?.first != id || current == null) return
    if (!MirrorGeometry.isDrawable(pane, size) || !MirrorGeometry.sameShape(current, size)) {
      if (strokeMode != StrokeMode.NONE && strokeMode != StrokeMode.CANCELLED) cancelStroke()
    }
    cancelZoomAnimation()
    doubleTap.cancel()
    discardTrackpad()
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
    // The share is over: the frozen frame and its text go before anything else.
    endTextSelection()
    // The release goes first: a stop or disconnect with a finger down sends
    // one leftUp at the cached point before the view clears.
    releasePointer(null, null, tap = false)
    discardTrackpad()
    doubleTap.cancel()
    trackpad = MirrorTrackpadInterpreter()
    feedback.clear()
    scrollLease = null
    pendingFrame = null
    readiness.clear()
    presentedFrameId = null
    announcedPresentation = null
    surfaceController?.showPicture(false)
    pictureShown = false
    picture = null
    pointerInFrame = false
    pointerIcon = null
    zoom = MirrorGeometry.MIN_ZOOM
    base = MirrorBaseScale.FIT
    pan = MirrorGeometry.Point.ZERO
    gesture = "idle"
    strokeMode = StrokeMode.NONE
    pinch = null
    twoFinger = null
    scrollInFrame = false
    strokeMidX = 0.0
    strokeMidY = 0.0
    cancelHold()
    cancelTrailingDelivery()
    cancelScheduledTransform()
    cancelZoomAnimation()
    cancelLiftAsk()
    surfaceController?.requestHighRefresh(false)
    post { sendViewportChange() }
  }

  // MARK: - Viewport

  fun currentViewport(): Map<String, Any> = viewportAt(zoom, pan)

  /** The viewport the drawing has at [atZoom] and [atPan]; commands report their target. */
  private fun viewportAt(atZoom: Double, atPan: MirrorGeometry.Point): Map<String, Any> {
    val picture = picture
    if (picture == null || !MirrorGeometry.isDrawable(pane, picture) || !picturePresented()) {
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
    val clamped = MirrorGeometry.clampZoom(atZoom, ceiling)
    val fitted = MirrorGeometry.fittedSize(pane, picture)
    val settledPan = if (clamped == MirrorGeometry.MIN_ZOOM) {
      MirrorGeometry.Point.ZERO
    } else {
      MirrorGeometry.clampPan(atPan, MirrorGeometry.panLimits(pane, fitted, clamped))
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
      // The mode, not an equality of numbers: a pinch from Fit can pass the
      // cover and still read Fit, the way the iOS scroll-view port reports
      // it. The tie at zoom 1 reads Fit either way.
      "isCover" to (base == MirrorBaseScale.FILL),
      // No threshold in it: the pan limits at zoom 1 are zero on both axes,
      // so `zoom > 1` covers every moved picture too (§4.4).
      "fitAvailable" to (clamped > MirrorGeometry.MIN_ZOOM),
      "gesture" to gesture,
    )
  }

  /** The native matrix alone: the picture follows the fingers with no JS roundtrip. */
  private fun applyTransform() {
    surfaceController?.applyTransform(pane, picture, zoom, pan, density)
  }

  /**
   * A sample updated zoom or pan: the matrix follows once this display frame.
   * The first sample of a burst posts the callback; the rest are folded in,
   * and the frame reads the model as it stands then, so the newest sample wins.
   */
  private fun scheduleTransform() {
    val token = transformFrames.offer(applyTransformAction) ?: return
    transformFrameToken = token
    Choreographer.getInstance().postFrameCallback(applyTransformFrame)
  }

  /** Ends the burst: a queued frame must not apply after the stroke is over. */
  private fun cancelScheduledTransform() {
    transformFrames.cancel()
    transformFrameToken = 0L
    Choreographer.getInstance().removeFrameCallback(applyTransformFrame)
  }

  /**
   * The stroke ended before its last frame ran: apply the newest model once
   * now, then drop the callback. Release loses neither the final state nor
   * the guarantee that nothing applies after it.
   */
  private fun flushScheduledTransform() {
    if (!transformFrames.isPending) return
    cancelScheduledTransform()
    applyTransform()
  }

  private fun emitViewportChange() {
    onViewportChange(currentViewport())
  }

  private fun sendViewportChange() {
    cancelScheduledTransform()
    applyTransform()
    emitViewportChange()
  }

  /**
   * One frame of a zoom command. The frame already runs on the display
   * clock, so the matrix applies directly instead of through the coalescer.
   * Intermediate viewports keep the pinch cadence; the last frame emits once
   * in full and drops any trailing delivery it supersedes.
   */
  private fun stepZoomAnimation(frameTimeNanos: Long) {
    val animation = zoomAnimation ?: return
    val elapsedMs = (frameTimeNanos - zoomAnimationStartNanos) / 1_000_000L
    val finished = animation.isFinished(elapsedMs)
    val frame = animation.frameAt(elapsedMs)
    zoom = frame.zoom
    pan = frame.pan
    applyTransform()
    if (finished) {
      zoomAnimation = null
      cancelTrailingDelivery()
      emitViewportChange()
      return
    }
    emitViewportThrottled()
    Choreographer.getInstance().postFrameCallback(zoomAnimationFrame)
  }

  private fun startZoomAnimation(animation: MirrorZoomAnimation) {
    cancelZoomAnimation()
    zoomAnimation = animation
    zoomAnimationStartNanos = System.nanoTime()
    Choreographer.getInstance().postFrameCallback(zoomAnimationFrame)
  }

  /**
   * A new command, a touch or a geometry change owns the drawing: the motion
   * stops where it is, leaving the shown state as the new start.
   */
  private fun cancelZoomAnimation() {
    if (zoomAnimation == null) return
    zoomAnimation = null
    Choreographer.getInstance().removeFrameCallback(zoomAnimationFrame)
  }

  /**
   * Intermediate pinch and pan moves: the model takes every sample and the
   * native matrix follows once per display frame, so the surface shows the
   * newest state on that frame. Only the JavaScript viewport event goes out
   * at most 30 times a second (§4.4), with one trailing delivery of the latest
   * state so the newest move is never dropped. Classification and settle
   * events stay immediate.
   */
  private fun sendViewportChangeThrottled() {
    scheduleTransform()
    emitViewportThrottled()
  }

  /** The JS cadence alone: the caller already scheduled the native transform. */
  private fun emitViewportThrottled() {
    when (val decision = emitCadence.offer(SystemClock.uptimeMillis())) {
      MirrorEmitCadence.Decision.EmitNow -> {
        // The pending delivery would only repeat this state: drop it.
        if (trailingPending) {
          mainHandler.removeCallbacks(trailingEmit)
          trailingPending = false
        }
        frameStats.emitted()
        emitViewportChange()
      }
      is MirrorEmitCadence.Decision.EmitLater -> {
        frameStats.coalesced()
        trailingPending = true
        mainHandler.postDelayed(trailingEmit, decision.delayMs)
      }
      MirrorEmitCadence.Decision.KeepPending -> frameStats.coalesced()
    }
  }

  private fun cancelTrailingDelivery() {
    if (trailingPending) {
      mainHandler.removeCallbacks(trailingEmit)
      trailingPending = false
    }
    emitCadence.cancel()
  }

  /** One line per pinch stroke, then a clean slate; silent when no sample was seen. */
  private fun reportFrameStats() {
    frameStats.summary()?.let { Log.i(TAG, it) }
    frameStats.reset()
  }

  // MARK: - Commands

  fun fit(animated: Boolean = true): Map<String, Any> {
    val picture = picture ?: return currentViewport()
    if (strokeMode != StrokeMode.NONE || !MirrorGeometry.isDrawable(pane, picture) ||
      !picturePresented()
    ) return currentViewport()
    cancelZoomAnimation()
    val baseChanged = base != MirrorBaseScale.FIT
    base = MirrorBaseScale.FIT
    gesture = "idle"
    return moveZoomTo(
      picture, ceilingZoom, null, MirrorGeometry.MIN_ZOOM,
      MirrorZoomAnimation.animates(animated, baseChanged),
    )
  }

  /** The presented picture, or the same `noPicture` rejection as a failed draw. */
  private fun requirePresentedPicture(): MirrorGeometry.Size {
    val picture = picture
    if (picture == null || !MirrorGeometry.isDrawable(pane, picture) || !picturePresented()) {
      throw MirrorModuleError("noPicture", "There is no picture to zoom.")
    }
    return picture
  }

  fun setZoom(
    zoom: Double,
    anchor: MirrorGeometry.Point?,
    animated: Boolean = true,
  ): Map<String, Any> {
    val picture = requirePresentedPicture()
    // The rollback snapshot is live even before classification and during scroll.
    if (strokeMode != StrokeMode.NONE) return currentViewport()
    cancelZoomAnimation()
    val ceiling = MirrorGeometry.maxZoom(coverZoom)
    // The base is the floor: from Fill a command cannot go under the cover.
    val next = maxOf(MirrorGeometry.clampZoom(zoom, ceiling), baseFloor)
    return moveZoomTo(picture, ceiling, anchor, next, animated)
  }

  /**
   * The one target path for a command: applied in a single step when
   * [animated] is false or the target is already the drawing, otherwise
   * handed to the frame sequence. The anchor defaults to the pane centre.
   * Either way it returns the resolved target viewport, so a caller reads
   * the destination even while the frames are still running.
   */
  private fun moveZoomTo(
    picture: MirrorGeometry.Size,
    ceiling: Double,
    anchor: MirrorGeometry.Point?,
    target: Double,
    animated: Boolean,
  ): Map<String, Any> {
    val at = anchor ?: MirrorGeometry.Point(pane.width / 2, pane.height / 2)
    val animation =
      MirrorZoomAnimation.plan(pane, picture, ceiling, at, zoom, pan, target, animated)
    if (animation != null) {
      startZoomAnimation(animation)
      return viewportAt(animation.targetZoom, animation.targetPan)
    }
    applyZoom(picture, ceiling, at, target)
    sendViewportChange()
    return viewportAt(zoom, pan)
  }

  /** The target applied once: the pinch step about [at], or a recentre at fit. */
  private fun applyZoom(
    picture: MirrorGeometry.Size,
    ceiling: Double,
    at: MirrorGeometry.Point,
    target: Double,
  ) {
    if (target == MirrorGeometry.MIN_ZOOM) {
      zoom = target
      pan = MirrorGeometry.Point.ZERO
      return
    }
    val fitted = MirrorGeometry.fittedSize(pane, picture)
    // A set about an anchor is a pinch whose midpoint never moved (§5.4).
    val step = MirrorGeometry.pinchStep(
      zoom, pan, pane, fitted, ceiling, from = at, to = at, factor = target / zoom,
    )
    zoom = target
    pan = step.pan
  }

  /**
   * Fill resolves its own target: the cover of this view's committed pane and
   * picture, computed here on the main thread when the command runs. It never
   * trusts a ratio JavaScript read earlier, so a resize between the last event
   * and the press cannot apply an obsolete zoom. It refuses a mount whose
   * texture is no longer presenting the picture. The base moves to Fill: a
   * base change establishes a new reference, it does not recentre — the pan
   * stays anchored at the pane centre, as on iOS.
   */
  fun fill(animated: Boolean = true): Map<String, Any> {
    val picture = requirePresentedPicture()
    // The rollback snapshot is live even before classification and during scroll.
    if (strokeMode != StrokeMode.NONE) return currentViewport()
    cancelZoomAnimation()
    base = MirrorBaseScale.FILL
    val cover = MirrorGeometry.coverZoom(pane, picture)
    return moveZoomTo(picture, MirrorGeometry.maxZoom(cover), null, cover, animated)
  }

  fun zoomBy(
    factor: Double,
    anchor: MirrorGeometry.Point?,
    animated: Boolean = true,
  ): Map<String, Any> {
    if (picture == null) throw MirrorModuleError("noPicture", "There is no picture to zoom.")
    // A second Zoom In during the run compounds the command's target, not
    // the zoom a frame happened to show: two 2x steps from fit end at 4x.
    val next = MirrorZoomAnimation.zoomByTarget(zoom, zoomAnimation?.targetZoom, factor)
    return setZoom(next, anchor, animated)
  }

  // MARK: - Layout (§5.5)

  override fun onConfigurationChanged(newConfig: Configuration) {
    super.onConfigurationChanged(newConfig)
    refreshDensity()
  }

  private val densityLayout = object : View.OnLayoutChangeListener {
    override fun onLayoutChange(
      view: View, left: Int, top: Int, right: Int, bottom: Int,
      oldLeft: Int, oldTop: Int, oldRight: Int, oldBottom: Int,
    ) {
      view.removeOnLayoutChangeListener(this)
      if (densityChanged) updateDisplayMetrics(width, height)
    }
  }

  private fun refreshDensity() {
    if (!densityChanged) return
    cancelLiftAsk()
    cancelScheduledTransform()
    if (strokeMode != StrokeMode.NONE && strokeMode != StrokeMode.CANCELLED) cancelStroke()
    discardTrackpad()
    hardware.cancel()
    if (isLayoutRequested) {
      removeOnLayoutChangeListener(densityLayout)
      addOnLayoutChangeListener(densityLayout)
    } else {
      updateDisplayMetrics(width, height)
    }
  }

  override fun onSizeChanged(width: Int, height: Int, oldWidth: Int, oldHeight: Int) {
    super.onSizeChanged(width, height, oldWidth, oldHeight)
    updateDisplayMetrics(width, height)
  }

  private fun updateDisplayMetrics(width: Int, height: Int) {
    val redraw = densityChanged
    if (redraw) {
      cancelLiftAsk()
      cancelScheduledTransform()
    }
    val current = resources.displayMetrics.density
    val next = MirrorGeometry.Size(width / current.toDouble(), height / current.toDouble())
    val paneChanged = next != pane
    if ((paneChanged || redraw) && strokeMode != StrokeMode.NONE && strokeMode != StrokeMode.CANCELLED) {
      // A hold or drag caches geometry of the old pane: cancel it first.
      cancelStroke()
    }
    if (paneChanged || redraw) discardTrackpad()
    density = current
    if (paneChanged) {
      updatePane(next)
      if (picture?.let { !MirrorGeometry.isDrawable(next, it) } == true) {
        // A collapsed pane can no longer show the frame: authority follows.
        pictureShown = false
        surfaceController?.showPicture(false)
        markPictureHidden(ControlStopReason.PANE_COLLAPSED)
      } else if (picture != null) {
        // A regrown pane holds no confirmed frame: ask for one fresh report
        // before this presentation may be offered again.
        session.presentationStateChanged(controlPresentation())
      }
    }
    deliverForLayout(paneChanged = paneChanged)
    if (paneChanged) {
      sendStreamPreferences()
    } else if (redraw) {
      applyTransform()
    }
  }

  /** §5.5 state update without emission: the layout pass emits exactly once below. */
  private fun updatePane(next: MirrorGeometry.Size) {
    // A resize supersedes the animation's frozen pane, not its command: land
    // on the target so Fit stays at 1 and Fill retargets the new cover.
    // Stopping at the last frame would stick a Fit from Fill at, say, 1.4x.
    zoomAnimation?.let { animation ->
      zoom = animation.targetZoom
      pan = animation.targetPan
    }
    cancelZoomAnimation()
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
   * limits. The base is the floor throughout: a Fill drawing never drops
   * under the new cover, whatever the resize, so a Fill view cannot come
   * back reporting fit.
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
    val raw = if (zoom == MirrorGeometry.MIN_ZOOM) {
      MirrorGeometry.ZoomStep(MirrorGeometry.MIN_ZOOM, MirrorGeometry.Point.ZERO)
    } else if (oldCover != null && zoom == oldCover) {
      MirrorGeometry.ZoomStep(
        cover,
        MirrorGeometry.clampPan(scaled, MirrorGeometry.panLimits(pane, fitted, cover)),
      )
    } else {
      val kept = MirrorGeometry.clampZoom(zoom, ceiling)
      if (kept == MirrorGeometry.MIN_ZOOM) {
        MirrorGeometry.ZoomStep(kept, MirrorGeometry.Point.ZERO)
      } else {
        MirrorGeometry.ZoomStep(
          kept,
          MirrorGeometry.clampPan(scaled, MirrorGeometry.panLimits(pane, fitted, kept)),
        )
      }
    }
    // The base is the floor: a Fill base retargets whatever the zoom reads,
    // even a stale fit, up to the new cover.
    if (base == MirrorBaseScale.FILL && raw.zoom < cover) {
      return MirrorGeometry.ZoomStep(
        cover,
        MirrorGeometry.clampPan(raw.pan, MirrorGeometry.panLimits(pane, fitted, cover)),
      )
    }
    return raw
  }

  // MARK: - Touches

  override fun onTouchEvent(event: MotionEvent): Boolean {
    // The Select text still owns the picture: nothing of it reaches the Mac.
    if (textSelectionView != null) return true
    val mouse = event.isHardwarePointer()
    if (event.actionMasked != MotionEvent.ACTION_CANCEL) {
      if (mouse && trackpadActive) return true
      if (controlStroke?.let { it.mouse != mouse } == true) return true
    }
    if (event.actionMasked == MotionEvent.ACTION_DOWN) {
      takeControlIfHeld()
      hardware.cancel()
      // Android also wraps a secondary button press in a touch down/up.
      secondaryTouch = event.isHardwarePointer() &&
        event.isButtonPressed(MotionEvent.BUTTON_SECONDARY) && !event.isButtonPressed(MotionEvent.BUTTON_PRIMARY)
    }
    if (secondaryTouch) {
      if (event.actionMasked == MotionEvent.ACTION_CANCEL || event.actionMasked == MotionEvent.ACTION_UP) {
        secondaryTouch = false
      }
      return true
    }
    // A contact owns the drawing: a zoom command still moving stops here, and
    // a stopped Fill lands on its cover rather than a letterboxed frame.
    if (event.actionMasked == MotionEvent.ACTION_DOWN) {
      cancelZoomAnimation()
      holdBaseFloor()
    }
    when (event.actionMasked) {
      // This view owns the whole stream, multi-touch included: an ancestor
      // must not steal a pinch halfway (its ACTION_CANCEL would end it).
      MotionEvent.ACTION_DOWN -> parent?.requestDisallowInterceptTouchEvent(true)
      MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL ->
        parent?.requestDisallowInterceptTouchEvent(false)
    }
    if (densityChanged) {
      if (event.actionMasked == MotionEvent.ACTION_UP || event.actionMasked == MotionEvent.ACTION_CANCEL) {
        strokeMode = StrokeMode.NONE
      } else {
        strokeMode = StrokeMode.CANCELLED
      }
      return true
    }
    val trackpadTime = event.eventTime / 1000.0
    if (trackpadActive ||
      (event.actionMasked == MotionEvent.ACTION_DOWN && !mouse && canStartTrackpad)
    ) {
      if (handleTrackpad(event, trackpadTime)) return true
    }
    when (event.actionMasked) {
      MotionEvent.ACTION_DOWN -> {
        // A new contact owns the view: the last pinch's pending ask is stale.
        cancelLiftAsk()
        if (strokeMode == StrokeMode.CANCELLED) return true // latched until every finger lifts
        frameStats.reset()
        strokeMode = StrokeMode.POINTER
        pinch = null
        twoFinger = null
        strokeZoom = zoom
        strokePan = pan
        // Captured at first contact, even when null: a grant acquired
        // mid-stroke is never used by it.
        strokeLease = currentLease()
        strokeLease?.pendingFieldTap = null
        beginPointer(event.getX(0) / density.toDouble(), event.getY(0) / density.toDouble(), mouse)
      }
      MotionEvent.ACTION_POINTER_DOWN -> {
        if (strokeMode == StrokeMode.CANCELLED) return true
        if (event.pointerCount == 2) {
          // A second finger is never a tap: forget a pending first tap.
          doubleTap.cancel()
          if (strokeMode != StrokeMode.PINCH && strokeMode != StrokeMode.SCROLL) {
            val stroke = controlStroke
            if (stroke != null && !stroke.committed) {
              // A second finger before the click was committed: zero packets.
              cancelControlStroke()
            } else {
              // A second finger takes over: balance the pointer already sent,
              // then the stroke is undecided until the first move.
              releasePointer(null, null)
            }
            strokeMode = StrokeMode.UNDECIDED
            strokeZoom = zoom
            strokePan = pan
            twoFinger = MirrorTwoFingerGesture(touchSlop(), pinchEnabled)
            // The lease from first contact stays: a second finger never
            // upgrades a view-only stroke into a remote one.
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
            startPinch()
            applyPinchEvent(event)
          }
        }
        event.pointerCount == 2 && strokeMode == StrokeMode.PINCH -> applyPinchEvent(event)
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
        releasePointer(null, null, tap = false)
        liftTransition(remaining = 0, liftedX = null, liftedY = null)
        // An interrupted stroke is not a settle: no keyframe ask.
        cancelLiftAsk()
        doubleTap.cancel()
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
    twoFinger(event) { spacing, midX, midY ->
      strokeSpacing = spacing
      strokeMidX = midX
      strokeMidY = midY
      lastSpacing = spacing
      lastMidX = midX
      lastMidY = midY
      pinch?.rebaseline(spacing, midX, midY)
      twoFinger?.rebaseline(spacing, MirrorGeometry.Point(midX, midY))
    }
  }

  private fun touchSlop(): Double =
    ViewConfiguration.get(context).scaledTouchSlop.toDouble() / density

  private fun classifyTwoFinger(event: MotionEvent): StrokeMode {
    twoFinger(event) { spacingNow, midX, midY ->
      val mid = MirrorGeometry.Point(midX, midY)
      // One two-finger stroke is classified once: an ambiguous sample leaves it
      // undecided, and a decided one never changes (§4.4).
      val decision = twoFinger?.sample(spacingNow, mid)
        ?: MirrorTwoFingerGesture.Mode.UNDECIDED
      if (decision == MirrorTwoFingerGesture.Mode.UNDECIDED) return StrokeMode.UNDECIDED
      strokeMode = if (decision == MirrorTwoFingerGesture.Mode.PINCH) {
        StrokeMode.PINCH
      } else {
        StrokeMode.SCROLL
      }
      lastSpacing = spacingNow
      lastMidX = midX
      lastMidY = midY
      if (strokeMode == StrokeMode.PINCH) {
        gesture = "pinching"
        scrollLease = null
        frameStats.emitted()
        sendViewportChange()
        return strokeMode
      }
      // A scroll sends only when its landing midpoint started on the
      // frame. A later re-baseline does not change this.
      val fraction = picture?.let {
        MirrorGeometry.frameFraction(
          MirrorGeometry.Point(strokeMidX, strokeMidY), pane, it, zoom, pan,
        )
      }
      scrollInFrame = fraction?.let(MirrorGeometry::isInsideFrame) ?: false
      // The lease captured at contact, never one acquired mid-stroke. While
      // the picture is zoomed these two fingers pan it locally, so a local
      // pan stays deliberate and never turns into Mac scroll by accident.
      val lease = strokeLease?.takeIf {
        scrollInFrame && zoom <= MirrorGeometry.MIN_ZOOM && currentLease() === it
      }
      scrollLease = lease
      // The classifying move is real movement: send it instead of discarding
      // it, and pan locally when there is no remote lease.
      if (lease != null) {
        sendControlScroll(strokeMidX, strokeMidY, midX, midY, lease)
      } else {
        panBy(midX - strokeMidX, midY - strokeMidY)
      }
    }
    return strokeMode
  }

  /** Opens the classified pinch at the landing baseline the first step zooms from. */
  private fun startPinch() {
    val picture = picture ?: return
    if (!MirrorGeometry.isDrawable(pane, picture) || !(strokeSpacing > 0)) return
    // The base freezes for the stroke: the gesture magnifies on top of it and
    // never toggles it, and a Fill stroke floors at the cover from the first
    // sample. A mid-stroke base change cannot happen: every command and pane
    // change cancels the stroke first, and a same-shape picture resize moves
    // no limit it froze.
    pinch = MirrorPinchStroke(
      pane = pane,
      picture = picture,
      ceiling = ceilingZoom,
      startZoom = zoom,
      startPan = pan,
      spacing = strokeSpacing,
      mid = MirrorGeometry.Point(strokeMidX, strokeMidY),
      base = base,
    )
    surfaceController?.requestHighRefresh(true)
  }

  private fun applyPinchEvent(event: MotionEvent) {
    twoFinger(event) { spacingNow, midX, midY -> applyPinchSample(spacingNow, midX, midY) }
  }

  private fun applyPinchSample(spacing: Double, midX: Double, midY: Double) {
    frameStats.sample()
    val pinch = pinch ?: return
    if (!pinch.sample(spacing, midX, midY)) return
    val nextZoom = pinch.zoom
    val nextPanX = pinch.panX
    val nextPanY = pinch.panY
    // A sample held at the ceiling, the floor or a pan edge repeats the shown
    // state: no Point, no frame, nothing to redraw.
    if (nextZoom == zoom && nextPanX == panX && nextPanY == panY) return
    zoom = nextZoom
    panX = nextPanX
    panY = nextPanY
    // The model is newest; the matrix follows once this display frame. The
    // JS event alone keeps its cadence.
    scheduleTransform()
    emitViewportThrottled()
  }

  private fun sendTwoFingerScroll(event: MotionEvent) {
    twoFinger(event) { spacingNow, midX, midY ->
      val lease = scrollLease
      // Re-checked per sample: authority can be revoked mid-stroke.
      if (lease != null && currentLease() === lease) {
        sendControlScroll(lastMidX, lastMidY, midX, midY, lease)
      } else {
        panBy(midX - lastMidX, midY - lastMidY)
      }
      lastSpacing = spacingNow
      lastMidX = midX
      lastMidY = midY
    }
  }

  /** View-only pan while zoomed: the picture moves, nothing goes to the Mac. */
  private fun panBy(dx: Double, dy: Double) {
    if (zoom <= MirrorGeometry.MIN_ZOOM) return
    val picture = picture ?: return
    // The same limits as panLimits+clampPan, computed without their objects:
    // this runs on every move of a pan stroke.
    val fit = MirrorGeometry.fitScale(pane, picture)
    val limitX = maxOf(0.0, (picture.width * fit * zoom - pane.width) / 2)
    val limitY = maxOf(0.0, (picture.height * fit * zoom - pane.height) / 2)
    val nextX = (panX + dx).coerceIn(-limitX, limitX)
    val nextY = (panY + dy).coerceIn(-limitY, limitY)
    // Held at an edge: the matrix is already there, so no frame is posted.
    if (nextX == panX && nextY == panY) return
    panX = nextX
    panY = nextY
    surfaceController?.requestHighRefresh(true)
    sendViewportChangeThrottled()
  }

  // MARK: - Touchpad (relative pointer over the same absolute events)

  /** Touchpad needs the live armed grant and a picture to map into. */
  private val canStartTrackpad: Boolean
    get() = session.controlInputMode == MirrorInputMode.TOUCHPAD &&
      picture != null && currentLease() != null

  /**
   * The session's mode changed: no gesture crosses it, and a pressed button is
   * balanced once. Returning to Direct Touch drops the interpreter, so a later
   * Touchpad seeds from its first valid point.
   */
  private fun applyInputMode(mode: String) {
    hardware.cancel()
    // A mode change owns the gesture: no ask from the last pinch survives it.
    cancelLiftAsk()
    doubleTap.cancel()
    if (trackpadActive) discardTrackpad()
    if (strokeMode != StrokeMode.NONE && strokeMode != StrokeMode.CANCELLED) cancelStroke()
    feedback.clear()
    if (mode == MirrorInputMode.DIRECT_TOUCH) trackpad.reset()
  }

  /**
   * The one pointer-to-frame conversion every Touchpad path uses: down, move,
   * up and both midpoints. The raw event is view-space dp; the interpreter
   * only ever sees frame fractions, exactly like the Swift side.
   */
  private fun trackpadFraction(
    event: MotionEvent, index: Int, picture: MirrorGeometry.Size?,
  ): MirrorGeometry.Point? = picture?.let {
    MirrorGeometry.frameFraction(pointerIndex(event, index), pane, it, zoom, pan)
  }

  /** Both fingers in frame fractions: the midpoint drives scroll, each start the slop. */
  private fun trackpadPoints(
    event: MotionEvent, picture: MirrorGeometry.Size?,
  ): Pair<MirrorGeometry.Point?, MirrorGeometry.Point?> {
    if (picture == null || event.pointerCount < 2) return null to null
    return trackpadFraction(event, 0, picture) to trackpadFraction(event, 1, picture)
  }

  /** Consumes the event when the Touchpad owns it. */
  private fun handleTrackpad(event: MotionEvent, time: Double): Boolean {
    val picture = picture
    when (event.actionMasked) {
      MotionEvent.ACTION_DOWN -> {
        // A Touchpad contact owns the view: the last pinch's pending ask is stale.
        cancelLiftAsk()
        if (trackpadActive) discardTrackpad()
        val lease = currentLease() ?: return false
        if (!canStartTrackpad) return false
        trackpadActive = true
        trackpadLease = lease
        lease.pendingFieldTap = null
        sendTrackpad(trackpad.begin(trackpadFraction(event, 0, picture), picture, time))
        scheduleTrackpadHold()
        return true
      }
      MotionEvent.ACTION_POINTER_DOWN -> {
        if (event.pointerCount == 2) {
          cancelTrackpadHold()
          val (first, second) = trackpadPoints(event, picture)
          sendTrackpad(trackpad.secondDown(first, second, picture, time))
        } else {
          discardTrackpad()
        }
        return true
      }
      MotionEvent.ACTION_MOVE -> {
        when (event.pointerCount) {
          1 -> sendTrackpad(trackpad.move(trackpadFraction(event, 0, picture), picture, time))
          2 -> {
            val (first, second) = trackpadPoints(event, picture)
            sendTrackpad(trackpad.secondMove(first, second))
          }
          else -> Unit
        }
        return true
      }
      MotionEvent.ACTION_POINTER_UP -> {
        trackpad.partialLift()
        return true
      }
      MotionEvent.ACTION_UP -> {
        sendTrackpad(trackpad.end(trackpadFraction(event, 0, picture), picture, time))
        cancelTrackpadHold()
        trackpadLease = null
        trackpadActive = false
        return true
      }
      MotionEvent.ACTION_CANCEL -> {
        cancelLiftAsk()
        discardTrackpad()
        if (strokeMode == StrokeMode.CANCELLED) endStroke()
        return true
      }
    }
    return false
  }

  private fun scheduleTrackpadHold() {
    cancelTrackpadHold()
    val hold = Runnable {
      trackpadHold = null
      if (!trackpadActive) return@Runnable
      val picture = picture ?: return@Runnable
      sendTrackpad(trackpad.hold(picture))
    }
    trackpadHold = hold
    mainHandler.postDelayed(hold, 500)
  }

  private fun cancelTrackpadHold() {
    trackpadHold?.let { mainHandler.removeCallbacks(it) }
    trackpadHold = null
  }

  /** Drop the stroke; a pressed button is balanced exactly once. */
  private fun discardTrackpad() {
    cancelTrackpadHold()
    sendTrackpad(trackpad.cancel())
    trackpadLease = null
    trackpadActive = false
  }

  private fun sendTrackpad(events: List<MirrorTrackpadEvent>) {
    val lease = trackpadLease ?: return
    sendPointerEvents(events, lease)
  }

  // MARK: - Flex control surface

  /**
   * One sample from the Flex control surface, the lower page's touchpad. The
   * point is surface-local dp and the surface's width is the isotropic
   * divisor, so the sample never depends on where the picture sits. The
   * interpreter, the lease and the hold timer are the ones a finger on the
   * picture uses; the surface is a touchpad by nature, so it does not wait for
   * the picture's own mode to say Touchpad.
   */
  fun trackpadEvent(
    phase: String,
    time: Double,
    surfaceWidth: Double,
    x: Double,
    y: Double,
  ) {
    val picture = picture
    val point = MirrorTouchpadSurface.relative(MirrorGeometry.Point(x, y), surfaceWidth)
      ?: return
    when (phase) {
      "begin" -> {
        if (trackpadActive) discardTrackpad()
        val lease = currentLease() ?: return
        trackpadActive = true
        trackpadLease = lease
        lease.pendingFieldTap = null
        sendTrackpad(trackpad.begin(point, picture, time))
        scheduleTrackpadHold()
      }
      "move" -> if (trackpadActive) sendTrackpad(trackpad.move(point, picture, time))
      "end" -> {
        if (!trackpadActive) return
        sendTrackpad(trackpad.end(point, picture, time))
        cancelTrackpadHold()
        trackpadLease = null
        trackpadActive = false
      }
      else -> discardTrackpad()
    }
  }

  private fun sendPointerEvents(events: List<MirrorTrackpadEvent>, lease: MirrorControlLease) {
    for (event in events) {
      when (event) {
        is MirrorTrackpadEvent.Pointer ->
          session.sendControlPointer(event.action, interior(event.fraction), lease, tap = event.tap)
        is MirrorTrackpadEvent.Scroll ->
          session.sendControlScroll(event.x, event.y, event.dx, event.dy, lease)
      }
    }
  }

  private fun sendControlScroll(
    fromX: Double, fromY: Double, toX: Double, toY: Double, lease: MirrorControlLease,
  ) {
    if (!scrollInFrame) return
    if (currentLease() !== lease) return
    val picture = picture ?: return
    val from = MirrorGeometry.frameFraction(
      MirrorGeometry.Point(fromX, fromY), pane, picture, zoom, pan,
    ) ?: return
    val to = MirrorGeometry.frameFraction(
      MirrorGeometry.Point(toX, toY), pane, picture, zoom, pan,
    ) ?: return
    val scroll = MirrorGeometry.frameScroll(from, to)
    session.sendControlScroll(
      interior(scroll.x, picture.width), interior(scroll.y, picture.height),
      scroll.dx, scroll.dy, lease,
    )
  }

  /** The last interior pixel on one axis: the host's `CGRect.contains` excludes 1.0. */
  private fun interior(fraction: Double, size: Double): Double =
    fraction.coerceIn(0.0, MirrorGeometry.interiorLimit(size))

  private fun interior(point: MirrorGeometry.Point): MirrorGeometry.Point =
    MirrorGeometry.clampToFrame(point, picture)

  /**
   * Both fingers as spacing and midpoint. Inline with primitives so the
   * per-sample path allocates nothing: it runs at the touch rate.
   */
  private inline fun twoFinger(
    event: MotionEvent,
    block: (spacing: Double, midX: Double, midY: Double) -> Unit,
  ) {
    val firstX = event.getX(0) / density.toDouble()
    val firstY = event.getY(0) / density.toDouble()
    val secondX = event.getX(1) / density.toDouble()
    val secondY = event.getY(1) / density.toDouble()
    block(hypot(secondX - firstX, secondY - firstY), (firstX + secondX) / 2, (firstY + secondY) / 2)
  }

  private fun liftTransition(remaining: Int, liftedX: Double?, liftedY: Double?) {
    if (remaining == 0) {
      if (strokeMode == StrokeMode.POINTER && liftedX != null && liftedY != null) {
        // A tap is down + up with no drag, so a stationary tap sends input.
        val wasTap = liftWasTap(liftedX, liftedY)
        // Read before releasePointer consumes the stroke: with a control
        // lease the taps went to the Mac as clicks, and a double-tap there is
        // a double-click, never a local zoom reset.
        val wasControlTap = controlStroke != null
        releasePointer(liftedX, liftedY)
        endStroke()
        if (wasTap && !wasControlTap) {
          noteTap(liftedX, liftedY)
        } else {
          doubleTap.cancel()
        }
      } else {
        endStroke()
      }
      return
    }
    // Otherwise the stroke stays classified until the last lift: no settle,
    // no reclassification, and no pointer for the finger left down. A scroll
    // is not a pointer; at 1.01 a one-finger lift must not reset zoom to 1.
  }

  /**
   * Whether this lift was a committed tap rather than a drag or a hold: the
   * double-tap detector only ever sees these. Read before [releasePointer],
   * which consumes the stroke. A control tap is an uncommitted press (slop
   * or hold would have committed it); a view-only tap is a stationary lift
   * with no hold.
   */
  private fun liftWasTap(x: Double, y: Double): Boolean {
    val stroke = controlStroke
    if (stroke != null) return !stroke.committed
    if (!press.isDown) return false
    return hypot(x - downX, y - downY) <= touchSlop() && !holdFired
  }

  /**
   * A completed single-finger tap's lift in view-only mode: the second of
   * two quick, close taps returns the drawing to its own base through the
   * existing Fit/Fill path — local only, no new wire. A controlling tap
   * never reaches here: the Mac got its clicks. At the base there is
   * nothing to reset.
   */
  private fun noteTap(x: Double, y: Double) {
    if (!doubleTap.tap(x, y, SystemClock.uptimeMillis())) return
    val picture = picture
    if (base == MirrorBaseScale.FILL) {
      if (picture != null && MirrorGeometry.isDrawable(pane, picture) && picturePresented()) {
        fill(animated = false)
      }
    } else if (zoom > MirrorGeometry.MIN_ZOOM) {
      fit(animated = false)
    }
  }

  /**
   * Three fingers cancel the pinch, put the zoom back where the stroke found
   * it, and latch until every finger lifts (§5.4). Finger identities are
   * retained: the latch holds with fingers still down, and the next lift
   * never ends a stroke that is not over.
   */
  private fun cancelStroke() {
    val stroke = controlStroke
    if (stroke != null && !stroke.committed) cancelControlStroke() else releasePointer(null, null)
    feedback.clear()
    doubleTap.cancel()
    scrollLease = null
    strokeLease = null
    zoom = strokeZoom
    pan = strokePan
    gesture = "idle"
    strokeMode = StrokeMode.CANCELLED
    pinch = null
    twoFinger = null
    scrollInFrame = false
    strokeMidX = 0.0
    strokeMidY = 0.0
    cancelHold()
    cancelTrailingDelivery()
    cancelScheduledTransform()
    cancelLiftAsk()
    surfaceController?.requestHighRefresh(false)
    frameStats.emitted()
    sendViewportChange()
    reportFrameStats()
  }

  private fun endStroke() {
    val mode = strokeMode
    // Release ends the burst: apply its last state once, then nothing more.
    // A pinch is the exception: its settle below rewrites zoom and pan and
    // `sendViewportChange` applies that final state once. Flushing first
    // would draw a sample state the settle supersedes in the same turn, and
    // no display frame can ever show it.
    if (mode != StrokeMode.PINCH) flushScheduledTransform()
    strokeMode = StrokeMode.NONE
    pinch = null
    twoFinger = null
    scrollInFrame = false
    scrollLease = null
    strokeLease = null
    strokeMidX = 0.0
    strokeMidY = 0.0
    // A throttled pan may still be pending: apply it before returning, or the
    // next click maps from a rectangle the layer never received.
    val hadTrailing = trailingPending
    cancelTrailingDelivery()
    if (mode != StrokeMode.PINCH) {
      if (gesture != "idle" || hadTrailing) {
        gesture = "idle"
        sendViewportChange()
      }
      surfaceController?.requestHighRefresh(false)
      return
    }
    // Settle the gesture factor against the frozen base (§5.4): within 2% of
    // the base it rests at the base, otherwise it stays. The absolute cover
    // snap is retired from the gesture path — passing through or ending on
    // the cover changes no mode, as on iOS — only the low band is kept.
    val settled = MirrorGeometry.settleStroke(zoom, baseFloor)
    zoom = settled
    val picture = picture
    pan = if (picture != null) {
      // At the Fit base the limits are zero on both axes, so this recentres;
      // at a Fill cover it holds the pan to the new limits instead.
      MirrorGeometry.clampPan(pan, MirrorGeometry.panLimits(pane, MirrorGeometry.fittedSize(pane, picture), settled))
    } else {
      MirrorGeometry.Point.ZERO
    }
    // A settled pinch sharper than fit asks for one keyframe after the lift:
    // the decoder redraws the current encode at full detail.
    scheduleLiftAsk(settled)
    gesture = "idle"
    frameStats.emitted()
    sendViewportChange()
    reportFrameStats()
    surfaceController?.requestHighRefresh(false)
  }

  // MARK: - Sharpness after lift

  /**
   * One keyframe ask after a pinch settled sharper than fit. The delay lets a
   * continuing pinch-lift-pinch finish; a new stroke, a cancel, a hidden
   * picture or a teardown drops it through [cancelLiftAsk] before it runs.
   */
  private fun scheduleLiftAsk(settledZoom: Double) {
    cancelLiftAsk()
    val delay = liftAsk.settled(settledZoom, SystemClock.uptimeMillis()) ?: return
    mainHandler.postDelayed(liftAskRunnable, delay)
  }

  /**
   * The settle's ask is due: send it only while no stroke is active and this
   * view still shows the picture. The write is the existing kind-44 request;
   * the grant check there retires it if the picture moved meanwhile.
   */
  private fun runLiftAsk() {
    if (strokeMode != StrokeMode.NONE || zoom <= MirrorGeometry.MIN_ZOOM || !presentationCurrent()) {
      // A new stroke, a Fit or a hidden picture made the settle's ask stale.
      liftAsk.cancel()
      return
    }
    if (!liftAsk.take(SystemClock.uptimeMillis())) return
    val presentation = controlPresentation() ?: return
    val grant = session.pictureAccess.let { it.ingress ?: it.display } ?: return
    session.requestPictureKeyframe(grant, presentation, MirrorKeyframeReason.LIFT)
  }

  private fun cancelLiftAsk() {
    liftAsk.cancel()
    mainHandler.removeCallbacks(liftAskRunnable)
  }

  // MARK: - Input (mapped back through zoom and pan, then normalized to
  // frame fractions; the caller converts nothing)

  private fun beginPointer(x: Double, y: Double, mouse: Boolean) {
    releasePointer(null, null)
    downX = x
    downY = y
    holdFired = false
    cancelHold()
    val picture = picture ?: return
    val raw = MirrorGeometry.frameFraction(
      MirrorGeometry.Point(x, y), pane, picture, zoom, pan,
    )
    val frac = press.begin(raw, picture) ?: return
    val lease = strokeLease?.takeIf { currentLease() === it }
    if (lease != null) {
      // A physical button is already a press; only fingers wait for gesture classification.
      controlStroke = ControlStroke(lease, interior(frac), mouse)
      if (mouse) {
        commitControlStroke()
        return
      }
      holdRunnable = Runnable { commitControlStroke() }
      mainHandler.postDelayed(holdRunnable!!, 500)
      return
    }
    session.sendInput(MirrorInput.Pointer("leftDown", frac.x, frac.y).payload())
    holdRunnable = Runnable {
      if (strokeMode == StrokeMode.POINTER && press.isDown && !holdFired) {
        holdFired = true
        // Local only: the down stays held on the Mac; no wire message.
      }
    }
    mainHandler.postDelayed(holdRunnable!!, 500)
  }

  /** The buffered press becomes a real down: on slop, on hold, or as half a tap. */
  private fun commitControlStroke(dragging: Boolean = false, at: MirrorGeometry.Point? = null) {
    val stroke = controlStroke ?: return
    if (stroke.committed) return
    stroke.committed = true
    holdFired = true
    session.sendControlPointer("leftDown", stroke.down, stroke.lease)
    // Only a down that really went out draws: the ring is the Mac's press.
    feedback.beginHold(at ?: MirrorGeometry.Point(downX, downY))
    if (dragging) feedback.beginDrag()
  }

  private fun movePointer(x: Double, y: Double) {
    if (!press.isDown) return
    val picture = picture ?: return
    val raw = MirrorGeometry.frameFraction(
      MirrorGeometry.Point(x, y), pane, picture, zoom, pan,
    )
    // Every move updates the cache, before the slop test: a nil conversion
    // sends nothing and keeps the cache.
    val frac = press.move(raw, picture) ?: return
    val stroke = controlStroke
    if (stroke != null) {
      if (!stroke.committed) {
        if (hypot(x - downX, y - downY) <= 8 && !holdFired) return
        cancelHold()
        commitControlStroke(dragging = true, at = MirrorGeometry.Point(x, y))
      }
      session.sendControlPointer("move", interior(frac), stroke.lease)
      if (currentLease() === stroke.lease) {
        if (hypot(x - downX, y - downY) > 8) {
          stroke.dragged = true
          feedback.beginDrag()
        }
        feedback.moveHold(MirrorGeometry.Point(x, y))
      } else {
        // The grant is gone: the ring must not outlive the authority it showed.
        feedback.clear()
      }
      return
    }
    if (hypot(x - downX, y - downY) <= 8 && !holdFired) return
    cancelHold()
    session.sendInput(MirrorInput.Pointer("move", frac.x, frac.y).payload())
  }

  /**
   * The release: cancel the hold, then send `leftUp` with what the press
   * returns. In control an uncommitted press is a tap sent only now; a
   * teardown passes [tap] false so a cancelled touch sends nothing.
   */
  private fun releasePointer(x: Double?, y: Double?, tap: Boolean = true) {
    cancelHold()
    val picture = picture
    val raw = if (x != null && y != null && picture != null) {
      MirrorGeometry.frameFraction(MirrorGeometry.Point(x, y), pane, picture, zoom, pan)
    } else {
      null
    }
    val frac = press.release(raw, picture) ?: return
    val stroke = controlStroke
    controlStroke = null
    if (stroke != null) {
      val at = interior(frac)
      if (stroke.committed) {
        val mouseUp = stroke.mouse && tap && raw != null
        if (mouseUp && canStartTrackpad && currentLease() === stroke.lease) trackpad.mouseReleased(at)
        session.sendControlPointer("leftUp", at, stroke.lease, tap = mouseUp && !stroke.dragged)
        feedback.endHold()
      } else if (tap) {
        session.sendControlPointer("leftDown", stroke.down, stroke.lease)
        session.sendControlPointer("leftUp", at, stroke.lease, tap = raw != null)
        // The ripple marks a click only under the grant it started with: a
        // stale lease is refused by the session, so nothing landed.
        if (x != null && y != null && currentLease() === stroke.lease) {
          feedback.tap(MirrorGeometry.Point(x, y))
        }
      }
      return
    }
    session.sendInput(MirrorInput.Pointer("leftUp", frac.x, frac.y).payload())
  }

  /** Drops the buffered press without a packet; a later finger may become a pinch. */
  private fun cancelControlStroke() {
    cancelHold()
    controlStroke = null
    press.release(null, picture)
  }

  /**
   * Synchronously takes the held pointer's release, if any, as a wire
   * payload. `connect` captures this together with the epoch bump, before
   * any suspension, so an overlapping replacement cannot miss it. The press
   * clears here; the matching release moment above is the only other place.
   */
  fun capturePointerRelease(): ByteArray? {
    cancelHold()
    if (controlStroke != null) {
      // The link is retiring: the host's revocation releases the Mac's input.
      controlStroke = null
      press.release(null, picture)
      // ...and the ring it showed must not outlive that authority.
      feedback.clear()
      return null
    }
    val frac = press.release(null, picture) ?: return null
    return MirrorInput.Pointer("leftUp", frac.x, frac.y).payload()
  }

  /** Convenience for a lift at a known point. */
  private fun releasePointer(x: Double, y: Double) {
    releasePointer(x as Double?, y as Double?)
  }

  private fun cancelHold() {
    holdRunnable?.let { mainHandler.removeCallbacks(it) }
    holdRunnable = null
  }

  // MARK: - Keyboard and secondary click (only under a live control lease)

  private val ime: InputMethodManager?
    get() = context.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager

  /**
   * This view owns the keyboard presentation: it is showing the frame and has
   * the live editor or the session's installed callback. A stale view owns
   * neither, so its detach or inset callback cannot clear a newer one.
   */
  private fun ownsKeyboardPresentation(): Boolean =
    presentationCurrent() &&
      (editor != null || (installedKeyboard != null && session.onControlKeyboard === installedKeyboard))

  /**
   * Ask the IME for this view. Returns whether the request was accepted: a
   * show that cannot even be asked (stale view, unarmed lease, refused focus)
   * clears the wanted state and answers false, so the session can tell the
   * person instead of leaving a button that does nothing. A first request the
   * IME refuses after a focus move is retried once on the next turn; the retry
   * owns the answer from there, and only the person's own press ([explicit])
   * gets a notice when it fails.
   */
  private fun showKeyboard(explicit: Boolean): Boolean {
    if (!presentationCurrent() || !session.controlInputArmed) {
      if (ownsKeyboardPresentation()) session.controlKeyboardHidden()
      return false
    }
    isFocusable = true
    isFocusableInTouchMode = true
    if (!requestFocus()) {
      session.controlKeyboardHidden()
      return false
    }
    // A retry belongs to the show that posted it: a newer show owns the answer.
    val attempt = ++keyboardShowAttempt
    if (ime?.showSoftInput(this, InputMethodManager.SHOW_IMPLICIT) == true) return true
    // The IME tracks the focused view one traversal late, so the call right
    // after a focus move is often refused. Retry once; a still-refused show
    // drops the wanted state, and a press that asked for it says so. The retry
    // re-checks ownership when it runs: a view that detached and was rehosted
    // must never clear the new owner's wanted state or record its blur.
    post {
      MirrorKeyboardShowRetry(
        attempt = attempt,
        latestAttempt = { keyboardShowAttempt },
        stillOurs = { session.controlKeyboardWanted && ownsKeyboardPresentation() },
        show = { ime?.showSoftInput(this, InputMethodManager.SHOW_IMPLICIT) == true },
        onRefused = {
          session.controlKeyboardHidden()
          if (explicit) onNotice(mapOf("message" to KEYBOARD_UNAVAILABLE))
        },
      ).run()
    }
    return true
  }

  /**
   * Hide the IME and retire this view's editor. A newer view's keyboard is
   * left alone: only held edges of this view are balanced. A forced hide is
   * the session asking for the person's own keyboard to go away, so it drops
   * the IME even when this view no longer owns the presentation, unless
   * another field in the window took focus and the IME is that field's.
   */
  private fun hideKeyboard(force: Boolean = false) {
    val focused = rootView.findFocus()
    val imeMayBeOurs = focused == null || focused === this
    if (!(force && imeMayBeOurs) && !ownsKeyboardPresentation()) {
      balanceHeldKeys()
      invalidateEditor()
      return
    }
    keyboardDismissed()
    ime?.hideSoftInputFromWindow(windowToken, 0)
  }

  /**
   * The IME is gone (Back, focus loss or a replaced editor): balance what it
   * held, retire it and report it through the sources event.
   */
  private fun keyboardDismissed() {
    balanceHeldKeys()
    invalidateEditor()
    session.controlKeyboardHidden()
  }

  /**
   * Releases keys this view pressed, each under its own lease: the session
   * balances a live one or fails closed for a stale one.
   */
  private fun balanceHeldKeys() {
    if (heldKeys.isEmpty()) return
    val held = heldKeys.entries.map { it.key to it.value }
    heldKeys.clear()
    for ((usage, value) in held) {
      val (lease, modifiers) = value
      session.sendControlKey(usage, false, modifiers, lease)
    }
  }

  override fun onApplyWindowInsets(insets: WindowInsets): WindowInsets {
    if (Build.VERSION.SDK_INT >= 30) {
      val visible = insets.isVisible(WindowInsets.Type.ime())
      // Report a dismissal only after the IME was actually shown, and only
      // from the view that owns it: a hardware responder has no IME inset.
      if (imeInsetVisible && !visible && session.controlKeyboardWanted && ownsKeyboardPresentation()) {
        keyboardDismissed()
      }
      imeInsetVisible = visible
    }
    return super.onApplyWindowInsets(insets)
  }

  private fun invalidateEditor() {
    editorGeneration += 1
    val current = editor
    editor = null
    if (current != null) {
      // Retire the keys it held under their original leases first.
      balanceHeldKeys()
      current.invalidate()
      session.controlKeyboardResponder(false, current, current.lease)
    }
  }

  // MARK: - Select text

  /**
   * Freezes the picture for Select text: the exact frame on screen becomes a
   * still with the recognized text selectable over it. Refused while a touch
   * stroke is live - the still owns the surface, and no half-sent gesture may
   * cross it - and whenever no picture is presented.
   */
  fun beginTextSelection(): Boolean {
    if (textSelectionView != null) return false
    if (!isAttachedToWindow || !isShown || !pictureShown) return false
    if (picture == null) return false
    if (strokeMode != StrokeMode.NONE && strokeMode != StrokeMode.CANCELLED) return false
    val controller = surfaceController ?: return false
    val frame = controller.capturePicture() ?: return false
    // The keyboard is a Mac input path: it is retired before the still takes
    // the keys, never after.
    hideKeyboard()
    feedback.clear()
    val selection = MirrorTextSelection(
      recognizer = MlKitTextRecognizer(),
      onText = { result -> textSelectionView?.install(result) },
    )
    if (!selection.begin(frame)) return false
    val still = MirrorTextSelectionView(context)
    still.onEnd = { endTextSelection() }
    addView(
      still,
      ViewGroup.LayoutParams(
        ViewGroup.LayoutParams.MATCH_PARENT,
        ViewGroup.LayoutParams.MATCH_PARENT,
      ),
    )
    if (!still.show(frame, pictureTransform())) {
      removeView(still)
      selection.end()
      return false
    }
    textSelection = selection
    textSelectionView = still
    onTextSelectionChange(mapOf("selecting" to true))
    return true
  }

  /**
   * Ends the Select text still at once and tells JavaScript. The one exit for
   * every drop event: Done, Back, a lost picture, a hidden view, backgrounding
   * or detaching.
   */
  fun endTextSelection() {
    val selection = textSelection ?: return
    textSelection = null
    selection.end()
    val still = textSelectionView ?: return
    textSelectionView = null
    still.end()
    removeView(still)
    onTextSelectionChange(mapOf("selecting" to false))
    requestFocus()
  }

  /** The matrix the picture is drawn with, copied for the still's frozen frame. */
  private fun pictureTransform(): Matrix {
    val matrix = Matrix()
    val transform = MirrorSurfaceTransform()
    transform.compute(pane, picture, zoom, panX, panY, density)
    if (!transform.valid) return matrix
    matrix.setScale(transform.scaleX, transform.scaleY, transform.centerX, transform.centerY)
    matrix.postTranslate(transform.translateX, transform.translateY)
    return matrix
  }

  /** The editor's captured lease is the live authority on the showing mount. */
  internal fun isEditorGeneration(generation: Long): Boolean = editorGeneration == generation

  internal fun controlEditorCurrent(lease: MirrorControlLease, generation: Long): Boolean =
    generation == editorGeneration && currentLease() === lease

  internal fun ownsEditor(connection: MirrorControlInputConnection): Boolean = editor === connection

  internal fun forgetEditor(connection: MirrorControlInputConnection) {
    if (editor === connection) editor = null
  }

  /**
   * An editor found itself stale: clear its responder claim, but never a
   * newer editor's, then retire it.
   */
  internal fun retireEditor(connection: MirrorControlInputConnection) {
    // Retiring the live editor advances its token: queued text and key downs
    // of this exact editor can no longer commit. A replaced one is already
    // inert and must not invalidate its successor.
    if (editor === connection) invalidateEditor() else connection.invalidate()
  }

  /**
   * The IME closed its own connection: only the still-current editor may
   * balance the edges it held and clear its presentation once. It is retired
   * through the same token bump as a dismissal, so its queued work is dropped.
   */
  internal fun keyboardClosed(connection: MirrorControlInputConnection) {
    if (editor !== connection) return
    val cleared = session.controlKeyboardResponder(false, connection, connection.lease)
    invalidateEditor()
    if (cleared) session.controlKeyboardHidden()
  }

  override fun onCheckIsTextEditor(): Boolean = session.controlKeyboardWanted && presentationCurrent()

  override fun onCreateInputConnection(outAttrs: EditorInfo): InputConnection? {
    if (!session.controlKeyboardWanted) return super.onCreateInputConnection(outAttrs)
    val lease = currentLease()
    if (lease == null) {
      // Only the view showing the frame may report; a stale one changes nothing.
      if (presentationCurrent()) session.controlKeyboardHidden()
      return super.onCreateInputConnection(outAttrs)
    }
    // No suggestions, no extracted fullscreen editor, no action key: the IME
    // composes locally and only committed text reaches the Mac.
    outAttrs.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS or
      InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD
    outAttrs.imeOptions = EditorInfo.IME_ACTION_NONE or EditorInfo.IME_FLAG_NO_EXTRACT_UI or
      EditorInfo.IME_FLAG_NO_FULLSCREEN
    outAttrs.initialSelStart = 0
    outAttrs.initialSelEnd = 0
    // The editor is bound to the lease and generation it started under; a
    // replacement grant or a dismissal never receives its delayed commits.
    invalidateEditor()
    val generation = editorGeneration
    val connection = MirrorControlInputConnection(this, lease, generation)
    editor = connection
    session.controlKeyboardResponder(true, connection, lease)
    return connection
  }

  private fun hidUsage(keyCode: Int): Int? = MirrorHardwareKey.specialUsage(keyCode)

  /**
   * One HID key edge from the IME or a hardware keyboard; false when
   * unmapped. A press is recorded with its lease so its release is balanced
   * only under that authority, never against a later grant. [usage] names the
   * HID usage of a chord key whose Android key code has no special meaning.
   */
  internal fun handleControlKey(
    event: KeyEvent, lease: MirrorControlLease, current: () -> Boolean = { true },
    usage: Int? = null,
  ): Boolean {
    val resolved = usage ?: hidUsage(event.keyCode) ?: return false
    val modifiers = MirrorHardwareKey.modifiers(event.metaState)
    when (event.action) {
      KeyEvent.ACTION_DOWN -> {
        if (currentLease() !== lease) return false
        // An IME down whose editor retired is consumed, never sent. Hardware
        // passes the default predicate and is independent of the IME.
        if (!current()) return true
        if (event.repeatCount > 0) return true
        val existing = heldKeys[resolved]
        if (existing != null) {
          if (existing.first === lease) return true
          // A newer authority repeats the key: balance the old edge first so
          // exactly one up follows every down.
          session.sendControlKey(resolved, false, existing.second, existing.first)
        }
        heldKeys[resolved] = lease to modifiers
        session.sendControlKey(resolved, true, modifiers, lease, current)
      }
      KeyEvent.ACTION_UP -> {
        // The release is balanced under the authority that pressed, even when
        // the presentation changed: the session drops a stale one safely.
        val held = heldKeys.remove(resolved) ?: return true
        if (held.first === lease) session.sendControlKey(resolved, false, held.second, held.first)
      }
      else -> return false
    }
    return true
  }

  /**
   * Committed IME text as one paced, ordered stream: bounded text runs and HID
   * key taps, cut between grapheme clusters. Queued work of this editor is
   * dropped once [generation] is retired.
   */
  internal fun commitControlText(text: CharSequence, lease: MirrorControlLease, generation: Long) {
    if (generation != editorGeneration || currentLease() !== lease) return
    val events = MirrorCommittedText.events(text)
    if (events.isEmpty()) return
    session.sendCommittedText(events, lease) { generation == editorGeneration }
  }

  internal fun tapControlKey(
    usage: Int, lease: MirrorControlLease? = null, current: () -> Boolean = { true },
    modifiers: Long = 0L,
  ) {
    val active = lease ?: currentLease() ?: return
    if (!current() || !presentationCurrent()) return
    session.sendControlKeyTap(usage, active, current, modifiers)
  }

  internal fun tapControlKeys(
    usage: Int, count: Int, lease: MirrorControlLease, current: () -> Boolean = { true },
  ) {
    if (count <= 0 || currentLease() !== lease) return
    session.sendControlKeyTaps(usage, count, lease, current)
  }

  /**
   * A mixed deletion reserves both directions as one action before either is
   * scheduled: a full queue retires once, not on the second half.
   */
  internal fun tapControlDeleteKeys(
    backspace: Int, forward: Int, lease: MirrorControlLease, current: () -> Boolean,
  ) {
    if ((backspace <= 0 && forward <= 0) || currentLease() !== lease) return
    session.sendControlDeleteTaps(backspace, forward, lease, current)
  }

  /**
   * While the Select text still is up, Back is its one key: it ends the still
   * and the Mac hears nothing. The selectable text keeps every other key.
   */
  override fun dispatchKeyEvent(event: KeyEvent): Boolean {
    if (textSelectionView != null && event.keyCode == KeyEvent.KEYCODE_BACK) {
      if (event.action == KeyEvent.ACTION_UP) endTextSelection()
      return true
    }
    return super.dispatchKeyEvent(event)
  }

  /**
   * A hardware key under a live lease: special keys, then Mac shortcut chords,
   * then plain typing. The IME has already had its turn (this is the post-IME
   * stage), so a key that arrives here was not committed by it and is never
   * sent twice. Keys with no text and no chord stay with the system.
   */
  override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
    // The still has the keys: an unhandled one is consumed, never sent.
    if (textSelectionView != null) return true
    val lease = currentLease()
    if (lease != null) {
      if (handleControlKey(event, lease)) return true
      val meta = event.metaState
      // AltGr types a character (Alt plus a printable result): keep it text.
      val chord = MirrorHardwareKey.isChord(meta) &&
        !MirrorHardwareKey.isAltGr(meta, event.unicodeChar)
      if (chord) {
        val usage = MirrorHardwareKey.chordUsage(keyCode)
        if (usage != 0 && handleControlKey(event, lease, usage = usage)) return true
      } else {
        val text = MirrorHardwareKey.text(event.unicodeChar)
        if (text != null) {
          session.sendControlText(text, lease)
          return true
        }
      }
    } else if (
      // A repeat is the key held when another device took control, not a new touch.
      event.repeatCount == 0 &&
      (hidUsage(keyCode) != null || MirrorHardwareKey.chordUsage(keyCode) != 0) && takeControlIfHeld()
    ) {
      // This key only takes control: the person could not know it would type.
      return true
    }
    return super.onKeyDown(keyCode, event)
  }

  /**
   * Reports that the person used this device while another one has control.
   * The input itself goes nowhere: a stroke keeps the lease it landed with.
   */
  private fun takeControlIfHeld(): Boolean {
    if (session.sources.controlHold != MirrorControlHold.TAKEN || !presentationCurrent()) return false
    onTakeControl(emptyMap<String, Any>())
    return true
  }

  override fun onKeyUp(keyCode: Int, event: KeyEvent): Boolean {
    if (textSelectionView != null) return true
    val special = hidUsage(keyCode)
    if (special != null) {
      val held = heldKeys[special]
      val lease = held?.first ?: currentLease()
      if (lease != null && handleControlKey(event, lease)) return true
      return super.onKeyUp(keyCode, event)
    }
    // A chord's key is resolved by its key code alone: the modifier may
    // already be released when the key comes up, and its down still owes an up.
    val chord = MirrorHardwareKey.chordUsage(keyCode)
    val held = if (chord != 0) heldKeys[chord] else null
    if (held != null && handleControlKey(event, held.first, usage = chord)) return true
    return super.onKeyUp(keyCode, event)
  }

  override fun onFocusChanged(gainFocus: Boolean, direction: Int, previouslyFocusedRect: Rect?) {
    super.onFocusChanged(gainFocus, direction, previouslyFocusedRect)
    // Only the view owning this keyboard may report its loss; a stale view
    // never hides a newer editor.
    if (!gainFocus && session.controlKeyboardWanted && ownsKeyboardPresentation()) hideKeyboard()
  }

  private fun MotionEvent.isHardwarePointer() =
    isFromSource(InputDevice.SOURCE_MOUSE) || isFromSource(InputDevice.SOURCE_TOUCHPAD)

  /**
   * Whether a hardware pointer is over the Mac picture this view draws: the
   * one rule the pointer icon and its hover tracking share.
   */
  private fun pointerOverPicture(event: MotionEvent, index: Int): Boolean {
    val picture = picture ?: return false
    if (densityChanged || canStartTrackpad) return false
    if (currentLease()?.picture?.window != null) return false
    val raw = MirrorGeometry.frameFraction(pointerIndex(event, index), pane, picture, zoom, pan)
    return raw != null && MirrorGeometry.isInsideFrame(raw)
  }

  override fun onResolvePointerIcon(event: MotionEvent, pointerIndex: Int): PointerIcon? {
    if (event.isHardwarePointer() && pointerOverPicture(event, pointerIndex)) {
      // No shape yet: hide the system pointer, as before the Mac streamed one.
      return cursorIcon ?: PointerIcon.getSystemIcon(context, PointerIcon.TYPE_NULL)
    }
    return super.onResolvePointerIcon(event, pointerIndex)
  }

  override fun onHoverEvent(event: MotionEvent): Boolean {
    if (!event.isHardwarePointer()) return super.onHoverEvent(event)
    val inFrame = event.actionMasked != MotionEvent.ACTION_HOVER_EXIT && pointerOverPicture(event, 0)
    if (inFrame != pointerInFrame) {
      pointerInFrame = inFrame
      pointerIcon = if (inFrame) {
        cursorIcon ?: PointerIcon.getSystemIcon(context, PointerIcon.TYPE_NULL)
      } else {
        null
      }
    }
    if (event.actionMasked == MotionEvent.ACTION_HOVER_EXIT || event.buttonState != 0) {
      hardware.cancel()
      return super.onHoverEvent(event)
    }
    return hardwareSample(event) || super.onHoverEvent(event)
  }

  /**
   * The Mac's cursor shape changed (kind 14): build its platform icon once.
   * A blob the bitmap decoder cannot use keeps the last icon.
   */
  private fun applyCursorShape(shape: MirrorCursorShape?) {
    if (shape === cursorShape) return
    if (shape == null) {
      cursorShape = null
      cursorIcon = null
    } else {
      val icon = buildPointerIcon(shape) ?: return
      cursorShape = shape
      cursorIcon = icon
      Log.i(TAG, "cursorShape applied ${shape.width.toInt()}x${shape.height.toInt()}")
    }
    // A shape change with a still pointer has no hover event to wait for.
    if (pointerInFrame) {
      pointerIcon = cursorIcon ?: PointerIcon.getSystemIcon(context, PointerIcon.TYPE_NULL)
    }
  }

  /** One PNG to an icon whose hotspot is in bitmap pixels, not Mac points. */
  private fun buildPointerIcon(shape: MirrorCursorShape): PointerIcon? {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(shape.png, 0, shape.png.size, bounds)
    if (bounds.outWidth !in 1..MirrorCursorShape.MAX_BITMAP_PX ||
      bounds.outHeight !in 1..MirrorCursorShape.MAX_BITMAP_PX
    ) {
      Log.i(TAG, "cursorShape kept: bitmap ${bounds.outWidth}x${bounds.outHeight}")
      return null
    }
    val bitmap: Bitmap = BitmapFactory.decodeByteArray(
      shape.png, 0, shape.png.size,
      BitmapFactory.Options().apply {
        inPreferredConfig = Bitmap.Config.ARGB_8888
        inScaled = false
        inSampleSize = 1
      },
    ) ?: run {
      Log.i(TAG, "cursorShape kept: unreadable png")
      return null
    }
    val (hotX, hotY) = shape.hotspotInPixels(bitmap.width, bitmap.height)
    return try {
      PointerIcon.create(bitmap, hotX, hotY)
    } catch (_: IllegalArgumentException) {
      Log.i(TAG, "cursorShape kept: hotspot $hotX,$hotY outside ${bitmap.width}x${bitmap.height}")
      null
    }
  }

  override fun onGenericMotionEvent(event: MotionEvent): Boolean {
    if (densityChanged) return true
    if (event.isHardwarePointer()) {
      if (event.actionMasked == MotionEvent.ACTION_SCROLL) return hardwareSample(event, wheel = true)
      if (event.actionMasked == MotionEvent.ACTION_BUTTON_PRESS &&
        event.actionButton == MotionEvent.BUTTON_SECONDARY
      ) return hardwareSample(event, secondary = true)
    }
    return super.onGenericMotionEvent(event)
  }

  private fun hardwareSample(event: MotionEvent, wheel: Boolean = false, secondary: Boolean = false): Boolean {
    // The still owns the picture: no pointer, wheel or button reaches the Mac.
    if (textSelectionView != null) return false
    hardware.cancel()
    val picture = picture ?: return false
    val lease = currentLease() ?: return false
    if (densityChanged || trackpadActive || strokeMode != StrokeMode.NONE) return false
    val point = MirrorGeometry.Point(event.x / density.toDouble(), event.y / density.toDouble())
    fun fraction(p: MirrorGeometry.Point) = MirrorGeometry.frameFraction(p, pane, picture, zoom, pan)
    val end = if (wheel) {
      val config = ViewConfiguration.get(context)
      val modern = android.os.Build.VERSION.SDK_INT >= 26
      val dx = event.getAxisValue(MotionEvent.AXIS_HSCROLL) *
        (if (modern) config.scaledHorizontalScrollFactor else 48f * density)
      val dy = event.getAxisValue(MotionEvent.AXIS_VSCROLL) *
        (if (modern) config.scaledVerticalScrollFactor else 48f * density)
      fraction(MirrorGeometry.Point(point.x + dx / density, point.y + dy / density)) ?: return false
    } else null
    val events = hardware.sample(
      lease, !canStartTrackpad && lease.picture.window == null,
      fraction(point), picture, secondary, end,
    )
    if (hardware.hasHover && !hoverScheduled) {
      hoverScheduled = true
      Choreographer.getInstance().postFrameCallback(hoverFrame)
    }
    if (events.isNotEmpty()) {
      sendPointerEvents(events, lease)
      if (secondary) {
        val up = events.last() as? MirrorTrackpadEvent.Pointer
        if (canStartTrackpad && up != null) trackpad.mouseReleased(up.fraction)
        feedback.secondaryTap(point)
      }
    }
    return events.isNotEmpty() || hardware.hasHover
  }

  internal companion object {
    private const val TAG = "AppShareMirror"

    /** Said when the IME refuses a show: the wanted state is already cleared. */
    private const val KEYBOARD_UNAVAILABLE = "The keyboard didn’t open. Try again."

    /** The one attached Mirror view, like iOS's liveViewHost. */
    private var liveView: WeakReference<AppShareMirrorView>? = null

    /** Select text for the module function: the attached view answers. */
    internal fun beginLiveTextSelection(): Boolean = liveView?.get()?.beginTextSelection() == true

    /** Ends a still left up when the app leaves the foreground. */
    internal fun endLiveTextSelection() {
      liveView?.get()?.endTextSelection()
    }
  }
}
