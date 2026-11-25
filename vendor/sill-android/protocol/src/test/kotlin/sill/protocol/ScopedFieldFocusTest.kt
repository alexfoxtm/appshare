package sill.protocol

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class ScopedFieldFocusTest {
    private val scope = "00000000-0000-0000-0000-000000000001"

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
}
