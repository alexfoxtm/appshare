package sill.android

import android.app.Activity
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.view.View
import android.widget.ImageButton
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.view.descendants
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import sill.protocol.WindowList

/**
 * A 600 dp-wide Full Screen Mirror header stays on the iPhone compact strip.
 * That width used to grow the bar to 86 dp with a 22 dp inset.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE, qualifiers = "w600dp-h800dp-mdpi")
class MirrorHeaderMetricsTest {
    @Test fun wideMirrorHeaderUsesTheIphoneCompactStrip() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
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
        val buttons = listOf(
            "viewer_change_view",
            "viewer_mirror_scale_to_fit",
            "viewer_mirror_show_keyboard",
            "viewer_dock_show",
            "Session controls",
        ).map { label -> stream.descendants.filterIsInstance<ImageButton>().single { it.contentDescription == label } }
        val bar = buttons.first().parent.parent as LinearLayout
        assertEquals(78, bar.minimumHeight)
        assertEquals(78, bar.height)
        assertEquals(14, bar.paddingLeft)
        assertEquals(14, bar.paddingRight)
        assertEquals(0f, (bar.background as GradientDrawable).cornerRadius, 0f)
        for (button in buttons) {
            assertEquals(64, button.layoutParams.width)
            assertEquals(58, button.layoutParams.height)
            assertEquals(22, button.drawable.intrinsicWidth)
            assertEquals(22, button.drawable.intrinsicHeight)
            val face = (button.background as RippleDrawable).getDrawable(0) as GradientDrawable
            assertEquals(16f, face.cornerRadius, 0f)
            val column = button.parent as LinearLayout
            val caption = column.getChildAt(1) as TextView
            assertEquals(11f, caption.textSize, 0f)
            assertTrue(caption.height in 1..20)
            assertTrue(column.height <= bar.height)
        }
    }

    private fun View.layOut() {
        measure(View.MeasureSpec.makeMeasureSpec(600, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(800, View.MeasureSpec.EXACTLY))
        layout(0, 0, 600, 800)
    }
}
