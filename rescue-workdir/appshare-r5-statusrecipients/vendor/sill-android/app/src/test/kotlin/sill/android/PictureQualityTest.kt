package sill.android

import android.app.Activity
import android.os.Looper
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import androidx.compose.runtime.BroadcastFrameClock
import androidx.compose.runtime.Recomposer
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.InternalComposeUiApi
import androidx.compose.ui.node.RootForTest
import androidx.compose.ui.platform.WindowRecomposerFactory
import androidx.compose.ui.platform.WindowRecomposerPolicy
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getAllSemanticsNodes
import androidx.compose.ui.semantics.getOrNull
import androidx.core.view.descendants
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowAlertDialog
import org.robolectric.shadows.ShadowDialog
import org.robolectric.shadows.ShadowWindowManagerImpl
import sill.protocol.Json
import sill.protocol.Kind
import sill.protocol.Source
import sill.protocol.WindowInfo
import sill.protocol.WindowList

@OptIn(InternalComposeUiApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE, qualifiers = "w375dp-h720dp-mdpi")
class PictureQualityTest {
    private val frames = BroadcastFrameClock()
    private val composeContext = Dispatchers.Unconfined + frames
    private val recomposer = Recomposer(composeContext)
    private val recomposition = CoroutineScope(composeContext).launch(start = CoroutineStart.UNDISPATCHED) {
        recomposer.runRecomposeAndApplyChanges()
    }

    @Before fun installRecomposer() {
        WindowRecomposerPolicy.setFactory { recomposer }
    }

    @After fun closeRecomposer() {
        WindowRecomposerPolicy.setFactory(WindowRecomposerFactory.LifecycleAware)
        recomposer.cancel()
        recomposition.cancel()
    }

    private val activity = Robolectric.buildActivity(Activity::class.java).setup().get().apply {
        setTheme(android.R.style.Theme_Material_NoActionBar)
    }
    private val list = WindowList(
        "Fixture", listOf(WindowInfo(1, "Window", "App", "test.app", 100, 100)),
        Source.Window(1), "fixture", null, null, null, null, scopedWindow = true,
    )
    private val chosen = mutableListOf<Int>()
    private val stream = StreamView(activity, {}, {}, {}, {}, {}).apply {
        activity.setContentView(this)
        measure(View.MeasureSpec.makeMeasureSpec(375, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(720, View.MeasureSpec.EXACTLY))
        layout(0, 0, 375, 720)
        onWindowFeature(null)
        onHostList(list, 1)
        onPictureQuality = { chosen.add(it) }
    }

    @Test fun scopedSettingsShowsHostBitrateWithoutChoices() {
        stream.pictureBitrate = 15_000_000
        val dialog = openSettings()
        assertEquals(ViewGroup.LayoutParams.MATCH_PARENT, dialog.window!!.attributes.width)
        assertEquals(ViewGroup.LayoutParams.MATCH_PARENT, dialog.window!!.attributes.height)
        val nodes = settingsNodes(dialog)
        val titles = listOf("Picture", "Appearance", "Input", "Network", "About")
        assertEquals(titles, nodes.flatMap { it.settingsText() }.filter { it in titles })
        assertTrue(nodes.any { "Balanced — 15 Mbps" in it.settingsText() })
        assertTrue(nodes.any { "Picture quality is read-only for a shared window." in it.settingsText() })
        assertFalse(nodes.any { it.config.getOrNull(SemanticsActions.OnClick) != null && "Picture quality" in it.subtreeText() })
        assertEquals(emptyList<Int>(), chosen)
    }

    @Test fun editableSettingsOffersCurrentAndOtherPresets() {
        stream.onHostList(list.copy(scopedWindow = false), 1)
        stream.pictureBitrate = 12_000_000
        val dialog = openSettings()
        val nodes = settingsNodes(dialog, width = 720)
        assertTrue(nodes.any { "Custom — 12 Mbps" in it.settingsText() })
        val picture = nodes.single { "Picture" in it.settingsText() }.boundsInRoot
        val appearance = nodes.single { "Appearance" in it.settingsText() }.boundsInRoot
        assertEquals(picture.top, appearance.top)
        assertTrue(picture.right < appearance.left)
        nodes.clickableWithText("Picture quality").invoke()
        val menu = advanceToMenu(activity, dialog, "Balanced — 15 Mbps", width = 720, frames = frames)
        assertTrue(menu.clickableWithText("Balanced — 15 Mbps").invoke())
        assertEquals(listOf(15_000_000), chosen)
    }

    @Test fun changeUsesTheExistingKindSeventeenFields() {
        assertEquals(17, Kind.CHANGE_SETTINGS)
        assertNull(PictureQuality.hostBitrate(mapOf("microphone" to mapOf("state" to "idle"))))
        assertEquals(15_000_000, PictureQuality.hostBitrate(mapOf("settings" to mapOf("bitrate" to 15_000_000L))))
        assertNull(PictureQuality.change(0, 15_000_000))
        assertNull(PictureQuality.change(1, 12_000_000))
        val body = PictureQuality.change(1, 8_000_000)
        assertEquals(mapOf("token" to 1, "bitrate" to 8_000_000), body)
        assertEquals("""{"token":1,"bitrate":8000000}""", Json.write(body))
    }

    private fun openSettings(): GalaxySettingsDialog {
        waitFor("Session controls", frames) {
            stream.descendants.any { it.contentDescription == "Session controls" }
        }
        stream.descendants.single { it.contentDescription == "Session controls" }.performClick()
        waitFor("Settings button", frames) {
            val menu = ShadowAlertDialog.getLatestAlertDialog()
            menu != null && (menu.window?.decorView as? ViewGroup)?.descendants
                ?.filterIsInstance<Button>()?.any { it.text == "Settings" } == true
        }
        val menu = ShadowAlertDialog.getLatestAlertDialog()
        (menu.window!!.decorView as ViewGroup).descendants.filterIsInstance<Button>()
            .single { it.text == "Settings" }.performClick()
        waitFor("Galaxy settings dialog", frames) {
            val shown = ShadowDialog.getLatestDialog()
            shown is GalaxySettingsDialog && shown.window?.decorView?.isAttachedToWindow == true
        }
        return ShadowDialog.getLatestDialog() as GalaxySettingsDialog
    }
}

private fun settingsNodes(dialog: GalaxySettingsDialog, width: Int = 375): List<SemanticsNode> {
    val decor = dialog.window!!.decorView as ViewGroup
    decor.measure(View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
        View.MeasureSpec.makeMeasureSpec(720, View.MeasureSpec.EXACTLY))
    decor.layout(0, 0, width, 720)
    val root = decor.descendants.filterIsInstance<RootForTest>().single().semanticsOwner.rootSemanticsNode
    fun children(node: SemanticsNode): List<SemanticsNode> = listOf(node) + node.children.flatMap(::children)
    return children(root)
}

private fun popupNodes(activity: Activity, dialog: GalaxySettingsDialog, width: Int = 375): List<SemanticsNode> {
    val manager = shadowOf(activity.windowManager) as ShadowWindowManagerImpl
    val excluded = setOf(activity.window.decorView, dialog.window!!.decorView)
    return manager.views.filterIsInstance<ViewGroup>().filter { it !in excluded }.flatMap { view ->
        view.measure(View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(720, View.MeasureSpec.EXACTLY))
        view.layout(0, 0, width, 720)
        view.descendants.filterIsInstance<RootForTest>().flatMap { root ->
            root.semanticsOwner.getAllSemanticsNodes(mergingEnabled = false)
        }
    }
}

/** Delivers snapshot writes, drains the looper and sends one Compose frame. */
private fun settleCompose(frames: BroadcastFrameClock) {
    Snapshot.sendApplyNotifications()
    val looper = shadowOf(Looper.getMainLooper())
    repeat(TASKS_PER_STEP) { looper.runOneTask() }
    frames.sendFrame(SystemClock.uptimeMillis() * 1_000_000)
    repeat(TASKS_PER_STEP) { looper.runOneTask() }
}

/** Settles Compose in bounded steps until [condition] holds, so setup cannot drain forever. */
private fun waitFor(description: String, frames: BroadcastFrameClock, condition: () -> Boolean) {
    repeat(MENU_STEPS) {
        if (condition()) return
        settleCompose(frames)
    }
    if (condition()) return
    throw AssertionError(
        "Timed out waiting for $description after ${MENU_STEPS * TASKS_PER_STEP} bounded looper tasks.",
    )
}

/**
 * Settles Compose one bounded step at a time until the [text] item is an actionable node in the
 * registered popup semantics root.
 *
 * The popup is a separate window, so it is read from the window manager rather than the dialog's
 * decor. A step delivers pending snapshot writes, drains the looper, sends one frame on the
 * test-owned clock and drains again: in a shared test JVM Compose's process-wide dispatcher can be
 * bound to another test, and only this test's own frame clock settles this composition.
 */
private fun advanceToMenu(
    activity: Activity,
    dialog: GalaxySettingsDialog,
    text: String,
    width: Int,
    frames: BroadcastFrameClock,
): List<SemanticsNode> {
    repeat(MENU_STEPS) {
        settleCompose(frames)
        val nodes = popupNodes(activity, dialog, width)
        if (nodes.any { it.config.getOrNull(SemanticsActions.OnClick) != null && text in it.subtreeText() }) {
            return nodes
        }
    }
    throw AssertionError(
        "Menu item \"$text\" was not available after ${MENU_STEPS * TASKS_PER_STEP} bounded looper tasks.",
    )
}

private const val MENU_STEPS = 200
private const val TASKS_PER_STEP = 20

private fun List<SemanticsNode>.clickableWithText(text: String): () -> Boolean {
    val node = single {
        it.config.getOrNull(SemanticsActions.OnClick) != null && text in it.subtreeText()
    }
    return node.config[SemanticsActions.OnClick].action!!
}

private fun SemanticsNode.subtreeText(): List<String> =
    settingsText() + children.flatMap { it.subtreeText() }

private fun SemanticsNode.settingsText(): List<String> =
    config.getOrNull(SemanticsProperties.Text).orEmpty().map { it.text }
