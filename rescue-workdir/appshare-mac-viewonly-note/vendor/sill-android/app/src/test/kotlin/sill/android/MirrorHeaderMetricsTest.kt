package sill.android

import android.graphics.Rect
import android.os.Looper
import android.os.SystemClock
import android.view.MotionEvent
import android.view.View
import androidx.activity.ComponentActivity
import androidx.compose.ui.platform.ComposeView
import androidx.compose.ui.platform.ViewRootForTest
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getAllSemanticsNodes
import androidx.compose.ui.semantics.getOrNull
import androidx.core.view.allViews
import androidx.core.view.descendants
import androidx.window.layout.FoldingFeature
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import sill.protocol.WindowList

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE, qualifiers = "w600dp-h800dp-mdpi")
class MirrorHeaderMetricsTest {
    @Test fun wideMirrorComposesTheFloatingToolbar() {
        val controller = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = controller.get().apply {
            setTheme(android.R.style.Theme_Material_NoActionBar)
        }
        val json = """{"active":{"desktop":{}},"scopedWindow":true,"windows":[],"viewerModes":{"generation":"00000000-0000-4000-8000-000000000001","offered":["mirror","windows"],"active":"mirror","mirror":{"display":"00000000-0000-4000-8000-000000000002","displays":[{"id":"00000000-0000-4000-8000-000000000002","name":"Display"}],"canControl":false}}}"""
        val list = WindowList.parse(json.toByteArray())!!
        val modes = list.viewerModes!!
        val stream = StreamView(NamedStrings(activity), {}, {}, {}, {}, {}).apply {
            activity.setContentView(this)
            layOut()
            onWindowFeature(null)
            setViewerModePresentation(ViewerModeChoices(ViewerMode.MIRROR, setOf(ViewerMode.MIRROR, ViewerMode.WINDOWS)), false)
            onHostList(list, 1)
            setViewerMirror(modes.mirrorPictureScope, gallery = false, presented = true)
            setMirrorControls(modes.mirror, pending = false, inputEnabled = false)
            setVideoSize(1920, 1080)
            layOut()
        }
        assertTrue(stream.resources.configuration.screenWidthDp >= 600)
        assertTrue(stream.width >= 600)
        val toolbar = stream.descendants.filterIsInstance<ComposeView>().single()
        assertTrue(toolbar.isShown)
        assertEquals(420, toolbar.width)
        assertEquals((stream.width - toolbar.width) / 2, (toolbar.parent as View).left)
        val composedContent = toolbar.getChildAt(0)
        assertTrue(composedContent.width > 0)
        assertTrue(composedContent.accessibilityNodeProvider != null)
    }

    @Test fun shortMirrorPaneKeepsDisconnectReachable() {
        val crease = Rect(0, 729, 600, 733)
        var disconnected = false
        val stream = mirrorOnTabletop(crease) { disconnected = true }
        val mapped = stream.streamRect(stream.toolbarButton("viewer_mode_disconnect"))
        assertTrue("the toolbar stays below the hinge", mapped.top >= crease.bottom)
        assertTrue("the toolbar stays on screen", stream.streamRect(stream.toolbar()).bottom <= stream.height)
        stream.tap(stream.visibleDisconnect())
        assertTrue("tapping Disconnect reaches its callback", disconnected)
    }

    @Test
    @Config(manifest = Config.NONE, qualifiers = "w600dp-h800dp-xxhdpi")
    fun tinyTabletopPaneMovesDisconnectToAReachablePane() {
        // 48 px is a valid tabletop pane, but only 16 dp at 3x density.
        val crease = Rect(0, 2350, 1800, 2352)
        var disconnected = false
        val stream = mirrorOnTabletop(crease, width = 1800, height = 2400) { disconnected = true }
        val mapped = stream.streamRect(stream.toolbarButton("viewer_mode_disconnect"))
        assertTrue("the toolbar leaves the unusable pane: $mapped", mapped.bottom <= crease.top)
        stream.tap(stream.visibleDisconnect())
        assertTrue("tapping Disconnect reaches its callback", disconnected)
    }

    private fun mirrorOnTabletop(crease: Rect, width: Int = 600, height: Int = 800, onDisconnect: () -> Unit): StreamView {
        val controller = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = controller.get().apply {
            setTheme(android.R.style.Theme_Material_NoActionBar)
        }
        val json = """{"active":{"desktop":{}},"scopedWindow":true,"windows":[],"viewerModes":{"generation":"00000000-0000-4000-8000-000000000001","offered":["mirror","windows"],"active":"mirror","mirror":{"display":"00000000-0000-4000-8000-000000000002","displays":[{"id":"00000000-0000-4000-8000-000000000002","name":"Display"}],"canControl":false}}}"""
        val list = WindowList.parse(json.toByteArray())!!
        val modes = list.viewerModes!!
        val stream = StreamView(NamedStrings(activity), {}, {}, onDisconnect, {}, {}).apply {
            activity.setContentView(this)
            layOut(width, height)
            onWindowFeature(tabletop(crease))
            setViewerModePresentation(ViewerModeChoices(ViewerMode.MIRROR, setOf(ViewerMode.MIRROR, ViewerMode.WINDOWS)), false)
            onHostList(list, 1)
            setViewerMirror(modes.mirrorPictureScope, gallery = false, presented = true)
            setMirrorControls(modes.mirror, pending = false, inputEnabled = false)
            setVideoSize(1920, 1080)
            layOut(width, height)
        }
        shadowOf(Looper.getMainLooper()).idle()
        return stream
    }

    private fun tabletop(crease: Rect) = object : FoldingFeature {
        override val bounds = crease
        override val isSeparating = true
        override val occlusionType = FoldingFeature.OcclusionType.FULL
        override val orientation = FoldingFeature.Orientation.HORIZONTAL
        override val state = FoldingFeature.State.HALF_OPENED
    }

    private fun dp(view: View, value: Int) = value * view.resources.displayMetrics.density

    private fun StreamView.toolbar(): ComposeView = descendants.filterIsInstance<ComposeView>().single()

    private fun View.composeNodes(): Sequence<SemanticsNode> =
        allViews.filterIsInstance<ViewRootForTest>()
            .flatMap { it.semanticsOwner.getAllSemanticsNodes(mergingEnabled = true).asSequence() }

    private fun StreamView.toolbarButton(label: String): SemanticsNode {
        val buttons = composeNodes().associateBy {
            it.config.getOrNull(SemanticsProperties.ContentDescription)?.singleOrNull()
        }
        return checkNotNull(buttons[label]) { "Missing toolbar button $label in ${buttons.keys}" }
    }

    /** The Disconnect target after clipping to the toolbar and the stream, which is all a finger can reach. */
    private fun StreamView.visibleDisconnect(): Rect {
        val mapped = streamRect(toolbarButton("viewer_mode_disconnect"))
        val visible = Rect(mapped)
        assertTrue("Disconnect $mapped is inside the toolbar", visible.intersect(streamRect(toolbar())))
        assertTrue("Disconnect $mapped is inside the stream", visible.intersect(Rect(0, 0, width, height)))
        val target = dp(this, 48)
        assertTrue("visible Disconnect target $visible is at least 48 dp",
            visible.width() >= target && visible.height() >= target)
        return visible
    }

    /** A finger tap: both events go through StreamView's normal dispatch at [rect]'s centre. */
    private fun StreamView.tap(rect: Rect) {
        val x = rect.centerX().toFloat()
        val y = rect.centerY().toFloat()
        val now = SystemClock.uptimeMillis()
        val down = MotionEvent.obtain(now, now, MotionEvent.ACTION_DOWN, x, y, 0)
        val up = MotionEvent.obtain(now, now + 16, MotionEvent.ACTION_UP, x, y, 0)
        try {
            assertTrue("tap down at $rect is routed", dispatchTouchEvent(down))
            assertTrue("tap up at $rect is routed", dispatchTouchEvent(up))
        } finally {
            down.recycle()
            up.recycle()
        }
        shadowOf(Looper.getMainLooper()).idle()
    }

    /** A semantics node's visible bounds in the stream's coordinates, not its parent's. */
    private fun StreamView.streamRect(node: SemanticsNode): Rect {
        val origin = IntArray(2)
        getLocationInWindow(origin)
        val rootLocation = IntArray(2)
        (toolbar().getChildAt(0) as View).getLocationInWindow(rootLocation)
        val bounds = node.boundsInRoot
        return Rect(
            bounds.left.toInt() + rootLocation[0] - origin[0],
            bounds.top.toInt() + rootLocation[1] - origin[1],
            bounds.right.toInt() + rootLocation[0] - origin[0],
            bounds.bottom.toInt() + rootLocation[1] - origin[1],
        )
    }

    private fun StreamView.streamRect(view: View): Rect {
        val origin = IntArray(2)
        getLocationInWindow(origin)
        val location = IntArray(2)
        view.getLocationInWindow(location)
        val left = location[0] - origin[0]
        val top = location[1] - origin[1]
        return Rect(left, top, left + view.width, top + view.height)
    }

    private fun View.layOut(width: Int = 600, height: Int = 800) {
        measure(View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(height, View.MeasureSpec.EXACTLY))
        layout(0, 0, width, height)
    }
}
