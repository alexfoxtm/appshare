package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Offline fixture: Android view visibility during one tap, pinned to dbad0bb7
 * in orca/workspaces/appshare-07-push (read only):
 *
 *  - apps/mobile/modules/appshare-mirror/android/src/main/java/expo/modules/appsharemirror/AppShareMirrorView.kt
 *  - apps/mobile/modules/appshare-mirror/android/src/main/java/expo/modules/appsharemirror/MirrorPictureBinding.kt
 *
 * This module's JVM tests have no Robolectric and no device, so the Android View
 * classes cannot be instantiated here. The fixture splits the question in two:
 *
 *  1. [FakeView] reproduces Android's visibility dispatch as read from the
 *     android-all-instrumented 15 bytecode: View.setFlags calls
 *     dispatchVisibilityChanged(this, visibility) on the changed view only;
 *     ViewGroup.dispatchVisibilityChanged repeats that down the descendants
 *     with the same changedView; a parent is told only through
 *     onChildVisibilityChanged, which AppShareMirrorView does not override.
 *  2. [FixtureMirrorView] carries the shipped decision slices verbatim
 *     (line-cited), with [FixtureSession] and [FixtureBinding] recording what
 *     they do. MirrorSession and MirrorHevcDecoder are neither changed nor
 *     linked here.
 *
 * Pane and picture sizes are already pixels: the fixture fixes density at 1.
 */
class AppShareMirrorVisibilityFixtureTest {

  @Test
  fun tapOnStableViewKeepsThePictureVisibleAndControl() {
    val rig = Rig()
    rig.present()
    rig.tap()
    assertEquals(1, rig.mirrorHost.disallowedIntercepts)
    assertEquals(1, rig.mirrorHost.allowedIntercepts)
    assertEquals(0, rig.session.withdrawals.size)
    assertTrue(rig.presentation.visible)
    assertTrue(rig.presentation.focused)
    assertEquals(Rig.FRAME, rig.presentation.displayedFrameId)
  }

  @Test
  fun positivePaneResizeDuringTapDoesNotWithdraw() {
    val rig = Rig()
    rig.present()
    rig.tap()
    // An IME or a normal re-layout shrinks the pane but leaves it drawable.
    rig.mirror.onSizeChanged(320, 240, 400, 300)
    assertEquals(0, rig.session.withdrawals.size)
    assertEquals(0, rig.session.renderReportRequests)
    assertTrue(rig.presentation.visible)
  }

  @Test
  fun childSurfaceVisibilityNeverReachesTheMirrorView() {
    val rig = Rig()
    rig.present()
    rig.tap()
    rig.surface.setVisibility(GONE)
    rig.surface.setVisibility(VISIBLE)
    // The changed view and its descendants hear about it...
    assertEquals(2, rig.surface.visibilityCallbacks)
    // ...and its parent only through onChildVisibilityChanged, which the
    // shipped view does not override (AppShareMirrorView.kt has no such method).
    assertEquals(2, rig.mirror.childVisibilityCallbacks)
    assertEquals(0, rig.mirror.shippedVisibilityCallbacks)
    assertEquals(0, rig.session.withdrawals.size)
    assertTrue(rig.presentation.visible)
  }

  @Test
  fun siblingVisibilityNeverReachesTheMirrorView() {
    val rig = Rig()
    rig.present()
    rig.tap()
    rig.controlsOverlay.setVisibility(INVISIBLE)
    rig.controlsOverlay.setVisibility(VISIBLE)
    assertEquals(2, rig.controlsOverlay.visibilityCallbacks)
    assertEquals(2, rig.container.childVisibilityCallbacks)
    assertEquals(0, rig.mirror.shippedVisibilityCallbacks)
    assertEquals(0, rig.session.withdrawals.size)
    assertTrue(rig.presentation.visible)
  }

  @Test
  fun ancestorHideWithdrawsAndRestoreWaitsForAFreshReport() {
    val rig = Rig()
    rig.present()
    rig.tap()
    rig.mirrorHost.setVisibility(INVISIBLE)
    // The ancestor's change is dispatched down with changedView = ancestor.
    assertEquals(listOf("mirrorHost:INVISIBLE"), rig.mirror.shippedVisibilityChanges)
    assertEquals(1, rig.session.withdrawals.size)
    assertFalse(rig.presentation.visible)
    assertNull(rig.presentation.displayedFrameId)

    rig.mirrorHost.setVisibility(VISIBLE)
    assertEquals(1, rig.session.renderReportRequests)
    // Restoring visibility republishes only: it never re-asserts visible.
    assertFalse(rig.presentation.visible)
    assertNull(rig.presentation.displayedFrameId)

    // A fresh report is what puts the picture back.
    rig.report()
    assertTrue(rig.presentation.visible)
    assertEquals(Rig.FRAME, rig.presentation.displayedFrameId)
  }

  @Test
  fun zeroPaneLayoutWithdrawsWhileWindowFocusStays() {
    val rig = Rig()
    rig.present()
    rig.tap()
    assertTrue(rig.mirror.hasWindowFocus())
    rig.mirror.onSizeChanged(0, 0, 400, 300)
    assertEquals(1, rig.session.withdrawals.size)
    assertFalse(rig.presentation.visible)
    assertTrue(rig.mirror.hasWindowFocus())

    rig.mirror.onSizeChanged(400, 300, 0, 0)
    assertEquals(1, rig.session.renderReportRequests)
    assertFalse(rig.presentation.visible)

    rig.report()
    assertTrue(rig.presentation.visible)
  }

  @Test
  fun windowFocusLossWithdrawsWhileActivityKeepsFocus() {
    val rig = Rig()
    rig.present()
    rig.setWindowFocused(false)
    assertTrue(rig.root.activityFocused)
    assertEquals(1, rig.session.withdrawals.size)
    assertFalse(rig.presentation.visible)
    assertFalse(rig.presentation.focused)

    rig.setWindowFocused(true)
    assertEquals(1, rig.session.renderReportRequests)
    assertFalse(rig.presentation.visible)

    rig.report()
    assertTrue(rig.presentation.visible)
    assertTrue(rig.presentation.focused)
  }

  @Test
  fun bindingHidePictureClearsThePresentationSynchronously() {
    val rig = Rig()
    rig.present()
    // MirrorPictureBinding.kt:206-213: clear first, then hide the mount.
    rig.binding.hidePicture()
    assertFalse(rig.presentation.visible)
    assertNull(rig.presentation.displayedFrameId)
    assertEquals(0L, rig.presentation.displayedReadiness)
    // The mount's hide is the view's hideBoundPicture, so control goes too.
    assertEquals(1, rig.session.withdrawals.size)
  }

  private class Rig {
    val root = FakeView("root", null)
    val container = FakeView("container", root)
    val mirrorHost = FakeView("mirrorHost", container)
    val controlsOverlay = FakeView("controlsOverlay", container)
    val session = FixtureSession()
    val binding = FixtureBinding(session)
    val mirror = FixtureMirrorView(mirrorHost, session, binding)
    val surface = FakeView("surface", mirror)
    val mount = FixtureMount { mirror }
    val presentation = FixturePresentation(mount)

    init {
      binding.presentation = presentation
      binding.mount = mount
      mirror.pictureMount = mount
      mirror.picture = Size(1000.0, 600.0)
      mirror.pane = Size(400.0, 300.0)
      mirror.width = 400
      mirror.height = 300
      session.readyPresentation = presentation
    }

    /** The picture was delivered and confirmed at [FRAME]. */
    fun present() {
      session.lastFrameId = FRAME
      mirror.pend(FRAME, Size(1000.0, 600.0))
      assertTrue(mirror.deliverBoundPicture(FRAME, Size(1000.0, 600.0)))
      assertTrue(presentation.visible)
      assertTrue(presentation.focused)
      assertEquals(FRAME, presentation.displayedFrameId)
    }

    /** The next report the decoder would deliver after requestRenderReport(). */
    fun report() {
      mirror.pend(FRAME, Size(1000.0, 600.0))
      assertTrue(mirror.deliverBoundPicture(FRAME, Size(1000.0, 600.0)))
    }

    /** One tap: DOWN then UP, as the shipped onTouchEvent sees it. */
    fun tap() {
      mirror.onTouchAction(DOWN)
      mirror.onTouchAction(UP)
    }

    fun setWindowFocused(focused: Boolean) {
      root.windowFocused = focused
      mirror.onWindowFocusChanged(focused)
    }

    companion object {
      const val FRAME = 7
    }
  }

  /**
   * Android's visibility dispatch, as read from the android-all-instrumented
   * 15 bytecode of View.setFlags and ViewGroup.dispatchVisibilityChanged.
   */
  private open class FakeView(val name: String, val parent: FakeView?) {
    val children = mutableListOf<FakeView>()
    var visibility = VISIBLE
      private set
    var attached = true
    var windowFocused = true
    var activityFocused = true
    var width = 0
    var height = 0
    var visibilityCallbacks = 0
    var childVisibilityCallbacks = 0
    var disallowedIntercepts = 0
    var allowedIntercepts = 0

    init {
      parent?.children?.add(this)
    }

    /** View.setFlags: the parent hears onChildVisibilityChanged, then the
     *  changed view (and, in a ViewGroup, its descendants) hear
     *  dispatchVisibilityChanged(this, visibility). Only while attached. */
    fun setVisibility(next: Int) {
      val old = visibility
      if (old == next) return
      visibility = next
      if (!attached) return
      parent?.onChildVisibilityChanged(this, old, next)
      dispatchVisibilityChanged(this, next)
    }

    fun dispatchVisibilityChanged(changedView: FakeView, visibility: Int) {
      onVisibilityChanged(changedView, visibility)
      children.forEach { it.dispatchVisibilityChanged(changedView, visibility) }
    }

    open fun onVisibilityChanged(changedView: FakeView, visibility: Int) {
      visibilityCallbacks++
    }

    open fun onChildVisibilityChanged(child: FakeView, oldVisibility: Int, newVisibility: Int) {
      childVisibilityCallbacks++
    }

    fun requestDisallowInterceptTouchEvent(disallow: Boolean) {
      if (disallow) disallowedIntercepts++ else allowedIntercepts++
    }

    /**
     * View.isShown's walk, ending at the window. Android stops at the
     * non-View ViewRootImpl; the fixture's [attached] stands in for it.
     */
    fun isShown(): Boolean {
      var current: FakeView? = this
      while (current != null) {
        if (current.visibility != VISIBLE) return false
        current = current.parent
      }
      return attached
    }

    fun hasWindowFocus(): Boolean = attached && root().windowFocused

    private fun root(): FakeView {
      var current = this
      while (current.parent != null) current = current.parent!!
      return current
    }

    fun layout(width: Int, height: Int) {
      if (this.width == width && this.height == height) return
      val oldWidth = this.width
      val oldHeight = this.height
      this.width = width
      this.height = height
      onSizeChanged(width, height, oldWidth, oldHeight)
    }

    open fun onSizeChanged(width: Int, height: Int, oldWidth: Int, oldHeight: Int) = Unit
  }

  private class FixturePresentation(val mount: Any) {
    var displayedFrameId: Int? = null
    var displayedReadiness: Long = 0
    var visible = false
    var focused = false
  }

  private class FixtureMount(private val view: () -> FixtureMirrorView) {
    fun hide() {
      view().hideBoundPicture()
    }
  }

  /** MirrorSession's presentation bookkeeping, reduced to what the view calls. */
  private class FixtureSession {
    var readyPresentation: FixturePresentation? = null
    var lastFrameId: Int? = null
    val withdrawals = mutableListOf<FixturePresentation>()
    val stateChanges = mutableListOf<FixturePresentation?>()
    var renderReportRequests = 0

    fun withdrawControlForSurface(presentation: FixturePresentation) {
      withdrawals += presentation
    }

    /** MirrorSession.kt:2421-2434: republish; a hidden presentation asks for
     *  one fresh report instead of re-asserting visible. */
    fun presentationStateChanged(presentation: FixturePresentation?) {
      stateChanges += presentation
      if (presentation != null && !presentationDisplayed(presentation)) {
        requestRenderReport()
      }
    }

    fun requestRenderReport() {
      renderReportRequests++
    }

    fun pictureDisplayed(presentation: FixturePresentation, frameId: Int) {
      assertEquals(readyPresentation, presentation)
      assertEquals(lastFrameId, frameId)
      assertEquals(frameId, presentation.displayedFrameId)
      assertTrue(presentation.visible)
    }

    /** MirrorSession.kt:467-475, with readiness held at a constant 0. */
    private fun presentationDisplayed(presentation: FixturePresentation): Boolean {
      if (presentation !== readyPresentation) return false
      if (!presentation.visible || !presentation.focused) return false
      if (presentation.displayedFrameId != lastFrameId) return false
      return true
    }
  }

  /** MirrorPictureBinding's presentation/mount state. */
  private class FixtureBinding(private val session: FixtureSession) {
    var presentation: FixturePresentation? = null
    var mount: FixtureMount? = null

    /** MirrorPictureBinding.kt:206-213. */
    fun hidePicture() {
      presentation?.let {
        it.visible = false
        it.displayedFrameId = null
        it.displayedReadiness = 0
      }
      mount?.hide()
    }
  }

  private class PendingNotice(
    val presentation: FixturePresentation,
    val frameId: Int,
    val size: Size,
  )

  private class FixtureMirrorView(
    host: FakeView,
    private val session: FixtureSession,
    private val binding: FixtureBinding,
  ) : FakeView("mirror", host) {
    var pictureMount: Any? = null
    var picture: Size? = null
    var pane = Size.ZERO
    var pictureShown = false
    var presentedFrameId: Int? = null
    var strokeMode = "NONE"
    var shippedVisibilityCallbacks = 0
    val shippedVisibilityChanges = mutableListOf<String>()
    private var pendingNotice: PendingNotice? = null

    fun pend(frameId: Int, size: Size) {
      pendingNotice = PendingNotice(binding.presentation!!, frameId, size)
    }

    private fun controlPresentation(): FixturePresentation? {
      val mount = pictureMount ?: return null
      val presentation = binding.presentation ?: return null
      return presentation.takeIf { it.mount === mount }
    }

    /** AppShareMirrorView.kt:1039-1046, the tap's only view-level writes. */
    fun onTouchAction(action: Int) {
      when (action) {
        DOWN -> parent?.requestDisallowInterceptTouchEvent(true)
        UP, CANCEL -> parent?.requestDisallowInterceptTouchEvent(false)
      }
    }

    /** AppShareMirrorView.kt:385-390. */
    fun onWindowFocusChanged(hasWindowFocus: Boolean) {
      val presentation = controlPresentation() ?: return
      presentation.focused = hasWindowFocus
      if (!hasWindowFocus) markPictureHidden() else session.presentationStateChanged(presentation)
    }

    /** AppShareMirrorView.kt:392-399. */
    override fun onVisibilityChanged(changedView: FakeView, visibility: Int) {
      super.onVisibilityChanged(changedView, visibility)
      shippedVisibilityCallbacks++
      val label = when (visibility) {
        VISIBLE -> "VISIBLE"
        INVISIBLE -> "INVISIBLE"
        else -> "GONE"
      }
      shippedVisibilityChanges += "${changedView.name}:$label"
      if (pictureMount == null) return
      if (visibility != VISIBLE || !isShown()) {
        markPictureHidden()
      } else {
        session.presentationStateChanged(controlPresentation())
      }
    }

    /** AppShareMirrorView.kt:413-420. */
    fun hideBoundPicture() {
      val wasPresented = pictureShown && picture != null
      pictureShown = false
      if (wasPresented && attached) Unit // sendViewportChange() is not modelled
      markPictureHidden()
    }

    /** AppShareMirrorView.kt:433-445, with the non-authority side effects
     *  reduced to the stroke cancel that matters here. */
    fun markPictureHidden() {
      val presentation = controlPresentation() ?: return
      presentation.visible = false
      presentation.displayedFrameId = null
      presentation.displayedReadiness = 0
      session.withdrawControlForSurface(presentation)
      if (strokeMode != "NONE" && strokeMode != "CANCELLED") {
        strokeMode = "CANCELLED"
      }
    }

    /** AppShareMirrorView.kt:880-920, density fixed at 1 and reduced to the
     *  pane decision. */
    override fun onSizeChanged(width: Int, height: Int, oldWidth: Int, oldHeight: Int) {
      val next = Size(width.toDouble(), height.toDouble())
      val paneChanged = next != pane
      pane = next
      if (!paneChanged) return
      if (picture?.let { !isDrawable(next, it) } == true) {
        pictureShown = false
        markPictureHidden()
      } else if (picture != null) {
        session.presentationStateChanged(controlPresentation())
      }
    }

    /** AppShareMirrorView.kt:460-500, reduced to the confirmation block. */
    fun deliverBoundPicture(frameId: Int, size: Size): Boolean {
      val notice = pendingNotice ?: return false
      if (pictureMount !== notice.presentation.mount || !attached || !isShown()) return false
      if (binding.presentation !== notice.presentation || session.lastFrameId != frameId) return false
      pendingNotice = null
      pictureShown = true
      picture = size
      val presentation = notice.presentation
      presentation.visible = isDrawable(pane, size) && isShown()
      presentation.focused = hasWindowFocus()
      presentation.displayedFrameId = frameId
      presentation.displayedReadiness = 0
      session.pictureDisplayed(presentation, frameId)
      return true
    }
  }

  private companion object {
    const val VISIBLE = 0
    const val INVISIBLE = 4
    const val GONE = 8
    const val DOWN = 0
    const val UP = 1
    const val CANCEL = 3
  }
}

private data class Size(val width: Double, val height: Double) {
  companion object {
    val ZERO = Size(0.0, 0.0)
  }
}

/** MirrorGeometry.kt:60-62. */
private fun isDrawable(pane: Size, picture: Size): Boolean =
  pane.width.isFinite() && pane.width > 0 && pane.height.isFinite() && pane.height > 0 &&
    picture.width.isFinite() && picture.width > 0 &&
    picture.height.isFinite() && picture.height > 0
