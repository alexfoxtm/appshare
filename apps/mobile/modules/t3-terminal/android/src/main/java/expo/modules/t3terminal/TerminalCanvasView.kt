package expo.modules.t3terminal

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.Typeface
import android.os.Build
import android.view.ActionMode
import android.view.GestureDetector
import android.view.HapticFeedbackConstants
import android.view.InputDevice
import android.view.Menu
import android.view.MenuItem
import android.view.MotionEvent
import android.view.View
import android.widget.OverScroller
import androidx.core.view.AccessibilityDelegateCompat
import androidx.core.view.ViewCompat
import androidx.core.view.accessibility.AccessibilityNodeInfoCompat
import com.facebook.react.common.assets.ReactFontManager
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min

private class TerminalTypefaces(context: Context, family: String) {
  private val fonts = ReactFontManager.getInstance()
  val regular: Typeface = fonts.getTypeface(family, Typeface.NORMAL, context.assets)
  val bold: Typeface = fonts.getTypeface(family, Typeface.BOLD, context.assets)
  val italic: Typeface = fonts.getTypeface(family, Typeface.ITALIC, context.assets)
  val boldItalic: Typeface = fonts.getTypeface(family, Typeface.BOLD_ITALIC, context.assets)
}

/**
 * Selection operations backed by the native terminal. The terminal owns the
 * selection state; the canvas only drives gestures and renders the result.
 */
internal interface TerminalSelectionDelegate {
  fun selectWordAt(col: Int, row: Int): Boolean

  fun extendSelection(anchorCol: Int, anchorRow: Int, col: Int, row: Int)

  fun selectAll(): Boolean

  fun clearSelection()

  fun selectionText(): String?
}

internal class TerminalCanvasView(context: Context) : View(context) {
  companion object {
    const val FLAG_BOLD = 1 shl 0
    const val FLAG_ITALIC = 1 shl 1
    const val FLAG_INVISIBLE = 1 shl 4
    const val FLAG_STRIKETHROUGH = 1 shl 5
    const val FLAG_OVERLINE = 1 shl 6
    const val FLAG_UNDERLINE = 1 shl 7
    const val FLAG_SELECTED = 1 shl 8

    private const val MENU_COPY = 1
    private const val MENU_SELECT_ALL = 2
    private const val HANDLE_COLOR = 0xFF7AA2F7.toInt()

    private const val MESLO_FONT_FAMILY = "MesloLGS-NF-Regular"

    /**
     * Mirrors POWERLINE_GLYPH_FALLBACKS in terminalPromptCells.ts: the full
     * powerline range plus the prompt icons the text fallback documents.
     * Only consulted for codepoints neither the active font nor Meslo draws.
     */
    private val PROMPT_SYMBOL_FALLBACKS: Map<Int, String> = mapOf(
      0xE0A0 to "*", 0xE0A1 to "≡", 0xE0A2 to "=", 0xE0A3 to "#",
      0xE0B0 to "▶", 0xE0B1 to "›", 0xE0B2 to "◀", 0xE0B3 to "‹",
      0xE0B4 to ")", 0xE0B5 to ")", 0xE0B6 to "(", 0xE0B7 to "(",
      0xE0B8 to "\\", 0xE0B9 to "\\", 0xE0BA to "/", 0xE0BB to "/",
      0xE0BC to "/", 0xE0BD to "/", 0xE0BE to "\\", 0xE0BF to "\\",
      0xE0C0 to "~", 0xE0C1 to "~", 0xE0C2 to "~", 0xE0C3 to "~",
      0xE0C4 to "#", 0xE0C5 to "#", 0xE0C6 to "#", 0xE0C7 to "#",
      0xE0C8 to "~", 0xE0CA to "~",
      0xE0CC to "o", 0xE0CD to "o",
      0xE0CE to "#", 0xE0CF to "#", 0xE0D0 to "#", 0xE0D1 to "#",
      0xE0D2 to "▶", 0xE0D4 to "◀",
      0xF00C to "✓", 0xF00D to "✗", 0xF013 to "*", 0xF07B to "~",
    )
  }

  private val density = resources.displayMetrics.density
  private val scaledDensity = density * resources.configuration.fontScale
  private val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG)

  private var typefaces = TerminalTypefaces(context, "monospace")

  private var mesloTypeface: Typeface? = null
  private val mesloCheckPaint = Paint()
  private val gestureDetector = GestureDetector(context, TerminalGestureListener())
  private val contentPadding = 8f * density
  private var frame: TerminalFrame? = null
  private var scrollRemainder = 0f
  private var wheelRemainder = 0f
  private var lastTouchX = 0f
  private var lastTouchY = 0f
  // The last scroll delta went to the running program (wheel report or cursor
  // keys): there is no momentum to carry into it, as on iOS.
  private var lastScrollReachedProgram = false
  private val scroller = OverScroller(context)
  private var flingLastY = 0
  private val flingRunnable = object : Runnable {
    override fun run() {
      if (!scroller.computeScrollOffset()) return
      val currentY = scroller.currY
      val deltaPx = (currentY - flingLastY).toFloat()
      flingLastY = currentY
      scrollRemainder += -deltaPx
      val step = scrollStepPx()
      val rows = (scrollRemainder / step).toInt()
      if (rows != 0) {
        scrollRemainder -= rows * step
        if (onScrollRows?.invoke(rows, lastTouchX, lastTouchY) == true) {
          scroller.forceFinished(true)
          return
        }
      }
      postOnAnimation(this)
    }
  }
  private var cursorOn = true
  private val cursorBlink = object : Runnable {
    override fun run() {
      val currentFrame = frame ?: return
      if (!currentFrame.cursorBlinking || !currentFrame.cursorVisible) return
      cursorOn = !cursorOn
      invalidate()
      postDelayed(this, 500)
    }
  }

  /**
   * One scroll delta in rows, at the touch position inside the grid. Returns
   * true when the delta went to the running program (wheel report or cursor
   * keys), so momentum stops instead of repeating it.
   */
  var onScrollRows: ((rows: Int, x: Float, y: Float) -> Boolean)? = null
  var onRequestKeyboard: (() -> Unit)? = null
  var onCellMetricsChanged: (() -> Unit)? = null
  var selectionDelegate: TerminalSelectionDelegate? = null

  /**
   * Selection and scrolling stay local either way; when false (the paired Home
   * Terminal) Copy is not offered and the clipboard is never written.
   */
  var copyEnabled: Boolean = true

  /**
   * The one TalkBack stop for the grid while the native terminal takes input,
   * named and explained exactly as VoiceOver hears it on iOS. The hint needs
   * an accessibility delegate because View has no hint setter.
   */
  fun labelAsTerminalGrid() {
    contentDescription = "Terminal"
    ViewCompat.setAccessibilityDelegate(
      this,
      object : AccessibilityDelegateCompat() {
        override fun onInitializeAccessibilityNodeInfo(
          host: View,
          info: AccessibilityNodeInfoCompat
        ) {
          super.onInitializeAccessibilityNodeInfo(host, info)
          info.hintText = "Double-tap to show or hide the keyboard."
        }
      },
    )
  }

  /** Back to the ordinary canvas, leaving no label or hint behind. */
  fun clearTerminalGridLabel() {
    contentDescription = null
    ViewCompat.setAccessibilityDelegate(this, null)
  }

  private val handlePaint = Paint(Paint.ANTI_ALIAS_FLAG)
  private var selectionActive = false
  private var dragSelecting = false
  private var draggingHandle = false
  private var anchorCol = 0
  private var anchorRow = 0
  private var extentCol = 0
  private var extentRow = 0

  // Word-snapped span from the initial long-press; extending anchors to the
  // far word edge so the word never shrinks mid-drag.
  private var wordStartCol = 0
  private var wordStartRow = 0
  private var wordEndCol = 0
  private var wordEndRow = 0
  private var actionMode: ActionMode? = null

  // Actual selection endpoints in viewport cells, derived from the decoded
  // frame (word-snap can extend past the pressed cell). Drive handle
  // placement and hit testing.
  private var selectionEndpointsValid = false
  private var selectionStartCol = 0
  private var selectionStartRow = 0
  private var selectionEndCol = 0
  private var selectionEndRow = 0

  var fontSizeSp: Float = 10f
    set(value) {
      if (field == value) return
      field = value
      updateCellMetrics()
    }

  /** A React Native family name; `monospace` selects the system monospace font. */
  var fontFamily: String = "monospace"
    set(value) {
      if (field == value) return
      field = value
      typefaces = TerminalTypefaces(context, value)
      updateCellMetrics()
    }

  var cellWidthPx: Float = 1f
    private set
  var cellHeightPx: Float = 1f
    private set
  private var baselineOffsetPx: Float = 1f

  init {
    isClickable = true
    isFocusable = true
    isFocusableInTouchMode = true
    paint.typeface = typefaces.regular
    updateCellMetrics()
  }

  fun setFrame(value: TerminalFrame) {
    frame = value
    cursorOn = true
    updateSelectionEndpoints()
    removeCallbacks(cursorBlink)
    if (value.cursorBlinking && value.cursorVisible) postDelayed(cursorBlink, 500)
    invalidate()
  }

  fun resetSelectionState() {
    selectionActive = false
    dragSelecting = false
    draggingHandle = false
    selectionEndpointsValid = false
    actionMode?.finish()
  }

  /** Drops the decoded frame so no terminal cell survives termination or detach. */
  fun clearFrame() {
    frame = null
    cursorOn = true
    scrollRemainder = 0f
    scroller.forceFinished(true)
    lastScrollReachedProgram = false
    removeCallbacks(cursorBlink)
    removeCallbacks(flingRunnable)
    resetSelectionState()
    invalidate()
  }

  fun hasActiveSelection(): Boolean = selectionActive

  fun usableWidth(): Float = max(width - contentPadding * 2f, 1f)

  fun usableHeight(): Float = max(height - contentPadding * 2f, 1f)

  /** The cell the renderer really draws, in dp: font scale and density included. */
  fun cellSizeDp(): Pair<Float, Float> = (cellWidthPx / density) to (cellHeightPx / density)

  @Suppress("NestedBlockDepth", "ComplexCondition")
  override fun onDraw(canvas: Canvas) {
    super.onDraw(canvas)
    val currentFrame = frame
    if (currentFrame == null) {
      canvas.drawColor(Color.TRANSPARENT)
      return
    }
    canvas.drawColor(currentFrame.background)
    canvas.save()
    canvas.clipRect(
      contentPadding,
      contentPadding,
      width - contentPadding,
      height - contentPadding,
    )

    for (row in 0 until currentFrame.rows) {
      val top = contentPadding + row * cellHeightPx
      val bottom = top + cellHeightPx
      for (column in 0 until currentFrame.cols) {
        val index = row * currentFrame.cols + column
        val left = contentPadding + column * cellWidthPx
        val right = left + cellWidthPx
        val background = currentFrame.cellBackgrounds[index]
        val flags = currentFrame.cellFlags[index]
        paint.style = Paint.Style.FILL
        paint.color = if (flags and FLAG_SELECTED != 0) {
          blend(currentFrame.cursorColor, background, 0.32f)
        } else {
          background
        }
        if (paint.color != currentFrame.background || flags and FLAG_SELECTED != 0) {
          canvas.drawRect(left, top, right + 0.5f, bottom + 0.5f, paint)
        }

        val text = currentFrame.cellText[index]
        if (text.isNotEmpty() && flags and FLAG_INVISIBLE == 0) {
          configureTextPaint(flags, currentFrame.cellForegrounds[index])
          canvas.drawText(displayCellText(text), left, top + baselineOffsetPx, paint)
          drawOverline(canvas, flags, left, top, right)
        }
      }
    }

    if (currentFrame.cursorVisible && cursorOn &&
      currentFrame.cursorX in 0 until currentFrame.cols &&
      currentFrame.cursorY in 0 until currentFrame.rows
    ) {
      drawCursor(canvas, currentFrame)
    }
    canvas.restore()
    drawSelectionHandles(canvas)
  }

  override fun onTouchEvent(event: MotionEvent): Boolean {
    if (event.actionMasked == MotionEvent.ACTION_DOWN) {
      parent?.requestDisallowInterceptTouchEvent(true)
      // Touch-down always stops momentum, even when the event is consumed by
      // a selection-handle grab and never reaches the gesture detector.
      scroller.forceFinished(true)
      removeCallbacks(flingRunnable)
    } else if (event.actionMasked == MotionEvent.ACTION_UP ||
      event.actionMasked == MotionEvent.ACTION_CANCEL
    ) {
      parent?.requestDisallowInterceptTouchEvent(false)
    }
    if (event.actionMasked == MotionEvent.ACTION_DOWN) {
      // A new gesture is judged on its own steps, never on the last one's.
      lastScrollReachedProgram = false
    }
    if (event.actionMasked == MotionEvent.ACTION_DOWN ||
      event.actionMasked == MotionEvent.ACTION_MOVE
    ) {
      // Grid-relative, so a fling frame reports the same position as a drag.
      lastTouchX = event.x - contentPadding
      lastTouchY = event.y - contentPadding
    }
    return when {
      dragSelecting -> {
        when (event.actionMasked) {
          MotionEvent.ACTION_MOVE -> extendSelectionTo(event.x, event.y)
          MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
            dragSelecting = false
            showSelectionActions()
          }
        }
        true
      }
      event.actionMasked == MotionEvent.ACTION_DOWN && grabHandleAt(event.x, event.y) -> true
      else -> gestureDetector.onTouchEvent(event) || super.onTouchEvent(event)
    }
  }

  override fun onDetachedFromWindow() {
    removeCallbacks(cursorBlink)
    removeCallbacks(flingRunnable)
    actionMode?.finish()
    super.onDetachedFromWindow()
  }

  /**
   * A mouse wheel is a scroll like a swipe, one notch per row, and reaches the
   * same router: a wheel inside less, vim or the shell does what the same
   * swipe does. AXIS_VSCROLL is positive for a wheel-up notch, the direction
   * of a downward swipe (negative rows).
   */
  override fun onGenericMotionEvent(event: MotionEvent): Boolean {
    if (event.actionMasked == MotionEvent.ACTION_SCROLL &&
      event.isFromSource(InputDevice.SOURCE_CLASS_POINTER)
    ) {
      val vertical = event.getAxisValue(MotionEvent.AXIS_VSCROLL)
      if (vertical != 0f) {
        wheelRemainder += -vertical
        val rows = wheelRemainder.toInt()
        if (rows != 0) {
          wheelRemainder -= rows
          onScrollRows?.invoke(rows, event.x - contentPadding, event.y - contentPadding)
        }
        return true
      }
    }
    return super.onGenericMotionEvent(event)
  }

  /** Touch travel for one scroll row, matching the iPhone viewport's step. */
  private fun scrollStepPx(): Float = TerminalScrollRouter.stepPx(fontSizeSp, density)

  /**
   * Accessibility entry point for keyboard activation, and the only keyboard
   * request on the touch path: a completed tap reaches it through
   * onSingleTapUp, which accessibility services never dispatch themselves.
   * Scrolling, flinging and long-press selection never call it, so they leave
   * the IME exactly as it was.
   *
   * Returns true when the canvas handled activation, so accessibility services
   * see ACTION_CLICK succeed instead of falling back to
   * View.performClick's false (there is no OnClickListener to report it).
   */
  override fun performClick(): Boolean {
    if (selectionActive) clearSelection()
    val keyboardRequested = onRequestKeyboard != null
    onRequestKeyboard?.invoke()
    return super.performClick() || keyboardRequested
  }

  private fun updateCellMetrics() {
    paint.textSize = fontSizeSp * scaledDensity
    paint.typeface = typefaces.regular
    cellWidthPx = ceil(paint.measureText("M").toDouble()).toFloat().coerceAtLeast(1f)
    val metrics = paint.fontMetrics
    val glyphHeight = metrics.descent - metrics.ascent
    cellHeightPx = ceil((glyphHeight * 1.12f).toDouble()).toFloat().coerceAtLeast(1f)
    baselineOffsetPx = (cellHeightPx - glyphHeight) / 2f - metrics.ascent
    onCellMetricsChanged?.invoke()
    invalidate()
  }

  private fun configureTextPaint(flags: Int, color: Int) {
    val bold = flags and FLAG_BOLD != 0
    val italic = flags and FLAG_ITALIC != 0
    paint.typeface = when {
      bold && italic -> typefaces.boldItalic
      bold -> typefaces.bold
      italic -> typefaces.italic
      else -> typefaces.regular
    }
    paint.textSize = fontSizeSp * scaledDensity
    paint.color = color
    paint.style = Paint.Style.FILL
    paint.isUnderlineText = flags and FLAG_UNDERLINE != 0
    paint.isStrikeThruText = flags and FLAG_STRIKETHROUGH != 0
  }

  /** Mirrors isNerdFontCodepoint in terminalPromptCells.ts. */
  private fun isPromptSymbolCodepoint(codepoint: Int): Boolean =
    (codepoint in 0xE000..0xF8FF) ||
      (codepoint in 0xF0000..0xFFFFD) ||
      (codepoint in 0x100000..0x10FFFD) ||
      (codepoint in 0x23FB..0x23FE)

  private fun mesloHasGlyph(glyph: String): Boolean {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return false
    // Retried until it resolves: a Meslo load that lands after this view must
    // still start covering glyphs instead of substituting them forever.
    if (mesloTypeface == null) {
      mesloTypeface = try {
        ReactFontManager.getInstance().getTypeface(MESLO_FONT_FAMILY, Typeface.NORMAL, context.assets)
      } catch (ignored: Exception) {
        null
      }
    }
    val face = mesloTypeface ?: return false
    mesloCheckPaint.typeface = face
    return mesloCheckPaint.hasGlyph(glyph)
  }

  /**
   * Replaces prompt symbols the active font stack cannot draw with their
   * documented fallbacks ("?" for any other private-use codepoint), so a
   * prompt glyph never renders as a tofu box. Call only after
   * configureTextPaint, which selects the cell's typeface; glyphs the active
   * font or the bundled Meslo fallback draws pass through untouched, as does
   * anything that is not a prompt symbol (CJK, emoji, box drawing).
   */
  private fun displayCellText(text: String): String {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M || text.isEmpty()) return text
    var index = 0
    var needsCheck = false
    while (index < text.length) {
      val codepoint = text.codePointAt(index)
      if (isPromptSymbolCodepoint(codepoint)) {
        needsCheck = true
        break
      }
      index += Character.charCount(codepoint)
    }
    if (!needsCheck) return text
    val out = StringBuilder(text.length)
    index = 0
    while (index < text.length) {
      val codepoint = text.codePointAt(index)
      val charCount = Character.charCount(codepoint)
      val glyph = text.substring(index, index + charCount)
      if (isPromptSymbolCodepoint(codepoint) &&
        !paint.hasGlyph(glyph) && !mesloHasGlyph(glyph)
      ) {
        out.append(PROMPT_SYMBOL_FALLBACKS[codepoint] ?: "?")
      } else {
        out.append(glyph)
      }
      index += charCount
    }
    return out.toString()
  }

  private fun drawCursor(canvas: Canvas, currentFrame: TerminalFrame) {
    val left = contentPadding + currentFrame.cursorX * cellWidthPx
    val top = contentPadding + currentFrame.cursorY * cellHeightPx
    val right = left + cellWidthPx
    val bottom = top + cellHeightPx
    paint.color = currentFrame.cursorColor
    paint.isUnderlineText = false
    paint.isStrikeThruText = false
    when (currentFrame.cursorStyle) {
      0 -> canvas.drawRect(left, top, left + max(2f * density, 2f), bottom, paint)
      2 -> canvas.drawRect(left, bottom - max(2f * density, 2f), right, bottom, paint)
      3 -> {
        paint.style = Paint.Style.STROKE
        paint.strokeWidth = max(density, 1f)
        canvas.drawRect(left, top, right, bottom, paint)
      }
      else -> {
        paint.style = Paint.Style.FILL
        canvas.drawRect(left, top, right, bottom, paint)
        val index = currentFrame.cursorY * currentFrame.cols + currentFrame.cursorX
        val text = currentFrame.cellText[index]
        val flags = currentFrame.cellFlags[index]
        if (text.isNotEmpty() && flags and FLAG_INVISIBLE == 0) {
          configureTextPaint(flags, currentFrame.background)
          canvas.drawText(displayCellText(text), left, top + baselineOffsetPx, paint)
          drawOverline(canvas, flags, left, top, right)
        }
      }
    }
  }

  private fun drawOverline(canvas: Canvas, flags: Int, left: Float, top: Float, right: Float) {
    if (flags and FLAG_OVERLINE != 0) {
      canvas.drawRect(left, top + 1f, right, top + max(2f, density), paint)
    }
  }

  private fun columnAt(px: Float): Int {
    val cols = frame?.cols ?: return 0
    return ((px - contentPadding) / cellWidthPx).toInt().coerceIn(0, max(cols - 1, 0))
  }

  private fun rowAt(py: Float): Int {
    val rows = frame?.rows ?: return 0
    return ((py - contentPadding) / cellHeightPx).toInt().coerceIn(0, max(rows - 1, 0))
  }

  private fun startWordSelection(px: Float, py: Float) {
    val delegate = selectionDelegate ?: return
    val col = columnAt(px)
    val row = rowAt(py)
    // Set before selectWordAt: the delegate re-renders synchronously and
    // updateSelectionEndpoints only scans while a selection is active.
    selectionActive = true
    if (!delegate.selectWordAt(col, row)) {
      selectionActive = false
      return
    }
    dragSelecting = true
    draggingHandle = false
    if (selectionEndpointsValid) {
      wordStartCol = selectionStartCol
      wordStartRow = selectionStartRow
      wordEndCol = selectionEndCol
      wordEndRow = selectionEndRow
    } else {
      wordStartCol = col
      wordStartRow = row
      wordEndCol = col
      wordEndRow = row
    }
    anchorCol = wordStartCol
    anchorRow = wordStartRow
    extentCol = col
    extentRow = row
    performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
  }

  private fun extendSelectionTo(px: Float, py: Float) {
    if (!selectionActive) return
    val col = columnAt(px)
    val row = rowAt(py)
    if (col == extentCol && row == extentRow) return
    extentCol = col
    extentRow = row
    if (!draggingHandle) {
      val beforeWord = row < wordStartRow || (row == wordStartRow && col < wordStartCol)
      if (beforeWord) {
        anchorCol = wordEndCol
        anchorRow = wordEndRow
      } else {
        anchorCol = wordStartCol
        anchorRow = wordStartRow
      }
    }
    selectionDelegate?.extendSelection(anchorCol, anchorRow, col, row)
  }

  private fun clearSelection() {
    if (!selectionActive) return
    selectionActive = false
    dragSelecting = false
    draggingHandle = false
    selectionEndpointsValid = false
    actionMode?.finish()
    selectionDelegate?.clearSelection()
  }

  private fun copySelection() {
    if (!copyEnabled) return
    val text = selectionDelegate?.selectionText() ?: return
    if (text.isEmpty()) return
    val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
    clipboard?.setPrimaryClip(ClipData.newPlainText("Terminal", text))
  }

  private fun handleCenterX(col: Int, leadingEdge: Boolean): Float =
    contentPadding + (col + if (leadingEdge) 0 else 1) * cellWidthPx

  private fun handleCenterY(row: Int): Float =
    contentPadding + (row + 1) * cellHeightPx + handleRadius()

  private fun handleRadius(): Float = max(cellHeightPx * 0.45f, 12f)

  private fun grabHandleAt(px: Float, py: Float): Boolean {
    if (!selectionActive || !selectionEndpointsValid) return false
    val slop = max(handleRadius() * 2f, 24 * density)

    fun near(cx: Float, cy: Float): Boolean {
      val dx = px - cx
      val dy = py - cy
      return dx * dx + dy * dy <= slop * slop
    }

    val startGrabbed =
      near(handleCenterX(selectionStartCol, true), handleCenterY(selectionStartRow))
    val endGrabbed =
      !startGrabbed && near(handleCenterX(selectionEndCol, false), handleCenterY(selectionEndRow))
    val handleGrabbed = startGrabbed || endGrabbed
    if (handleGrabbed) {
      if (startGrabbed) {
        anchorCol = selectionEndCol
        anchorRow = selectionEndRow
        extentCol = selectionStartCol
        extentRow = selectionStartRow
      } else {
        anchorCol = selectionStartCol
        anchorRow = selectionStartRow
        extentCol = selectionEndCol
        extentRow = selectionEndRow
      }
      dragSelecting = true
      draggingHandle = true
      actionMode?.finish()
    }
    return handleGrabbed
  }

  private fun updateSelectionEndpoints() {
    selectionEndpointsValid = false
    val currentFrame = frame
    if (!selectionActive || currentFrame == null) return
    val totalCells = currentFrame.cols * currentFrame.rows
    var first = -1
    var last = -1
    for (index in 0 until totalCells) {
      if (currentFrame.cellFlags[index] and FLAG_SELECTED != 0) {
        if (first < 0) first = index
        last = index
      }
    }
    if (first >= 0 && currentFrame.cols > 0) {
      selectionStartCol = first % currentFrame.cols
      selectionStartRow = first / currentFrame.cols
      selectionEndCol = last % currentFrame.cols
      selectionEndRow = last / currentFrame.cols
      selectionEndpointsValid = true
    }
  }

  // Anchor the toolbar to the actual word-snapped endpoints when known;
  // gesture cells can lag behind what the terminal selected.
  private fun selectionBounds(): Rect {
    val startCol = if (selectionEndpointsValid) selectionStartCol else min(anchorCol, extentCol)
    val endCol = if (selectionEndpointsValid) selectionEndCol else max(anchorCol, extentCol)
    val startRow = if (selectionEndpointsValid) selectionStartRow else min(anchorRow, extentRow)
    val endRow = if (selectionEndpointsValid) selectionEndRow else max(anchorRow, extentRow)
    val left = contentPadding + min(startCol, endCol) * cellWidthPx
    val right = contentPadding + (max(startCol, endCol) + 1) * cellWidthPx
    val top = contentPadding + startRow * cellHeightPx
    val bottom = contentPadding + (endRow + 1) * cellHeightPx
    return Rect(left.toInt(), top.toInt(), right.toInt(), bottom.toInt())
  }

  private fun showSelectionActions() {
    if (actionMode != null || !selectionActive) return
    actionMode = startActionMode(
      object : ActionMode.Callback2() {
        override fun onCreateActionMode(mode: ActionMode, menu: Menu): Boolean {
          if (copyEnabled) menu.add(Menu.NONE, MENU_COPY, 0, android.R.string.copy)
          menu.add(Menu.NONE, MENU_SELECT_ALL, 1, android.R.string.selectAll)
          return true
        }

        override fun onPrepareActionMode(mode: ActionMode, menu: Menu): Boolean = false

        override fun onActionItemClicked(mode: ActionMode, item: MenuItem): Boolean =
          when (item.itemId) {
            MENU_COPY -> {
              copySelection()
              clearSelection()
              true
            }
            MENU_SELECT_ALL -> {
              val currentFrame = frame
              if (currentFrame != null && selectionDelegate?.selectAll() == true) {
                anchorCol = 0
                anchorRow = 0
                extentCol = max(currentFrame.cols - 1, 0)
                extentRow = max(currentFrame.rows - 1, 0)
              }
              true
            }
            else -> false
          }

        override fun onDestroyActionMode(mode: ActionMode) {
          actionMode = null
          // Dismissing the toolbar (e.g. Back) drops the selection too —
          // except mid-drag, where grabHandleAt finishes the mode on purpose.
          if (selectionActive && !dragSelecting) clearSelection()
        }

        override fun onGetContentRect(mode: ActionMode, view: View, outRect: Rect) {
          outRect.set(selectionBounds())
        }
      },
      ActionMode.TYPE_FLOATING,
    )
  }

  private fun drawSelectionHandles(canvas: Canvas) {
    if (!selectionActive || !selectionEndpointsValid) return
    val radius = handleRadius()
    handlePaint.color = HANDLE_COLOR
    val stemWidth = max(radius / 4f, 2f)

    fun drawHandle(cx: Float, row: Int) {
      val cornerY = contentPadding + (row + 1) * cellHeightPx
      val cy = handleCenterY(row)
      canvas.drawRect(cx - stemWidth / 2f, cornerY, cx + stemWidth / 2f, cy, handlePaint)
      canvas.drawCircle(cx, cy, radius, handlePaint)
    }

    drawHandle(handleCenterX(selectionStartCol, true), selectionStartRow)
    drawHandle(handleCenterX(selectionEndCol, false), selectionEndRow)
  }

  private fun blend(foreground: Int, background: Int, amount: Float): Int {
    val inverseAmount = 1f - amount
    return Color.rgb(
      (Color.red(foreground) * amount + Color.red(background) * inverseAmount).toInt(),
      (Color.green(foreground) * amount + Color.green(background) * inverseAmount).toInt(),
      (Color.blue(foreground) * amount + Color.blue(background) * inverseAmount).toInt(),
    )
  }

  private inner class TerminalGestureListener : GestureDetector.SimpleOnGestureListener() {
    override fun onDown(event: MotionEvent): Boolean {
      scroller.forceFinished(true)
      removeCallbacks(flingRunnable)
      return true
    }

    override fun onSingleTapUp(event: MotionEvent): Boolean {
      // The completed tap is the one gesture that asks for the keyboard.
      // performClick also clears an active selection, so touch and
      // accessibility activation share one path; scrolling, flinging and
      // long-press selection never reach here.
      performClick()
      return true
    }

    override fun onLongPress(event: MotionEvent) {
      startWordSelection(event.x, event.y)
    }

    override fun onScroll(
      first: MotionEvent?,
      current: MotionEvent,
      distanceX: Float,
      distanceY: Float
    ): Boolean {
      val step = scrollStepPx()
      scrollRemainder += distanceY
      val rows = (scrollRemainder / step).toInt()
      if (rows != 0) {
        scrollRemainder -= rows * step
        lastScrollReachedProgram = onScrollRows?.invoke(
          rows, current.x - contentPadding, current.y - contentPadding,
        ) == true
      }
      return true
    }

    override fun onFling(
      first: MotionEvent?,
      current: MotionEvent,
      velocityX: Float,
      velocityY: Float
    ): Boolean {
      // A swipe that reached the program has no momentum: repeating a wheel
      // report or cursor key dozens of times would not match the iPhone.
      if (lastScrollReachedProgram) return true
      flingLastY = 0
      scroller.fling(0, 0, 0, velocityY.toInt(), 0, 0, Int.MIN_VALUE / 2, Int.MAX_VALUE / 2)
      postOnAnimation(flingRunnable)
      return true
    }
  }
}
