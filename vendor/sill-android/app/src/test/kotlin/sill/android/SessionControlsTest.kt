package sill.android

import android.app.Activity
import android.app.AlertDialog
import android.content.Context
import android.os.Looper
import android.view.accessibility.AccessibilityManager
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.ImageButton
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.core.view.descendants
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
import org.robolectric.shadows.ShadowAlertDialog
import sill.protocol.ClipboardClient
import sill.protocol.ClipboardWire
import sill.protocol.DesignTokens
import sill.protocol.DeviceIdentity
import sill.protocol.PasteResult
import sill.protocol.ScopedFrameRate
import sill.protocol.Session
import sill.protocol.SessionListener
import sill.protocol.Source
import sill.protocol.Target
import sill.protocol.WindowInfo
import sill.protocol.WindowList
import java.util.concurrent.TimeUnit

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE, qualifiers = "w375dp-h720dp-mdpi")
class SessionControlsTest {
    private val activity = Robolectric.buildActivity(Activity::class.java).setup().get().apply {
        setTheme(android.R.style.Theme_Material_NoActionBar)
    }
    private val rate = ScopedFrameRate("00000000-0000-4000-8000-000000000001", true)
    private val list = WindowList("Fixture", listOf(WindowInfo(1, "Window", "App", "test.app", 100, 100)),
        Source.Window(1), "fixture", null, null, null, null, scopedWindow = true,
        scopedWindowSwitch = rate.scope, scopedFrameRate = rate, virtualDesktop = 1)
    private val stream = StreamView(activity, {}, {}, {}, {}, {}).apply {
        activity.setContentView(this)
        measure(View.MeasureSpec.makeMeasureSpec(375, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(720, View.MeasureSpec.EXACTLY))
        layout(0, 0, 375, 720)
        onWindowFeature(null)
        onHostList(list, 1)
        frameRateOffer = { rate }
    }

    private fun openMenu(): AlertDialog {
        stream.descendants.single { it.contentDescription == "Session controls" }.performClick()
        return ShadowAlertDialog.getLatestAlertDialog()
    }

    @Test fun virtualDisplaySizesScrollAndDisconnectRemainsLastOutsideScroller() {
        val icons = stream.descendants.filterIsInstance<ImageButton>().map { it.contentDescription?.toString() }
        assertTrue(icons.contains("Switcher"))
        assertTrue(icons.contains("Disconnect"))
        assertTrue(icons.any {
            it == "Keyboard" || it == "Compose terminal text" || it?.contains("keyboard", ignoreCase = true) == true
        })
        val menu = openMenu()
        val root = (menu.window!!.decorView as ViewGroup).descendants.filterIsInstance<PillMenu>().single()
        val body = root.descendants.filterIsInstance<ScrollView>().single()
        val scrollWeight = (body.layoutParams as LinearLayout.LayoutParams).weight
        assertEquals(0f, scrollWeight)
        val rows = body.descendants.filterIsInstance<TextView>().map { it.text.toString() }.toList()
        assertTrue(rows.containsAll(listOf("1920×1080", "Microphone", "Full frame rate", "Disconnect")))
        assertFalse(rows.contains("View"))
        assertFalse(rows.contains("App"))
        assertFalse(rows.contains("Session"))
        assertEquals("Disconnect", root.descendants.filterIsInstance<TextView>()
            .last { it.isShown && it.isClickable }.text.toString())
        val lead = GalaxyChrome.dp(activity, DesignTokens.Layout.GUTTER_DP)
        val pads = root.descendants.filterIsInstance<Button>().map { it.paddingStart }.toSet()
        assertEquals(setOf(lead), pads)
        val window = menu.window!!.attributes
        assertEquals(Gravity.TOP, window.gravity and Gravity.VERTICAL_GRAVITY_MASK)
        assertTrue(window.height == ViewGroup.LayoutParams.WRAP_CONTENT || window.height in 1 until 720)
        val offers = mutableListOf<Pair<ScopedFrameRate, Boolean>>()
        stream.onFullFrameRate = { grant, full -> offers.add(grant to full) }
        val toggle = body.descendants.filterIsInstance<Button>().single { it.text == "Full frame rate" }
        assertEquals(lead, toggle.paddingStart)
        assertTrue(toggle.compoundDrawablesRelative[2] != null)
        toggle.performClick()
        assertEquals(listOf(rate to false), offers)
        assertFalse(menu.isShowing)
    }

    @Test fun replacedWindowCannotDispatchOldFrameRateSwitch() {
        val menu = openMenu()
        val toggle = (menu.window!!.decorView as ViewGroup).descendants.filterIsInstance<Button>()
            .single { it.text == "Full frame rate" }
        var sends = 0
        stream.onFullFrameRate = { _, _ -> sends++ }
        stream.onHostList(list.copy(active = Source.None, scopedFrameRate = null), 2)
        assertFalse(menu.isShowing)
        toggle.performClick()
        assertEquals(0, sends)
    }

    @Test fun shortMenuMeasuresToItsRows() {
        val menu = PillMenu(activity)
        val view = menu.section("View")
        view.row("Change view", ViewerGlyph.VIEWS) {}
        view.row("Fit Window", ViewerGlyph.FIT) {}
        menu.measure(
            View.MeasureSpec.makeMeasureSpec(320, View.MeasureSpec.AT_MOST),
            View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED),
        )
        val row = GalaxyChrome.dp(activity, DesignTokens.MinTarget.ANDROID)
        assertTrue(menu.measuredHeight > row)
        assertTrue(menu.measuredHeight < row * 5)
    }

    @Test fun scopedPasteReceiptDoesNotScheduleCommandV() {
        val viewer = Robolectric.buildActivity(MainActivity::class.java).get()
        val type = MainActivity::class.java
        fun field(name: String) = type.getDeclaredField(name).apply { isAccessible = true }
        lateinit var session: Session
        val listener = type.getDeclaredMethod("listenerFor", Long::class.javaPrimitiveType, Function0::class.java)
            .apply { isAccessible = true }.invoke(viewer, 0L, { session }) as SessionListener
        session = Session(Target("127.0.0.1", 1, ByteArray(32)), DeviceIdentity.generate(),
            "Fixture viewer", "0.6.2", "0", listener)

        try {
            field("session").set(viewer, session)
            field("listedSession").set(viewer, session)
            field("windowList").set(viewer, list)
            Session::class.java.getDeclaredField("windowList").apply { isAccessible = true }.set(session, list)
            field("inForeground").set(viewer, true)
            field("activeViewerMode").set(viewer, ViewerMode.WINDOWS)
            val canSendViewerInput = type.getDeclaredMethod("canSendViewerInput").apply { isAccessible = true }
            assertEquals(true, canSendViewerInput.invoke(viewer))

            val clipboard = field("clipboard").get(viewer) as ClipboardClient
            val now = System.nanoTime() / 1e9
            clipboard.share = true
            clipboard.streaming = true
            clipboard.pasteRightAway = true
            clipboard.onList(ClipboardWire.GENERATION, now)
            val paste = clipboard.paste("fixture", now, ByteArray(ClipboardWire.RECEIPT_BYTES)) as PasteResult.Send

            listener.onPong(paste.receipt)
            shadowOf(Looper.getMainLooper()).idle()
            assertNull(field("pasteV").get(viewer))
        } finally {
            session.close()
        }
    }

    @Test fun clipboardChipStaysOffUntilTheSwitchAndLetsGoOnDismiss() {
        stream.onHostList(list.copy(clipboard = 1), 1)
        val card = stream.descendants.filterIsInstance<GalaxyClipboardOffCard>().single()
        stream.requestLayout()
        stream.measure(View.MeasureSpec.makeMeasureSpec(375, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(720, View.MeasureSpec.EXACTLY))
        stream.layout(0, 0, 375, 720)
        assertEquals(View.VISIBLE, card.visibility)
        assertTrue(card.width > 0 && card.height > 0)
        assertTrue(card.descendants.filterIsInstance<TextView>().any { it.text == "Share clipboard off" })
        assertTrue(stream.descendants.filterIsInstance<GalaxyClipboardChip>().none())

        val switch = card.descendants.filterIsInstance<GalaxyClipboardSwitch>().single()
        val info = switch.createAccessibilityNodeInfo()
        assertEquals("android.widget.Switch", info.className)
        assertTrue(info.isCheckable)
        assertFalse(info.isChecked)
        switch.performClick()

        assertTrue(Store(activity).shareClipboard)
        assertFalse(stream.descendants.any { it === card })
        val chip = stream.descendants.filterIsInstance<GalaxyClipboardChip>().single()
        assertEquals(View.VISIBLE, chip.visibility)
        assertTrue(chip.descendants.filterIsInstance<TextView>().any { it.text == "Paste on Fixture" })

        chip.descendants.filterIsInstance<ImageButton>()
            .single { it.contentDescription == "Dismiss" }.performClick()
        assertEquals(View.GONE, chip.visibility)
        stream.onHostList(list.copy(clipboard = 1), 1)
        assertEquals(View.GONE, chip.visibility)
    }

    @Test fun clipboardSettingsLabelUsesLightPaletteInLightAppearance() {
        val viewer = Robolectric.buildActivity(MainActivity::class.java).get().apply {
            setTheme(android.R.style.Theme_Material_NoActionBar)
            getSharedPreferences("viewerAppearance", Context.MODE_PRIVATE).edit()
                .putString("selection", DesignTokens.Appearance.LIGHT.name).apply()
        }
        assertTrue(viewer.viewerAppearance.usesLightScheme)

        val lightStream = StreamView(viewer, {}, {}, {}, {}, {})
        viewer.setContentView(lightStream)
        lightStream.onHostList(list.copy(clipboard = 1), 1)
        StreamView::class.java.getDeclaredMethod("showSettings").apply { isAccessible = true }.invoke(lightStream)

        repeat(30) { shadowOf(Looper.getMainLooper()).runOneTask() }
        val dialog = org.robolectric.shadows.ShadowDialog.getLatestDialog()
        val decor = dialog.window!!.decorView as ViewGroup
        decor.measure(View.MeasureSpec.makeMeasureSpec(375, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(720, View.MeasureSpec.EXACTLY))
        decor.layout(0, 0, 375, 720)
        val label = (dialog.window!!.decorView as ViewGroup).descendants.filterIsInstance<TextView>()
            .single { it.text == "Share clipboard with the Mac" }
        assertEquals(DesignTokens.Palette.light.textPrimary, label.currentTextColor)
    }

    @Test fun accessibleClipboardChipWaitsAndHidesWhenPasteIsUnavailable() {
        val accessibility = activity.getSystemService(AccessibilityManager::class.java)
        shadowOf(accessibility).setTouchExplorationEnabled(true)
        Store(activity).shareClipboard = true
        val clipboardList = list.copy(clipboard = 1)
        stream.onHostList(clipboardList, 1)
        val chip = stream.descendants.filterIsInstance<GalaxyClipboardChip>().single()
        shadowOf(Looper.getMainLooper()).idleFor(21, TimeUnit.SECONDS)
        assertEquals(View.VISIBLE, chip.visibility)

        stream.showSignIn(View(activity))
        assertEquals(View.GONE, chip.visibility)
        stream.clearSignIn()
        assertEquals(View.VISIBLE, chip.visibility)
        stream.onHostList(clipboardList.copy(locked = true), 1)
        assertEquals(View.GONE, chip.visibility)
    }
}
