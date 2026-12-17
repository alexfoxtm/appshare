package sill.android

import android.text.InputType
import android.view.inputmethod.EditorInfo
import sill.protocol.ScopedFieldFocus

internal class ScopedKeyboardState {
    var hint: ScopedFieldFocus? = null
        private set
    private var dismissed = false
    private var manual = false

    fun observe(next: ScopedFieldFocus?) {
        if (hint != next) {
            dismissed = false
            manual = false
        }
        hint = next
    }

    fun close(manually: Boolean = false) {
        manual = false
        if (manually) dismissed = true
    }

    fun shouldOpen(available: Boolean, explicit: Boolean = false): Boolean {
        val state = hint?.state ?: return false
        if (!available) return false
        if (explicit) {
            dismissed = false
            manual = state == ScopedFieldFocus.State.NONE
        }
        return !dismissed && (manual || state != ScopedFieldFocus.State.NONE)
    }
}

internal object ScopedSecureKeyboard {
    val inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD or
        InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
    val imeOptions = EditorInfo.IME_ACTION_GO or EditorInfo.IME_FLAG_NO_EXTRACT_UI or
        EditorInfo.IME_FLAG_NO_FULLSCREEN or EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING

    fun commit(value: CharSequence?, clear: () -> Unit, send: (String) -> Boolean): Boolean {
        val committed = value?.toString()
        clear()
        return !committed.isNullOrEmpty() && send(committed)
    }
}
