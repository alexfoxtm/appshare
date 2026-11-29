package sill.android

import android.app.AlertDialog
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.InsetDrawable
import android.graphics.drawable.RippleDrawable
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.net.Uri
import android.text.InputType
import android.util.TypedValue
import android.view.Gravity
import android.view.KeyCharacterMap
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.view.accessibility.AccessibilityNodeInfo
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.HorizontalScrollView
import android.widget.ImageButton
import android.widget.LinearLayout
import android.widget.PopupMenu
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import androidx.core.view.WindowCompat
import com.termux.terminal.KeyHandler
import com.termux.terminal.TerminalEmulator
import com.termux.terminal.TerminalOutput
import com.termux.terminal.TextStyle
import com.termux.view.TerminalRenderer
import sill.protocol.DesignTokens
import sill.protocol.MacTerminal
import sill.protocol.Session
import java.util.UUID
import kotlin.math.ceil
import kotlin.math.roundToInt

/** One pane, one request on one exact connection. All view and emulator work runs on the main thread. */
internal class MacTerminalPane(
    context: Context,
    val session: Session,
    private val onFinished: (MacTerminalPane, MacTerminal.EndReason?) -> Unit,
) : LinearLayout(context) {
    private val requestId = UUID.randomUUID()
    private val main = Handler(Looper.getMainLooper())
    private val keys = LinearLayout(context)
    private val rail = HorizontalScrollView(context).apply {
        isHorizontalScrollBarEnabled = true
        isScrollbarFadingEnabled = true
        layoutDirection = View.LAYOUT_DIRECTION_LTR
        addView(keys)
    }
    private val endLabel = TextView(context).apply {
        gravity = Gravity.CENTER_VERTICAL
        text = "Session ended"
        setTextColor(DesignTokens.Neutral.SUPPORTING)
        accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
        setPadding(dp(DesignTokens.Layout.GUTTER_DP), 0, dp(DesignTokens.Layout.GUTTER_DP), 0)
        visibility = GONE
    }
    private val keyboardButton: ImageButton
    private val terminal = TerminalDisplay(context)
    private val target = dp(DesignTokens.MinTarget.ANDROID)
    private var requestedSize: MacTerminal.Size? = null
    private var sentSize: MacTerminal.Size? = null
    private var opened = false
    private var closed = false
    private var control = false
    private val controlKey: Button
    private val outputLock = Any()
    private val output = ArrayDeque<ByteArray>()
    private var outputBytes = 0
    private var outputPosted = false
    private var outputOverflow = false
    private var acceptsOutput = true
    private var textDialog: AlertDialog? = null
    private var textMenu: PopupMenu? = null
    private var menuWorkspace: Rect? = null
    private var dialogWorkspace: Rect? = null
    private var dialogFillsWorkspace = false

    private val flushOutput = Runnable { drainOutput() }
    private val openTimeout = Runnable {
        if (!opened && !closed) onFinished(this, MacTerminal.EndReason.FAILURE)
    }

    init {
        orientation = VERTICAL
        isClickable = true
        setBackgroundColor(DesignTokens.Neutral.CANVAS)
        accessibilityPaneTitle = "Terminal"
        val header = LinearLayout(context).apply {
            gravity = Gravity.CENTER_VERTICAL
            setBackgroundColor(DesignTokens.Neutral.SURFACE)
        }
        val headerActionInset = dp(DesignTokens.Space.SM_DP)
        val close = Button(context).apply {
            text = "Close"
            isAllCaps = false
            isSingleLine = true
            contentDescription = "Close Terminal and return to AppShare"
            setTextColor(DesignTokens.Neutral.TEXT)
            background = RippleDrawable(ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY), null, null)
            setPadding(headerActionInset, 0, headerActionInset, 0)
            setOnClickListener { onFinished(this@MacTerminalPane, null) }
        }
        val title = TextView(context).apply {
            text = "Terminal"
            textSize = 16f
            gravity = Gravity.CENTER
            setTypeface(typeface, Typeface.BOLD)
            setTextColor(DesignTokens.Neutral.TEXT)
            isAccessibilityHeading = true
        }
        val closeTextWidth = ceil(close.paint.measureText(close.text.toString())).toInt()
        val headerActionWidth = maxOf(target, closeTextWidth) + 2 * headerActionInset
        close.gravity = Gravity.START or Gravity.CENTER_VERTICAL
        header.addView(close, LayoutParams(2 * headerActionWidth, target))
        header.addView(title, LayoutParams(0, target, 1f))
        addView(header, LayoutParams(LayoutParams.MATCH_PARENT, target + 2 * dp(DesignTokens.Space.XS_DP)))
        addView(terminal, LayoutParams(LayoutParams.MATCH_PARENT, 0, 1f))
        val bar = LinearLayout(context).apply {
            gravity = Gravity.CENTER_VERTICAL
            setBackgroundColor(DesignTokens.Neutral.SURFACE)
        }
        bar.addView(rail, LayoutParams(0, target, 1f))
        bar.addView(endLabel, LayoutParams(0, target, 1f))
        addKey("Paste", "Paste into Terminal") { pasteClipboard() }
        addKey("Select", "Select Terminal text") { selectText() }
        controlKey = addKey("Ctrl", "Control") {
            control = !control
            updateControl()
            terminal.requestFocus()
        }
        addKey("Esc", "Escape") { terminal.specialKey(KeyEvent.KEYCODE_ESCAPE) }
        addKey("Tab", "Tab") { terminal.specialKey(KeyEvent.KEYCODE_TAB) }
        addKey("↑", "Up arrow") { terminal.specialKey(KeyEvent.KEYCODE_DPAD_UP) }
        addKey("↓", "Down arrow") { terminal.specialKey(KeyEvent.KEYCODE_DPAD_DOWN) }
        addKey("←", "Left arrow") { terminal.specialKey(KeyEvent.KEYCODE_DPAD_LEFT) }
        addKey("→", "Right arrow") { terminal.specialKey(KeyEvent.KEYCODE_DPAD_RIGHT) }
        addKey("Shift+Tab", "Shift Tab") {
            terminal.specialKey(KeyEvent.KEYCODE_TAB, KeyHandler.KEYMOD_SHIFT)
        }
        addKey("Ctrl-C", "Control C") { terminal.symbolKey("\u0003") }
        for ((symbol, description) in shellSymbols) {
            addKey(symbol, description) { terminal.symbolKey(symbol) }
        }
        addKey("Home", "Home") { terminal.specialKey(KeyEvent.KEYCODE_MOVE_HOME) }
        addKey("End", "End") { terminal.specialKey(KeyEvent.KEYCODE_MOVE_END) }
        addKey("PgUp", "Page Up") { terminal.specialKey(KeyEvent.KEYCODE_PAGE_UP) }
        addKey("PgDn", "Page Down") { terminal.specialKey(KeyEvent.KEYCODE_PAGE_DOWN) }
        for (number in 1..12) {
            addKey("F$number", "F$number") { terminal.specialKey(KeyEvent.KEYCODE_F1 + number - 1) }
        }
        fun action(glyph: ViewerGlyph, label: String, click: (View) -> Unit): ImageButton {
            val button = ImageButton(context).apply {
                contentDescription = label
                tooltipText = label
                background = RippleDrawable(ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY), null, null)
                scaleType = android.widget.ImageView.ScaleType.CENTER
                setImageDrawable(ViewerIcon(glyph, dp(DesignTokens.Space.XL_DP)))
                setOnClickListener { click(it) }
            }
            header.addView(button, LayoutParams(headerActionWidth, target))
            return button
        }
        keyboardButton = action(ViewerGlyph.KEYBOARD, "Toggle Terminal keyboard") {
            if (!terminal.hideKeyboard()) terminal.showKeyboard()
        }
        action(ViewerGlyph.MORE, "Terminal text actions") { showTextActions(it) }
        addView(bar, LayoutParams(LayoutParams.MATCH_PARENT, target))
        updateControl()
        terminal.requestFocus()
    }

    private fun addKey(label: String, description: String, click: () -> Unit) = Button(context).apply {
        text = label
        contentDescription = description
        isAllCaps = false
        textSize = 13f
        setTextColor(DesignTokens.Neutral.TEXT)
        background = keyBackground()
        val inset = dp(DesignTokens.Space.SM_DP)
        setPadding(inset, 0, inset, 0)
        minWidth = target
        minimumWidth = target
        isSingleLine = true
        setOnClickListener { click() }
        keys.addView(this, LayoutParams(LayoutParams.WRAP_CONTENT, target))
    }

    private fun updateControl() {
        controlKey.isSelected = control
        controlKey.stateDescription = if (control) "On for next key" else "Off"
        controlKey.setTextColor(if (control) DesignTokens.Neutral.ON_ACTION else DesignTokens.Neutral.TEXT)
        controlKey.background = keyBackground(armed = control)
    }

    private fun keyBackground(armed: Boolean = false): RippleDrawable {
        val face = GradientDrawable().apply {
            setColor(if (armed) DesignTokens.Neutral.ACTION else DesignTokens.Neutral.CONTROL)
            cornerRadius = dp(DesignTokens.Layout.CONTROL_RADIUS_DP).toFloat()
        }
        val press = if (armed) DesignTokens.withAlpha(DesignTokens.Neutral.ON_ACTION, 0.14f)
            else DesignTokens.State.PRESS_OVERLAY
        return RippleDrawable(ColorStateList.valueOf(press), InsetDrawable(face, dp(2)), null)
    }

    fun hardwareKey(event: KeyEvent) = terminal.handleKey(event)

    fun hideKeyboard() = terminal.hideKeyboard()

    fun isCurrent() = requestedSize == null || session.isMacTerminalCurrent(requestId)

    /** Called on the reader. Keep a single pending UI drain and cap undrawn terminal bytes. */
    fun receive(event: MacTerminal.Event) {
        if (event.id != requestId) return
        when (event) {
            is MacTerminal.Event.Opened -> main.post {
                if (!closed && isCurrent()) {
                    opened = true
                    terminal.contentDescription = "Terminal"
                    terminal.invalidate()
                    main.removeCallbacks(openTimeout)
                    flushSize()
                }
            }
            is MacTerminal.Event.Output -> synchronized(outputLock) {
                if (!acceptsOutput || outputOverflow) return
                if (outputBytes + event.bytes.size > MAX_QUEUED_OUTPUT) {
                    outputOverflow = true
                    output.clear()
                    outputBytes = 0
                } else {
                    output.addLast(event.bytes)
                    outputBytes += event.bytes.size
                }
                if (!outputPosted) {
                    outputPosted = true
                    main.postDelayed(flushOutput, FRAME_DELAY_MS)
                }
            }
            is MacTerminal.Event.Ended -> main.post {
                if (closed) return@post
                if (event.reason == MacTerminal.EndReason.EXITED && opened && isCurrent()) {
                    terminal.hideKeyboard()
                    rail.visibility = GONE
                    keyboardButton.visibility = INVISIBLE
                    endLabel.visibility = VISIBLE
                } else onFinished(this, event.reason)
            }
        }
    }

    fun retire() {
        closed = true
        opened = false
        textDialog?.dismiss()
        textDialog = null
        textMenu?.dismiss()
        textMenu = null
        synchronized(outputLock) {
            acceptsOutput = false
            output.clear()
            outputBytes = 0
            main.removeCallbacks(flushOutput)
        }
        main.removeCallbacks(openTimeout)
        terminal.hideKeyboard()
        terminal.retireInput()
        session.closeMacTerminal(requestId)
    }

    private fun drainOutput() {
        if (closed || !isCurrent()) return
        val batch = synchronized(outputLock) {
            if (outputOverflow) null else buildList<ByteArray> {
                var total = 0
                while (output.isNotEmpty() && total < OUTPUT_PER_FRAME) {
                    val bytes = output.removeFirst()
                    total += bytes.size
                    add(bytes)
                }
                outputBytes -= total
                outputPosted = output.isNotEmpty()
                if (outputPosted) main.postDelayed(flushOutput, FRAME_DELAY_MS)
            }
        }
        if (batch == null) onFinished(this, MacTerminal.EndReason.FAILURE)
        else if (opened) terminal.append(batch)
    }

    private fun setSize(size: MacTerminal.Size) {
        if (closed || size == requestedSize) return
        requestedSize = size
        if (sentSize == null) {
            if (!session.openMacTerminal(requestId, size)) {
                onFinished(this, MacTerminal.EndReason.UNAVAILABLE)
                return
            }
            sentSize = size
            main.postDelayed(openTimeout, OPEN_TIMEOUT_MS)
        } else flushSize()
    }

    private fun flushSize() {
        val size = requestedSize ?: return
        if (!opened || size == sentSize || session.hasMacTerminalExited(requestId)) return
        if (session.resizeMacTerminal(requestId, size)) sentSize = size
        else if (!session.hasMacTerminalExited(requestId)) onFinished(this, MacTerminal.EndReason.UNAVAILABLE)
    }

    private fun write(bytes: ByteArray) {
        if (opened && !closed && !session.inputMacTerminal(requestId, bytes) && !session.hasMacTerminalExited(requestId)) {
            onFinished(this, MacTerminal.EndReason.FAILURE)
        }
    }

    private fun textActionsAllowed() = opened && !closed && isCurrent()

    private fun notice(message: String) = Toast.makeText(context, message, Toast.LENGTH_SHORT).show()

    private fun copyText(text: String) {
        if (!textActionsAllowed()) return
        if (text.isEmpty()) { notice("No text to copy."); return }
        context.getSystemService(ClipboardManager::class.java)?.setPrimaryClip(ClipData.newPlainText("Terminal", text))
    }

    private fun showTextActions(anchor: View) {
        if (!textActionsAllowed()) return
        textMenu?.dismiss()
        menuWorkspace = workspaceBounds()
        textMenu = PopupMenu(context, anchor).apply {
            menu.add("Select Text…").setOnMenuItemClickListener { selectText(); true }
            menu.add("Copy Line").setOnMenuItemClickListener { copyText(terminal.lineAtCursor()); true }
            menu.add("Paste").apply {
                isEnabled = !session.hasMacTerminalExited(requestId)
                setOnMenuItemClickListener { pasteClipboard(); true }
            }
            menu.add("Links…").setOnMenuItemClickListener { chooseLink(); true }
            setOnDismissListener {
                if (textMenu === this) { textMenu = null; menuWorkspace = null }
            }
            show()
        }
    }

    private fun workspaceBounds(): Rect {
        val position = IntArray(2)
        getLocationOnScreen(position)
        val workspace = Rect(position[0] + paddingLeft, position[1] + paddingTop,
            position[0] + width - paddingRight, position[1] + height - paddingBottom)
        val visible = Rect()
        getWindowVisibleDisplayFrame(visible)
        if (!workspace.intersect(visible)) workspace.setEmpty()
        return workspace
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        super.onLayout(changed, l, t, r, b)
        if (menuWorkspace != null && menuWorkspace != workspaceBounds()) textMenu?.dismiss()
        if (dialogWorkspace != null && dialogWorkspace != workspaceBounds()) {
            textMenu?.dismiss()
            textDialog?.let { positionDialog(it) }
        }
    }

    private fun showDialog(dialog: AlertDialog, fullWorkspace: Boolean = false) {
        if (!textActionsAllowed()) return
        val workspace = workspaceBounds()
        if (workspace.isEmpty) return
        textDialog?.dismiss()
        textDialog = dialog
        dialogWorkspace = workspace
        dialogFillsWorkspace = fullWorkspace
        dialog.setOnDismissListener {
            if (textDialog === dialog) { textDialog = null; dialogWorkspace = null }
        }
        dialog.show()
        positionDialog(dialog)
    }

    private fun positionDialog(dialog: AlertDialog) {
        val workspace = workspaceBounds()
        if (workspace.isEmpty) { dialog.dismiss(); return }
        dialogWorkspace = workspace
        dialog.window?.let { window ->
            WindowCompat.setDecorFitsSystemWindows(window, false)
            window.addFlags(WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN)
            val dialogWidth = minOf(workspace.width(), dp(560))
            window.decorView.measure(MeasureSpec.makeMeasureSpec(dialogWidth, MeasureSpec.EXACTLY),
                MeasureSpec.makeMeasureSpec(workspace.height(), MeasureSpec.AT_MOST))
            val dialogHeight = if (dialogFillsWorkspace) workspace.height()
                else window.decorView.measuredHeight.coerceAtMost(workspace.height())
            val attributes = window.attributes
            attributes.gravity = Gravity.TOP or Gravity.LEFT
            attributes.x = workspace.left + (workspace.width() - dialogWidth) / 2
            attributes.y = workspace.top + (workspace.height() - dialogHeight) / 2
            attributes.width = dialogWidth
            attributes.height = dialogHeight
            window.attributes = attributes
        }
    }

    private fun selectText() {
        if (!textActionsAllowed()) return
        terminal.hideKeyboard()
        val content = terminal.transcript()
        if (content.isEmpty()) { notice("Terminal has no text to select."); return }
        val text = TextView(context).apply {
            textSize = 14f
            typeface = Typeface.MONOSPACE
            setTextColor(DesignTokens.Neutral.TEXT)
            setBackgroundColor(DesignTokens.Neutral.CANVAS)
            val inset = dp(DesignTokens.Layout.GUTTER_DP)
            setPadding(inset, inset, inset, inset)
            setTextIsSelectable(true)
            text = content
        }
        val scroll = ScrollView(context).apply { addView(text) }
        showDialog(AlertDialog.Builder(context).setTitle("Select Terminal Text")
            .setView(scroll).setPositiveButton("Done", null).create(), fullWorkspace = true)
    }

    private fun chooseLink() {
        if (!textActionsAllowed()) return
        val urls = TerminalTextActions.links(terminal.transcript()).asReversed()
        if (urls.isEmpty()) { notice("No web links in Terminal yet."); return }
        showDialog(AlertDialog.Builder(context).setTitle("Terminal Links")
            .setItems(urls.toTypedArray()) { _, index -> showLinkActions(urls[index]) }
            .setNegativeButton("Cancel", null).create())
    }

    private fun showLinkActions(text: String) {
        if (!textActionsAllowed()) return
        val url = TerminalTextActions.webUrl(text) ?: return
        showDialog(AlertDialog.Builder(context).setTitle("Open in Browser?")
            .setMessage("$url\n\nOpening this link leaves AppShare and ends this Terminal session.")
            .setPositiveButton("Open Link") { _, _ -> openLink(url) }
            .setNeutralButton("Copy Link") { _, _ -> copyText(url) }
            .setNegativeButton("Cancel", null).create())
    }

    private fun openLink(url: String) {
        if (!textActionsAllowed() || TerminalTextActions.webUrl(url) == null) return
        try { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addCategory(Intent.CATEGORY_BROWSABLE)) }
        catch (_: ActivityNotFoundException) { notice("No browser is available to open this link.") }
        catch (_: SecurityException) { notice("This device didn’t allow opening the link.") }
    }

    private fun pasteClipboard() {
        if (!textActionsAllowed() || session.hasMacTerminalExited(requestId)) return
        val raw = context.getSystemService(ClipboardManager::class.java)?.primaryClip
            ?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.text
        if (raw.isNullOrEmpty()) { notice("Clipboard has no text to paste."); return }
        val paste = TerminalTextActions.pasteText(raw)
        if (paste == null) {
            notice(if (raw.toString().toByteArray(Charsets.UTF_8).size > TerminalTextActions.MAX_PASTE_BYTES)
                "Paste up to 16 KB of text at a time." else "Clipboard has no text to paste.")
            return
        }
        if ('\n' in paste || '\r' in paste) {
            showDialog(AlertDialog.Builder(context).setTitle("Paste Multiple Lines?")
                .setMessage("Pasting line breaks can run commands in Terminal.")
                .setPositiveButton("Paste") { _, _ -> terminal.paste(paste) }
                .setNegativeButton("Cancel", null).create())
        } else terminal.paste(paste)
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).roundToInt()

    private inner class TerminalDisplay(context: Context) : View(context) {
        private var renderer = terminalRenderer()
        private val inset get() = dp(DesignTokens.Space.SM_DP)
        private val statusPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = DesignTokens.Neutral.SUPPORTING
            textSize = dp(14).toFloat()
        }
        private var engine: TerminalEmulator? = null
        private var input: BaseInputConnection? = null
        private var historyRow = 0
        private var scrollRemainder = 0f
        private var touchY = 0f
        private var dragged = false
        private var longPressed = false
        private var accent = 0
        private val showSelection = Runnable {
            if (!closed && isCurrent()) {
                longPressed = true
                selectText()
            }
        }

        private val terminalOutput = object : TerminalOutput() {
            override fun write(data: ByteArray, offset: Int, count: Int) {
                this@MacTerminalPane.write(data.copyOfRange(offset, offset + count))
            }
            override fun titleChanged(oldTitle: String?, newTitle: String?) = Unit
            override fun onBell() = Unit
            override fun onColorsChanged() = Unit
        }

        init {
            isFocusableInTouchMode = true
            isClickable = true
            setBackgroundColor(DesignTokens.Neutral.CANVAS)
            contentDescription = "Connecting to Terminal"
            accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
        }

        private val updateSize = Runnable {
            if (closed || width <= 2 * inset || height <= 2 * inset || !isAttachedToWindow) return@Runnable
            val columns = ((width - 2 * inset) / renderer.fontWidth).toInt().coerceIn(2, 360)
            val lineHeight = renderer.fontLineSpacing
            val rows = ((height - 2 * inset) / lineHeight).coerceIn(2, 120)
            val size = MacTerminal.Size(columns, rows)
            val cellWidth = renderer.fontWidth.roundToInt().coerceAtLeast(1)
            val current = engine
            if (current == null) {
                engine = TerminalEmulator(terminalOutput, columns, rows, cellWidth, lineHeight, 2000,
                    DesignTokens.Neutral.TEXT, DesignTokens.Neutral.CANVAS)
            } else {
                current.resize(columns, rows, cellWidth, lineHeight)
                historyRow = historyRow.coerceIn(-current.screen.activeTranscriptRows, 0)
            }
            setSize(size)
            invalidate()
        }

        private fun terminalRenderer(): TerminalRenderer {
            val size = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, 14f, resources.displayMetrics)
            return TerminalRenderer(size.roundToInt().coerceAtLeast(1), Typeface.MONOSPACE)
        }

        override fun onConfigurationChanged(newConfig: Configuration) {
            super.onConfigurationChanged(newConfig)
            renderer = terminalRenderer()
            statusPaint.textSize = dp(14).toFloat()
            removeCallbacks(updateSize)
            post(updateSize)
        }

        override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
            removeCallbacks(updateSize)
            post(updateSize)
        }

        override fun onDraw(canvas: Canvas) {
            if (closed || !isCurrent()) return
            if (!opened) {
                canvas.drawText("Connecting…", inset.toFloat(), inset - statusPaint.ascent(), statusPaint)
                return
            }
            val current = engine ?: return
            canvas.drawColor(current.mColors.mCurrentColors[TextStyle.COLOR_INDEX_BACKGROUND])
            val save = canvas.save()
            canvas.clipRect(inset, inset, width - inset, height - inset)
            canvas.translate(inset.toFloat(), inset.toFloat())
            renderer.render(current, canvas, historyRow, -1, -2, -1, -1)
            canvas.restoreToCount(save)
        }

        fun append(output: List<ByteArray>) {
            val current = engine ?: return
            val alt = current.isAlternateBufferActive
            current.clearScrollCounter()
            for (data in output) {
                if (closed || !isCurrent()) return
                try {
                    current.append(data, data.size)
                } catch (_: RuntimeException) {
                    onFinished(this@MacTerminalPane, MacTerminal.EndReason.FAILURE)
                    return
                }
            }
            val count = current.scrollCounter
            historyRow = when {
                alt != current.isAlternateBufferActive || current.isAlternateBufferActive -> 0
                historyRow == 0 -> 0
                else -> (historyRow - count).coerceIn(-current.screen.activeTranscriptRows, 0)
            }
            invalidate()
        }

        private fun scrollHistory(rows: Int): Boolean {
            val history = engine?.screen?.activeTranscriptRows ?: 0
            val next = (historyRow + rows).coerceIn(-history, 0)
            if (historyRow == next) return false
            historyRow = next
            invalidate()
            return true
        }

        override fun onTouchEvent(event: MotionEvent): Boolean {
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    touchY = event.y
                    scrollRemainder = 0f
                    dragged = false
                    longPressed = false
                    postDelayed(showSelection, android.view.ViewConfiguration.getLongPressTimeout().toLong())
                }
                MotionEvent.ACTION_MOVE -> {
                    if (longPressed) return true
                    if (!dragged && kotlin.math.abs(event.y - touchY) <
                        android.view.ViewConfiguration.get(context).scaledTouchSlop) return true
                    dragged = true
                    removeCallbacks(showSelection)
                    scrollRemainder += (touchY - event.y) / renderer.fontLineSpacing
                    touchY = event.y
                    val lines = scrollRemainder.toInt()
                    scrollRemainder -= lines
                    scrollHistory(lines)
                }
                MotionEvent.ACTION_UP -> {
                    removeCallbacks(showSelection)
                    if (!dragged && !longPressed) performClick()
                }
                MotionEvent.ACTION_CANCEL -> removeCallbacks(showSelection)
            }
            return true
        }

        override fun onGenericMotionEvent(event: MotionEvent): Boolean {
            if (event.action == MotionEvent.ACTION_SCROLL) {
                scrollHistory((-3 * event.getAxisValue(MotionEvent.AXIS_VSCROLL)).roundToInt())
                return true
            }
            return super.onGenericMotionEvent(event)
        }

        override fun performClick(): Boolean {
            super.performClick()
            showKeyboard()
            return true
        }

        override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
            super.onInitializeAccessibilityNodeInfo(info)
            info.isScrollable = true
            info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_BACKWARD)
            info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_FORWARD)
        }

        override fun performAccessibilityAction(action: Int, arguments: Bundle?): Boolean =
            when (action) {
                AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD -> scrollHistory(-(requestedSize?.rows ?: 1))
                AccessibilityNodeInfo.ACTION_SCROLL_FORWARD -> scrollHistory(requestedSize?.rows ?: 1)
                else -> super.performAccessibilityAction(action, arguments)
            }

        fun showKeyboard() {
            if (closed || !hasWindowFocus() || session.hasMacTerminalExited(requestId)) return
            requestFocus()
            context.getSystemService(InputMethodManager::class.java)?.showSoftInput(this, InputMethodManager.SHOW_IMPLICIT)
        }

        fun hideKeyboard(): Boolean {
            if (rootWindowInsets?.isVisible(android.view.WindowInsets.Type.ime()) != true) return false
            context.getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(windowToken, 0)
            return true
        }

        fun retireInput() {
            input = null
            engine = null
            removeCallbacks(updateSize)
            removeCallbacks(showSelection)
            if (hasFocus() && windowToken != null) {
                context.getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(windowToken, 0)
            }
            clearFocus()
        }

        override fun onWindowFocusChanged(hasWindowFocus: Boolean) {
            super.onWindowFocusChanged(hasWindowFocus)
            if (hasWindowFocus) {
                if (hasFocus() && !closed) context.getSystemService(InputMethodManager::class.java)?.restartInput(this)
            } else {
                input?.closeConnection()
                input = null
                accent = 0
                consumeControl()
            }
        }

        override fun onCheckIsTextEditor() = !closed && hasWindowFocus() && !session.hasMacTerminalExited(requestId)

        override fun onCreateInputConnection(info: EditorInfo): BaseInputConnection? {
            if (!onCheckIsTextEditor()) return null
            info.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD or
                InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            info.imeOptions = EditorInfo.IME_FLAG_NO_FULLSCREEN or EditorInfo.IME_FLAG_NO_EXTRACT_UI or
                EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
            info.initialSelStart = 0
            info.initialSelEnd = 0
            return object : BaseInputConnection(this, true) {
                private fun current() = input === this && !closed && hasFocus() && hasWindowFocus()
                    && !session.hasMacTerminalExited(requestId)

                override fun commitText(text: CharSequence?, newCursorPosition: Int): Boolean {
                    if (current()) {
                        editable?.clear()
                        sendText(text?.toString().orEmpty())
                    }
                    return true
                }

                override fun setComposingText(text: CharSequence?, newCursorPosition: Int): Boolean =
                    !current() || super.setComposingText(text, newCursorPosition)

                override fun finishComposingText(): Boolean {
                    if (!current()) return true
                    val text = editable?.toString().orEmpty()
                    super.finishComposingText()
                    editable?.clear()
                    sendText(text)
                    return true
                }

                override fun deleteSurroundingText(beforeLength: Int, afterLength: Int): Boolean {
                    if (!current()) return true
                    if (editable?.isNotEmpty() == true) return super.deleteSurroundingText(beforeLength, afterLength)
                    repeat(beforeLength.coerceIn(0, 64)) { specialKey(KeyEvent.KEYCODE_DEL) }
                    repeat(afterLength.coerceIn(0, 64)) { specialKey(KeyEvent.KEYCODE_FORWARD_DEL) }
                    return true
                }

                override fun deleteSurroundingTextInCodePoints(beforeLength: Int, afterLength: Int): Boolean {
                    if (current() && editable?.isNotEmpty() == true) {
                        return super.deleteSurroundingTextInCodePoints(beforeLength, afterLength)
                    }
                    return deleteSurroundingText(beforeLength, afterLength)
                }

                override fun sendKeyEvent(event: KeyEvent): Boolean {
                    if (current()) handleKey(event)
                    return true
                }

                override fun performEditorAction(actionCode: Int): Boolean {
                    if (current()) specialKey(KeyEvent.KEYCODE_ENTER)
                    return true
                }

                override fun closeConnection() {
                    if (input === this) input = null
                    editable?.clear()
                    super.closeConnection()
                }
            }.also { input = it }
        }

        fun specialKey(code: Int, modifiers: Int = 0) {
            if (!hasWindowFocus() || session.hasMacTerminalExited(requestId)) return
            requestFocus()
            sendSpecial(code, modifiers or if (control) KeyHandler.KEYMOD_CTRL else 0)
            consumeControl()
        }

        fun symbolKey(symbol: String) {
            if (!opened || closed || !hasWindowFocus() || session.hasMacTerminalExited(requestId)) return
            requestFocus()
            sendText(symbol)
        }

        fun transcript(): String {
            if (!textActionsAllowed()) return ""
            val current = engine ?: return ""
            return current.screen.getSelectedText(0, -current.screen.activeTranscriptRows,
                current.mColumns, current.mRows, true, true)
        }

        fun lineAtCursor(): String {
            if (!textActionsAllowed()) return ""
            val current = engine ?: return ""
            val row = current.cursorRow
            return current.screen.getSelectedText(0, row, current.mColumns, row, true, true)
        }

        fun paste(text: String) {
            if (!textActionsAllowed() || session.hasMacTerminalExited(requestId)) return
            val current = engine ?: return
            consumeControl()
            historyRow = 0
            // Termux applies bracketed paste when the current shell requests it.
            current.paste(text)
            invalidate()
            showKeyboard()
        }

        private fun sendSpecial(code: Int, modifiers: Int): Boolean {
            val current = engine ?: return false
            val sequence = KeyHandler.getCode(code, modifiers,
                current.isCursorKeysApplicationMode, current.isKeypadApplicationMode) ?: return false
            writeKey(sequence)
            return true
        }

        fun handleKey(event: KeyEvent) {
            if (!opened || closed || !hasWindowFocus() || session.hasMacTerminalExited(requestId)
                || event.action != KeyEvent.ACTION_DOWN) return
            val ctrl = control || event.isCtrlPressed
            val rightAlt = event.metaState and KeyEvent.META_ALT_RIGHT_ON != 0
            val alt = event.isAltPressed
            var mods = if (ctrl) KeyHandler.KEYMOD_CTRL else 0
            if (alt) mods = mods or KeyHandler.KEYMOD_ALT
            if (event.isShiftPressed) mods = mods or KeyHandler.KEYMOD_SHIFT
            if (event.isNumLockOn) mods = mods or KeyHandler.KEYMOD_NUM_LOCK
            if (sendSpecial(event.keyCode, mods)) {
                consumeControl()
                return
            }
            val ignoredMods = KeyEvent.META_CTRL_MASK or if (rightAlt) KeyEvent.META_ALT_LEFT_ON else KeyEvent.META_ALT_MASK
            var code = event.getUnicodeChar(event.metaState and ignoredMods.inv())
            if (code == 0) return
            if (code and KeyCharacterMap.COMBINING_ACCENT != 0) {
                accent = code and KeyCharacterMap.COMBINING_ACCENT_MASK
                return
            }
            var prefix = if (alt && !rightAlt) "\u001b" else ""
            if (accent != 0) {
                val combined = KeyCharacterMap.getDeadChar(accent, code)
                if (combined != 0) code = combined else prefix += String(Character.toChars(accent))
                accent = 0
            }
            if (ctrl) code = controlCode(code)
            consumeControl()
            writeKey(prefix + String(Character.toChars(code)))
        }

        private fun sendText(text: String) {
            if (text.isEmpty()) return
            // The terminal receives Return as CR. Keep the other committed UTF-8 code points intact.
            val normalized = text.replace("\r\n", "\r").replace('\n', '\r')
            if (control) {
                val first = normalized.codePointAt(0)
                consumeControl()
                writeKey(String(Character.toChars(controlCode(first))) + normalized.substring(Character.charCount(first)))
            } else writeKey(normalized)
        }

        private fun writeKey(text: String) {
            historyRow = 0
            write(text.toByteArray(Charsets.UTF_8))
            invalidate()
        }

        private fun consumeControl() {
            if (control) {
                control = false
                updateControl()
            }
        }

        private fun controlCode(code: Int) = when (code) {
            in 'a'.code..'z'.code -> code - 'a'.code + 1
            in '@'.code..'_'.code -> code and 0x1f
            ' '.code -> 0
            '?'.code -> 127
            else -> code
        }
    }

    private companion object {
        val shellSymbols = listOf(
            "|" to "Pipe", "~" to "Tilde", "/" to "Slash", "-" to "Hyphen",
            "`" to "Backtick", "\\" to "Backslash", "_" to "Underscore", "=" to "Equals",
            "(" to "Left parenthesis", ")" to "Right parenthesis",
            "[" to "Left bracket", "]" to "Right bracket", "{" to "Left brace", "}" to "Right brace",
            "'" to "Single quote", "\"" to "Double quote", "$" to "Dollar sign", "&" to "Ampersand",
            "*" to "Asterisk", "+" to "Plus", "<" to "Less than", ">" to "Greater than",
            ";" to "Semicolon", ":" to "Colon", "@" to "At sign", "#" to "Hash",
            "%" to "Percent", "^" to "Caret", "!" to "Exclamation mark", "?" to "Question mark",
            "." to "Period", "," to "Comma",
        )
        const val FRAME_DELAY_MS = 16L
        const val OPEN_TIMEOUT_MS = 10_000L
        const val OUTPUT_PER_FRAME = 32 * 1024
        const val MAX_QUEUED_OUTPUT = 256 * 1024
    }
}
