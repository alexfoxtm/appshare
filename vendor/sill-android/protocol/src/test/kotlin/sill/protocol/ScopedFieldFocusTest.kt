package sill.protocol

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class ScopedFieldFocusTest {
    private val scope = "00000000-0000-0000-0000-000000000001"

    @Test fun helloCarriesMirrorFieldFocusOnlyWithScopedFieldFocus() {
        val asked = Payloads.hello("1", "1", "Tablet", scopedWindowSwitch = true, scopedFieldFocus = true)
        assertEquals(1, asked["mirrorFieldFocus"])
        assertFalse(Payloads.hello("1", "1", "Tablet", scopedWindowSwitch = true).containsKey("mirrorFieldFocus"))
        assertFalse(Payloads.hello("1", "1", "Tablet", scopedFieldFocus = true).containsKey("mirrorFieldFocus"))
    }

    @Test fun negotiatedFocusBindsEditingToTheListedWindowAndSequence() {
        val list = WindowList.parse("""{"scopedWindow":true,"active":{"window":{"_0":42}},
            "scopedWindowSwitch":"$scope","scopedFieldFocus":2}""".toByteArray())!!
        assertEquals(2, Payloads.hello("1", "1", "Tablet", scopedWindowSwitch = true, scopedFieldFocus = true)["scopedFieldFocus"])
        assertNull(Payloads.hello("1", "1", "Tablet", scopedFieldFocus = true)["scopedFieldFocus"])
        val hint = ScopedFieldFocus.parse("""{"scope":"$scope","seq":2,"state":"text",
            "frame":{"x":0.1,"y":0.2,"width":0.3,"height":0.4}}""".toByteArray())!!
        assertTrue(hint.follows(null, ScopedFieldFocus.scope(list)))
        assertFalse(hint.follows(hint, scope))
        assertNull(ScopedFieldFocus.scope(list.copy(locked = true)))
        assertNull(ScopedFieldFocus.scope(list.copy(scopedFieldFocus = 1)))
        val input = hint.encodeInput(Input.key(0x50, true, Modifiers.SHIFT))!!
        assertEquals(scope, input["scopedWindowSwitch"])
        assertEquals(2L, input["scopedFieldFocusSeq"])
        val text = String(Character.toChars(0x1f600))
        assertEquals(Input.text(text)["text"], hint.encodeInput(Input.text(text))?.get("text"))
    }

    @Test fun secureInputAndExplicitManualInputUseTheCurrentStampAndRefuseChords() {
        val hint = ScopedFieldFocus.parse("""{"scope":"$scope","seq":1,"state":"secure"}""".toByteArray())!!
        val backspace = Input.key(0x2a, true, 0)
        val secure = hint.encodeInput(backspace)!!
        assertEquals(1L, secure["scopedFieldFocusSeq"])
        assertFalse(secure.containsKey("scopedFieldManual"))
        assertNull(hint.encodeInput(backspace, manual = true))
        val manual = hint.copy(seq = 2, state = ScopedFieldFocus.State.NONE)
        assertNull(manual.encodeInput(backspace))
        val input = manual.encodeInput(backspace, manual = true)!!
        assertEquals(scope, input["scopedWindowSwitch"])
        assertEquals(2L, input["scopedFieldFocusSeq"])
        assertEquals(true, input["scopedFieldManual"])
        assertNull(manual.encodeInput(Input.key(0x2a, true, Modifiers.COMMAND), manual = true))
        assertNull(hint.copy(state = ScopedFieldFocus.State.TEXT).encodeInput(Input.key(0x2a, true, Modifiers.CONTROL)))
        assertNull(ScopedFieldFocus.parse("""{"scope":"$scope","seq":0,"state":"none"}""".toByteArray()))
    }

    @Test fun mirrorControlScopeIsTheGrantOnAMirrorDesktopAndNullForAWindowShare() {
        val mirror = mirrorList(control)
        assertEquals(control, ScopedFieldFocus.mirrorControlScope(mirror))
        assertNull(ScopedFieldFocus.scope(mirror))
        assertEquals(control, ScopedFieldFocus.mirrorControlScope(mirrorList(control, paused = true)))
        assertNull(ScopedFieldFocus.mirrorControlScope(windowShare(scope)))
        assertEquals(scope, ScopedFieldFocus.scope(windowShare(scope)))
        assertNull(ScopedFieldFocus.mirrorControlScope(mirrorList(null)))
        assertNull(ScopedFieldFocus.mirrorControlScope(mirrorList(null, canControl = false)))
    }

    @Test fun mirrorKeyboardOpensForTextAndClosesOnlyAnAutomaticKeyboard() {
        val text = ScopedFieldFocus.State.TEXT
        val none = ScopedFieldFocus.State.NONE
        val secure = ScopedFieldFocus.State.SECURE
        assertEquals(MirrorKeyboardChange(true, false, true), ScopedFieldFocus.mirrorKeyboard(text, true, false, false))
        assertEquals(MirrorKeyboardChange(false, false, true), ScopedFieldFocus.mirrorKeyboard(text, true, true, true))
        assertEquals(MirrorKeyboardChange(false, false, false), ScopedFieldFocus.mirrorKeyboard(none, true, true, false))
        assertEquals(MirrorKeyboardChange(false, true, false), ScopedFieldFocus.mirrorKeyboard(none, true, true, true))
        assertEquals(MirrorKeyboardChange(false, false, false), ScopedFieldFocus.mirrorKeyboard(text, false, false, false))
        assertEquals(MirrorKeyboardChange(false, false, true), ScopedFieldFocus.mirrorKeyboard(text, false, true, true))
        assertEquals(MirrorKeyboardChange(false, true, false), ScopedFieldFocus.mirrorKeyboard(secure, true, true, true))
        assertEquals(MirrorKeyboardChange(false, false, false), ScopedFieldFocus.mirrorKeyboard(secure, true, false, false))
        assertEquals(MirrorKeyboardChange(true, false, true), ScopedFieldFocus.mirrorKeyboard(text, true, false, false))
    }

    @Test fun mirrorFieldKeyboardOpensWhenInputIsReadyAndKeepsADeliberateDismissal() {
        val keyboard = MirrorFieldKeyboard()
        val nothing = MirrorKeyboardChange(open = false, close = false, automatic = false)
        val text = ScopedFieldFocus(scope, 3, ScopedFieldFocus.State.TEXT)
        // The editor tap's text arrives before input is ready (no window focus, the grant's first frame not shown).
        assertEquals(nothing, keyboard.observe(text, ready = false, keyboardOpen = false))
        assertFalse(keyboard.resumes(ready = false, keyboardOpen = false))
        assertTrue(keyboard.resumes(ready = true, keyboardOpen = false))
        keyboard.opened()
        assertTrue(keyboard.automatic)
        assertFalse(keyboard.resumes(ready = true, keyboardOpen = true))
        // Input goes away for a moment (window focus, a grant flap) and comes back: so does the keyboard.
        keyboard.closed(deliberate = false)
        assertFalse(keyboard.automatic)
        assertTrue(keyboard.resumes(ready = true, keyboardOpen = false))
        keyboard.opened()
        // The person dismisses it: it stays down, and the same hint delivered again changes nothing.
        keyboard.closed(deliberate = true)
        assertFalse(keyboard.resumes(ready = true, keyboardOpen = false))
        assertEquals(nothing, keyboard.observe(text, ready = true, keyboardOpen = false))
        assertFalse(keyboard.resumes(ready = true, keyboardOpen = false))
        // A re-tap on the same editor is a later hint, which opens it once.
        val again = text.copy(seq = 4)
        assertEquals(MirrorKeyboardChange(true, false, true), keyboard.observe(again, ready = true, keyboardOpen = false))
        keyboard.opened()
        assertEquals(MirrorKeyboardChange(false, false, true), keyboard.observe(again, ready = true, keyboardOpen = true))
        // A password field closes the keyboard a hint opened, and nothing brings it back.
        val secure = ScopedFieldFocus(scope, 5, ScopedFieldFocus.State.SECURE)
        assertEquals(MirrorKeyboardChange(false, true, false), keyboard.observe(secure, ready = true, keyboardOpen = true))
        keyboard.closed(deliberate = true)
        assertFalse(keyboard.resumes(ready = true, keyboardOpen = false))
        assertEquals(nothing, keyboard.observe(again, ready = true, keyboardOpen = false))
        assertFalse(keyboard.resumes(ready = true, keyboardOpen = false))
    }

    @Test fun mirrorFieldKeyboardLeavesThePersonsKeyboardAndFollowsANewScope() {
        val keyboard = MirrorFieldKeyboard()
        val nothing = MirrorKeyboardChange(open = false, close = false, automatic = false)
        // The person opened the keyboard: text does not take it over, and none leaves it up.
        assertEquals(nothing, keyboard.observe(ScopedFieldFocus(scope, 1, ScopedFieldFocus.State.TEXT), true, true))
        assertEquals(nothing, keyboard.observe(ScopedFieldFocus(scope, 2, ScopedFieldFocus.State.NONE), true, true))
        assertFalse(keyboard.resumes(ready = true, keyboardOpen = false))
        // A text hint whose open was given up because the person or the Mac changed context opens nothing later.
        keyboard.observe(ScopedFieldFocus(scope, 3, ScopedFieldFocus.State.TEXT), ready = false, keyboardOpen = false)
        keyboard.closed(deliberate = true)
        assertFalse(keyboard.resumes(ready = true, keyboardOpen = false))
        // A new control scope starts its own sequence.
        val other = "00000000-0000-0000-0000-000000000002"
        assertEquals(MirrorKeyboardChange(true, false, true),
            keyboard.observe(ScopedFieldFocus(other, 1, ScopedFieldFocus.State.TEXT), ready = true, keyboardOpen = false))
    }

    @Test fun mirrorFieldFocusFollowsTheControlScopeAndRejectsAStaleOrForeignHint() {
        FocusFixture().use { fixture ->
            fixture.list(mirrorList(control))
            fixture.focus(control, 2, "text")
            fixture.list(mirrorList(control))
            fixture.focus(control, 2, "text")
            fixture.focus(control, 1, "text")
            fixture.focus(control, 3, "text")
            assertEquals(listOf(2L, 3L), fixture.hints.map { it.seq })
            assertEquals(control, fixture.session.scopedFieldFocusForPicture()?.scope)
            fixture.list(mirrorList(otherControl))
            fixture.focus(control, 4, "text")
            fixture.focus(otherControl, 1, "text")
            assertEquals(listOf(2L, 3L, 1L), fixture.hints.map { it.seq })
            assertEquals(otherControl, fixture.hints.last().scope)
            fixture.list(mirrorList(null))
            assertNull(fixture.session.scopedFieldFocusForPicture())
            fixture.focus(control, 5, "text")
            fixture.list(mirrorList(null, canControl = false))
            fixture.focus(control, 6, "text")
            assertEquals(3, fixture.hints.size)
        }
        FocusFixture().use { fixture ->
            fixture.list(mirrorList(control))
            fixture.focus(control, 1, "text")
            fixture.focus(control, 2, "none")
            fixture.list(windowShare(scope))
            assertNull(fixture.session.scopedFieldFocusForPicture())
            fixture.focus(control, 3, "text")
            fixture.keyframe()
            fixture.focus(scope, 1, "text")
            assertEquals(listOf(control, control, scope), fixture.hints.map { it.scope })
            assertEquals(listOf(ScopedFieldFocus.State.TEXT, ScopedFieldFocus.State.NONE, ScopedFieldFocus.State.TEXT),
                fixture.hints.map { it.state })
            assertEquals(scope, fixture.session.scopedFieldFocusForPicture()?.scope)
        }
    }

    private val control = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"
    private val otherControl = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
    private val display = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
    private val generation = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"

    private fun mirrorList(controlScope: String?, canControl: Boolean = true, paused: Boolean = false): WindowList {
        val grant = controlScope?.let { ",\"controlScope\":\"$it\"" } ?: ""
        val pause = if (paused) ",\"inputPaused\":true" else ""
        return WindowList.parse("""
            {"windows":[],"active":{"desktop":{}},"launchID":"fixture","scopedWindow":true,
            "viewerModes":{"generation":"$generation","offered":["mirror","windows"],"active":"mirror",
            "mirror":{"displays":[{"id":"$display","name":"Main"}],"display":"$display","canControl":$canControl$grant$pause}}}
        """.trimIndent().toByteArray())!!
    }

    private fun windowShare(token: String) = WindowList.parse("""
        {"windows":[],"active":{"window":{"_0":42}},"launchID":"fixture","scopedWindow":true,
        "scopedWindowSwitch":"$token","scopedFieldFocus":2}
    """.trimIndent().toByteArray())!!

    private class FocusFixture : AutoCloseable {
        val hints = mutableListOf<ScopedFieldFocus>()
        val session = Session(Target("fixture.local", 1, ByteArray(32)), DeviceIdentity.generate(),
            "Fixture", "1", "1", object : SessionListener {
                override fun onScopedFieldFocus(hint: ScopedFieldFocus) { hints.add(hint) }
            }).apply { autoDesktop = false }
        private val onList = Session::class.java.getDeclaredMethod("onWindowList", WindowList::class.java)
            .apply { isAccessible = true }
        private val handle = Session::class.java.getDeclaredMethod("handle", Message::class.java)
            .apply { isAccessible = true }

        init {
            Session::class.java.getDeclaredField("supportsViewerModes").apply { isAccessible = true }
                .setBoolean(session, true)
        }

        fun list(windows: WindowList) { onList.invoke(session, windows) }

        fun focus(token: String, seq: Long, state: String) {
            handle.invoke(session, Message(Kind.SCOPED_FIELD_FOCUS, Wire.now(), false,
                """{"scope":"$token","seq":$seq,"state":"$state"}""".toByteArray()))
        }

        fun keyframe() {
            handle.invoke(session, Message(Kind.FRAME, Wire.now(), true, byteArrayOf(1)))
        }

        override fun close() = session.close()
    }
}
