package sill.android

import android.graphics.Rect
import android.os.Looper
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
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import sill.protocol.ViewerModes
import sill.protocol.WindowList

/**
 * Layout measurement of the Mirror toolbar through the real [StreamView] at the three bounds the
 * P4 layout prep measured. It asserts the 48 dp glyph segments and the fully visible Spaces button,
 * and pins Settings and Disconnect to the bounds recorded in galaxy-mirror-layout-prep/measurements.txt.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE, qualifiers = "w600dp-h800dp-mdpi")
class MirrorSpaces48LayoutTest {
    @Test
    @Config(qualifiers = "w880dp-h700dp-mdpi")
    fun wide() = measure(
        width = 880, height = 700, crease = null,
        settings = Rect(550, 12, 598, 60), disconnect = Rect(598, 12, 646, 60),
    )

    @Test
    fun tabletop() = measure(
        width = 600, height = 800, crease = Rect(0, 396, 600, 404),
        settings = Rect(410, 416, 458, 464), disconnect = Rect(458, 416, 506, 464),
    )

    @Test
    @Config(qualifiers = "w600dp-h800dp-xxhdpi")
    fun tinyTabletopPane() = measure(
        width = 1800, height = 2400, crease = Rect(0, 2350, 1800, 2352),
        settings = Rect(1230, 36, 1374, 180), disconnect = Rect(1374, 36, 1518, 180),
    )

    @Test
    fun viewOnlyKeepsTheStatusTextAndDropsTheSegments() {
        val stream = stream(880, 700, null, controlling = false)
        val nodes = stream.composeNodes().toList()
        val status = titled(nodes, stream, R.string.viewer_mirror_view_only)
        assertTrue("View only is still visible", status != null && status.boundsInRoot.width > 0 && status.boundsInRoot.height > 0)
        assertNull(described(nodes, stream, R.string.viewer_mirror_direct_touch))
        assertNull(described(nodes, stream, R.string.viewer_mirror_trackpad))
        val spaces = titled(nodes, stream, R.string.viewer_mirror_spaces_title)
        assertTrue("Spaces is present and disabled", spaces != null && spaces.disabled)
    }

    private fun measure(
        width: Int,
        height: Int,
        crease: Rect?,
        settings: Rect,
        disconnect: Rect,
    ) {
        val stream = stream(width, height, crease, controlling = true)
        val density = stream.resources.displayMetrics.density
        val target = (48 * density).toInt()
        val toolbar = stream.streamRect(stream.toolbar())
        assertEquals((420 * density).toInt(), toolbar.width())
        assertEquals((56 * density).toInt(), toolbar.height())

        val nodes = stream.composeNodes().toList()
        val direct = checkNotNull(described(nodes, stream, R.string.viewer_mirror_direct_touch))
        val trackpad = checkNotNull(described(nodes, stream, R.string.viewer_mirror_trackpad))
        for ((name, node) in listOf("Direct" to direct, "Trackpad" to trackpad)) {
            val bounds = stream.streamRect(node)
            assertEquals("$name width", target, bounds.width())
            assertEquals("$name height", target, bounds.height())
        }
        println("== ${width}x$height density=$density ==")
        println("toolbar=$toolbar")
        println("Direct=${stream.streamRect(direct)} Trackpad=${stream.streamRect(trackpad)}")

        val spaces = checkNotNull(titled(nodes, stream, R.string.viewer_mirror_spaces_title))
        val spacesBounds = stream.streamRect(spaces)
        assertEquals((58 * density).toInt(), spacesBounds.width())
        assertEquals(target, spacesBounds.height())
        val spacesVisible = Rect(spacesBounds).apply {
            assertTrue("Spaces intersects the toolbar", intersect(toolbar))
        }
        assertEquals("Spaces is fully visible at rest", spacesBounds, spacesVisible)

        val scroll = checkNotNull(
            nodes.firstOrNull { it.config.contains(SemanticsProperties.HorizontalScrollAxisRange) },
        )
        assertEquals(37f * density, scroll.config[SemanticsProperties.HorizontalScrollAxisRange].maxValue(), 0.01f)
        println("Spaces=$spacesBounds visible=$spacesVisible rowScrollMax=${scroll.config[SemanticsProperties.HorizontalScrollAxisRange].maxValue()}")

        val settingsBounds = stream.streamRect(checkNotNull(described(nodes, stream, R.string.viewer_toolbar_settings)))
        val disconnectBounds = stream.streamRect(checkNotNull(described(nodes, stream, R.string.viewer_mode_disconnect)))
        println("Settings=$settingsBounds Disconnect=$disconnectBounds")
        assertEquals("Settings bounds", settings, settingsBounds)
        assertEquals("Disconnect bounds", disconnect, disconnectBounds)
        assertTrue("Spaces ends before pinned Settings", spacesBounds.right <= settingsBounds.left)
        assertTrue("Settings ends before pinned Disconnect", settingsBounds.right <= disconnectBounds.left)
        assertTrue("Disconnect stays inside the toolbar", disconnectBounds.right <= toolbar.right)

        val hairline = 1 * density
        val overlap = Rect(stream.streamRect(direct)).apply { intersect(stream.streamRect(trackpad)) }
        assertTrue("segments keep the shared border", overlap.width() <= hairline)
    }

    private fun stream(width: Int, height: Int, crease: Rect?, controlling: Boolean): StreamView {
        val controller = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = controller.get().apply {
            setTheme(android.R.style.Theme_Material_NoActionBar)
        }
        val json = """{"active":{"desktop":{}},"scopedWindow":true,"windows":[],"viewerModes":{"generation":"00000000-0000-4000-8000-000000000001","offered":["mirror","windows"],"active":"mirror","mirror":{"display":"00000000-0000-4000-8000-000000000002","displays":[{"id":"00000000-0000-4000-8000-000000000002","name":"Display"}],"canControl":false}}}"""
        val list = WindowList.parse(json.toByteArray())!!
        val modes = list.viewerModes!!
        val stream = StreamView(NamedStrings(activity), {}, {}, {}, {}, {}).apply {
            activity.setContentView(this)
            layOut(width, height)
            onWindowFeature(crease?.let { tabletop(it) })
            setViewerModePresentation(ViewerModeChoices(ViewerMode.MIRROR, setOf(ViewerMode.MIRROR, ViewerMode.WINDOWS)), false)
            onHostList(list, 1)
            setViewerMirror(modes.mirrorPictureScope, gallery = false, presented = true)
            setMirrorControls(if (controlling) controllingMirror(modes) else modes.mirror, pending = false, inputEnabled = controlling)
            setVideoSize(1920, 1080)
            layOut(width, height)
        }
        shadowOf(Looper.getMainLooper()).idle()
        return stream
    }

    private fun controllingMirror(modes: ViewerModes.State): ViewerModes.Mirror {
        val base = checkNotNull(modes.mirror)
        return base.copy(
            canControl = true,
            controlScope = "00000000-0000-4000-8000-000000000003",
            spaces = ViewerModes.Spaces(
                revision = "00000000-0000-4000-8000-000000000004",
                current = "space-a",
                ids = listOf("space-a", "space-b"),
            ),
        )
    }

    private fun tabletop(crease: Rect) = object : FoldingFeature {
        override val bounds = crease
        override val isSeparating = true
        override val occlusionType = FoldingFeature.OcclusionType.FULL
        override val orientation = FoldingFeature.Orientation.HORIZONTAL
        override val state = FoldingFeature.State.HALF_OPENED
    }

    private fun StreamView.composeNodes(): Sequence<SemanticsNode> =
        allViews.filterIsInstance<ViewRootForTest>()
            .flatMap { it.semanticsOwner.getAllSemanticsNodes(mergingEnabled = true).asSequence() }

    private fun described(nodes: List<SemanticsNode>, view: View, label: Int): SemanticsNode? {
        val text = view.context.getString(label)
        return nodes.firstOrNull { it.config.getOrNull(SemanticsProperties.ContentDescription)?.contains(text) == true }
    }

    private fun titled(nodes: List<SemanticsNode>, view: View, label: Int): SemanticsNode? {
        val text = view.context.getString(label)
        return nodes.firstOrNull { node -> node.config.getOrNull(SemanticsProperties.Text)?.any { it.text == text } == true }
    }

    private val SemanticsNode.disabled get() = config.contains(SemanticsProperties.Disabled)

    private fun StreamView.toolbar(): ComposeView = descendants.filterIsInstance<ComposeView>().single()

    private fun StreamView.streamRect(node: SemanticsNode): Rect = streamRect(node.boundsInRoot)

    private fun StreamView.streamRect(bounds: androidx.compose.ui.geometry.Rect): Rect {
        val origin = IntArray(2)
        getLocationInWindow(origin)
        val rootLocation = IntArray(2)
        (toolbar().getChildAt(0) as View).getLocationInWindow(rootLocation)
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

    private fun View.layOut(width: Int, height: Int) {
        measure(
            View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(height, View.MeasureSpec.EXACTLY),
        )
        layout(0, 0, width, height)
    }
}
