package sill.android

import android.os.Looper
import android.view.View
import android.widget.FrameLayout
import androidx.activity.ComponentActivity
import androidx.compose.ui.platform.ComposeView
import androidx.compose.ui.platform.ViewRootForTest
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getAllSemanticsNodes
import androidx.compose.ui.semantics.getOrNull
import androidx.core.view.allViews
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import sill.protocol.DesignTokens

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE, qualifiers = "w600dp-h800dp-mdpi")
class MirrorToolbarSegmentsTest {
    private val calls = mutableListOf<String>()

    @Test fun controllingPutsInputModeAndSpacesOnTheBar() {
        val bar = toolbar(state(controlling = true, trackpad = false, canChooseSpace = true))
        val direct = bar.described(R.string.viewer_mirror_direct_touch)!!
        val trackpad = bar.described(R.string.viewer_mirror_trackpad)!!
        assertEquals(true, direct.config.getOrNull(SemanticsProperties.Selected))
        assertEquals(false, trackpad.config.getOrNull(SemanticsProperties.Selected))
        for (segment in listOf(direct, trackpad)) {
            assertTrue("segment is a 48 dp target: ${segment.size}", segment.size.width >= 48 && segment.size.height >= 48)
        }
        trackpad.click()
        direct.click()
        val spaces = bar.titled(R.string.viewer_mirror_spaces_title)!!
        assertFalse(spaces.disabled)
        spaces.click()
        bar.described(R.string.viewer_mirror_display)!!.click()
        assertEquals(listOf("trackpad:true", "trackpad:false", "spaces", "display"), calls)
    }

    @Test fun glyphSegmentsAre48WideAndSpacesIsFullyVisibleAtThe420Bar() {
        val bar = toolbar(state(controlling = true, trackpad = false, canChooseSpace = true))
        for (segment in listOf(
            bar.described(R.string.viewer_mirror_direct_touch)!!,
            bar.described(R.string.viewer_mirror_trackpad)!!,
        )) {
            assertEquals("glyph segment width: ${segment.size}", 48, segment.size.width)
            assertEquals("glyph segment height: ${segment.size}", 48, segment.size.height)
        }
        val spaces = bar.titled(R.string.viewer_mirror_spaces_title)!!
        val settings = bar.described(R.string.viewer_toolbar_settings)!!
        assertEquals(58f, spaces.boundsInRoot.width)
        assertTrue(
            "Spaces is fully inside the scroll viewport: ${spaces.boundsInRoot} ends after ${settings.boundsInRoot.left}",
            spaces.boundsInRoot.right <= settings.boundsInRoot.left,
        )
        val scroll = bar.nodes().first { it.config.contains(SemanticsProperties.HorizontalScrollAxisRange) }
        assertEquals(37f, scroll.config[SemanticsProperties.HorizontalScrollAxisRange].maxValue())
    }

    @Test fun trackpadModeSelectsTheTrackpadSegment() {
        val bar = toolbar(state(controlling = true, trackpad = true, canChooseSpace = true))
        assertEquals(true, bar.described(R.string.viewer_mirror_trackpad)!!.config.getOrNull(SemanticsProperties.Selected))
        assertEquals(false, bar.described(R.string.viewer_mirror_direct_touch)!!.config.getOrNull(SemanticsProperties.Selected))
    }

    @Test fun spacesIsDisabledWithoutAChoice() {
        val bar = toolbar(state(controlling = true, trackpad = false, canChooseSpace = false))
        assertTrue(bar.titled(R.string.viewer_mirror_spaces_title)!!.disabled)
    }

    @Test fun viewOnlyShowsStatusWithoutSegmentsAndDisablesSpaces() {
        val bar = toolbar(state(controlling = false, trackpad = false, canChooseSpace = true))
        val status = bar.titled(R.string.viewer_mirror_view_only)!!
        assertTrue(status.boundsInRoot.width > 0 && status.boundsInRoot.height > 0)
        assertNull(bar.described(R.string.viewer_mirror_direct_touch))
        assertNull(bar.described(R.string.viewer_mirror_trackpad))
        assertTrue(bar.titled(R.string.viewer_mirror_spaces_title)!!.disabled)
    }

    @Test fun disconnectIsTheLastControlAndFollowsCanDisconnect() {
        val bar = toolbar(state(controlling = true, trackpad = false, canChooseSpace = true))
        val disconnect = bar.described(R.string.viewer_mode_disconnect)!!
        val rightmost = bar.nodes().filter { it.config.contains(SemanticsActions.OnClick) }.maxBy { it.boundsInRoot.right }
        assertEquals(disconnect.id, rightmost.id)
        assertTrue("Disconnect stays inside the 420 dp bar: ${disconnect.boundsInRoot}", disconnect.boundsInRoot.right <= 420f)
        disconnect.click()
        assertEquals(listOf("disconnect"), calls)
        val locked = toolbar(state(controlling = true, trackpad = false, canChooseSpace = true, canDisconnect = false))
        assertTrue(locked.described(R.string.viewer_mode_disconnect)!!.disabled)
    }

    private fun state(controlling: Boolean, trackpad: Boolean, canChooseSpace: Boolean, canDisconnect: Boolean = true) =
        MirrorToolbarState(
            canChangeView = true,
            canScale = true,
            fill = false,
            canChooseDisplay = true,
            controlling = controlling,
            trackpad = trackpad,
            keyboard = false,
            canChooseSpace = canChooseSpace,
            controlLabel = null,
            canDisconnect = canDisconnect,
        )

    /** The toolbar at its 420 dp cap, as StreamView hosts it. */
    private fun toolbar(state: MirrorToolbarState): ComposeView {
        val activity = Robolectric.buildActivity(ComponentActivity::class.java).setup().get().apply {
            setTheme(android.R.style.Theme_Material_NoActionBar)
        }
        val view = ComposeView(activity).apply {
            setContent {
                ViewerMaterialTheme(DesignTokens.Palette.light) {
                    MirrorToolbar(
                        state,
                        onView = { calls += "view" },
                        onScale = { calls += "scale" },
                        onDisplay = { calls += "display" },
                        onTrackpad = { calls += "trackpad:$it" },
                        onKeyboard = { calls += "keyboard" },
                        onSpaces = { calls += "spaces" },
                        onControl = { calls += "control" },
                        onMore = { calls += "more" },
                        onSettings = { calls += "settings" },
                        onDisconnect = { calls += "disconnect" },
                    )
                }
            }
        }
        activity.setContentView(FrameLayout(activity).apply {
            addView(view, FrameLayout.LayoutParams(420, FrameLayout.LayoutParams.WRAP_CONTENT))
        })
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(420, view.width)
        return view
    }

    private fun View.nodes(): List<SemanticsNode> =
        allViews.filterIsInstance<ViewRootForTest>()
            .flatMap { it.semanticsOwner.getAllSemanticsNodes(mergingEnabled = true).asSequence() }.toList()

    private fun View.described(label: Int): SemanticsNode? {
        val text = context.getString(label)
        return nodes().firstOrNull { it.config.getOrNull(SemanticsProperties.ContentDescription)?.contains(text) == true }
    }

    private fun View.titled(label: Int): SemanticsNode? {
        val text = context.getString(label)
        return nodes().firstOrNull { node -> node.config.getOrNull(SemanticsProperties.Text)?.any { it.text == text } == true }
    }

    private val SemanticsNode.disabled get() = config.contains(SemanticsProperties.Disabled)

    private fun SemanticsNode.click() {
        assertFalse("clicked a disabled control", disabled)
        assertTrue(config[SemanticsActions.OnClick].action!!.invoke())
        shadowOf(Looper.getMainLooper()).idle()
    }
}
