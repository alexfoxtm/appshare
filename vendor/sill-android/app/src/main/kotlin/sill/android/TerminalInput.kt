package sill.android

import android.content.Context
import android.graphics.Canvas
import android.graphics.Rect
import android.provider.Settings
import android.text.InputType
import android.text.Selection
import android.view.KeyCharacterMap
import android.view.KeyEvent
import android.view.View
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.CompletionInfo
import android.view.inputmethod.CorrectionInfo
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputConnectionWrapper
import android.view.inputmethod.InputMethodManager
import android.view.inputmethod.SurroundingText
import android.view.inputmethod.TextAttribute
import android.widget.EditText
import androidx.annotation.RequiresApi
import sill.protocol.Composer
import sill.protocol.Input
import sill.protocol.Modifiers
import sill.protocol.ScopedFieldFocus
import sill.protocol.TerminalShortcut

/** The IME composes locally until it commits. The terminal itself renders every delivered byte. */
internal class TerminalInput(
    context: Context,
    private val current: (TerminalInput) -> Boolean,
    private val send: (TerminalInput, List<Map<String, Any?>>) -> Boolean,
    private val controlArmed: () -> Boolean,
    private val takeControl: () -> Boolean,
    private val controlUsage: (Char) -> Int?,
    private val scopedHint: ScopedFieldFocus.State? = null,
) : EditText(context) {
    private companion object {
        // A nonword look-behind lets the IME offer Backspace on the empty local editor.
        // It is never in the Editable and could not be committed to the terminal.
        const val REMOTE_BOUNDARY = "\u0085"
        const val BACKSPACE = 0x2a
        const val RETURN = 0x28
    }

    private val secure = scopedHint != null && scopedHint != ScopedFieldFocus.State.TEXT
    private var generation = 0L
    @Volatile var isLive = true
        private set

    init {
        background = null
        isSingleLine = true
        inputType = if (secure) ScopedSecureKeyboard.inputType
            else InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
        imeOptions = ScopedSecureKeyboard.imeOptions
        isCursorVisible = false
        isFocusableInTouchMode = true
        isLongClickable = false
        isSaveEnabled = false
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
        importantForContentCapture = View.IMPORTANT_FOR_CONTENT_CAPTURE_NO
    }

    private fun active() = isLive && isAttachedToWindow && hasFocus() && hasWindowFocus() && current(this)

    fun retire() {
        isLive = false
        ++generation
        discard()
    }

    private fun valid(text: CharSequence?) = text != null && text.length <= Composer.MAX_UTF8 &&
        Charsets.UTF_8.newEncoder().canEncode(text) && Composer.assess(text.toString()) is Composer.Assessment.Ok

    private fun discard() {
        val editable = text ?: return
        BaseInputConnection.removeComposingSpans(editable)
        editable.clear()
        Selection.setSelection(editable, 0)
    }

    private fun commit(keys: List<Map<String, Any?>> = emptyList()): Boolean {
        if (!active()) return false
        val value = text?.toString().orEmpty()
        discard()
        val control = (value.isNotEmpty() || keys.isNotEmpty()) && takeControl()
        val events = buildList {
            if (value.isNotEmpty()) {
                if (!valid(value)) return false
                val letter = value.asciiLetter()
                if (control && letter != null) {
                    controlUsage(letter)?.let { addAll(keyPress(it, Modifiers.CONTROL)) }
                } else {
                    add(Input.text(value))
                }
            }
            addAll(keys)
        }
        return events.isEmpty() || send(this, events)
    }

    // An old IME can still commit a buffer that we just flushed. Retire that connection before
    // arming Control so those bytes cannot become a shortcut on the new connection.
    fun prepareControl() = commitWithBoundary(emptyList(), restart = true)

    // The local composing text and the key must land together, in that order, or be dropped together.
    fun sendKey(usage: Int, modifiers: Long = 0) = commitWithBoundary(keyPress(usage, modifiers))

    fun sendShortcut(shortcut: TerminalShortcut) = commitWithBoundary(listOf(Input.terminalShortcut(shortcut)))

    fun sendSymbol(symbol: Char): Boolean {
        val text = Composer.typeEvent(symbol.toString()) ?: return false
        return commitWithBoundary(listOf(text))
    }

    private fun commitWithBoundary(keys: List<Map<String, Any?>>, restart: Boolean = length() > 0): Boolean {
        if (!active()) return false
        if (restart) ++generation
        val sent = commit(keys)
        if (restart && active()) context.getSystemService(InputMethodManager::class.java)?.restartInput(this)
        return sent
    }

    private fun commitSecure(value: CharSequence?): Boolean =
        ScopedSecureKeyboard.commit(value, clear = ::discard) {
            active() && valid(it) && send(this, listOf(Input.text(it)))
        }

    private fun keyPress(usage: Int, modifiers: Long) =
        listOf(Input.key(usage, true, modifiers), Input.key(usage, false, modifiers))

    private fun CharSequence.asciiLetter(): Char? =
        singleOrNull()?.takeIf { it in 'a'..'z' || it in 'A'..'Z' }

    override fun onFocusChanged(focused: Boolean, direction: Int, previouslyFocusedRect: Rect?) {
        if (!focused) {
            ++generation
            discard()
        }
        super.onFocusChanged(focused, direction, previouslyFocusedRect)
    }

    override fun onWindowFocusChanged(hasWindowFocus: Boolean) {
        if (!hasWindowFocus) discard()
        super.onWindowFocusChanged(hasWindowFocus)
    }

    override fun onCreateInputConnection(outAttrs: EditorInfo): InputConnection? {
        val native = super.onCreateInputConnection(outAttrs) ?: return null
        val keyboard = Settings.Secure.getString(context.contentResolver, Settings.Secure.DEFAULT_INPUT_METHOD)
        if (!secure && keyboard?.substringBefore('/') == "com.samsung.android.honeyboard") {
            // Samsung buffers normal text until the next delimiter, even with NO_SUGGESTIONS.
            // This terminal-only EditorInfo asks it to commit character by character.
            outAttrs.inputType = InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
        }
        val connectionGeneration = ++generation
        return object : InputConnectionWrapper(native, false) {
            private fun current() = connectionGeneration == generation && active()

            override fun closeConnection() {
                if (connectionGeneration == generation) {
                    ++generation
                    discard()
                }
                super.closeConnection()
            }

            override fun setComposingText(value: CharSequence?, newCursorPosition: Int): Boolean {
                if (!current() || secure || !valid(value) || !super.setComposingText(value, newCursorPosition)) return false
                // Some keyboards compose the first letter and only commit after adding a space.
                // Take Control here, then drop any replacement or commit from this connection.
                return value?.asciiLetter() == null || !controlArmed() || commitWithBoundary(emptyList(), restart = true)
            }

            @RequiresApi(33)
            override fun setComposingText(value: CharSequence, newCursorPosition: Int, attribute: TextAttribute?) =
                setComposingText(value, newCursorPosition)

            override fun setComposingRegion(start: Int, end: Int): Boolean =
                current() && !secure && super.setComposingRegion(start, end)

            @RequiresApi(33)
            override fun setComposingRegion(start: Int, end: Int, attribute: TextAttribute?) = setComposingRegion(start, end)

            override fun setSelection(start: Int, end: Int) = current() && super.setSelection(start, end)

            override fun commitText(value: CharSequence?, newCursorPosition: Int): Boolean {
                if (!current()) return false
                if (secure) return commitSecure(value)
                if (!valid(value)) {
                    discard()
                    return false
                }
                return super.commitText(value, newCursorPosition) && commit()
            }

            @RequiresApi(33)
            override fun commitText(value: CharSequence, newCursorPosition: Int, attribute: TextAttribute?) =
                commitText(value, newCursorPosition)

            override fun finishComposingText(): Boolean = current() && (secure || super.finishComposingText() && commit())

            @RequiresApi(34)
            override fun replaceText(start: Int, end: Int, value: CharSequence, newCursorPosition: Int,
                                     attribute: TextAttribute?): Boolean {
                if (!current() || start !in 0..end || end > length()) return false
                if (secure) return commitSecure(value)
                if (!valid(value)) return false
                return super.replaceText(start, end, value, newCursorPosition, attribute) && commit()
            }

            override fun commitCompletion(completion: CompletionInfo?): Boolean =
                completion?.text?.let { commitText(it, 1) } ?: false

            // The preceding terminal text has no local edit position or model to correct.
            override fun commitCorrection(correctionInfo: CorrectionInfo?): Boolean = false
            override fun performContextMenuAction(id: Int): Boolean = false

            override fun performEditorAction(actionCode: Int): Boolean =
                current() && actionCode == EditorInfo.IME_ACTION_GO && sendKey(RETURN)

            override fun getTextBeforeCursor(n: Int, flags: Int): CharSequence? {
                if (!current()) return null
                return if (n > 0 && length() == 0) REMOTE_BOUNDARY else super.getTextBeforeCursor(n, flags)
            }

            @RequiresApi(31)
            override fun getSurroundingText(beforeLength: Int, afterLength: Int, flags: Int): SurroundingText? {
                if (!current()) return null
                if (beforeLength > 0 && afterLength >= 0 && length() == 0) return SurroundingText(REMOTE_BOUNDARY, 1, 1, -1)
                return super.getSurroundingText(beforeLength, afterLength, flags)
            }

            override fun deleteSurroundingText(beforeLength: Int, afterLength: Int): Boolean =
                deleteAround(beforeLength, afterLength) { super.deleteSurroundingText(beforeLength, afterLength) }

            override fun deleteSurroundingTextInCodePoints(beforeLength: Int, afterLength: Int): Boolean =
                deleteAround(beforeLength, afterLength) { super.deleteSurroundingTextInCodePoints(beforeLength, afterLength) }

            private fun deleteAround(before: Int, after: Int, local: () -> Boolean): Boolean {
                if (!current() || before < 0 || after < 0) return false
                if (length() > 0) return local()
                return when {
                    before == 1 && after == 0 -> sendKey(BACKSPACE)
                    scopedHint != null && before == 0 && after == 1 -> sendKey(0x4c)
                    else -> false
                }
            }

            override fun sendKeyEvent(event: KeyEvent): Boolean {
                if (!current()) return false
                if (event.keyCode == KeyEvent.KEYCODE_ENTER || event.keyCode == KeyEvent.KEYCODE_DEL ||
                    event.keyCode == KeyEvent.KEYCODE_SPACE || event.isPrintingKey) {
                    return when (event.action) {
                        KeyEvent.ACTION_DOWN -> onKeyDown(event.keyCode, event)
                        KeyEvent.ACTION_UP -> true
                        else -> false
                    }
                }
                return false
            }
        }
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        if (!active() || event.isCanceled) return false
        if (scopedHint != null && (event.isCtrlPressed || event.isAltPressed || event.isMetaPressed ||
                event.isFunctionPressed)) return true
        if (secure && event.isPrintingKey) {
            val scalar = event.unicodeChar
            return scalar > 0 && Character.isValidCodePoint(scalar) && commitSecure(String(Character.toChars(scalar)))
        }
        if (keyCode == KeyEvent.KEYCODE_SPACE && (event.hasNoModifiers() || event.hasModifiers(KeyEvent.META_SHIFT_ON))) {
            return sendSymbol(' ')
        }
        if (event.hasNoModifiers()) {
            if (keyCode == KeyEvent.KEYCODE_ENTER) return event.repeatCount > 0 || sendKey(RETURN)
            if (keyCode == KeyEvent.KEYCODE_DEL && length() == 0) return sendKey(BACKSPACE)
        }
        val handled = super.onKeyDown(keyCode, event)
        if (handled && event.isPrintingKey && event.unicodeChar and KeyCharacterMap.COMBINING_ACCENT == 0) commit()
        return handled
    }

    override fun onDraw(canvas: Canvas) = Unit
}
