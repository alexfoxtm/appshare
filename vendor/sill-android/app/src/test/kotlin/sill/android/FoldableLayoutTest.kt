package sill.android

import android.app.Activity
import android.app.AlertDialog
import android.content.ContextWrapper
import android.content.res.Configuration
import android.content.res.Resources
import android.graphics.Bitmap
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
import android.widget.ImageButton
import android.widget.RadioButton
import android.widget.RadioGroup
import android.widget.ScrollView
import android.widget.TextView
import android.window.OnBackInvokedCallback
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
import sill.protocol.PickerPreviews
import sill.protocol.WindowPicker
import java.io.ByteArrayOutputStream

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

    @Test
    @Config(manifest = Config.NONE, qualifiers = "w850dp-h800dp-mdpi")
    fun modalCancelAndFinalBackDeliverOwnerCallbackOnce() {
        val activity = activity()
        activity.applicationInfo.javaClass
            .getMethod("setEnableOnBackInvokedCallback", Boolean::class.javaPrimitiveType)
            .invoke(activity.applicationInfo, true)
        var cancels = 0
        val rows = listOf(
            WindowPicker.Choice("a", "Example", "Doc A"),
            WindowPicker.Choice("b", "Example", "Doc B"),
        )
        val picker = WindowChoiceDialog(activity) { Rect(0, 120, 850, 800) }
        fun showModal(galleryOnly: Boolean = false): AlertDialog {
            picker.show(
                WindowPicker.Phase.READY, rows, 0, 1, null, "offer", null,
                { _, _ -> }, {}, { _, _ -> }, { cancels++ },
                supportsSearch = true, galleryOnly = galleryOnly,
            )
            val dlg = ShadowAlertDialog.getLatestAlertDialog()
            repeat(5) { shadowOf(Looper.getMainLooper()).idle() }
            return dlg
        }

        // Cancel button with no selection.
        val first = showModal()
        first.getButton(AlertDialog.BUTTON_NEGATIVE).performClick()
        shadowOf(Looper.getMainLooper()).idle()
        assertFalse(first.isShowing)
        assertEquals("Cancel button must deliver owner callback once", 1, cancels)

        // Final legacy Back with no selection.
        val second = showModal()
        second.onBackPressed()
        shadowOf(Looper.getMainLooper()).idle()
        assertFalse(second.isShowing)
        assertEquals("final onBackPressed must deliver owner callback once", 2, cancels)

        // Cancel button with an app selected in beside mode still dismisses and notifies owner once.
        val third = showModal()
        val thirdRoot = third.window!!.decorView as ViewGroup
        thirdRoot.descendants.first { it.isClickable && it.contentDescription?.startsWith("Example") == true }.performClick()
        repeat(5) { shadowOf(Looper.getMainLooper()).idle() }
        third.getButton(AlertDialog.BUTTON_NEGATIVE).performClick()
        shadowOf(Looper.getMainLooper()).idle()
        assertFalse(third.isShowing)
        assertEquals("Cancel with beside selection must deliver owner callback once", 3, cancels)

        // Final predictive Back callback with no selection.
        val fourth = showModal()
        val dispatcher = backDispatcher(fourth)
        val top = dispatcher.javaClass.getMethod("getTopCallback").invoke(dispatcher) as OnBackInvokedCallback
        top.onBackInvoked()
        shadowOf(Looper.getMainLooper()).idle()
        assertFalse(fourth.isShowing)
        assertEquals("predictive Back dismissal must deliver owner callback once", 4, cancels)

        // Mirror gallery modal: Cancel and final Back each notify owner once.
        val galleryCancel = showModal(galleryOnly = true)
        galleryCancel.getButton(AlertDialog.BUTTON_NEGATIVE).performClick()
        shadowOf(Looper.getMainLooper()).idle()
        assertFalse(galleryCancel.isShowing)
        assertEquals("Mirror gallery Cancel must deliver owner callback once", 5, cancels)

        val galleryBack = showModal(galleryOnly = true)
        galleryBack.onBackPressed()
        shadowOf(Looper.getMainLooper()).idle()
        assertFalse(galleryBack.isShowing)
        assertEquals("Mirror gallery Back must deliver owner callback once", 6, cancels)

        // Phone without a hinge (null workspace): Cancel and Back each notify owner once.
        val phonePicker = WindowChoiceDialog(activity) { null }
        phonePicker.show(
            WindowPicker.Phase.READY, rows, 0, 1, null, "offer", null,
            { _, _ -> }, {}, { _, _ -> }, { cancels++ }, supportsSearch = true,
        )
        val phoneDialog = ShadowAlertDialog.getLatestAlertDialog()
        repeat(5) { shadowOf(Looper.getMainLooper()).idle() }
        phoneDialog.getButton(AlertDialog.BUTTON_NEGATIVE).performClick()
        shadowOf(Looper.getMainLooper()).idle()
        assertFalse(phoneDialog.isShowing)
        assertEquals("phone modal Cancel must deliver owner callback once", 7, cancels)

        phonePicker.show(
            WindowPicker.Phase.READY, rows, 0, 1, null, "offer", null,
            { _, _ -> }, {}, { _, _ -> }, { cancels++ }, supportsSearch = true,
        )
        val phoneBackDialog = ShadowAlertDialog.getLatestAlertDialog()
        repeat(5) { shadowOf(Looper.getMainLooper()).idle() }
        phoneBackDialog.onBackPressed()
        shadowOf(Looper.getMainLooper()).idle()
        assertFalse(phoneBackDialog.isShowing)
        assertEquals("phone modal Back must deliver owner callback once", 8, cancels)
    }

    @Test
    @Config(manifest = Config.NONE, qualifiers = "w850dp-h800dp-mdpi")
    fun predictiveBackDismissesKeyboardBeforePickerAndKeepsDraft() {
        val activity = activity()
        activity.applicationInfo.javaClass
            .getMethod("setEnableOnBackInvokedCallback", Boolean::class.javaPrimitiveType)
            .invoke(activity.applicationInfo, true)
        var cancels = 0
        val rows = listOf(
            WindowPicker.Choice("a", "Example", "Doc A"),
            WindowPicker.Choice("b", "Example", "Doc B"),
        )
        val picker = WindowChoiceDialog(activity) { Rect(0, 120, 850, 800) }
        picker.show(
            WindowPicker.Phase.READY, rows, 0, 1, null, "offer", null,
            { _, _ -> }, {}, { _, _ -> }, { cancels++ },
            supportsSearch = true,
        )
        val dialog = ShadowAlertDialog.getLatestAlertDialog()
        repeat(5) { shadowOf(Looper.getMainLooper()).idle() }
        val root = dialog.window!!.decorView as ViewGroup
        val field = root.descendants.filterIsInstance<EditText>().single()
        field.requestFocus()
        // Typing filters the rows already held. "Doc" matches Doc A and Doc B, so Example stays selectable.
        val draft = "Doc"
        field.setText(draft)

        val dispatcher = backDispatcher(dialog)
        var imeCalls = 0
        val ime = OnBackInvokedCallback { imeCalls++ }
        dispatcher.javaClass
            .getMethod("registerOnBackInvokedCallbackUnchecked", OnBackInvokedCallback::class.java, Int::class.javaPrimitiveType)
            .invoke(dispatcher, ime, 0)

        // With keyboard open and no app selected: IME wins Back, picker stays open with draft.
        val firstTop = dispatcher.javaClass.getMethod("getTopCallback").invoke(dispatcher) as OnBackInvokedCallback
        firstTop.onBackInvoked()
        shadowOf(Looper.getMainLooper()).idle()
        assertSame("IME callback must win over picker while keyboard is open", ime, firstTop)
        assertEquals(1, imeCalls)
        assertTrue(dialog.isShowing)
        assertEquals(0, cancels)
        assertEquals(draft, root.descendants.filterIsInstance<EditText>().single().text?.toString())

        // With keyboard open and an app selected in beside mode: IME still wins ahead of popping detail.
        root.descendants.first { it.isClickable && it.contentDescription?.startsWith("Example") == true }.performClick()
        repeat(5) { shadowOf(Looper.getMainLooper()).idle() }
        assertTrue(root.descendants.filterIsInstance<TextView>().any { it.text == "Doc A" })
        val secondTop = dispatcher.javaClass.getMethod("getTopCallback").invoke(dispatcher) as OnBackInvokedCallback
        secondTop.onBackInvoked()
        shadowOf(Looper.getMainLooper()).idle()
        assertSame("IME callback must still win with a beside app selected", ime, secondTop)
        assertEquals(2, imeCalls)
        assertTrue(dialog.isShowing)
        assertTrue(root.descendants.filterIsInstance<TextView>().any { it.text == "Doc A" })
        assertEquals(draft, root.descendants.filterIsInstance<EditText>().single().text?.toString())
        assertEquals(0, cancels)

        // Once the keyboard closes (IME unregisters), picker Back pops detail first, then closes and notifies owner.
        dispatcher.javaClass
            .getMethod("unregisterOnBackInvokedCallback", OnBackInvokedCallback::class.java)
            .invoke(dispatcher, ime)
        val thirdTop = dispatcher.javaClass.getMethod("getTopCallback").invoke(dispatcher) as OnBackInvokedCallback
        thirdTop.onBackInvoked()
        repeat(5) { shadowOf(Looper.getMainLooper()).idle() }
        assertTrue("first Back after keyboard closes must clear beside selection", dialog.isShowing)
        assertTrue(root.descendants.filterIsInstance<TextView>().any { it.text == "Choose an app" })
        assertFalse(root.descendants.filterIsInstance<TextView>().any { it.text == "Doc A" })
        assertEquals(draft, root.descendants.filterIsInstance<EditText>().single().text?.toString())
        assertEquals(0, cancels)

        val fourthTop = dispatcher.javaClass.getMethod("getTopCallback").invoke(dispatcher) as OnBackInvokedCallback
        fourthTop.onBackInvoked()
        shadowOf(Looper.getMainLooper()).idle()
        assertFalse("final Back must close the dialog", dialog.isShowing)
        assertEquals("final Back must deliver owner callback once", 1, cancels)
    }

    @Test
    @Config(manifest = Config.NONE, qualifiers = "w900dp-h950dp-mdpi")
    fun shortTabletopModalShowsFirstWindowAndInlineResizeFitsViewport() {
        val activity = activity()
        val modal = WindowChoiceDialog(activity) { Rect(0, 120, 850, 800) }
        val nineWindows = (0..8).map { WindowPicker.Choice("id$it", "Example", "Doc $it") }
        modal.show(WindowPicker.Phase.READY, nineWindows, 0, 1, null, "offer", null, { _, _ -> }, {}, { _, _ -> }, {})
        val dlg = ShadowAlertDialog.getLatestAlertDialog()
        val root = dlg.window!!.decorView as ViewGroup
        repeat(5) { shadowOf(Looper.getMainLooper()).idle() }
        assertTrue(root.descendants.filterIsInstance<TextView>().any { it.text == "Choose an app" })

        val row = root.descendants.first { it.isClickable && it.contentDescription?.startsWith("Example") == true }
        row.performClick()
        repeat(5) { shadowOf(Looper.getMainLooper()).idle() }
        val doc = root.descendants.filterIsInstance<TextView>().first { it.text == "Doc 0" }
        val detail = root.descendants.filterIsInstance<ScrollView>().first { it.tag == "windows" }
        assertTrue(
            "first window must be visible on screen (detail height=${detail.height}, decor=${root.width}x${root.height})",
            doc.getGlobalVisibleRect(Rect()) && onScreen(detail, doc),
        )

        // Inline same-arrangement resize: shrinking from 750x850 to 750x500 must keep beside columns inside the viewport.
        val outer = FrameLayout(activity)
        val host = FrameLayout(activity)
        activity.setContentView(outer)
        outer.addView(host)
        val inline = WindowChoiceDialog(activity) { null }
        val fortyApps = (0 until 40).flatMap { i ->
            (0..1).map { j -> WindowPicker.Choice("id-$i-$j", "App %02d".format(i), "Doc $i.$j") }
        }
        inline.showInline(
            host, WindowPicker.Phase.READY, fortyApps, 0, 1, null, "offer", null,
            { _, _ -> }, {}, { _, _ -> }, supportsSearch = true, supportsAllApps = true,
        )
        fun layoutInline(w: Int, h: Int) {
            host.layoutParams = FrameLayout.LayoutParams(w, h)
            repeat(5) {
                outer.measure(
                    View.MeasureSpec.makeMeasureSpec(900, View.MeasureSpec.EXACTLY),
                    View.MeasureSpec.makeMeasureSpec(950, View.MeasureSpec.EXACTLY),
                )
                outer.layout(0, 0, 900, 950)
                shadowOf(Looper.getMainLooper()).idle()
            }
        }
        layoutInline(750, 850)
        val outerScroll = host.descendants.filterIsInstance<ScrollView>().first()
        val appScrollTall = host.descendants.filterIsInstance<ScrollView>().first { it.tag == "apps" }
        val initialHeight = appScrollTall.height
        assertTrue("tall beside column must fit inside outer viewport", initialHeight in 1..outerScroll.height)

        layoutInline(750, 500)
        val appScrollShort = host.descendants.filterIsInstance<ScrollView>().first { it.tag == "apps" }
        assertTrue(
            "shrunk beside column (${appScrollShort.height}) must fit inside shorter viewport (${outerScroll.height})",
            appScrollShort.height in 1..outerScroll.height && appScrollShort.height < initialHeight,
        )

        // With preview action above the split, the beside columns shrink further to fit inside the 500 px viewport.
        inline.showInline(
            host, WindowPicker.Phase.READY, fortyApps, 0, 1, null, "offer", null,
            { _, _ -> }, {}, { _, _ -> }, supportsSearch = true, supportsAllApps = true, previewAvailable = true,
        )
        layoutInline(750, 500)
        val appScrollWithPreviewHeader = host.descendants.filterIsInstance<ScrollView>().first { it.tag == "apps" }
        assertTrue(
            "preview header above split must be subtracted from column height (${appScrollWithPreviewHeader.height} vs ${appScrollShort.height})",
            appScrollWithPreviewHeader.height in 1 until appScrollShort.height,
        )
    }

    @Test
    @Config(manifest = Config.NONE, qualifiers = "w900dp-h950dp-mdpi")
    fun foldingAndRefreshingAtTopKeepSearchAndTabsVisible() {
        val activity = activity()
        val outer = FrameLayout(activity)
        val host = FrameLayout(activity)
        activity.setContentView(outer)
        outer.addView(host)
        val picker = WindowChoiceDialog(activity) { null }
        val fortyApps = (0 until 40).flatMap { i ->
            (0..1).map { j -> WindowPicker.Choice("id-$i-$j", "App %02d".format(i), "Doc $i.$j") }
        }
        fun show(note: String? = null) {
            picker.showInline(
                host, WindowPicker.Phase.READY, fortyApps, 0, 1, null, "offer", note,
                { _, _ -> }, {}, { _, _ -> }, supportsSearch = true, supportsAllApps = true,
            )
        }
        fun layoutInline(w: Int, h: Int) {
            host.layoutParams = FrameLayout.LayoutParams(w, h)
            repeat(5) {
                outer.measure(
                    View.MeasureSpec.makeMeasureSpec(900, View.MeasureSpec.EXACTLY),
                    View.MeasureSpec.makeMeasureSpec(950, View.MeasureSpec.EXACTLY),
                )
                outer.layout(0, 0, 900, 950)
                shadowOf(Looper.getMainLooper()).idle()
            }
        }

        // At the very top in wide beside mode -> fold to narrow 390 dp: stay at top with tabs & Search visible.
        show()
        layoutInline(750, 700)
        val searchBefore = host.descendants.filterIsInstance<EditText>().single()
        val tabsBefore = host.descendants.filterIsInstance<RadioGroup>().single()
        assertTrue(searchBefore.getGlobalVisibleRect(Rect()))
        assertTrue(tabsBefore.getGlobalVisibleRect(Rect()))

        layoutInline(390, 700)
        val scroll = host.descendants.filterIsInstance<ScrollView>().first()
        val searchAfterFold = host.descendants.filterIsInstance<EditText>().single()
        val tabsAfterFold = host.descendants.filterIsInstance<RadioGroup>().single()
        assertEquals("folding from the top must keep scroll at 0", 0, scroll.scrollY)
        assertTrue("Search must remain visible after folding at the top", searchAfterFold.getGlobalVisibleRect(Rect()))
        assertTrue("catalog tabs must remain visible after folding at the top", tabsAfterFold.getGlobalVisibleRect(Rect()))

        // Refreshing a ready catalog at top on an ordinary narrow phone must keep scroll at 0 and Search visible.
        show("refresh-1")
        layoutInline(390, 600)
        assertEquals("refreshing at top on a phone must keep scroll at 0", 0, scroll.scrollY)
        assertTrue(host.descendants.filterIsInstance<EditText>().single().getGlobalVisibleRect(Rect()))

        // Partial scroll above the first app row preserves the exact viewport offset on refresh.
        scroll.scrollTo(0, 40)
        assertEquals(40, scroll.scrollY)
        show("refresh-2")
        layoutInline(390, 600)
        assertEquals("refreshing with partial scroll must preserve anchor offset", 40, scroll.scrollY)
    }

    @Test
    @Config(manifest = Config.NONE, qualifiers = "w900dp-h950dp-mdpi")
    fun chooseAppInlineFoldKeepsFocusedAppAndWindowWithoutFocusingRunningTab() {
        val activity = activity()
        val outer = FrameLayout(activity)
        val host = FrameLayout(activity)
        activity.setContentView(outer)
        outer.addView(host)
        val picker = WindowChoiceDialog(activity) { null }
        val rows = (0..19).flatMap { i ->
            (0..1).map { j ->
                WindowPicker.Choice("id-$i-$j", "App %02d".format(i), "Doc $i.$j")
            }
        }
        picker.showInline(
            host, WindowPicker.Phase.READY, rows, 0, 1, null, "offer", null,
            { _, _ -> }, {}, { _, _ -> }, supportsSearch = true, supportsAllApps = true,
        )
        fun layout(w: Int) {
            host.layoutParams = FrameLayout.LayoutParams(w, 700)
            repeat(5) {
                outer.measure(
                    View.MeasureSpec.makeMeasureSpec(900, View.MeasureSpec.EXACTLY),
                    View.MeasureSpec.makeMeasureSpec(950, View.MeasureSpec.EXACTLY),
                )
                outer.layout(0, 0, 900, 950)
                shadowOf(Looper.getMainLooper()).idle()
            }
        }
        fun appRow(name: String) =
            host.descendants.first { it.isClickable && it.contentDescription?.startsWith("$name,") == true }
        fun windowRow(title: String) =
            host.descendants.first { it.isClickable && it.contentDescription == title }
        fun tab(label: String) =
            host.descendants.filterIsInstance<RadioButton>().first { it.contentDescription == label }

        // 1. Focus App 03 in wide beside mode, then fold to narrow stacked mode: App 03 keeps focus (not Running).
        layout(750)
        val app03Wide = appRow("App 03")
        assertTrue(app03Wide.requestFocusFromTouch())
        assertEquals("App 03, 2 windows", host.findFocus()?.contentDescription)

        layout(390)
        val app03Narrow = appRow("App 03")
        assertTrue("folding must keep focus on App 03, got ${host.findFocus()?.contentDescription}", app03Narrow.hasFocus())
        assertEquals("App 03, 2 windows", host.findFocus()?.contentDescription)
        assertFalse("Running tab must not steal focus on fold", tab("Running").hasFocus())
        assertFalse("row must stay non-focusable in touch mode so single tap opens", app03Narrow.isFocusableInTouchMode)
        val outerScroll = host.descendants.filterIsInstance<ScrollView>().first()
        assertEquals("folding from the top must keep scroll at 0", 0, outerScroll.scrollY)
        assertTrue(host.descendants.filterIsInstance<EditText>().single().getGlobalVisibleRect(Rect()))

        // 2. Unfold back to 750 dp: App 03 keeps focus in beside mode.
        layout(750)
        assertTrue("unfolding must keep focus on App 03, got ${host.findFocus()?.contentDescription}", appRow("App 03").hasFocus())
        assertFalse(tab("Running").hasFocus())

        // 3. Scroll down to App 15, focus it, fold and unfold: both focus and visibility survive.
        val app15Wide = appRow("App 15")
        val appScrollWide = scrollOf(app15Wide)
        appScrollWide.scrollTo(0, contentTop(appScrollWide, app15Wide))
        assertTrue(app15Wide.requestFocusFromTouch())
        layout(390)
        val app15Narrow = appRow("App 15")
        assertTrue("folding scrolled list must keep focus on App 15, got ${host.findFocus()?.contentDescription}", app15Narrow.hasFocus())
        assertTrue("App 15 must stay visible after fold", onScreen(scrollOf(app15Narrow), app15Narrow))
        layout(750)
        val app15Back = appRow("App 15")
        assertTrue("unfolding scrolled list must keep focus on App 15, got ${host.findFocus()?.contentDescription}", app15Back.hasFocus())
        assertTrue("App 15 must stay visible after unfold", onScreen(scrollOf(app15Back), app15Back))

        // 4. Selecting (drilling into) App 03 in beside mode keeps focus on App 03, and folding moves into App 03's windows rather than Running.
        val app03BeforeSelect = appRow("App 03")
        scrollOf(app03BeforeSelect).scrollTo(0, 0)
        assertTrue(app03BeforeSelect.requestFocusFromTouch())
        app03BeforeSelect.performClick()
        layout(750)
        assertTrue("selecting App 03 in beside mode must keep focus on App 03, got ${host.findFocus()?.contentDescription}", appRow("App 03").hasFocus())
        assertFalse(tab("Running").hasFocus())

        layout(390)
        assertEquals("folding with App 03 selected must focus its first window, not Running", "Doc 3.0", host.findFocus()?.contentDescription)
        assertFalse(tab("Running").hasFocus())

        val doc31Narrow = windowRow("Doc 3.1")
        assertTrue(doc31Narrow.requestFocusFromTouch())
        layout(750)
        assertTrue("unfolding must keep focus on Doc 3.1, got ${host.findFocus()?.contentDescription}", windowRow("Doc 3.1").hasFocus())
        layout(390)
        assertTrue("folding must keep focus on Doc 3.1, got ${host.findFocus()?.contentDescription}", windowRow("Doc 3.1").hasFocus())

        // 5. Explicitly focusing All Apps tab survives fold without jumping back to Running.
        assertTrue(tab("All Apps").requestFocusFromTouch())
        layout(750)
        assertTrue("All Apps tab focus must survive unfold, got ${host.findFocus()?.contentDescription}", tab("All Apps").hasFocus())
        layout(390)
        assertTrue("All Apps tab focus must survive fold, got ${host.findFocus()?.contentDescription}", tab("All Apps").hasFocus())
    }

    @Test
    @Config(manifest = Config.NONE, qualifiers = "w900dp-h950dp-mdpi")
    fun chooseAppModalAndFavoritesFoldKeepFocusedTarget() {
        val activity = activity()
        var pane = Rect(0, 120, 850, 800)
        val picker = WindowChoiceDialog(activity) { pane }
        val rows = (0..19).flatMap { i ->
            (0..1).map { j ->
                WindowPicker.Choice(
                    "id-$i-$j", "App %02d".format(i), "Doc $i.$j",
                    bundleID = "dev.example.app%02d".format(i),
                )
            }
        }
        picker.setFavorites(setOf("dev.example.app03"), enabled = true) { _, _ -> }
        picker.show(
            WindowPicker.Phase.READY, rows, 0, 1, null, "offer", null,
            { _, _ -> }, {}, { _, _ -> }, {},
            supportsSearch = true, supportsAllApps = true,
        )
        fun settlePane(width: Int) {
            pane = Rect(0, 120, width, 800)
            activity.window.decorView.viewTreeObserver.dispatchOnGlobalLayout()
            repeat(5) { shadowOf(Looper.getMainLooper()).idle() }
        }
        repeat(5) { shadowOf(Looper.getMainLooper()).idle() }
        val dlg = ShadowAlertDialog.getLatestAlertDialog()
        val root = dlg.window!!.decorView as ViewGroup
        fun appAction(name: String) =
            root.descendants.first { it.isClickable && it.contentDescription?.startsWith("$name,") == true }
        fun favStar(name: String) =
            root.descendants.filterIsInstance<ImageButton>().first { it.contentDescription?.contains(name) == true }
        fun tab(label: String) =
            root.descendants.filterIsInstance<RadioButton>().first { it.contentDescription == label }

        // 1. Modal Choose App with favorites enabled: focusing the wrapped App 03 action row survives fold and unfold.
        val app03 = appAction("App 03")
        assertTrue(app03.requestFocusFromTouch())
        assertEquals("App 03, 2 windows", root.findFocus()?.contentDescription)
        settlePane(420)
        assertTrue("modal fold must keep focus on App 03 row, got ${root.findFocus()?.contentDescription}", appAction("App 03").hasFocus())
        assertFalse(tab("Running").hasFocus())

        // 2. Focusing the favorite star button on App 03 survives unfold.
        val star = favStar("App 03")
        assertTrue(star.requestFocusFromTouch())
        settlePane(850)
        assertTrue("modal unfold must keep focus on App 03 favorite button, got ${root.findFocus()?.contentDescription}", favStar("App 03").hasFocus())
        assertFalse(tab("Running").hasFocus())

        // 3. Focusing Search keeps both focus and draft text across modal fold.
        val search = root.descendants.filterIsInstance<EditText>().single()
        assertTrue(search.requestFocus())
        search.setText("finder")
        settlePane(420)
        val searchAfter = root.descendants.filterIsInstance<EditText>().single()
        assertTrue("Search field must stay focused across modal fold", searchAfter.hasFocus())
        assertEquals("finder", searchAfter.text?.toString())
    }

    @Test
    @Config(manifest = Config.NONE, qualifiers = "w900dp-h950dp-mdpi")
    fun mirrorGalleryFoldKeepsThumbnailScrollAndAvoidsFirstThumbnailFocus() {
        val activity = activity()
        var pane = Rect(0, 120, 850, 800)
        val picker = WindowChoiceDialog(activity) { pane }
        val rows = (0..19).flatMap { i ->
            (0..1).map { j ->
                WindowPicker.Choice("id-$i-$j", "App %02d".format(i), "Doc $i.$j", mirrorFocusable = true)
            }
        }
        val jpeg = ByteArrayOutputStream().also {
            Bitmap.createBitmap(16, 16, Bitmap.Config.ARGB_8888).compress(Bitmap.CompressFormat.JPEG, 85, it)
        }.toByteArray()
        val cards = rows.associate { it.id to PickerPreviews.Card(jpeg) }
        fun idle() { repeat(5) { shadowOf(Looper.getMainLooper()).idle() } }
        fun foldTo(width: Int) {
            pane = Rect(0, 120, width, 800)
            activity.window.decorView.viewTreeObserver.dispatchOnGlobalLayout()
            idle()
        }

        // 1. Read-only gallery (no onMirrorFocus): matches reviewer probe 850 -> 420 -> 850.
        picker.show(
            WindowPicker.Phase.READY, rows, 0, 1, null, "offer-1", null,
            { _, _ -> }, {}, { _, _ -> }, {},
            previewCards = cards, galleryOnly = true,
        )
        idle()
        val dlg = ShadowAlertDialog.getLatestAlertDialog()
        val root = dlg.window!!.decorView as ViewGroup
        fun rail() = root.descendants.filterIsInstance<PickerPreviewRail>().single()
        rail().scrollTo(1700, 0)
        assertEquals(1700, rail().scrollX)
        val initialRail = rail()
        val wideWidth = root.width
        assertTrue("gallery should start wide ($wideWidth)", wideWidth > 700)

        foldTo(420)
        assertTrue("gallery should narrow on fold (${root.width})", root.width < 500)
        assertSame("gallery fold must reuse the preview rail", initialRail, rail())
        assertEquals("gallery fold must preserve thumbnail scrollX", 1700, rail().scrollX)

        foldTo(850)
        assertSame("gallery unfold must reuse the preview rail", initialRail, rail())
        assertEquals("gallery unfold must preserve thumbnail scrollX", 1700, rail().scrollX)
        picker.dismiss()
        idle()

        // 2. Production Mirror gallery with focusable thumbnails (onMirrorFocus != null, mirrorFocusable = true).
        pane = Rect(0, 120, 850, 800)
        picker.onMirrorFocus = { _, _ -> }
        picker.show(
            WindowPicker.Phase.READY, rows, 0, 1, null, "offer-focus", null,
            { _, _ -> }, {}, { _, _ -> }, {},
            previewCards = cards, galleryOnly = true,
        )
        idle()
        val focusDlg = ShadowAlertDialog.getLatestAlertDialog()
        val focusRoot = focusDlg.window!!.decorView as ViewGroup
        fun focusRail() = focusRoot.descendants.filterIsInstance<PickerPreviewRail>().single()
        fun card(id: String) = focusRail().findViewWithTag<View>(id)!!
        fun appRow(name: String) =
            focusRoot.descendants.first { it.isClickable && it.contentDescription?.startsWith("$name,") == true }

        // 2a. First thumbnail focused, then scrolled off-screen to x=1700: fold must keep x=1700 and NOT re-focus first thumbnail.
        assertTrue(card("id-0-0").requestFocusFromTouch())
        focusRail().scrollTo(1700, 0)
        assertEquals(1700, focusRail().scrollX)
        val prodRail = focusRail()
        foldTo(420)
        assertSame(prodRail, focusRail())
        assertEquals("folding with off-screen first thumbnail must keep scrollX=1700", 1700, focusRail().scrollX)
        assertFalse("first thumbnail must not be re-focused when scrolled past it", card("id-0-0").hasFocus())

        // 2b. Later visible thumbnail (id-5-1) focused at x=1700: fold and unfold keep both scrollX and that thumbnail's focus.
        foldTo(850)
        focusRail().scrollTo(1700, 0)
        assertTrue(card("id-5-1").requestFocusFromTouch())
        foldTo(420)
        assertTrue("later visible thumbnail must keep focus on fold, got ${focusRoot.findFocus()?.contentDescription}", card("id-5-1").hasFocus())
        assertFalse(card("id-0-0").hasFocus())
        assertEquals(1700, focusRail().scrollX)
        foldTo(850)
        assertTrue("later visible thumbnail must keep focus on unfold, got ${focusRoot.findFocus()?.contentDescription}", card("id-5-1").hasFocus())
        assertEquals(1700, focusRail().scrollX)

        // 2c. App row below the gallery focused while scrolled to x=1700: fold keeps App 03 focus and x=1700.
        assertTrue(appRow("App 03").requestFocusFromTouch())
        foldTo(420)
        assertTrue("App 03 below gallery must keep focus on fold, got ${focusRoot.findFocus()?.contentDescription}", appRow("App 03").hasFocus())
        assertFalse(card("id-0-0").hasFocus())
        assertEquals(1700, focusRail().scrollX)

        // 2d. Stacked drill-in hides preview area, then Back returns to x=1700 for the same offer.
        appRow("App 03").performClick()
        idle()
        focusRoot.descendants.first { it.isClickable && it.contentDescription == "Back, All apps" }.performClick()
        idle()
        assertSame(prodRail, focusRail())
        assertEquals("returning from stacked drill-in for same offer must keep gallery scrollX", 1700, focusRail().scrollX)

        // 2e. A new offer resets the gallery rail back to x=0.
        picker.show(
            WindowPicker.Phase.READY, rows, 0, 1, null, "offer-next", null,
            { _, _ -> }, {}, { _, _ -> }, {},
            previewCards = cards, galleryOnly = true,
        )
        idle()
        assertEquals("a new offer must reset gallery scrollX to 0", 0, focusRail().scrollX)
    }

    private fun backDispatcher(dialog: AlertDialog): Any {
        val decor = dialog.window!!.decorView
        val root = View::class.java.getMethod("getViewRootImpl").invoke(decor)
        return checkNotNull(root.javaClass.getMethod("getOnBackInvokedDispatcher").invoke(root))
    }

    private fun activity(): Activity = Robolectric.buildActivity(PickerTestActivity::class.java).setup().get().apply {
        setTheme(android.R.style.Theme_Material_NoActionBar)
    }

    private class PickerTestActivity : Activity() {
        private var wrappedResources: Resources? = null

        @Suppress("DEPRECATION")
        override fun getResources(): Resources {
            val base = super.getResources()
            return wrappedResources ?: object : Resources(base.assets, base.displayMetrics, base.configuration) {
                override fun getText(id: Int): CharSequence =
                    if (id == R.string.viewer_window_gallery) "Window Previews" else base.getText(id)

                override fun getString(id: Int): String =
                    if (id == R.string.viewer_window_gallery) "Window Previews" else base.getString(id)
            }.also { wrappedResources = it }
        }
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
