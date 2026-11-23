package sill.android

import android.content.Context
import android.graphics.Canvas
import android.graphics.Rect
import android.text.Editable
import android.text.InputFilter
import android.text.InputType
import android.text.SpannableStringBuilder
import android.view.KeyEvent
import android.view.View
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputConnectionWrapper
import android.view.inputmethod.InputMethodManager
import android.view.inputmethod.SurroundingText
import android.view.inputmethod.TextAttribute
import android.widget.EditText
import androidx.annotation.RequiresApi
import androidx.core.widget.doAfterTextChanged
import sill.protocol.InlineField
import java.util.concurrent.atomic.AtomicBoolean

/** Android supplies the input connection and composing spans. The Mac renders the actual text. */
internal class InlineInput(
    context: Context,
    private val multiline: Boolean,
    segment: String,
    private val backspaceAllowed: (InlineInput) -> Boolean,
    private val committedOnly: Boolean = false,
    private val literalInput: Boolean = false,
    private val submitAllowed: (InlineInput) -> Boolean = { false },
    private val changed: (InlineInput, String, Int, Boolean) -> Unit,
) : EditText(context) {
    val multilineMode: Boolean get() = multiline
    val literalMode: Boolean get() = literalInput
    val submitMode: Boolean get() = !multiline && !committedOnly && submitAllowed(this)
    private companion object {
        // A nonword look-behind for IMEs that skip Backspace on an empty editor. This character
        // is outside the inline wire's permitted text. It has no position in the real Editable.
        const val REMOTE_BOUNDARY = '\u0085'
    }

    private var changePosted = false
    private var connectionGeneration = 0L
    private val retired = AtomicBoolean(false)

    fun permitsQueuedWrite(): Boolean = !retired.get()

    fun retire() {
        retired.set(true)
        ++connectionGeneration
        changePosted = false
        text?.let {
            BaseInputConnection.removeComposingSpans(it)
            it.clear()
        }
    }

    private fun activeInput() = permitsQueuedWrite() && isAttachedToWindow && hasFocus() && hasWindowFocus()

    init {
        background = null
        isSingleLine = !multiline
        val lineFlag = if (multiline) InputType.TYPE_TEXT_FLAG_MULTI_LINE else 0
        val predictionFlags = if (committedOnly || literalInput) InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS else
            InputType.TYPE_TEXT_FLAG_CAP_SENTENCES or InputType.TYPE_TEXT_FLAG_AUTO_CORRECT
        inputType = InputType.TYPE_CLASS_TEXT or lineFlag or predictionFlags
        val action = when {
            multiline -> EditorInfo.IME_ACTION_NONE
            !committedOnly && submitAllowed(this) -> EditorInfo.IME_ACTION_GO
            else -> EditorInfo.IME_ACTION_DONE
        }
        imeOptions = action or EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_FLAG_NO_FULLSCREEN
        if (committedOnly) {
            setOnEditorActionListener { _, _, _ -> true }
        } else if (!multiline) {
            setOnEditorActionListener { _, actionId, event ->
                val isAction = actionId == EditorInfo.IME_ACTION_GO || actionId == EditorInfo.IME_ACTION_DONE ||
                    actionId == EditorInfo.IME_ACTION_SEARCH || actionId == EditorInfo.IME_ACTION_SEND ||
                    actionId == EditorInfo.IME_ACTION_UNSPECIFIED
                val isEnterDown = event == null || (event.action == KeyEvent.ACTION_DOWN && event.keyCode == KeyEvent.KEYCODE_ENTER)
                if (isAction && isEnterDown && submitAllowed(this)) {
                    triggerSubmit()
                    true
                } else false
            }
        }
        isCursorVisible = false
        isFocusable = true
        isFocusableInTouchMode = true
        showSoftInputOnFocus = true
        isLongClickable = false
        isSaveEnabled = false
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
        importantForContentCapture = View.IMPORTANT_FOR_CONTENT_CAPTURE_NO
        filters += InputFilter { source, start, end, _, _, _ ->
            if ((start until end).none { source[it] == REMOTE_BOUNDARY }) null
            else SpannableStringBuilder(source, start, end).apply {
                for (i in lastIndex downTo 0) if (this[i] == REMOTE_BOUNDARY) delete(i, i + 1)
            }
        }
        setText(segment)
        setSelection(length())

        // A native keyboard may perform several edits in a batch. Publish the resulting segment.
        doAfterTextChanged { postChanges() }
    }

    private fun postChanges() {
        if (!activeInput() || changePosted) return
        changePosted = true
        post { if (changePosted) flushChanges() }
    }

    fun flushChanges() {
        if (!activeInput()) {
            changePosted = false
            return
        }
        if (committedOnly) {
            changePosted = false
            val editable = text ?: return
            if (editable.isEmpty() || hasComposition(editable)) return
        } else if (!changePosted) return
        publish()
    }

    fun clearCommit() {
        changePosted = true
        text?.clear()
        setSelection(0)
        changePosted = false
    }

    private fun publish(backspaces: Int = 0, submit: Boolean = false) {
        changePosted = false
        if (!activeInput()) return
        val segment = text?.toString().orEmpty()
        changed(
            this,
            if (multiline || committedOnly) segment else InlineField.normalize(segment).replace('\n', ' '),
            backspaces,
            submit && !multiline && !committedOnly && submitAllowed(this),
        )
    }

    private fun triggerSubmit() {
        if (!activeInput() || multiline || committedOnly || !submitAllowed(this)) return
        text?.let { BaseInputConnection.removeComposingSpans(it) }
        publish(submit = true)
    }

    override fun onFocusChanged(focused: Boolean, direction: Int, previouslyFocusedRect: Rect?) {
        if (!focused) {
            ++connectionGeneration
            changePosted = false
        }
        super.onFocusChanged(focused, direction, previouslyFocusedRect)
    }

    private fun backspaceCaret(): Int? {
        if (!activeInput() || !backspaceAllowed(this)) return null
        val editable = text ?: return null
        val caret = selectionStart
        if (caret != selectionEnd || caret !in 0..editable.length || hasComposition(editable)) return null
        return caret
    }

    fun readyForNewBaseline(segment: String): Boolean {
        val editable = text ?: return false
        return activeInput() && !changePosted &&
            !hasComposition(editable) && selectionStart == editable.length && selectionEnd == editable.length &&
            editable.toString() == segment
    }

    /** Clean same-field grant rotation when every local character is already confirmed on the Mac. */
    fun canResetForReplacement(segment: String): Boolean {
        val editable = text ?: return false
        return activeInput() && !changePosted && editable.toString() == segment
    }

    fun resetForNewBaseline() {
        val editable = text ?: return
        val hadComposition = hasComposition(editable)
        changePosted = true
        BaseInputConnection.removeComposingSpans(editable)
        editable.clear()
        setSelection(0)
        changePosted = false
        if (hadComposition && activeInput()) {
            context.getSystemService(InputMethodManager::class.java)?.restartInput(this)
        }
    }

    private fun hasComposition(editable: Editable): Boolean =
        BaseInputConnection.getComposingSpanStart(editable) >= 0 ||
            BaseInputConnection.getComposingSpanEnd(editable) >= 0

    override fun onCreateInputConnection(outAttrs: EditorInfo): InputConnection? {
        val connection = super.onCreateInputConnection(outAttrs) ?: return null
        if (!multiline && !committedOnly && submitAllowed(this)) {
            outAttrs.imeOptions = (outAttrs.imeOptions and EditorInfo.IME_MASK_ACTION.inv()) or EditorInfo.IME_ACTION_GO
        }
        val generation = ++connectionGeneration
        return object : InputConnectionWrapper(connection, false) {
            private fun active() = generation == connectionGeneration && activeInput()

            override fun closeConnection() {
                if (generation == connectionGeneration) ++connectionGeneration
                super.closeConnection()
            }

            override fun commitText(text: CharSequence?, newCursorPosition: Int): Boolean {
                if (!active()) return false
                if (!multiline && !committedOnly && text != null && text.toString() == "\n" && submitAllowed(this@InlineInput)) {
                    triggerSubmit()
                    return true
                }
                return super.commitText(text, newCursorPosition).also { if (it && committedOnly) postChanges() }
            }

            @RequiresApi(33)
            override fun commitText(text: CharSequence, newCursorPosition: Int, textAttribute: TextAttribute?): Boolean {
                if (!active()) return false
                if (!multiline && !committedOnly && text.toString() == "\n" && submitAllowed(this@InlineInput)) {
                    triggerSubmit()
                    return true
                }
                return super.commitText(text, newCursorPosition, textAttribute).also { if (it && committedOnly) postChanges() }
            }

            override fun finishComposingText(): Boolean {
                if (!active()) return false
                return super.finishComposingText().also { if (it && committedOnly) postChanges() }
            }

            private fun emptyAtRemoteBoundary() = length() == 0 && backspaceCaret() == 0

            override fun getTextBeforeCursor(n: Int, flags: Int): CharSequence? {
                if (!active()) return null
                if (n > 0 && emptyAtRemoteBoundary()) return REMOTE_BOUNDARY.toString()
                return super.getTextBeforeCursor(n, flags)
            }

            @RequiresApi(31)
            override fun getSurroundingText(beforeLength: Int, afterLength: Int, flags: Int): SurroundingText? {
                if (!active()) return null
                if (beforeLength > 0 && afterLength >= 0 && emptyAtRemoteBoundary()) {
                    return SurroundingText(REMOTE_BOUNDARY.toString(), 1, 1, -1)
                }
                return super.getSurroundingText(beforeLength, afterLength, flags)
            }

            override fun deleteSurroundingText(beforeLength: Int, afterLength: Int): Boolean =
                deleteAround(beforeLength, afterLength, codePoints = false) {
                    super.deleteSurroundingText(beforeLength, afterLength.coerceAtMost(length()))
                }

            override fun deleteSurroundingTextInCodePoints(beforeLength: Int, afterLength: Int): Boolean =
                deleteAround(beforeLength, afterLength, codePoints = true) {
                    super.deleteSurroundingTextInCodePoints(beforeLength, afterLength)
                }

            private fun deleteAround(before: Int, after: Int, codePoints: Boolean, apply: () -> Boolean): Boolean {
                if (!active() || before < 0 || after < 0) return false
                val caret = backspaceCaret()
                val editable = text
                if (after != 0 || caret == null || editable == null || before == 0) return apply()
                val localCount = if (codePoints) Character.codePointCount(editable, 0, caret) else caret
                val extra = before - localCount
                if (extra !in 1..InlineField.MAX_BACKSPACE) return apply()
                if (caret == 0) {
                    // Nothing local precedes the caret; do not depend on EditText returning true
                    // for a zero-length local deletion before forwarding the Mac Backspace.
                    publish(extra)
                    return true
                }
                if (!Charsets.UTF_8.newEncoder().canEncode(editable.subSequence(0, caret))) return apply()
                val remaining = editable.substring(caret)
                val accepted = apply()
                // The native call must have consumed the local portion exactly once. A malformed
                // code-point range, selection or active composition cannot reach the Mac prefix.
                if (accepted && text?.toString() == remaining && active() && backspaceCaret() == 0) publish(extra)
                return accepted
            }

            @RequiresApi(34)
            override fun replaceText(
                start: Int, end: Int, text: CharSequence, newCursorPosition: Int,
                textAttribute: TextAttribute?,
            ): Boolean {
                if (!active()) return false
                if (emptyAtRemoteBoundary() && start == 0 && end == 1) {
                    publish(backspaces = 1)
                    return if (text.isEmpty()) true else super.commitText(text, newCursorPosition)
                }
                return super.replaceText(start, end, text, newCursorPosition, textAttribute)
            }

            override fun sendKeyEvent(event: KeyEvent): Boolean {
                if (!active()) return false
                if (event.keyCode == KeyEvent.KEYCODE_ENTER && event.hasNoModifiers()) {
                    if (committedOnly) return true
                    if (!multiline && submitAllowed(this@InlineInput)) {
                        return when (event.action) {
                            KeyEvent.ACTION_DOWN -> { triggerSubmit(); true }
                            KeyEvent.ACTION_UP -> true
                            else -> false
                        }
                    }
                }
                if (event.keyCode == KeyEvent.KEYCODE_DEL && event.hasNoModifiers()) {
                    return when (event.action) {
                        KeyEvent.ACTION_DOWN -> onKeyDown(event.keyCode, event)
                        KeyEvent.ACTION_UP -> true
                        else -> false
                    }
                }
                return super.sendKeyEvent(event)
            }
        }
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        if (keyCode == KeyEvent.KEYCODE_ENTER && event.hasNoModifiers() && !event.isCanceled &&
            !multiline && !committedOnly && submitAllowed(this)) {
            triggerSubmit()
            return true
        }
        if (keyCode == KeyEvent.KEYCODE_DEL && event.hasNoModifiers() && !event.isCanceled && backspaceCaret() == 0) {
            publish(backspaces = 1)
            return true
        }
        return super.onKeyDown(keyCode, event)
    }

    override fun onDraw(canvas: Canvas) = Unit
}
