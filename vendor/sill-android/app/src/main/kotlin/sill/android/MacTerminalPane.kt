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
import android.text.TextUtils
import android.util.TypedValue
import android.view.ActionMode
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.KeyCharacterMap
import android.view.KeyEvent
import android.view.Menu
import android.view.MenuItem
import android.view.MotionEvent
import android.view.View
import android.view.accessibility.AccessibilityNodeInfo
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.HorizontalScrollView
import android.widget.ImageButton
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import com.termux.terminal.KeyHandler
import com.termux.terminal.TerminalEmulator
import com.termux.terminal.TerminalOutput
import com.termux.terminal.TextStyle
import com.termux.view.TerminalRenderer
import sill.protocol.DesignTokens
import sill.protocol.MacTerminal
import sill.protocol.Session
import java.util.UUID
import kotlin.math.roundToInt

/** One pane, one request on one exact connection. All view and emulator work runs on the main thread. */
internal class MacTerminalPane(
    context: Context,
    val session: Session,
    private val attachment: MacTerminal.Attachment?,
    private val onExited: (MacTerminalPane) -> Unit,
    private val onChangeView: (() -> Unit)? = null,
    private val onFinished: (MacTerminalPane, MacTerminal.EndReason?) -> Unit,
) : LinearLayout(context) {
    private val requestId = UUID.randomUUID()
    private val macName: String
        get() = session.windowList?.macName?.trim()
            ?.takeIf { it.isNotEmpty() && it != "No project" } ?: "Mac"
    private val resumable = session.canResumeMacTerminal()
    val persistent = attachment != null
    private var inputForeground = true
    // The reader queues history before Opened. Delay the normal drain until replay is consumed.
    private var liveOutputReady = !resumable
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
    private val sessionStatus = TextView(context).apply {
        text = if (attachment?.reattach == true) "$macName · Restoring…" else "$macName · Opening…"
        textSize = 12f
        setTextColor(DesignTokens.Neutral.SUPPORTING)
        isSingleLine = true
        ellipsize = TextUtils.TruncateAt.END
        accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
    }
    private val keyboardButton: ImageButton
    private val trashButton: ImageButton
    private var fontSp = DEFAULT_FONT_SP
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
    private var textMenu: AlertDialog? = null
    private var confirmedPaste: String? = null
    private var selectionActions: ActionMode? = null
    private var menuWorkspace: Rect? = null
    private var dialogWorkspace: Rect? = null
    private var dialogFillsWorkspace = false
    private var dialogIsSheet = false

    private val flushOutput = Runnable { drainOutput() }
    private val openTimeout = Runnable {
        if (!opened && !closed) onFinished(this, MacTerminal.EndReason.FAILURE)
    }

    init {
        orientation = VERTICAL
        isClickable = true
        setBackgroundColor(DesignTokens.Neutral.SURFACE)
        accessibilityPaneTitle = "Terminal"
        val header = LinearLayout(context).apply {
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = target + 2 * dp(DesignTokens.Space.XS_DP)
            setBackgroundColor(DesignTokens.Neutral.SURFACE)
            setPadding(dp(DesignTokens.Space.SM_DP), dp(DesignTokens.Space.XS_DP),
                dp(DesignTokens.Space.SM_DP), dp(DesignTokens.Space.XS_DP))
        }
        fun action(parent: LinearLayout, glyph: ViewerGlyph, label: String, click: (View) -> Unit): ImageButton {
            val button = ImageButton(context).apply {
                contentDescription = label
                tooltipText = label
                val face = GradientDrawable().apply {
                    shape = GradientDrawable.OVAL
                    setColor(DesignTokens.Neutral.CONTROL)
                }
                background = RippleDrawable(ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY),
                    InsetDrawable(face, dp(DesignTokens.Space.XS_DP)), null)
                scaleType = android.widget.ImageView.ScaleType.CENTER
                setImageDrawable(ViewerIcon(glyph, dp(DesignTokens.Space.XL_DP)))
                setOnClickListener { click(it) }
            }
            parent.addView(button, LayoutParams(target, target))
            return button
        }
        action(header, ViewerGlyph.BACK,
            if (resumable) "Hide Terminal and keep it running on the Mac" else "Close Terminal and return to AppShare") {
            onFinished(this@MacTerminalPane, null)
        }
        val title = TextView(context).apply {
            text = "Terminal"
            textSize = 18f
            setTypeface(typeface, Typeface.BOLD)
            setTextColor(DesignTokens.Neutral.TEXT)
            isAccessibilityHeading = true
            isSingleLine = true
            ellipsize = TextUtils.TruncateAt.END
        }
        val titleColumn = LinearLayout(context).apply {
            orientation = VERTICAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(DesignTokens.Space.SM_DP), 0, dp(DesignTokens.Space.SM_DP), 0)
            addView(title)
            addView(sessionStatus)
        }
        header.addView(titleColumn, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
        trashButton = action(header, ViewerGlyph.TRASH, "Clear Terminal") { clearTerminal() }
        action(header, ViewerGlyph.MORE, "Terminal actions") { showTextActions(it) }
        addView(header, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        addView(terminal, LayoutParams(LayoutParams.MATCH_PARENT, 0, 1f).apply {
            leftMargin = dp(DesignTokens.Space.SM_DP)
            rightMargin = dp(DesignTokens.Space.SM_DP)
        })
        val bar = LinearLayout(context).apply {
            gravity = Gravity.CENTER_VERTICAL
            setBackgroundColor(DesignTokens.Neutral.SURFACE)
            setPadding(dp(DesignTokens.Space.SM_DP), dp(DesignTokens.Space.XS_DP),
                dp(DesignTokens.Space.SM_DP), dp(DesignTokens.Space.XS_DP))
        }
        rail.minimumHeight = target
        bar.addView(rail, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
        endLabel.minimumHeight = target
        bar.addView(endLabel, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
        addKey("Paste", "Paste into Terminal") { pasteClipboard() }
        addKey("Select", "Select Terminal text") { selectAtCursor() }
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
        keyboardButton = action(bar, ViewerGlyph.KEYBOARD, "Toggle Terminal keyboard") {
            if (!terminal.hideKeyboard()) terminal.showKeyboard()
        }
        addView(bar, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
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
        minHeight = target
        keys.addView(this, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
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

    fun setInputForeground(foreground: Boolean) {
        inputForeground = foreground
        updateInputFocus(hasWindowFocus())
        if (!foreground) {
            confirmedPaste = null
            terminal.hideKeyboard()
            terminal.clearFocus()
            control = false
            updateControl()
        }
    }

    override fun onWindowFocusChanged(hasWindowFocus: Boolean) {
        super.onWindowFocusChanged(hasWindowFocus)
        updateInputFocus(hasWindowFocus)
    }

    private fun updateInputFocus(focused: Boolean) {
        if (closed) return
        session.setMacTerminalInputForeground(inputForeground && focused)
        if (inputForeground && focused) {
            val paste = confirmedPaste ?: return
            confirmedPaste = null
            terminal.paste(paste)
        }
    }

    fun isCurrent() = requestedSize == null || session.isMacTerminalCurrent(requestId)

    /** Called on the reader. Keep a single pending UI drain and cap undrawn terminal bytes. */
    fun receive(event: MacTerminal.Event) {
        if (event.id != requestId) return
        when (event) {
            is MacTerminal.Event.Opened -> {
                val replay = synchronized(outputLock) {
                    if (outputOverflow) null else if (resumable) output.toList().also {
                        output.clear()
                        outputBytes = 0
                    } else emptyList()
                }
                main.post {
                    if (closed || !isCurrent()) return@post
                    if (replay == null) {
                        onFinished(this, MacTerminal.EndReason.FAILURE)
                        return@post
                    }
                    // The emulator can reply to queries as it renders. Keep write() disabled until
                    // all replay is consumed, then process live output with the shell attached.
                    if (replay.isNotEmpty()) terminal.append(replay)
                    opened = true
                    sessionStatus.text = macName
                    terminal.contentDescription = "Terminal"
                    terminal.invalidate()
                    main.removeCallbacks(openTimeout)
                    synchronized(outputLock) {
                        liveOutputReady = true
                        if (outputOverflow || output.isNotEmpty()) scheduleOutputDrain()
                    }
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
                if (liveOutputReady) {
                    scheduleOutputDrain()
                } else {
                    main.removeCallbacks(openTimeout)
                    main.postDelayed(openTimeout, OPEN_TIMEOUT_MS)
                }
            }
            is MacTerminal.Event.Ended -> main.post {
                if (closed) return@post
                if (event.reason == MacTerminal.EndReason.EXITED) onExited(this)
                if (event.reason == MacTerminal.EndReason.EXITED && opened && isCurrent()) {
                    terminal.hideKeyboard()
                    rail.visibility = GONE
                    keyboardButton.visibility = INVISIBLE
                    trashButton.visibility = GONE
                    endLabel.visibility = VISIBLE
                    sessionStatus.text = "$macName · Session ended"
                } else onFinished(this, event.reason)
            }
        }
    }

    private fun scheduleOutputDrain() {
        if (outputPosted) return
        outputPosted = true
        main.postDelayed(flushOutput, FRAME_DELAY_MS)
    }

    fun retire() {
        closed = true
        opened = false
        confirmedPaste = null
        textDialog?.dismiss()
        textDialog = null
        textMenu?.dismiss()
        textMenu = null
        selectionActions?.finish()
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
            if (!session.openMacTerminal(requestId, size, attachment)) {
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
        if (opened && !closed && inputForeground && hasWindowFocus() &&
            !session.inputMacTerminal(requestId, bytes) &&
            !session.hasMacTerminalExited(requestId)) {
            onFinished(this, MacTerminal.EndReason.FAILURE)
        }
    }

    private fun textActionsAllowed() = opened && !closed && inputForeground && isCurrent()

    private fun notice(message: String) = Toast.makeText(context, message, Toast.LENGTH_SHORT).show()

    private fun copyText(text: String) {
        if (!textActionsAllowed()) return
        if (text.isBlank()) { notice("No text to copy."); return }
        if (text.length > 128 * 1024) { notice("Select a smaller range to copy."); return }
        context.getSystemService(ClipboardManager::class.java)?.setPrimaryClip(ClipData.newPlainText("Terminal", text))
    }

    private fun showTextActions(anchor: View) {
        if (!textActionsAllowed()) return
        textMenu?.dismiss()
        val workspace = workspaceBounds()
        if (workspace.isEmpty) return
        menuWorkspace = workspace
        val selecting = terminal.hasSelection()
        val column = LinearLayout(context).apply {
            orientation = VERTICAL
            setPadding(dp(DesignTokens.Space.SM_DP), 0, dp(DesignTokens.Space.SM_DP), dp(DesignTokens.Space.SM_DP))
        }
        var sheet: AlertDialog? = null
        fun action(label: String, enabled: Boolean = true, keep: Boolean = false, run: () -> Unit): Button {
            val row = Button(context).apply {
                text = label
                contentDescription = label
                GalaxyChrome.action(this, GalaxyChrome.Tone.TEXT)
                gravity = Gravity.START or Gravity.CENTER_VERTICAL
                isEnabled = enabled
                setOnClickListener {
                    if (!keep) sheet?.dismiss()
                    if (textActionsAllowed()) run()
                }
            }
            column.addView(row, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
            return row
        }
        if (selecting) action("Copy") { copySelection() }
        else action("Select") { selectAtCursor() }
        action("Copy Line") { copyLine(selecting) }
        action("Select in Transcript…") { selectInTranscript() }
        action("Select All") {
            if (terminal.selectAllText()) post { showSelectionActions() }
        }
        action("Paste", enabled = !session.hasMacTerminalExited(requestId)) { pasteClipboard() }
        action("Links…") { chooseLink() }
        var decrease: Button? = null
        var increase: Button? = null
        fun syncFontActions() {
            decrease?.isEnabled = fontSp > MIN_FONT_SP
            increase?.isEnabled = fontSp < MAX_FONT_SP
        }
        decrease = action("A-", enabled = fontSp > MIN_FONT_SP, keep = true) {
            setFontSize(fontSp - FONT_STEP)
            syncFontActions()
        }
        increase = action("A+", enabled = fontSp < MAX_FONT_SP, keep = true) {
            setFontSize(fontSp + FONT_STEP)
            syncFontActions()
        }
        if (onChangeView != null) action("Change View") { onChangeView?.invoke() }
        if (resumable && !session.hasMacTerminalExited(requestId)) {
            column.addView(View(context).apply { setBackgroundColor(DesignTokens.Neutral.DIVIDER) },
                LayoutParams(LayoutParams.MATCH_PARENT, dp(DesignTokens.Layout.HAIRLINE_DP)).apply {
                    topMargin = dp(DesignTokens.Space.SM_DP)
                    bottomMargin = dp(DesignTokens.Space.SM_DP)
                })
            action("End Terminal…") { confirmEndTerminal() }
        }
        val scroll = ScrollView(context).apply {
            isFillViewport = false
            addView(column)
        }
        val dialog = AlertDialog.Builder(context).setTitle("Terminal actions").setView(scroll).create()
        sheet = dialog
        textMenu = dialog
        dialog.setOnDismissListener {
            if (textMenu === dialog) { textMenu = null; menuWorkspace = null }
            if (!closed && anchor.isAttachedToWindow) anchor.requestFocus()
        }
        GalaxyChrome.show(dialog, sheet = true, anchor = anchor, pane = workspace)
    }

    private fun dismissTextMenu() {
        textMenu?.dismiss()
        selectionActions?.finish()
    }

    private fun showSelectionActions() {
        if (!textActionsAllowed() || !terminal.hasSelection()) return
        textMenu?.dismiss()
        if (selectionActions != null) {
            selectionActions?.invalidateContentRect()
            return
        }
        selectionActions = terminal.startActionMode(object : ActionMode.Callback2() {
            override fun onCreateActionMode(mode: ActionMode, menu: Menu): Boolean {
                var id = 1
                fun action(label: String, primary: Boolean = false, perform: () -> Unit) {
                    menu.add(Menu.NONE, id++, Menu.NONE, label).apply {
                        if (primary) setShowAsAction(MenuItem.SHOW_AS_ACTION_IF_ROOM)
                        setOnMenuItemClickListener { perform(); true }
                    }
                }
                action("Copy", primary = true) { copySelection() }
                action("Copy Line", primary = true) { copyLine(requireSelection = true) }
                if (!session.hasMacTerminalExited(requestId)) {
                    action("Paste", primary = true) { pasteClipboard() }
                }
                action("Select All") {
                    if (terminal.selectAllText()) mode.invalidateContentRect()
                }
                action("Cancel Selection") { terminal.clearSelection() }
                return true
            }

            override fun onPrepareActionMode(mode: ActionMode, menu: Menu) = false
            override fun onActionItemClicked(mode: ActionMode, item: MenuItem) = false

            override fun onGetContentRect(mode: ActionMode, view: View, outRect: Rect) {
                outRect.set(terminal.selectionActionBounds())
            }

            override fun onDestroyActionMode(mode: ActionMode) {
                if (selectionActions === mode) selectionActions = null
            }
        }, ActionMode.TYPE_FLOATING)
    }

    private fun selectAtCursor() {
        if (!textActionsAllowed()) return
        if (terminal.selectAtCursor()) showSelectionActions()
        else notice("Terminal has no text to select.")
    }

    private fun copySelection() {
        if (!textActionsAllowed()) return
        val text = terminal.selectedText()
        terminal.clearSelection()
        if (text == null) notice("Selection is no longer on this screen.")
        else copyText(text)
    }

    private fun copyLine(requireSelection: Boolean) {
        if (!textActionsAllowed()) return
        val line = terminal.lineForCopy(requireSelection)
        terminal.clearSelection()
        if (line == null) notice("Selection is no longer on this screen.")
        else copyText(line)
    }

    private fun selectInTranscript() {
        if (!textActionsAllowed()) return
        terminal.clearSelection()
        terminal.hideKeyboard()
        val content = terminal.transcript()
        if (content.isBlank()) { notice("Terminal has no text to select."); return }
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
        showDialog(AlertDialog.Builder(context).setTitle("Terminal Transcript")
            .setView(scroll).setPositiveButton("Done", null).create(), fullWorkspace = true, sheet = true)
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

    private fun showDialog(dialog: AlertDialog, fullWorkspace: Boolean = false, sheet: Boolean = false) {
        if (!textActionsAllowed()) return
        val workspace = workspaceBounds()
        if (workspace.isEmpty) return
        textDialog?.dismiss()
        textDialog = dialog
        dialogWorkspace = workspace
        dialogFillsWorkspace = fullWorkspace
        dialogIsSheet = sheet
        dialog.setOnDismissListener {
            if (textDialog === dialog) { textDialog = null; dialogWorkspace = null }
        }
        positionDialog(dialog)
    }

    private fun positionDialog(dialog: AlertDialog) {
        val workspace = workspaceBounds()
        if (workspace.isEmpty) { dialog.dismiss(); return }
        dialogWorkspace = workspace
        GalaxyChrome.show(dialog, sheet = dialogIsSheet, anchor = this, pane = workspace)
        if (dialogFillsWorkspace) {
            dialog.window?.let { window ->
                val gutter = dp(DesignTokens.Layout.GUTTER_DP)
                val params = window.attributes
                params.height = (workspace.height() - 2 * gutter).coerceAtLeast(1)
                window.attributes = params
            }
        }
    }

    private fun chooseLink() {
        if (!textActionsAllowed()) return
        val urls = TerminalTextActions.links(terminal.transcript()).asReversed()
        if (urls.isEmpty()) { notice("No web links in Terminal yet."); return }
        showDialog(AlertDialog.Builder(context).setTitle("Terminal Links")
            .setItems(urls.toTypedArray()) { _, index -> showLinkActions(urls[index]) }
            .setNegativeButton("Cancel", null).create(), sheet = true)
    }

    private fun confirmEndTerminal() {
        if (!textActionsAllowed()) return
        showDialog(AlertDialog.Builder(context).setTitle("End Terminal?")
            .setMessage("This ends the shell and its running commands on your Mac.")
            .setNegativeButton("Cancel", null)
            .setPositiveButton("End Terminal") { _, _ ->
                if (!textActionsAllowed()) return@setPositiveButton
                if (session.endMacTerminal(requestId)) {
                    notice("End Terminal request sent.")
                    onFinished(this, null)
                } else {
                    notice("Couldn’t send the End Terminal request.")
                }
            }.create())
    }

    private fun showLinkActions(text: String) {
        if (!textActionsAllowed()) return
        val url = TerminalTextActions.webUrl(text) ?: return
        val consequence = if (resumable) "Your shell keeps running while you’re in the browser."
            else "Opening this link leaves AppShare and ends this Terminal session."
        showDialog(AlertDialog.Builder(context).setTitle("Open in Browser?")
            .setMessage("$url\n\n$consequence")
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
                .setPositiveButton("Paste") { _, _ ->
                    if (textActionsAllowed()) {
                        confirmedPaste = paste
                        updateInputFocus(hasWindowFocus())
                    }
                }
                .setNegativeButton("Cancel", null).create())
        } else terminal.paste(paste)
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).roundToInt()

    /** Font size lives only while this pane is open. */
    fun setFontSize(sp: Int) {
        val next = sp.coerceIn(MIN_FONT_SP, MAX_FONT_SP)
        if (next == fontSp) return
        fontSp = next
        terminal.applyFontSize()
    }

    private fun clearTerminal() {
        if (closed || session.hasMacTerminalExited(requestId)) return
        terminal.clearTranscript()
    }

    private inner class TerminalDisplay(context: Context) : View(context) {
        private var renderer = terminalRenderer()
        private val inset get() = dp(DesignTokens.Space.SM_DP)
        private val gridTop get() = inset + renderer.gridTop
        private val statusPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = DesignTokens.Neutral.SUPPORTING
            textSize = dp(14).toFloat()
        }
        private var engine: TerminalEmulator? = null
        private var input: BaseInputConnection? = null
        private var historyRow = 0
        private var scrollRemainder = 0f
        private var touchX = 0f
        private var touchY = 0f
        private var dragged = false
        private var longPressed = false
        private var selectionMoved = false
        private var accent = 0
        private var screenEpoch = 0L
        private var selection: TerminalSelection.Selection? = null
        private var gestureAnchor: TerminalSelection.Range? = null
        private var editStart: Boolean? = null
        private var handleOrigin: Pair<Float, Float>? = null
        private var edgeDirection = 0
        private val handleFill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = DesignTokens.Neutral.TEXT }
        private val handleStroke = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = DesignTokens.Neutral.CANVAS
            style = Paint.Style.STROKE
            strokeWidth = dp(2).toFloat()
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
            background = GradientDrawable().apply {
                setColor(DesignTokens.Neutral.CANVAS)
                cornerRadius = dp(DesignTokens.Layout.CARD_RADIUS_DP).toFloat()
            }
            clipToOutline = true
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
                screenEpoch++
            } else if (current.mColumns != columns || current.mRows != rows) {
                screenEpoch++
                clearSelection()
                current.resize(columns, rows, cellWidth, lineHeight)
                historyRow = historyRow.coerceIn(-current.screen.activeTranscriptRows, 0)
            } else {
                historyRow = historyRow.coerceIn(-current.screen.activeTranscriptRows, 0)
            }
            setSize(size)
            invalidate()
        }

        private fun terminalRenderer(): TerminalRenderer {
            val size = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, fontSp.toFloat(), resources.displayMetrics)
            return TerminalRenderer(size.roundToInt().coerceAtLeast(1), Typeface.MONOSPACE)
        }

        fun applyFontSize() {
            renderer = terminalRenderer()
            removeCallbacks(updateSize)
            post(updateSize)
        }

        fun clearTranscript() {
            if (!textActionsAllowed()) return
            clearSelection()
            // Keep the live emulator so DECSET state (bracketed paste and friends) survives the clear.
            engine?.screen?.clearTranscript()
            historyRow = 0
            screenEpoch++
            symbolKey("\u000c")
            invalidate()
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
            if (closed || !isCurrent()) {
                if (selection != null && !closed) post { if (!isCurrent()) clearSelection() }
                return
            }
            if (!opened) {
                canvas.drawText("Connecting…", inset.toFloat(), inset - statusPaint.ascent(), statusPaint)
                return
            }
            val current = engine ?: return
            canvas.drawColor(current.mColors.mCurrentColors[TextStyle.COLOR_INDEX_BACKGROUND])
            val selected = visibleSelection(current)
            val ordered = selected?.range?.ordered()
            val save = canvas.save()
            canvas.clipRect(inset, inset, width - inset, height - inset)
            canvas.translate(inset.toFloat(), inset.toFloat())
            if (ordered == null) renderer.render(current, canvas, historyRow, -1, -2, -1, -1)
            else renderer.render(current, canvas, historyRow, ordered.top, ordered.bottom, ordered.left, ordered.right)
            canvas.restoreToCount(save)
            if (ordered != null) drawHandles(canvas, ordered)
        }

        fun append(output: List<ByteArray>) {
            val current = engine ?: return
            val alt = current.isAlternateBufferActive
            val columns = current.mColumns
            val rows = current.mRows
            val selectionMapping = current.selectionDiscontinuity
            current.clearScrollCounter()
            for (data in output) {
                if (closed || !isCurrent()) {
                    clearSelection()
                    return
                }
                try {
                    current.append(data, data.size)
                } catch (_: RuntimeException) {
                    clearSelection()
                    onFinished(this@MacTerminalPane, MacTerminal.EndReason.FAILURE)
                    return
                }
            }
            screenEpoch++
            val count = current.scrollCounter
            val mappingChanged = current.selectionDiscontinuity != selectionMapping
            historyRow = when {
                alt != current.isAlternateBufferActive || current.isAlternateBufferActive -> 0
                historyRow == 0 -> 0
                mappingChanged -> historyRow.coerceIn(-current.screen.activeTranscriptRows, 0)
                else -> (historyRow - count).coerceIn(-current.screen.activeTranscriptRows, 0)
            }
            val selected = selection
            if (selected != null) {
                val live = liveScreen()
                val next = if (mappingChanged || live == null || live.columns != columns ||
                    live.screenRows != rows || live.alternate != alt) {
                    null
                } else {
                    val moved = TerminalSelection.followOutput(selected.range, count, live)
                    if (moved == null) null else TerminalSelection.reconcile(selected, count, live, read(moved))
                }
                if (next == null || live == null) clearSelection()
                else {
                    val anchor = gestureAnchor
                    gestureAnchor = anchor?.let { TerminalSelection.followOutput(it, count, live) }
                    if (anchor != null && gestureAnchor == null) clearSelection()
                    else {
                        selection = next
                        if (count != 0) selectionActions?.invalidateContentRect()
                    }
                }
            }
            invalidate()
        }

        private fun scrollHistory(rows: Int): Boolean {
            val history = engine?.screen?.activeTranscriptRows ?: 0
            val next = (historyRow + rows).coerceIn(-history, 0)
            if (historyRow == next) return false
            historyRow = next
            invalidate()
            selectionActions?.invalidateContentRect()
            return true
        }

        private fun liveScreen(): TerminalSelection.Screen? {
            val current = engine ?: return null
            if (!opened || closed || !isCurrent()) return null
            return TerminalSelection.Screen(
                current.mColumns, current.mRows, current.screen.activeTranscriptRows,
                current.isAlternateBufferActive, screenEpoch,
            )
        }

        private fun read(range: TerminalSelection.Range): String {
            val current = engine ?: return ""
            val ordered = range.ordered()
            return current.screen.getSelectedText(ordered.left, ordered.top, ordered.right, ordered.bottom, true, false)
        }

        private fun cellText(col: Int, row: Int): String {
            val current = engine ?: return ""
            if (col !in 0 until current.mColumns) return ""
            return current.screen.getSelectedText(col, row, col, row, true, false)
        }

        private fun pointCell(x: Float, y: Float, screen: TerminalSelection.Screen, clampToEdges: Boolean) =
            TerminalSelection.cellForPoint(
                x, y, inset.toFloat(), gridTop.toFloat(), renderer.fontWidth, renderer.fontLineSpacing.toFloat(),
                historyRow, screen, clampToEdges,
            )

        private fun replaceSelection(range: TerminalSelection.Range) {
            val screen = liveScreen() ?: return clearSelection()
            val buffer = engine?.screen ?: return clearSelection()
            if (!TerminalSelection.retained(range, screen)) return clearSelection()
            val aligned = TerminalSelection.alignGlyphs(range, screen, buffer)
            selection = TerminalSelection.Selection(aligned, screen, read(aligned))
            invalidate()
        }

        private fun visibleSelection(current: TerminalEmulator): TerminalSelection.Selection? {
            val selected = selection ?: return null
            val matches = selected.screen.epoch == screenEpoch &&
                selected.screen.columns == current.mColumns &&
                selected.screen.screenRows == current.mRows &&
                selected.screen.alternate == current.isAlternateBufferActive
            if (!matches) {
                post { clearSelection() }
                return null
            }
            return selected
        }

        private fun drawHandles(canvas: Canvas, ordered: TerminalSelection.Ordered) {
            val screen = liveScreen() ?: return
            val first = historyRow
            val last = historyRow + screen.screenRows - 1
            val radius = dp(7).toFloat()
            fun draw(handle: TerminalSelection.Handle) {
                val row = if (handle == TerminalSelection.Handle.START) ordered.top else ordered.bottom
                if (row !in first..last) return
                val point = TerminalSelection.handlePoint(
                    ordered, handle, inset.toFloat(), gridTop.toFloat(), renderer.fontWidth,
                    renderer.fontLineSpacing.toFloat(), historyRow,
                )
                canvas.drawCircle(point.first, point.second, radius, handleFill)
                canvas.drawCircle(point.first, point.second, radius, handleStroke)
            }
            draw(TerminalSelection.Handle.START)
            draw(TerminalSelection.Handle.END)
        }

        private fun applySelection(x: Float, y: Float) {
            val screen = liveScreen() ?: return
            val origin = handleOrigin
            val cell = if (origin == null) pointCell(x, y, screen, clampToEdges = true)
                else pointCell(origin.first + x - touchX, origin.second + y - touchY, screen, clampToEdges = true)
            if (cell == null) return
            val editing = editStart
            val anchor = gestureAnchor
            val current = selection?.range
            val next = when {
                editing != null && current != null -> TerminalSelection.moveEndpoint(current, editing, cell, screen)
                anchor != null -> TerminalSelection.extendWord(anchor, cell, screen)
                else -> return
            }
            replaceSelection(next)
        }

        private fun updateEdge(y: Float) {
            val margin = renderer.fontLineSpacing.toFloat()
            val direction = when {
                y < inset + margin -> -1
                y > height - inset - margin -> 1
                else -> 0
            }
            if (direction == edgeDirection) return
            edgeDirection = direction
            removeCallbacks(edgeScroll)
            if (direction != 0) post(edgeScroll)
        }

        private val startTouchSelection = Runnable {
            if (closed || !isCurrent() || !hasWindowFocus() || dragged || editStart != null) return@Runnable
            val screen = liveScreen() ?: return@Runnable
            val cell = pointCell(touchX, touchY, screen, clampToEdges = false) ?: return@Runnable
            val range = TerminalSelection.wordRange(cell, screen, ::cellText)
            longPressed = true
            selectionMoved = false
            replaceSelection(range)
            gestureAnchor = selection?.range
            performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
        }

        private val edgeScroll = object : Runnable {
            override fun run() {
                if (edgeDirection == 0 || selection == null) return
                if (!scrollHistory(edgeDirection)) {
                    edgeDirection = 0
                    return
                }
                applySelection(lastX, lastY)
                postDelayed(this, 50)
            }
        }

        private var lastX = 0f
        private var lastY = 0f

        override fun onTouchEvent(event: MotionEvent): Boolean {
            when (val action = event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    parent?.requestDisallowInterceptTouchEvent(true)
                    touchX = event.x
                    touchY = event.y
                    lastX = event.x
                    lastY = event.y
                    scrollRemainder = 0f
                    dragged = false
                    longPressed = false
                    selectionMoved = false
                    edgeDirection = 0
                    removeCallbacks(edgeScroll)
                    val screen = liveScreen()
                    val range = selection?.range
                    val handle = if (screen != null && range != null) TerminalSelection.handleAt(
                        event.x, event.y, inset.toFloat(), gridTop.toFloat(), renderer.fontWidth,
                        renderer.fontLineSpacing.toFloat(), historyRow, screen.screenRows, range, dp(24).toFloat(),
                    ) else null
                    editStart = if (handle != null && range != null) TerminalSelection.editsStart(range, handle) else null
                    val endpoint = when (editStart) {
                        true -> range?.start
                        false -> range?.end
                        null -> null
                    }
                    handleOrigin = endpoint?.let {
                        TerminalSelection.cellCenter(
                            it, inset.toFloat(), gridTop.toFloat(), renderer.fontWidth,
                            renderer.fontLineSpacing.toFloat(), historyRow,
                        )
                    }
                    if (editStart == null) {
                        postDelayed(startTouchSelection, android.view.ViewConfiguration.getLongPressTimeout().toLong())
                    }
                }
                MotionEvent.ACTION_POINTER_DOWN -> removeCallbacks(startTouchSelection)
                MotionEvent.ACTION_MOVE -> {
                    lastX = event.x
                    lastY = event.y
                    if (editStart != null || longPressed) {
                        val slop = android.view.ViewConfiguration.get(context).scaledTouchSlop
                        val withinSlop = kotlin.math.abs(event.x - touchX) < slop &&
                            kotlin.math.abs(event.y - touchY) < slop
                        if (!selectionMoved && withinSlop) return true
                        if (!selectionMoved) selectionActions?.finish()
                        selectionMoved = true
                        applySelection(event.x, event.y)
                        updateEdge(event.y)
                        return true
                    }
                    val slop = android.view.ViewConfiguration.get(context).scaledTouchSlop
                    if (kotlin.math.abs(event.x - touchX) >= slop) removeCallbacks(startTouchSelection)
                    if (!dragged && kotlin.math.abs(event.y - touchY) < slop) return true
                    dragged = true
                    removeCallbacks(startTouchSelection)
                    scrollRemainder += (touchY - event.y) / renderer.fontLineSpacing
                    touchY = event.y
                    val lines = scrollRemainder.toInt()
                    scrollRemainder -= lines
                    scrollHistory(lines)
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    removeCallbacks(startTouchSelection)
                    val adjusting = action == MotionEvent.ACTION_UP && (longPressed || editStart != null)
                    editStart = null
                    handleOrigin = null
                    edgeDirection = 0
                    removeCallbacks(edgeScroll)
                    gestureAnchor = null
                    if (action == MotionEvent.ACTION_UP) {
                        if (adjusting && hasSelection()) showSelectionActions()
                        else if (!dragged && !adjusting) {
                            if (selection != null) clearSelection()
                            else performClick()
                        }
                    }
                }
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

        fun hasSelection(): Boolean {
            val current = engine ?: return false
            val selected = selection ?: return false
            return opened && !closed && isCurrent() && selected.screen.epoch == screenEpoch &&
                selected.screen.columns == current.mColumns && selected.screen.screenRows == current.mRows &&
                selected.screen.alternate == current.isAlternateBufferActive
        }

        fun selectedText(): String? {
            val live = liveScreen() ?: return null
            val selected = selection ?: return null
            return TerminalSelection.copyIfCurrent(selected, live, read(selected.range), textActionsAllowed())
        }

        fun selectAtCursor(): Boolean {
            val screen = liveScreen() ?: return false
            val current = engine ?: return false
            val row = if (historyRow == 0) current.cursorRow else historyRow
            val cursor = if (historyRow == 0) current.cursorCol else 0
            val col = (cursor downTo 0).firstOrNull { cellText(it, row).isNotBlank() }
                ?: ((cursor + 1) until screen.columns).firstOrNull { cellText(it, row).isNotBlank() }
                ?: return false
            replaceSelection(TerminalSelection.wordRange(TerminalSelection.Cell(col, row), screen, ::cellText))
            return selection != null
        }

        fun selectionActionBounds(): Rect {
            val ordered = selection?.range?.ordered() ?: return Rect(inset, inset, width - inset, height - inset)
            val lineHeight = renderer.fontLineSpacing
            val top = (gridTop + (ordered.top - historyRow) * lineHeight).coerceIn(gridTop, maxOf(gridTop, height - inset))
            val bottom = (gridTop + (ordered.bottom - historyRow + 1) * lineHeight)
                .coerceIn(top, maxOf(top, height - inset))
            val left = if (ordered.top == ordered.bottom) inset + (ordered.left * renderer.fontWidth).roundToInt() else inset
            val right = if (ordered.top == ordered.bottom) inset + ((ordered.right + 1) * renderer.fontWidth).roundToInt()
                else width - inset
            return Rect(left, top, right, maxOf(top + 1, bottom))
        }

        fun selectAllText(): Boolean {
            val screen = liveScreen() ?: return false
            val range = TerminalSelection.selectAll(screen)
            val lastRow = (range.end.row downTo range.start.row).firstOrNull { row ->
                read(TerminalSelection.Range(TerminalSelection.Cell(0, row), TerminalSelection.Cell(range.end.col, row)))
                    .isNotBlank()
            } ?: return false
            replaceSelection(range.copy(end = range.end.copy(row = lastRow)))
            return selection != null
        }

        fun clearSelection() {
            val had = selection != null
            selection = null
            longPressed = false
            gestureAnchor = null
            editStart = null
            handleOrigin = null
            selectionMoved = false
            edgeDirection = 0
            removeCallbacks(edgeScroll)
            if (!had) return
            invalidate()
            dismissTextMenu()
        }

        fun retireInput() {
            clearSelection()
            input = null
            engine = null
            screenEpoch++
            removeCallbacks(updateSize)
            removeCallbacks(startTouchSelection)
            removeCallbacks(edgeScroll)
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

        override fun onCheckIsTextEditor() = !closed && inputForeground && hasWindowFocus() &&
            !session.hasMacTerminalExited(requestId)

        override fun onCreateInputConnection(info: EditorInfo): BaseInputConnection? {
            if (!onCheckIsTextEditor()) return null
            info.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD or
                InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            info.imeOptions = EditorInfo.IME_FLAG_NO_FULLSCREEN or EditorInfo.IME_FLAG_NO_EXTRACT_UI or
                EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
            info.initialSelStart = 0
            info.initialSelEnd = 0
            return object : BaseInputConnection(this, true) {
                private fun current() = input === this && !closed && inputForeground && hasFocus() && hasWindowFocus()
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

        fun lineForCopy(requireSelection: Boolean): String? {
            if (!textActionsAllowed()) return null
            val current = engine ?: return null
            val row = if (requireSelection) {
                if (selectedText() == null) return null
                selection?.range?.ordered()?.top ?: return null
            } else current.cursorRow
            return current.screen.getSelectedText(0, row, current.mColumns, row, true, true)
        }

        fun paste(text: String) {
            if (!textActionsAllowed() || session.hasMacTerminalExited(requestId)) return
            val current = engine ?: return
            consumeControl()
            clearSelection()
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
            clearSelection()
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
        const val DEFAULT_FONT_SP = 14
        const val MIN_FONT_SP = 10
        const val MAX_FONT_SP = 24
        const val FONT_STEP = 2
    }
}
