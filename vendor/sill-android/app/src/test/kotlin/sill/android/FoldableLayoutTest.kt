package sill.android

import android.app.Activity
import android.content.ContextWrapper
import android.content.res.Configuration
import android.graphics.Rect
import android.hardware.display.DisplayManager
import android.os.Looper
import android.util.DisplayMetrics
import android.view.Display
import android.view.Surface
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.core.view.descendants
import androidx.window.layout.FoldingFeature
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowAlertDialog
import org.robolectric.shadows.ShadowDisplayManager
import sill.android.embedded.NetworkPairScanner
import sill.protocol.WindowPicker

/** Fold and density behaviour the picker and the pair scanner have to keep. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class FoldableLayoutTest {
    @Test
    @Config(manifest = Config.NONE, qualifiers = "w850dp-h800dp-mdpi")
    fun tabletopShortCatalogStaysBeside() {
        val activity = activity()
        val picker = WindowChoiceDialog(activity) { Rect(0, 120, 850, 800) }
        val rows = listOf(
            WindowPicker.Choice("a", "Example", "Doc A"),
            WindowPicker.Choice("b", "Example", "Doc B"),
        )
        picker.show(WindowPicker.Phase.READY, rows, 0, 1, null, "offer", null, { _, _ -> }, {}, { _, _ -> }, {})
        val dialog = ShadowAlertDialog.getLatestAlertDialog()
        var beside = false
        repeat(5) {
            shadowOf(Looper.getMainLooper()).idle()
            val root = dialog.window!!.decorView as ViewGroup
            root.measure(
                View.MeasureSpec.makeMeasureSpec(850, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(800, View.MeasureSpec.EXACTLY),
            )
            root.layout(0, 0, 850, 800)
            shadowOf(Looper.getMainLooper()).idle()
            beside = root.descendants.filterIsInstance<TextView>().any { it.text == "Choose an app" }
        }
        assertTrue("a short catalog in a tall tabletop pane stays beside", beside)
        assertTrue(dialog.isShowing)
    }

    @Test
    @Config(manifest = Config.NONE, qualifiers = "w850dp-h800dp-mdpi")
    fun selectedWindowStaysOnScreenAcrossAFold() {
        val activity = activity()
        val outer = FrameLayout(activity)
        activity.setContentView(outer)
        val host = FrameLayout(activity)
        outer.addView(host, FrameLayout.LayoutParams(750, 600))
        val picker = WindowChoiceDialog(activity) { null }
        val rows = (0..39).flatMap { index ->
            (0..(if (index == 25) 1 else 0)).map { window ->
                WindowPicker.Choice(
                    java.util.UUID.nameUUIDFromBytes("id-$index-$window".toByteArray()).toString(),
                    "App %02d".format(index),
                    "Doc $index.$window",
                )
            }
        }
        picker.showInline(host, WindowPicker.Phase.READY, rows, 0, 1, null, "offer", null, { _, _ -> }, {}, { _, _ -> })
        fun layout(width: Int) {
            host.layoutParams = FrameLayout.LayoutParams(width, 600)
            repeat(3) {
                outer.measure(
                    View.MeasureSpec.makeMeasureSpec(850, View.MeasureSpec.EXACTLY),
                    View.MeasureSpec.makeMeasureSpec(800, View.MeasureSpec.EXACTLY),
                )
                outer.layout(0, 0, 850, 800)
                shadowOf(Looper.getMainLooper()).idle()
            }
        }
        layout(750)
        val app = text(host, "App 25")
        val appScroll = scrollOf(app)
        appScroll.scrollTo(0, contentTop(appScroll, app))
        appScroll.descendants.first { it.isClickable && it.contentDescription?.startsWith("App 25") == true }.performClick()
        layout(750)
        val openDoc = text(host, "Doc 25.0")
        assertTrue("the chosen app's first window is on screen", onScreen(scrollOf(openDoc), openDoc))
        layout(390)
        assertTrue("folding keeps that window on screen", onScreen(scrollOf(text(host, "Doc 25.0")), text(host, "Doc 25.0")))
        layout(750)
        assertTrue("unfolding puts the app list back on the same app", onScreen(scrollOf(text(host, "App 25")), text(host, "App 25")))
        assertTrue(onScreen(scrollOf(text(host, "Doc 25.0")), text(host, "Doc 25.0")))
    }

    @Test
    @Config(manifest = Config.NONE, qualifiers = "w850dp-h800dp-mdpi")
    fun draftQuerySurvivesALayoutRefresh() {
        val activity = activity()
        val outer = FrameLayout(activity)
        activity.setContentView(outer)
        val host = FrameLayout(activity)
        outer.addView(host, FrameLayout.LayoutParams(800, 700))
        val picker = WindowChoiceDialog(activity) { null }
        picker.showInline(
            host, WindowPicker.Phase.READY,
            listOf(WindowPicker.Choice("a", "Example", "Doc A"), WindowPicker.Choice("b", "Example", "Doc B")),
            0, 1, null, "offer", null, { _, _ -> }, {}, { _, _ -> },
            supportsSearch = true,
        )
        fun layout(width: Int) {
            host.layoutParams = FrameLayout.LayoutParams(width, 700)
            repeat(3) {
                outer.measure(
                    View.MeasureSpec.makeMeasureSpec(850, View.MeasureSpec.EXACTLY),
                    View.MeasureSpec.makeMeasureSpec(800, View.MeasureSpec.EXACTLY),
                )
                outer.layout(0, 0, 850, 800)
                shadowOf(Looper.getMainLooper()).idle()
            }
        }
        layout(800)
        val field = host.descendants.filterIsInstance<EditText>().single()
        field.setText("draft notes")
        val other = View(activity).apply { isFocusable = true; isFocusableInTouchMode = true }
        host.addView(other)
        other.requestFocus()
        assertFalse(field.isFocused)
        layout(400)
        assertEquals("draft notes", host.descendants.filterIsInstance<EditText>().single().text?.toString())
        field.requestFocus()
        field.setText("still drafting")
        layout(800)
        assertEquals("still drafting", host.descendants.filterIsInstance<EditText>().single().text?.toString())
    }

    @Test
    @Config(manifest = Config.NONE, qualifiers = "w850dp-h800dp-mdpi")
    fun backClearsBesideSelectionBeforeItCloses() {
        val activity = activity()
        val picker = WindowChoiceDialog(activity) { Rect(0, 120, 850, 800) }
        val rows = listOf(
            WindowPicker.Choice("a", "Example", "Doc A"),
            WindowPicker.Choice("b", "Example", "Doc B"),
        )
        picker.show(WindowPicker.Phase.READY, rows, 0, 1, null, "offer", null, { _, _ -> }, {}, { _, _ -> }, {})
        val dialog = ShadowAlertDialog.getLatestAlertDialog()
        settle(dialog)
        val root = dialog.window!!.decorView as ViewGroup
        root.descendants.first { it.isClickable && it.contentDescription?.startsWith("Example") == true }.performClick()
        settle(dialog)
        assertTrue(root.descendants.filterIsInstance<TextView>().any { it.text == "Doc A" })
        dialog.onBackPressed()
        shadowOf(Looper.getMainLooper()).idle()
        assertTrue("Back clears the selection and leaves the dialog open", dialog.isShowing)
        assertTrue(root.descendants.filterIsInstance<TextView>().any { it.text == "Choose an app" })
        assertFalse(root.descendants.filterIsInstance<TextView>().any { it.text == "Doc A" })
        dialog.onBackPressed()
        shadowOf(Looper.getMainLooper()).idle()
        assertFalse(dialog.isShowing)

        val outer = FrameLayout(activity)
        val host = FrameLayout(activity)
        outer.addView(host, FrameLayout.LayoutParams(800, 700))
        activity.setContentView(outer)
        val inline = WindowChoiceDialog(activity) { null }
        inline.showInline(host, WindowPicker.Phase.READY, rows, 0, 1, null, "offer", null, { _, _ -> }, {}, { _, _ -> })
        measure(outer, host, 800)
        host.descendants.first { it.isClickable && it.contentDescription?.startsWith("Example") == true }.performClick()
        measure(outer, host, 800)
        assertTrue(inline.navigateBack())
        measure(outer, host, 800)
        assertTrue(host.descendants.filterIsInstance<TextView>().any { it.text == "Choose an app" })
        assertFalse(inline.navigateBack())
    }

    @Test
    @Config(qualifiers = "w400dp-h800dp-mdpi")
    fun scannerActionsStayAtLeast48DpAfterADensityChange() {
        val controller = Robolectric.buildActivity(
            NetworkPairScanner::class.java,
            NetworkPairScanner.lanIntent(RuntimeEnvironment.getApplication()),
        )
        val activity = controller.setup().get()
        fun actions() = (activity.window.decorView as ViewGroup).descendants.filterIsInstance<Button>().filter { it.visibility == View.VISIBLE }
        val allow = actions().first { it.text == "Allow" }
        val cancel = actions().first { it.text == "Cancel" }
        val metrics = activity.resources.displayMetrics
        metrics.density = 2f
        metrics.densityDpi = DisplayMetrics.DENSITY_XHIGH
        metrics.scaledDensity = 2f
        val config = Configuration(activity.resources.configuration)
        config.densityDpi = DisplayMetrics.DENSITY_XHIGH
        activity.onConfigurationChanged(config)
        assertSame(activity, controller.get())
        assertSame(allow, actions().first { it.text == "Allow" })
        assertSame(cancel, actions().first { it.text == "Cancel" })
        val density = activity.resources.displayMetrics.density
        for (button in listOf(allow, cancel)) {
            assertTrue(
                "${button.text} is ${button.minimumHeight} px at density $density",
                button.minimumHeight / density >= 48f - 0.01f,
            )
        }
        val turned = Configuration(activity.resources.configuration)
        turned.orientation = Configuration.ORIENTATION_LANDSCAPE
        turned.screenWidthDp = 800
        turned.screenHeightDp = 400
        activity.onConfigurationChanged(turned)
        assertSame(allow, actions().first { it.text == "Allow" })
        assertNotNull(activity.window)
    }

    @Test
    @Config(qualifiers = "w800dp-h220dp-mdpi")
    fun scannerHingeAndDensityChangeKeepsTargetsOffHingeAndKeepsScroll() {
        val controller = Robolectric.buildActivity(
            NetworkPairScanner::class.java,
            NetworkPairScanner.intent(RuntimeEnvironment.getApplication(), "node-1"),
        )
        val activity = controller.setup().get()
        val decor = activity.window.decorView as ViewGroup
        fun layoutWindow(width: Int, height: Int) {
            decor.measure(
                View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(height, View.MeasureSpec.EXACTLY),
            )
            decor.layout(0, 0, width, height)
        }
        fun actions() = decor.descendants.filterIsInstance<Button>().filter { it.visibility == View.VISIBLE }
        val scaffold = activity.findViewById<ViewGroup>(android.R.id.content).getChildAt(0) as ViewGroup
        val scroll = scaffold.getChildAt(0) as ScrollView
        layoutWindow(800, 220)
        val allow = actions().first { it.text == "Allow" }
        val cancel = actions().first { it.text == "Cancel" }
        scroll.scrollTo(0, 40)
        assertEquals(40, scroll.scrollY)

        // One configuration change moves the hinge and changes density together.
        val firstHinge = Rect(500, 0, 520, 400)
        setScannerFeature(scaffold, bookFeature(firstHinge))
        val metrics = activity.resources.displayMetrics
        metrics.density = 2f
        metrics.densityDpi = DisplayMetrics.DENSITY_XHIGH
        metrics.scaledDensity = 2f
        activity.resources.configuration.densityDpi = DisplayMetrics.DENSITY_XHIGH
        val folded = Configuration(activity.resources.configuration).apply {
            densityDpi = DisplayMetrics.DENSITY_XHIGH
            screenWidthDp = 500
            screenHeightDp = 200
        }
        activity.onConfigurationChanged(folded)
        layoutWindow(1000, 400)

        assertSame(activity, controller.get())
        assertSame(allow, actions().first { it.text == "Allow" })
        assertSame(cancel, actions().first { it.text == "Cancel" })
        val density = activity.resources.displayMetrics.density
        for (button in listOf(allow, cancel)) {
            assertTrue(
                "${button.text} is ${button.minimumHeight} px at density $density",
                button.minimumHeight / density >= 48f - 0.01f,
            )
        }
        val firstPage = Rect(scroll.left, scroll.top, scroll.right, scroll.bottom)
        assertTrue("scanner page must have width", firstPage.width() > 0)
        assertFalse("scanner page $firstPage must clear hinge $firstHinge", Rect.intersects(firstPage, firstHinge))
        assertEquals(40, scroll.scrollY)

        // A second configuration change moves the hinge at the same density and window size.
        val shiftedHinge = Rect(360, 0, 380, 400)
        assertFalse("baseline page must not already have a pending layout", decor.isLayoutRequested)
        assertTrue("baseline page $firstPage should cross the future hinge $shiftedHinge", Rect.intersects(firstPage, shiftedHinge))

        setScannerFeature(scaffold, bookFeature(shiftedHinge))
        val sameDensity = Configuration(folded)
        activity.onConfigurationChanged(sameDensity)
        assertTrue("configuration change must request layout to re-place off the hinge", decor.isLayoutRequested && scaffold.isLayoutRequested)
        layoutWindow(1000, 400)

        assertSame(activity, controller.get())
        assertSame(allow, actions().first { it.text == "Allow" })
        assertSame(cancel, actions().first { it.text == "Cancel" })
        val shiftedPage = Rect(scroll.left, scroll.top, scroll.right, scroll.bottom)
        assertFalse("scanner page $shiftedPage must clear shifted hinge $shiftedHinge", Rect.intersects(shiftedPage, shiftedHinge))
        assertEquals(40, scroll.scrollY)
    }

    @Test
    @Config(qualifiers = "w800dp-h320dp-mdpi")
    fun scannerFoldWhileCameraIsRunningKeepsCameraNodeAndScroll() {
        val app = RuntimeEnvironment.getApplication()
        val controller = Robolectric.buildActivity(
            NetworkPairScanner::class.java,
            NetworkPairScanner.intent(app, "mac-node-42"),
        )
        val activity = controller.setup().get()
        val decor = activity.window.decorView as ViewGroup
        fun layoutWindow(width: Int, height: Int) {
            decor.measure(
                View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(height, View.MeasureSpec.EXACTLY),
            )
            decor.layout(0, 0, width, height)
        }
        val scaffold = activity.findViewById<ViewGroup>(android.R.id.content).getChildAt(0) as ViewGroup
        val scroll = scaffold.getChildAt(0) as ScrollView
        val cameraArea = NetworkPairScanner::class.java.getDeclaredField("cameraArea")
            .apply { isAccessible = true }.get(activity) as View
        val cameraAction = NetworkPairScanner::class.java.getDeclaredField("cameraAction")
            .apply { isAccessible = true }.get(activity) as Button
        val cancel = decor.descendants.filterIsInstance<Button>().first { it.text == "Cancel" }
        val generationField = NetworkPairScanner::class.java.getDeclaredField("generation").apply { isAccessible = true }
        val startingField = NetworkPairScanner::class.java.getDeclaredField("starting").apply { isAccessible = true }
        val nodeField = NetworkPairScanner::class.java.getDeclaredField("selectedNodeID").apply { isAccessible = true }

        // Put the scanner in its active camera state without booting CameraX hardware in Robolectric.
        cameraArea.visibility = View.VISIBLE
        cameraAction.visibility = View.GONE
        generationField.setInt(activity, 1)
        startingField.setBoolean(activity, true)
        layoutWindow(800, 320)
        assertEquals(View.VISIBLE, cameraArea.visibility)
        scroll.scrollTo(0, 60)
        assertEquals(60, scroll.scrollY)

        val hinge = Rect(360, 0, 380, 480)
        setScannerFeature(scaffold, bookFeature(hinge))
        val metrics = activity.resources.displayMetrics
        metrics.density = 2f
        metrics.densityDpi = DisplayMetrics.DENSITY_XHIGH
        metrics.scaledDensity = 2f
        activity.resources.configuration.densityDpi = DisplayMetrics.DENSITY_XHIGH
        val folded = Configuration(activity.resources.configuration).apply {
            densityDpi = DisplayMetrics.DENSITY_XHIGH
            screenWidthDp = 500
            screenHeightDp = 240
        }
        activity.onConfigurationChanged(folded)
        layoutWindow(1000, 480)

        assertSame(activity, controller.get())
        assertEquals(View.VISIBLE, cameraArea.visibility)
        assertEquals("folding must not restart the camera", 1, generationField.getInt(activity))
        assertTrue("camera startup ticket must remain active", startingField.getBoolean(activity))
        assertEquals("mac-node-42", nodeField.get(activity))
        assertTrue(cancel.minimumHeight / activity.resources.displayMetrics.density >= 48f - 0.01f)
        val page = Rect(scroll.left, scroll.top, scroll.right, scroll.bottom)
        assertFalse("camera scanner page $page must clear hinge $hinge", Rect.intersects(page, hinge))
        assertEquals(60, scroll.scrollY)
    }

    @Test
    @Config(manifest = Config.NONE, qualifiers = "w400dp-h800dp-mdpi")
    fun virtualDesktopTurnReadsActivityDisplayInsteadOfDefaultDisplay() {
        val activity = Robolectric.buildActivity(MainActivity::class.java).get()
        val turnMethod = MainActivity::class.java.getDeclaredMethod("virtualDesktopTurn").apply { isAccessible = true }
        fun turn(): Int = turnMethod.invoke(activity) as Int

        // Cover / default display upright.
        @Suppress("DEPRECATION")
        val defaultDisplay = activity.windowManager.defaultDisplay
        setActivityDisplay(activity, defaultDisplay)
        shadowOf(defaultDisplay).setRotation(Surface.ROTATION_0)
        assertEquals(0, turn())

        // Inner foldable panel attached to the activity while defaultDisplay stays upright.
        val innerId = ShadowDisplayManager.addDisplay("w1800dp-h2200dp-mdpi")
        val innerDisplay = activity.getSystemService(DisplayManager::class.java).getDisplay(innerId)
        assertNotNull(innerDisplay)
        setActivityDisplay(activity, innerDisplay)
        assertEquals(Surface.ROTATION_0, defaultDisplay.rotation)

        shadowOf(innerDisplay).setRotation(Surface.ROTATION_90)
        assertEquals(1, turn())
        shadowOf(innerDisplay).setRotation(Surface.ROTATION_180)
        assertEquals(2, turn())
        shadowOf(innerDisplay).setRotation(Surface.ROTATION_270)
        assertEquals(3, turn())
        shadowOf(innerDisplay).setRotation(Surface.ROTATION_0)
        assertEquals(0, turn())
    }

    @Test
    @Config(manifest = Config.NONE, qualifiers = "w850dp-h800dp-mdpi")
    fun oneAppStaysBesideAndOneWindowChoosesAtOnce() {
        val activity = activity()
        var chosen: String? = null
        val picker = WindowChoiceDialog(activity) { Rect(0, 120, 850, 800) }
        picker.show(
            WindowPicker.Phase.READY,
            listOf(WindowPicker.Choice("only", "Solo", "Doc")),
            0, 1, null, "offer", null, { id, _ -> chosen = id }, {}, { _, _ -> }, {},
        )
        val dialog = ShadowAlertDialog.getLatestAlertDialog()
        settle(dialog)
        val root = dialog.window!!.decorView as ViewGroup
        assertTrue(root.descendants.filterIsInstance<TextView>().any { it.text == "Choose an app" })
        root.descendants.first { it.isClickable && it.contentDescription?.startsWith("Solo") == true }.performClick()
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals("only", chosen)
        assertTrue(dialog.isShowing)
        assertTrue(root.descendants.filterIsInstance<TextView>().any { it.text == "Choose an app" })
    }

    private fun activity(): Activity = Robolectric.buildActivity(Activity::class.java).setup().get().apply {
        setTheme(android.R.style.Theme_Material_NoActionBar)
    }

    private fun settle(dialog: android.app.AlertDialog) {
        repeat(4) {
            shadowOf(Looper.getMainLooper()).idle()
            val root = dialog.window!!.decorView
            root.measure(
                View.MeasureSpec.makeMeasureSpec(850, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(800, View.MeasureSpec.EXACTLY),
            )
            root.layout(0, 0, 850, 800)
        }
        shadowOf(Looper.getMainLooper()).idle()
    }

    private fun measure(outer: FrameLayout, host: FrameLayout, width: Int) {
        host.layoutParams = FrameLayout.LayoutParams(width, 700)
        repeat(3) {
            outer.measure(
                View.MeasureSpec.makeMeasureSpec(850, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(800, View.MeasureSpec.EXACTLY),
            )
            outer.layout(0, 0, 850, 800)
            shadowOf(Looper.getMainLooper()).idle()
        }
    }

    private fun text(root: View, label: String) =
        (root as ViewGroup).descendants.filterIsInstance<TextView>().first { it.text == label }

    private fun scrollOf(view: View): ScrollView {
        var parent = view.parent
        while (parent is View) {
            if (parent is ScrollView) return parent
            parent = parent.parent
        }
        error("no scroll")
    }

    private fun contentTop(scroll: ScrollView, view: View): Int {
        val rect = Rect(0, 0, view.width, view.height)
        scroll.offsetDescendantRectToMyCoords(view, rect)
        return rect.top
    }

    private fun onScreen(scroll: ScrollView, view: View): Boolean {
        val top = contentTop(scroll, view) - scroll.scrollY
        return top >= 0 && top < scroll.height
    }

    private fun setScannerFeature(scaffold: View, feature: FoldingFeature?) {
        scaffold.javaClass.getDeclaredField("feature").apply { isAccessible = true }.set(scaffold, feature)
    }

    private fun bookFeature(crease: Rect) = object : FoldingFeature {
        override val bounds = crease
        override val isSeparating = true
        override val occlusionType = FoldingFeature.OcclusionType.FULL
        override val orientation = FoldingFeature.Orientation.VERTICAL
        override val state = FoldingFeature.State.HALF_OPENED
    }

    private fun setActivityDisplay(activity: Activity, display: Display) {
        val displayContext = activity.baseContext.createDisplayContext(display)
        val baseField = ContextWrapper::class.java.getDeclaredField("mBase").apply { isAccessible = true }
        baseField.set(activity, displayContext)
        assertSame(display, activity.display)
    }
}
