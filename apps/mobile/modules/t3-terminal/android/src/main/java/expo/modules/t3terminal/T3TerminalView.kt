package expo.modules.t3terminal

import android.content.Context
import android.graphics.Color
import android.graphics.Typeface
import android.os.Build
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.view.Choreographer
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.FrameLayout
import expo.modules.kotlin.AppContext
import expo.modules.kotlin.viewevent.EventDispatcher
import expo.modules.kotlin.views.ExpoView
import kotlin.math.max

class T3TerminalView(context: Context, appContext: AppContext) : ExpoView(context, appContext) {
  private val container = FrameLayout(context)
  private val terminalCanvas = TerminalCanvasView(context)
  private val sentText = TerminalSentText()

  // Newer Android can request autofill even with importantForAutofill=no.
  // Reporting no autofill type keeps terminal input out of credential autofill.
  private val inputView = object : EditText(context) {
    override fun getAutofillType(): Int = View.AUTOFILL_TYPE_NONE

    override fun onCreateInputConnection(outAttrs: EditorInfo): InputConnection? =
      super.onCreateInputConnection(outAttrs)?.let { connection ->
        TerminalInputConnection(
          connection,
          sentText,
          { !readOnly },
          { count -> if (!readOnly) onInput(mapOf("data" to "\u007F".repeat(count))) },
          { count -> if (!readOnly) onInput(mapOf("data" to "\u001b[3~".repeat(count))) },
        )
      }
  }
  private val onInput by EventDispatcher()
  private val onResize by EventDispatcher()
  private val onCapture by EventDispatcher()
  var captureRequest: Double = 0.0
    set(value) {
      // Capture is a JS path; native mode never reads Terminal cells out.
      if (nativeMode) return
      if (field == value || value <= 0) return
      field = value
      val frame = if (terminalHandle !=
        0L
      ) {
        TerminalFrame.decode(GhosttyBridge.nativeSnapshot(terminalHandle))
      } else {
        null
      }
      val text = frame?.let { snapshot ->
        (0 until snapshot.rows).joinToString("\n") { row ->
          (0 until snapshot.cols).joinToString("") { col ->
            snapshot.cellText[
              row * snapshot.cols +
                col
            ]
          }.trimEnd()
        }
      } ?: ""
      onCapture(mapOf("text" to text))
    }
  private var terminalHandle = 0L
  private var fedBuffer = ""
  private var streamedOutput: TerminalOutputBuffer? = null
  // Every output chunk is fed at once, but the snapshot decode that draws it is
  // coalesced to one per display frame: a streaming log decodes once per frame,
  // not once per chunk.
  private val snapshotFrames = TerminalSnapshotScheduler(
    postFrame = { onFrame ->
      val callback = Choreographer.FrameCallback { onFrame() }
      Choreographer.getInstance().postFrameCallback(callback)
      SnapshotFrameHandle { Choreographer.getInstance().removeFrameCallback(callback) }
    },
    render = ::renderSnapshot,
  )
  private var cols = 0
  private var rows = 0
  private var cellSize = 0 to 0
  private var measuredCols = 0
  private var measuredRows = 0
  private var clearingInput = false
  private var isCleanedUp = false
  private var backgroundColorValue = Color.parseColor("#24292E")
  private var foregroundColorValue = Color.parseColor("#D1D5DA")
  private var mutedForegroundColorValue = Color.parseColor("#959DA5")
  private var cursorColorValue = Color.parseColor("#009FFF")
  private var paletteColors = IntArray(0)

  // Native-only mode: the same renderer, grid, scrolling, selection and theme
  // code, with a private responder in place of the editor and no JS sink.
  private val nativeInputView = TerminalNativeInputView(context)
  private var nativeSink: TerminalNativeSink? = null
  private var nativeMode = false
  private var nativeInputEnabled = false
  private var nativeReported: Pair<Int, Int>? = null
  private var nativeReportedCell: Pair<Int, Int>? = null
  private var nativeCreateFailed = false

  // The scroll entry points ship in the same library build as this code. A
  // stale libt3terminal.so (a dev cache, a partial rebuild) lacks them, and a
  // swipe must fall back to history instead of crashing. The probe runs once:
  // a zero handle makes the real function return without touching a terminal.
  private val scrollBridgeAvailable: Boolean by lazy {
    try {
      GhosttyBridge.nativeScrollModes(0L)
      true
    } catch (_: UnsatisfiedLinkError) {
      false
    }
  }

  var terminalKey: String = ""
    set(value) {
      if (field == value) return
      field = value
      recreateTerminal()
    }

  // Expo sets a batch's props in no fixed order, so the buffer waits for the whole batch:
  // output fed before the same batch's sharedGrid lands would be drawn, and clipped, at the
  // previous grid.
  var initialBuffer: String = ""
    set(value) {
      if (field == value) return
      field = value
      hasPendingBuffer = true
    }
  private var hasPendingBuffer = false

  var fontSize: Float = 10f
    set(value) {
      field = value
      terminalCanvas.fontSizeSp = value
      inputView.textSize = max(value, 13f)
      emitResize()
    }

  var fontFamily: String = "monospace"
    set(value) {
      field = value
      terminalCanvas.fontFamily = value
      emitResize()
    }

  var appearanceScheme: String = "dark"

  // The PTY grid shared by every attached client, or empty before the server reports one.
  // The terminal draws this grid, clamped to the view's own fit (the server's grid lags a
  // local resize, and read-only observers never constrain it), so its wrapping and cursor
  // match the PTY; the view's own fit still goes out through onResize.
  var sharedGrid: List<Int> = emptyList()
    set(value) {
      if (field == value) return
      field = value
      applyGrid()
    }

  var themeConfig: String = ""
    set(value) {
      field = value
      parseThemeConfig(value)
      applyTheme()
    }

  var focusRequest: Double = 0.0
    set(value) {
      val previous = field
      field = value
      if (value != previous && value > 0) {
        requestKeyboardFocus()
      }
    }

  var readOnly: Boolean = false
    set(value) {
      field = value
      inputView.isEnabled = !value
      if (value) {
        inputView.clearFocus()
        hideKeyboard()
      }
    }

  var autoFocus: Boolean = true
    set(value) {
      field = value
      if (value) {
        requestKeyboardFocus()
      } else {
        inputView.clearFocus()
        hideKeyboard()
      }
    }

  var backgroundColorHex: String = "#24292E"
    set(value) {
      field = value
      backgroundColorValue = parseColor(value, backgroundColorValue)
      applyTheme()
    }

  var foregroundColorHex: String = "#D1D5DA"
    set(value) {
      field = value
      foregroundColorValue = parseColor(value, foregroundColorValue)
      applyTheme()
    }

  var mutedForegroundColorHex: String = "#959DA5"
    set(value) {
      field = value
      mutedForegroundColorValue = parseColor(value, mutedForegroundColorValue)
    }

  init {
    terminalCanvas.fontSizeSp = fontSize
    terminalCanvas.onRequestKeyboard = { requestKeyboardFocus() }
    terminalCanvas.onScrollRows = { rows, x, y -> routeScroll(rows, x, y) }
    terminalCanvas.onCellMetricsChanged = { emitResize() }
    terminalCanvas.selectionDelegate = object : TerminalSelectionDelegate {
      override fun selectWordAt(col: Int, row: Int): Boolean {
        if (terminalHandle == 0L) return false
        val selected = GhosttyBridge.nativeSelectWordAt(terminalHandle, col, row)
        if (selected) renderSnapshot()
        return selected
      }

      override fun extendSelection(anchorCol: Int, anchorRow: Int, col: Int, row: Int) {
        if (terminalHandle == 0L) return
        GhosttyBridge.nativeExtendSelection(terminalHandle, anchorCol, anchorRow, col, row)
        renderSnapshot()
      }

      override fun selectAll(): Boolean {
        if (terminalHandle == 0L) return false
        val selected = GhosttyBridge.nativeSelectAll(terminalHandle)
        if (selected) renderSnapshot()
        return selected
      }

      override fun clearSelection() {
        if (terminalHandle == 0L) return
        GhosttyBridge.nativeClearSelection(terminalHandle)
        renderSnapshot()
      }

      override fun selectionText(): String? =
        if (terminalHandle == 0L) {
          null
        } else {
          GhosttyBridge.nativeGetSelectionText(terminalHandle)?.let { String(it, Charsets.UTF_8) }
        }
    }

    configureInputView()
    container.addView(
      terminalCanvas,
      FrameLayout.LayoutParams(
        ViewGroup.LayoutParams.MATCH_PARENT,
        ViewGroup.LayoutParams.MATCH_PARENT,
      ),
    )
    container.addView(inputView, FrameLayout.LayoutParams(1, 1))
    addView(
      container,
      LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT),
    )
    applyTheme()
  }

  override fun onSizeChanged(width: Int, height: Int, oldWidth: Int, oldHeight: Int) {
    super.onSizeChanged(width, height, oldWidth, oldHeight)
    if (width != oldWidth || height != oldHeight) emitResize()
  }

  override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
    super.onMeasure(widthMeasureSpec, heightMeasureSpec)
    val childWidthSpec = MeasureSpec.makeMeasureSpec(measuredWidth, MeasureSpec.EXACTLY)
    val childHeightSpec = MeasureSpec.makeMeasureSpec(measuredHeight, MeasureSpec.EXACTLY)
    container.measure(childWidthSpec, childHeightSpec)
  }

  override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
    container.layout(0, 0, right - left, bottom - top)
    if (changed) emitResize()
  }

  // MARK: - Native-only mode

  /**
   * Hands this view to one native owner. The ordinary JS props, events,
   * buffer, capture and editor path stay out of the way; the same renderer,
   * grid, scrolling, selection and theme code keep running.
   */
  fun enterNativeMode(sink: TerminalNativeSink) {
    if (nativeMode) return
    nativeMode = true
    nativeSink = sink
    nativeInputEnabled = false
    nativeReported = null
    nativeReportedCell = null
    nativeCreateFailed = false
    // The paired owner has no clipboard export; selection itself stays local.
    terminalCanvas.copyEnabled = false
    // The Home Terminal's documented default; a terminalStyle replaces it.
    fontSize = 10.5f
    inputView.clearFocus()
    hideKeyboard()
    container.removeView(inputView)
    nativeInputView.onText = { text ->
      if (nativeInputEnabled) nativeSink?.onInput(text.toByteArray(Charsets.UTF_8))
    }
    nativeInputView.onDelete = { count ->
      if (nativeInputEnabled && count > 0) {
        nativeSink?.onInput(ByteArray(count) { 0x7f })
      }
    }
    nativeInputView.onForwardDelete = { count ->
      if (nativeInputEnabled && count > 0) {
        nativeSink?.onInput("\u001b[3~".repeat(count).toByteArray(Charsets.UTF_8))
      }
    }
    nativeInputView.onPaste = {
      if (nativeInputEnabled) nativeSink?.onPaste()
    }
    container.addView(nativeInputView, FrameLayout.LayoutParams(1, 1))
    // One labeled action for the grid; the invisible editor is not a second stop.
    terminalCanvas.contentDescription = "Terminal keyboard"
    nativeInputView.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    applyGrid()
  }

  fun exitNativeMode() {
    if (!nativeMode) return
    nativeMode = false
    nativeInputEnabled = false
    nativeSink = null
    nativeInputView.onText = null
    nativeInputView.onDelete = null
    nativeInputView.onForwardDelete = null
    nativeInputView.onPaste = null
    nativeInputView.enabledForInput = false
    nativeInputView.clearComposition()
    container.removeView(nativeInputView)
    terminalCanvas.contentDescription = null
    terminalCanvas.copyEnabled = true
    if (inputView.parent == null) container.addView(inputView, FrameLayout.LayoutParams(1, 1))
  }

  fun setNativeInputEnabled(enabled: Boolean, showKeyboard: Boolean = true) {
    if (!nativeMode || nativeInputEnabled == enabled) return
    nativeInputEnabled = enabled
    nativeInputView.enabledForInput = enabled
    if (enabled) {
      // First ready focus is T3's own behavior; never before approval. A
      // viewer return passes showKeyboard=false so the IME a mask hid cannot
      // reopen on the same mask clearing.
      if (showKeyboard) requestKeyboardFocus()
    } else {
      nativeInputView.clearComposition()
      nativeInputView.clearFocus()
      hideKeyboard()
    }
    val manager = context.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
    manager?.restartInput(nativeInputView)
  }

  /** The one atomic style; the renderer is never restarted for it. */
  fun applyNativeStyle(style: TerminalNativeStyle) {
    if (!nativeMode) return
    appearanceScheme = style.appearanceScheme
    fontSize = style.fontSize.coerceIn(6f, 14f)
    fontFamily = style.fontFamily
    backgroundColorHex = style.backgroundColor
    foregroundColorHex = style.foregroundColor
    mutedForegroundColorHex = style.mutedForegroundColor
    themeConfig = style.themeConfig
  }

  /** Ensures the renderer exists for this layout and returns its real grid. */
  fun nativePrepare(): Pair<Int, Int>? {
    if (!nativeMode) return null
    if (terminalHandle == 0L) applyGrid()
    return nativeGrid()
  }

  /** A creation attempt already failed and there is no renderer to wait for. */
  val nativeRendererUnavailable: Boolean
    get() = nativeMode && nativeCreateFailed && terminalHandle == 0L

  fun nativeGrid(): Pair<Int, Int>? =
    if (nativeMode && terminalHandle != 0L && cols > 0 && rows > 0) cols to rows else null

  /** The renderer's real cell height in dp, or null outside native mode. */
  fun nativeCellHeightDp(): Float? =
    if (nativeMode) terminalCanvas.cellSizeDp().second else null

  /** DECCKM of the shown terminal: arrows are SS3 in application mode. */
  fun nativeApplicationCursorKeys(): Boolean =
    if (nativeMode && terminalHandle != 0L) {
      GhosttyBridge.nativeModeEnabled(terminalHandle, 1)
    } else {
      false
    }

  fun nativeFeed(bytes: ByteArray) {
    if (!nativeMode || bytes.isEmpty()) return
    // The bytes are applied now; the frame they produce is drawn once.
    feedOutput(bytes)
    snapshotFrames.schedule()
  }

  /**
   * Encodes paste text exactly as the renderer would write it: its own control
   * byte rule, CR for line breaks outside bracketed paste, and the bracketed
   * frame when the remote program set mode 2004. Null when there is no
   * renderer or nothing to paste.
   */
  fun nativeEncodePaste(text: String): ByteArray? {
    if (!nativeMode || terminalHandle == 0L || text.isEmpty()) return null
    val encoded = GhosttyBridge.nativeEncodePaste(
      terminalHandle,
      text.toByteArray(Charsets.UTF_8),
    )
    return encoded.takeIf { it.isNotEmpty() }
  }

  fun nativeSendText(text: String): Boolean {
    if (!nativeMode || !nativeInputEnabled || text.isEmpty()) return false
    val sink = nativeSink ?: return false
    sink.onInput(text.toByteArray(Charsets.UTF_8))
    return true
  }

  fun nativeToggleKeyboard(): Boolean {
    if (!nativeMode || !nativeInputEnabled) {
      hideKeyboard()
      return false
    }
    // A served editor is not a visible keyboard: the window's IME inset decides.
    if (imeVisible()) {
      hideKeyboard()
      nativeInputView.clearFocus()
    } else {
      requestKeyboardFocus()
    }
    return true
  }

  /** Renderer-local clear only: no host write and no synthesized shell command. */
  fun nativeClear(): Boolean {
    if (!nativeMode || terminalHandle == 0L) return false
    // Local erase of the visible buffer and scrollback (ED 2/3, cursor home):
    // terminal modes, the emulator and its handle all stay as they are.
    feedOutput("\u001b[H\u001b[2J\u001b[3J".toByteArray(Charsets.US_ASCII))
    renderSnapshot()
    return true
  }

  /** Ends this owner: input off, Ghostty state gone, no frame kept. */
  fun nativeWipe() {
    if (!nativeMode) return
    // The last chunk still draws once: teardown flushes before the frame is dropped.
    snapshotFrames.flush()
    setNativeInputEnabled(false)
    destroyTerminal()
    terminalCanvas.clearFrame()
    nativeReported = null
    nativeReportedCell = null
    nativeCreateFailed = false
  }

  /**
   * One scroll step, routed as the iPhone does: a wheel report when the
   * program tracks the mouse, cursor keys on the alternate screen when it
   * asked for alternate scroll (DEC 1007), local history otherwise.
   *
   * Returns true when the step became input for the program, so the canvas
   * starts no momentum for it.
   */
  private fun routeScroll(rows: Int, x: Float, y: Float): Boolean {
    if (terminalHandle == 0L || rows == 0) return false
    if (!scrollBridgeAvailable) {
      // An old libt3terminal.so has no mode query: keep the history scroll
      // instead of throwing UnsatisfiedLinkError on the main thread.
      GhosttyBridge.nativeScroll(terminalHandle, rows)
      renderSnapshot()
      return false
    }
    val modes = TerminalScrollModes.fromMask(GhosttyBridge.nativeScrollModes(terminalHandle))
    return performScroll(TerminalScrollRouter.route(rows, modes), rows, x, y, modes)
  }

  private fun performScroll(
    action: TerminalScrollAction,
    rows: Int,
    x: Float,
    y: Float,
    modes: TerminalScrollModes,
  ): Boolean = when (action) {
    is TerminalScrollAction.History -> {
      GhosttyBridge.nativeScroll(terminalHandle, action.rows)
      renderSnapshot()
      false
    }
    is TerminalScrollAction.Keys -> {
      typeScrollInput(action.sequence)
      true
    }
    is TerminalScrollAction.Wheel -> {
      // Ghostty's own encoder builds the report, so its format follows the
      // modes the program set exactly as it does on the iPhone.
      val report = GhosttyBridge.nativeWheelReport(terminalHandle, action.up, x, y)
      if (report.isNotEmpty()) {
        typeScrollInput(String(report, Charsets.UTF_8).repeat(action.count))
        true
      } else {
        // No report was due (no grid yet): the key or history route still is,
        // as on the iPhone, which falls through when the encoder writes none.
        performScroll(
          TerminalScrollRouter.route(rows, modes.copy(mouseTracking = false)),
          rows, x, y, modes,
        )
      }
    }
  }

  /**
   * Scroll-generated input is user input: it takes the same path, gates and
   * one-shot modifier as a keystroke. The viewport returns to the bottom
   * first, as it does for the iPhone's input.
   */
  private fun typeScrollInput(text: String) {
    if (text.isEmpty()) return
    GhosttyBridge.nativeScrollToBottom(terminalHandle)
    renderSnapshot()
    if (nativeMode) {
      if (nativeInputEnabled) nativeSink?.onGestureInput(text.toByteArray(Charsets.UTF_8))
      return
    }
    if (!readOnly) onInput(mapOf("data" to text))
  }

  private fun imeVisible(): Boolean {
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
      return rootWindowInsets?.isVisible(WindowInsets.Type.ime()) == true
    }
    val manager = context.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
    return nativeInputView.hasFocus() && manager?.isAcceptingText() == true
  }

  fun cleanup() {
    if (isCleanedUp) return
    isCleanedUp = true
    snapshotFrames.flush()
    if (nativeMode) exitNativeMode()
    inputView.setOnEditorActionListener(null)
    terminalCanvas.onScrollRows = null
    terminalCanvas.onRequestKeyboard = null
    terminalCanvas.onCellMetricsChanged = null
    terminalCanvas.selectionDelegate = null
    destroyTerminal()
  }

  private fun configureInputView() {
    inputView.setSingleLine(true)
    inputView.setTextColor(Color.TRANSPARENT)
    inputView.setHintTextColor(Color.TRANSPARENT)
    inputView.setBackgroundColor(Color.TRANSPARENT)
    inputView.typeface = Typeface.MONOSPACE
    inputView.textSize = max(fontSize, 13f)
    inputView.alpha = 0.01f
    inputView.isFocusableInTouchMode = true
    inputView.imeOptions = EditorInfo.IME_ACTION_SEND or
      EditorInfo.IME_FLAG_NO_EXTRACT_UI or
      EditorInfo.IME_FLAG_NO_FULLSCREEN or
      EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
    inputView.inputType = InputType.TYPE_CLASS_TEXT or
      InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD or
      InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
    inputView.setPadding(0, 0, 0, 0)
    inputView.setOnEditorActionListener(
      TerminalEnterListener({ readOnly }) {
        // Enter must send CR: raw-mode TUIs treat LF as Ctrl+J (insert newline).
        onInput(mapOf("data" to "\r"))
      },
    )
    val navigationKeys = TerminalNavigationKeyListener(
      { onInput(mapOf("data" to it)) },
      { nativeApplicationCursorKeys() },
    )
    inputView.setOnKeyListener { _, keyCode, event ->
      if (readOnly) return@setOnKeyListener true
      if (navigationKeys.onKey(inputView, keyCode, event)) return@setOnKeyListener true
      if (event.action != KeyEvent.ACTION_DOWN) return@setOnKeyListener false
      when {
        keyCode == KeyEvent.KEYCODE_DEL -> {
          sentText.removeCodePoints(1)
          onInput(mapOf("data" to "\u007F"))
          true
        }
        event.isCtrlPressed && keyCode in KeyEvent.KEYCODE_A..KeyEvent.KEYCODE_Z -> {
          onInput(
            mapOf("data" to (keyCode - KeyEvent.KEYCODE_A + 1).toChar().toString()),
          )
          true
        }
        else -> false
      }
    }
    inputView.addTextChangedListener(
      object : TextWatcher {
        override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit

        override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {
          if (readOnly) return
          if (clearingInput || s == null || count <= 0) return
          val end = (start + count).coerceAtMost(s.length)
          if (start < end) {
            val insertedText = s.subSequence(start, end).toString()
            sentText.append(insertedText)
            onInput(mapOf("data" to insertedText))
          }
        }

        override fun afterTextChanged(editable: Editable?) {
          if (clearingInput || editable.isNullOrEmpty()) return
          clearingInput = true
          editable.clear()
          clearingInput = false
        }
      },
    )
  }

  @Suppress("ComplexCondition")
  private fun emitResize() {
    if (
      width <= 0 ||
      height <= 0 ||
      terminalCanvas.width <= 0 ||
      terminalCanvas.height <= 0 ||
      isCleanedUp
    ) {
      return
    }
    // The Terminal attachment uses the Mac's own grid bounds.
    val nextCols = (terminalCanvas.usableWidth() / terminalCanvas.cellWidthPx)
      .toInt()
      .coerceIn(2, if (nativeMode) 360 else 400)
    val nextRows = (terminalCanvas.usableHeight() / terminalCanvas.cellHeightPx)
      .toInt()
      .coerceIn(2, if (nativeMode) 120 else 200)
    if (nextCols != measuredCols || nextRows != measuredRows) {
      measuredCols = nextCols
      measuredRows = nextRows
      if (!nativeMode) onResize(mapOf("cols" to measuredCols, "rows" to measuredRows))
    }
    applyGrid()
    // Report only a grid the renderer really created, and only when it changed.
    if (nativeMode && terminalHandle != 0L) {
      val reported = cols to rows
      // A font change moves the real cell even when the clamped grid does not
      // move; the owner budgets rows from that cell, so it hears the change too.
      if (reported != nativeReported || cellSize != nativeReportedCell) {
        nativeReported = reported
        nativeReportedCell = cellSize
        nativeSink?.onResize(reported.first, reported.second)
      }
    }
  }

  @Suppress("ComplexCondition")
  private fun applyGrid() {
    if (measuredCols <= 0 || measuredRows <= 0 || isCleanedUp) return
    val shared = sharedGrid.takeIf { it.size == 2 && it[0] > 0 && it[1] > 0 }
    val nextCols = shared?.get(0)?.coerceAtMost(measuredCols) ?: measuredCols
    val nextRows = shared?.get(1)?.coerceAtMost(measuredRows) ?: measuredRows
    val nextCellSize = terminalCanvas.cellWidthPx.toInt() to terminalCanvas.cellHeightPx.toInt()
    if (nextCols == cols && nextRows == rows && nextCellSize == cellSize && terminalHandle != 0L) {
      return
    }
    cols = nextCols
    rows = nextRows
    cellSize = nextCellSize
    val response = if (terminalHandle == 0L) {
      createTerminal()
      ByteArray(0)
    } else {
      GhosttyBridge.nativeResize(terminalHandle, cols, rows, cellSize.first, cellSize.second)
    }
    emitResponse(response)
    if (!hasPendingBuffer) feedPendingBuffer()
    renderSnapshot()
  }

  @Suppress("ComplexCondition")
  private fun createTerminal() {
    if (terminalHandle != 0L || cols <= 0 || rows <= 0 || isCleanedUp) return
    val handle = GhosttyBridge.nativeCreate(
      cols,
      rows,
      cellSize.first,
      cellSize.second,
      foregroundColorValue,
      backgroundColorValue,
      cursorColorValue,
      paletteColors,
    )
    if (handle == 0L) {
      if (nativeMode) failNativeRenderer()
      return
    }
    nativeCreateFailed = false
    terminalHandle = handle
    fedBuffer = ""
    streamedOutput?.let { output -> feedOutput(output.data) }
  }

  private fun recreateTerminal() {
    if (terminalHandle == 0L) return
    destroyTerminal()
    createTerminal()
    if (!hasPendingBuffer) feedPendingBuffer()
    renderSnapshot()
  }

  private fun destroyTerminal() {
    // A pending visual frame belongs to the renderer being destroyed; a later
    // terminal renders its own state.
    snapshotFrames.cancel()
    if (terminalHandle == 0L) return
    GhosttyBridge.nativeDestroy(terminalHandle)
    terminalHandle = 0L
    fedBuffer = ""
    terminalCanvas.resetSelectionState()
  }

  fun applyPendingBuffer() {
    if (!hasPendingBuffer) return
    hasPendingBuffer = false
    feedPendingBuffer()
  }

  private fun feedPendingBuffer() {
    if (streamedOutput != null || terminalHandle == 0L || initialBuffer == fedBuffer) return
    if (!initialBuffer.startsWith(fedBuffer)) {
      recreateTerminal()
      if (terminalHandle == 0L) return
    }
    val suffix = initialBuffer.substring(fedBuffer.length)
    if (suffix.isNotEmpty()) {
      emitResponse(GhosttyBridge.nativeFeed(terminalHandle, suffix.toByteArray(Charsets.UTF_8)))
      // New output invalidates an active selection (matches the web drawer);
      // otherwise the copy toolbar drifts out of sync with the grid.
      if (terminalCanvas.hasActiveSelection()) {
        GhosttyBridge.nativeClearSelection(terminalHandle)
        terminalCanvas.resetSelectionState()
      }
    }
    fedBuffer = initialBuffer
    renderSnapshot()
  }

  fun writeOutput(data: String, reset: Boolean) {
    if (isCleanedUp || nativeMode) return
    val output = streamedOutput ?: TerminalOutputBuffer()
    val bytes = data.toByteArray(Charsets.UTF_8)
    output.write(bytes, reset)
    streamedOutput = output
    if (reset) {
      recreateTerminal()
    } else if (terminalHandle != 0L) {
      feedOutput(bytes)
      renderSnapshot()
    }
  }

  private fun feedOutput(data: ByteArray) {
    if (terminalHandle == 0L || data.isEmpty()) return
    emitResponse(GhosttyBridge.nativeFeed(terminalHandle, data))
    if (terminalCanvas.hasActiveSelection()) {
      GhosttyBridge.nativeClearSelection(terminalHandle)
      terminalCanvas.resetSelectionState()
    }
  }

  private fun renderSnapshot() {
    // This render already shows the newest state: a queued frame is redundant.
    snapshotFrames.cancel()
    if (terminalHandle == 0L) return
    val frame = TerminalFrame.decode(GhosttyBridge.nativeSnapshot(terminalHandle))
    if (frame != null) terminalCanvas.setFrame(frame)
    else if (nativeMode) failNativeRenderer()
  }

  private fun failNativeRenderer() {
    setNativeInputEnabled(false)
    destroyTerminal()
    nativeReported = null
    nativeReportedCell = null
    nativeCreateFailed = true
    terminalCanvas.clearFrame()
    nativeSink?.onUnavailable()
  }

  private fun emitResponse(response: ByteArray) {
    if (response.isEmpty()) return
    if (nativeMode) {
      // A VT reply is protocol traffic, not keyboard input: it stays live while
      // suspension has disabled the keyboard, and the session authorizes the write.
      nativeSink?.onReply(response)
    } else if (!readOnly) {
      onInput(mapOf("data" to String(response, Charsets.UTF_8)))
    }
  }

  private fun requestKeyboardFocus() {
    val target = if (nativeMode) {
      if (!nativeInputEnabled || !isAttachedToWindow || !hasWindowFocus()) return
      nativeInputView
    } else {
      if (readOnly) return
      inputView
    }
    if (!target.requestFocus()) return
    val inputMethodManager = context.getSystemService(
      Context.INPUT_METHOD_SERVICE
    ) as? InputMethodManager
    inputMethodManager?.showSoftInput(target, InputMethodManager.SHOW_IMPLICIT)
  }

  private fun hideKeyboard() {
    val inputMethodManager = context.getSystemService(
      Context.INPUT_METHOD_SERVICE
    ) as? InputMethodManager
    inputMethodManager?.hideSoftInputFromWindow(windowToken, 0)
  }

  private fun applyTheme() {
    setBackgroundColor(backgroundColorValue)
    container.setBackgroundColor(backgroundColorValue)
    terminalCanvas.setBackgroundColor(backgroundColorValue)
    if (terminalHandle != 0L) {
      GhosttyBridge.nativeSetTheme(
        terminalHandle,
        foregroundColorValue,
        backgroundColorValue,
        cursorColorValue,
        paletteColors,
      )
      renderSnapshot()
    }
  }

  @Suppress("LoopWithTooManyJumpStatements")
  private fun parseThemeConfig(config: String) {
    val palette = sortedMapOf<Int, Int>()
    for (line in config.lineSequence()) {
      val parts = line.split('=', limit = 2)
      if (parts.size != 2) continue
      val key = parts[0].trim()
      val value = parts[1].trim()
      when (key) {
        "cursor-color" -> cursorColorValue = parseColor(value, cursorColorValue)
        "palette" -> {
          val paletteParts = value.split('=', limit = 2)
          val index = paletteParts.firstOrNull()?.trim()?.toIntOrNull() ?: continue
          val color = paletteParts.getOrNull(1)?.trim() ?: continue
          if (index in 0..255) palette[index] = parseColor(color, foregroundColorValue)
        }
      }
    }
    if (palette.isNotEmpty()) {
      val lastIndex = palette.lastKey()
      paletteColors = IntArray(lastIndex + 1) { index ->
        palette[index] ?: foregroundColorValue
      }
    }
  }

  private fun parseColor(value: String, fallback: Int): Int =
    try {
      Color.parseColor(value)
    } catch (_: IllegalArgumentException) {
      fallback
    }
}
