package sill.android

import android.text.InputType
import android.view.inputmethod.EditorInfo
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.ScopedFieldFocus
import sill.protocol.ScopedFieldTap
import sill.protocol.Source

class ScopedKeyboardStateTest {
    private val text = ScopedFieldFocus("00000000-0000-0000-0000-000000000001", 1, ScopedFieldFocus.State.TEXT)
    private val tap = StreamView.InlineTap(1, Source.Window(1), null, null, null,
        0.5 to 0.5, 1_000L, 1_000L + ScopedFieldTap.MAX_AGE_MS, null, null, waitForTextGrant = true)

    @Test fun headerCancelsPendingGrantAndOpensImmediately() {
        val state = ScopedKeyboardState()
        state.observe(text.copy(state = ScopedFieldFocus.State.NONE))
        val retained = tap.retainingGrant(now = 1_001L, explicitKeyboard = true)
        assertEquals(null, retained)
        assertTrue(state.shouldOpen(available = retained == null, explicit = true))
        val retap = tap.copy(waitForTextGrant = false)
        assertTrue(state.shouldOpen(available = !retap.blocksFocusedKeyboard(state.hint?.state, now = 1_001L)))
        state.observe(text.copy(seq = 2))
        assertTrue(state.shouldOpen(available = !retap.blocksFocusedKeyboard(state.hint?.state, now = 1_002L)))
    }

    @Test fun automaticTextFocusWaitsBrieflyAndKeepsTheTapEligibleForLateGrants() {
        assertTrue(tap.blocksFocusedKeyboard(text.state, now = 1_899L))
        assertFalse(tap.blocksFocusedKeyboard(text.state, now = 1_900L))
        assertFalse(tap.copy(waitForTextGrant = false).blocksFocusedKeyboard(text.state, now = 1_001L))
        assertEquals(tap, tap.retainingGrant(now = 2_000L))
        assertEquals(null, tap.retainingGrant(now = tap.expiresAt))
    }

    @Test fun secureRetapKeepsTypingAvailableAndAFreshHintReopensAfterDismissal() {
        val state = ScopedKeyboardState()
        val secure = text.copy(state = ScopedFieldFocus.State.SECURE)
        state.observe(secure)
        val available = !tap.blocksFocusedKeyboard(secure.state, now = 1_001L)
        assertTrue(state.shouldOpen(available))
        state.close(manually = true)
        assertFalse(state.shouldOpen(available))
        val refreshed = secure.copy(seq = 2)
        assertTrue(refreshed.follows(secure, secure.scope))
        state.observe(refreshed)
        assertTrue(state.shouldOpen(available))
    }

    @Test fun manualDismissalLastsUntilNewFocusOrExplicitReopen() {
        val state = ScopedKeyboardState()
        state.observe(text)
        assertTrue(state.shouldOpen(available = true))
        state.close(manually = true)
        state.observe(text)
        assertFalse(state.shouldOpen(available = true))
        assertTrue(state.shouldOpen(available = true, explicit = true))
        state.close(manually = true)
        state.observe(text.copy(seq = 2))
        assertTrue(state.shouldOpen(available = true))
    }

    @Test fun secureFocusOpensAutomaticallyAndManualModeRequiresTheHeader() {
        val state = ScopedKeyboardState()
        state.observe(text)
        assertFalse(state.shouldOpen(available = false, explicit = true))
        state.observe(text.copy(seq = 2, state = ScopedFieldFocus.State.SECURE))
        assertTrue(state.shouldOpen(available = true))
        state.observe(text.copy(seq = 3, state = ScopedFieldFocus.State.NONE))
        assertFalse(state.shouldOpen(available = true))
        assertTrue(state.shouldOpen(available = true, explicit = true))
        assertTrue(state.shouldOpen(available = true))
        state.close()
        assertFalse(state.shouldOpen(available = true))
        state.observe(null)
        assertFalse(state.shouldOpen(available = true, explicit = true))
    }

    @Test fun secureEditorUsesPasswordTraitsAndClearsBeforeSendingIncludingOnFailure() {
        val type = ScopedSecureKeyboard.inputType
        val flags = ScopedSecureKeyboard.imeOptions
        assertEquals(InputType.TYPE_CLASS_TEXT, type and InputType.TYPE_MASK_CLASS)
        assertEquals(InputType.TYPE_TEXT_VARIATION_PASSWORD, type and InputType.TYPE_MASK_VARIATION)
        assertTrue(type and InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS != 0)
        assertTrue(flags and EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING != 0)
        assertTrue(flags and EditorInfo.IME_FLAG_NO_EXTRACT_UI != 0)

        val fixture = 0x61.toChar()
        val buffer = StringBuilder().append(fixture)
        var sent = 0
        assertFalse(ScopedSecureKeyboard.commit(buffer, clear = { buffer.clear() }) {
            assertTrue(buffer.isEmpty() && it.singleOrNull() == fixture)
            sent++
            false
        })
        assertTrue(buffer.isEmpty())
        assertEquals(1, sent)
    }
}
