package sill.android

import android.content.Context
import android.content.ContextWrapper
import android.content.res.Resources
import android.os.Looper
import android.os.SystemClock
import android.view.MotionEvent
import android.view.View
import android.view.WindowInsets
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import androidx.activity.ComponentActivity
import androidx.core.view.descendants
import java.time.Duration
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import sill.protocol.Input
import sill.protocol.PointerAction
import sill.protocol.ScopedFieldFocus
import sill.protocol.WindowList

/**
 * The Mirror keyboard on the real StreamView: a Mac text hint (kind 207, as Session hands it over) opens the native
 * keyboard when local input is ready, as App Windows' field keyboard does, and only for the hint the session still
 * holds. Window focus and the grant's input stand in for a sheet over the stream and the grant's first frame.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE, qualifiers = "w800dp-h1280dp-mdpi")
class MirrorFieldKeyboardTest {
    private val generation = "00000000-0000-4000-8000-000000000010"
    private val display = "00000000-0000-4000-8000-000000000011"
    private val control = "00000000-0000-4000-8000-000000000012"
    /** Created only: the stream is its content before it starts and shows, as in MainActivity.onCreate. */
    private val controller = Robolectric.buildActivity(ComponentActivity::class.java).create()
    private val activity = controller.get().apply { setTheme(android.R.style.Theme_Material_NoActionBar) }
    /** [fieldTap]: the host echoes this viewer's tagged releases (`viewerModes.mirror.fieldTap` 1). */
    private fun mirrorList(fieldTap: Boolean = false) = WindowList.parse("""
        {"windows":[],"active":{"desktop":{}},"launchID":"fixture","scopedWindow":true,
        "viewerModes":{"generation":"$generation","offered":["mirror","windows"],"active":"mirror",
        "mirror":{"displays":[{"id":"$display","name":"Main"}],"display":"$display","canControl":true,
        "controlScope":"$control"${if (fieldTap) ",\"fieldTap\":1" else ""}}}}
    """.trimIndent().toByteArray())!!
    private var list = mirrorList()
    private var mirror = list.viewerModes!!.mirror!!
    /** The hint the session holds for the picture (Session.scopedFieldFocusForPicture). */
    private var sessionHint: ScopedFieldFocus? = null
    /** What the stream wrote to the Mac: pointer input, and the Mirror keyboard's keys. */
    private val sent = mutableListOf<Map<String, Any?>>()
    private val typed = mutableListOf<Map<String, Any?>>()
    private val stream = StreamView(Strings(activity), { sent += it }, {}, {}, {}, {}).apply {
        activity.setContentView(this)
        setVideoSize(1600, 1000)
        measure(View.MeasureSpec.makeMeasureSpec(800, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(1280, View.MeasureSpec.EXACTLY))
        layout(0, 0, 800, 1280)
        onWindowFeature(null)
        setViewerModePresentation(ViewerModeChoices(ViewerMode.MIRROR, setOf(ViewerMode.MIRROR, ViewerMode.WINDOWS)),
            landing = false)
        onHostList(list, 1)
        setViewerMirror(list.viewerModes?.mirrorPictureScope, gallery = false, presented = true)
        mirrorFieldFocusCurrent = { it == sessionHint }
        onMirrorInput = { typed += it; true }
    }

    init {
        // Robolectric's window manager shows an added window only when asked to (it reads this when the window is
        // added); otherwise the stream's window stays GONE, as if the activity were never shown.
        val marked = System.setProperty(MARK_WINDOWS_VISIBLE, "true")
        try {
            controller.start().resume().visible()
        } finally {
            if (marked == null) System.clearProperty(MARK_WINDOWS_VISIBLE) else System.setProperty(MARK_WINDOWS_VISIBLE, marked)
        }
        focus(has = true)
        check(stream.windowVisibility == View.VISIBLE && stream.hasWindowFocus()) { "the stream is not on screen" }
    }

    /** The app's strings stand in as their ids: this module's tests run without the app's resource table. */
    private class Strings(base: Context) : ContextWrapper(base) {
        @Suppress("DEPRECATION")
        private val strings = object : Resources(base.resources.assets, base.resources.displayMetrics,
            base.resources.configuration) {
            override fun getText(id: Int): CharSequence =
                try { super.getText(id) } catch (_: NotFoundException) { "string #$id" }
        }

        override fun getResources(): Resources = strings
    }

    private fun hint(seq: Long, state: ScopedFieldFocus.State = ScopedFieldFocus.State.TEXT, scope: String = control,
                     fieldTap: String? = null) = ScopedFieldFocus(scope, seq, state, fieldTap = fieldTap)

    /** The host advertises that it echoes tagged releases, and input is ready. */
    private fun echoingHost() {
        list = mirrorList(fieldTap = true)
        mirror = list.viewerModes!!.mirror!!
        stream.onHostList(list, 1)
        input(enabled = true)
    }

    /** The tag on the last release the stream sent, checked against the control scope. */
    private fun lastTap(): String {
        val release = sent.last { (it["pointer"] as? Map<*, *>)?.get("_0") == PointerAction.LEFT_UP.wire }["pointer"] as Map<*, *>
        assertEquals(control, release["fieldTapScope"])
        return release["fieldTap"] as String
    }

    /** The Mac's hint arrives through MainActivity: the session holds it, then the view gets it. */
    private fun deliver(next: ScopedFieldFocus) {
        sessionHint = next
        stream.onScopedFieldFocus(next)
        settle()
    }

    /** Posted work and a layout pass run; the keyboard request repeats every 100 ms, so it has asked by then. */
    private fun settle() = shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(300))

    private fun focus(has: Boolean) {
        controller.windowFocusChanged(has)
        settle()
    }

    private fun input(enabled: Boolean) {
        stream.setMirrorControls(mirror, pending = false, inputEnabled = enabled)
        settle()
    }

    /** The Mirror keyboard's input view, and whether the native keyboard was asked up for it. */
    private fun keyboard(): Pair<Int, Boolean> {
        val inputs = stream.descendants.filterIsInstance<TerminalInput>().toList()
        val manager = activity.getSystemService(InputMethodManager::class.java)
        return inputs.size to (inputs.singleOrNull()?.hasFocus() == true && shadowOf(manager).isSoftInputVisible)
    }

    /** The system's IME insets reach the stream, as when the keyboard shows or hides. */
    private fun ime(visible: Boolean) {
        stream.dispatchApplyWindowInsets(WindowInsets.Builder().setVisible(WindowInsets.Type.ime(), visible).build())
    }

    /** The person hides the keyboard from the IME after it came up for the Mirror input, the stream focused. */
    private fun hide() {
        ime(visible = true)
        activity.getSystemService(InputMethodManager::class.java).hideSoftInputFromWindow(stream.windowToken, 0)
        ime(visible = false)
        settle()
    }

    /** A finger taps the middle of the Mirror picture. */
    private fun tapPicture() {
        val now = SystemClock.uptimeMillis()
        for (action in listOf(MotionEvent.ACTION_DOWN, MotionEvent.ACTION_UP)) {
            val event = MotionEvent.obtain(now, now, action, 400f, 640f, 0)
            stream.dispatchTouchEvent(event)
            event.recycle()
        }
        settle()
    }

    /** The IME commits text into the Mirror keyboard's input. */
    private fun type(text: String) {
        val input = stream.descendants.filterIsInstance<TerminalInput>().single()
        assertTrue(input.onCreateInputConnection(EditorInfo())!!.commitText(text, 1))
    }

    private val up = 1 to true
    private val down = 0 to false

    @Test fun anEditorTapsTextOpensTheNativeKeyboardOnce() {
        input(enabled = true)
        deliver(hint(1))
        assertEquals(up, keyboard())
        deliver(hint(2))
        assertEquals(up, keyboard())
    }

    @Test fun aKeyboardThePersonHidesStaysDownForTheAnswerToATapFromBefore() {
        input(enabled = true)
        deliver(hint(1))
        assertEquals(up, keyboard())
        // The person hides it from the IME before the request's next 100 ms retry.
        hide()
        assertEquals(down, keyboard())
        stream.onScopedFieldFocus(hint(1))
        settle()
        assertEquals(down, keyboard())
        // The Mac's answer to a tap made before the Hide is a later hint, but no picture tap followed the Hide.
        deliver(hint(2))
        assertEquals(down, keyboard())
        focus(has = false)
        focus(has = true)
        input(enabled = false)
        input(enabled = true)
        assertEquals(down, keyboard())
    }

    @Test fun withAnEchoingHostTheEchoOfTheLatestTapOpensTheKeyboardAndEachEditorTypes() {
        echoingHost()
        tapPicture()
        deliver(hint(1, fieldTap = lastTap()))
        assertEquals(up, keyboard())
        type("a")
        // The second editor: its own echo keeps the keyboard up.
        tapPicture()
        deliver(hint(2, fieldTap = lastTap()))
        assertEquals(up, keyboard())
        type("b")
        hide()
        tapPicture()
        deliver(hint(3, fieldTap = lastTap()))
        assertEquals(up, keyboard())
        type("c")
        assertEquals(listOf("a", "b", "c").map(Input::text), typed)
    }

    @Test fun withAnEchoingHostAnAnswerToAnEarlierOrUntaggedTapOpensNothing() {
        echoingHost()
        tapPicture()
        deliver(hint(1, fieldTap = lastTap()))
        assertEquals(up, keyboard())
        // An editor tap whose answer is still on its way, the Hide, then a tap on no editor: that answer arrives last.
        tapPicture()
        val beforeHide = lastTap()
        hide()
        tapPicture()
        // A pending display switch temporarily disarms input. The host still offers tagged replies.
        stream.setMirrorControls(mirror.copy(controlScope = null), pending = true, inputEnabled = false, hostControlActive = true)
        deliver(hint(2, fieldTap = beforeHide))
        assertEquals(down, keyboard())
        input(enabled = true)
        assertEquals(down, keyboard())
        // Two taps with answers in flight: only the second's would open it, and a text hint naming no tap never does.
        tapPicture()
        val first = lastTap()
        tapPicture()
        deliver(hint(3, fieldTap = first))
        assertEquals(down, keyboard())
        deliver(hint(4))
        assertEquals(down, keyboard())
        focus(has = false)
        focus(has = true)
        assertEquals(down, keyboard())
    }

    @Test fun aPictureTapAfterTheHideLetsItsAnswerOpenTheKeyboardAndEachEditorTypes() {
        input(enabled = true)
        tapPicture()
        deliver(hint(1))
        assertEquals(up, keyboard())
        type("a")
        hide()
        assertEquals(down, keyboard())
        tapPicture()
        deliver(hint(2))
        assertEquals(up, keyboard())
        type("b")
        // The second editor's tap: the keyboard stays up and its keys go out.
        tapPicture()
        deliver(hint(3))
        assertEquals(up, keyboard())
        type("c")
        assertEquals(listOf("a", "b", "c").map(Input::text), typed)
        val release = sent.filter { (it["pointer"] as? Map<*, *>)?.get("_0") == PointerAction.LEFT_UP.wire }
        assertEquals(3, release.size)
    }

    @Test fun textThatArrivesUnderASheetOpensTheKeyboardWhenWindowFocusComesBack() {
        input(enabled = true)
        assertFalse(stream.dismissMirrorKeyboard(byPerson = true)) // Back while the keyboard is already hidden.
        focus(has = false)
        deliver(hint(1))
        assertEquals(down, keyboard())
        focus(has = true)
        assertEquals(up, keyboard())
    }

    @Test fun textThatArrivesBeforeTheGrantTakesInputOpensTheKeyboardWhenItDoes() {
        input(enabled = false)
        deliver(hint(1))
        assertEquals(down, keyboard())
        input(enabled = true)
        assertEquals(up, keyboard())
    }

    @Test fun aKeyboardThatWentWithWindowFocusComesBackButNotOnceThePersonDismissedIt() {
        input(enabled = true)
        deliver(hint(1))
        focus(has = false)
        assertEquals(down, keyboard())
        focus(has = true)
        assertEquals(up, keyboard())
        assertTrue(stream.dismissMirrorKeyboard())
        assertEquals(down, keyboard())
        focus(has = false)
        focus(has = true)
        input(enabled = false)
        input(enabled = true)
        stream.onScopedFieldFocus(hint(1))
        settle()
        assertEquals(down, keyboard())
        // A re-tap on the same editor is a later hint: it opens the keyboard again.
        deliver(hint(2))
        assertEquals(up, keyboard())
    }

    @Test fun aStaleForeignOrSecureHintOpensNothing() {
        input(enabled = true)
        deliver(hint(1))
        focus(has = false)
        sessionHint = null
        focus(has = true)
        assertEquals(down, keyboard())
        deliver(hint(1, scope = "00000000-0000-4000-8000-000000000013"))
        assertEquals(down, keyboard())
        deliver(hint(2))
        assertEquals(up, keyboard())
        deliver(hint(3, ScopedFieldFocus.State.SECURE))
        assertEquals(down, keyboard())
        focus(has = false)
        focus(has = true)
        input(enabled = false)
        input(enabled = true)
        assertEquals(down, keyboard())
        assertFalse(stream.dismissMirrorKeyboard())
    }

    private companion object {
        const val MARK_WINDOWS_VISIBLE = "robolectric.areWindowsMarkedVisible"
    }
}
