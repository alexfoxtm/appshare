package sill.android

import android.annotation.SuppressLint
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import sill.protocol.DesignTokens

/** A Dock action after the tiles (Full Screen Mirror's Fill/Fit, Keyboard and Settings): the toolbar's action. */
internal data class DockShortcut(
    val key: String, val glyph: ViewerGlyph, val label: String, val description: String,
    val on: Boolean = false, val enabled: Boolean = true,
)

private val GLASS = Color.argb(0xD0, 0x1C, 0x1C, 0x1E)
private val TILE = Color.argb(0x22, 0xFF, 0xFF, 0xFF)
private val TILE_CURRENT = Color.argb(0x4D, 0xFF, 0xFF, 0xFF)
private val EDGE = Color.argb(0x24, 0xFF, 0xFF, 0xFF)

/**
 * The Dock drawn (MirrorDock.kt): rounded tiles on a dark translucent bar, a small dot under the current tile,
 * a divider between the groups, sideways scrolling when the tiles do not fit. [StreamView] places it over the
 * bottom of the picture; every touch on it stays here and restarts its 3 s through [touched].
 */
internal class DockBar(
    context: Context,
    private val pick: (DockTile) -> Unit,
    private val shortcut: (String) -> Unit,
    private val touched: () -> Unit,
    private val glyph: (ViewerGlyph) -> android.graphics.drawable.Drawable,
    private val icon: (String) -> Bitmap? = { null },
    /** A Mac Dock app's own icon, by its catalog id (kind 218). */
    private val appIcon: (String) -> Bitmap? = { null },
) : FrameLayout(context) {
    private val row = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.TOP
    }
    // Only a finger on the Dock restarts its 3 s ([dispatchTouchEvent], a finger's scroll included). The Dock's own
    // scroll to its current tile, when it opens or the Mac changes the current desktop, is no touch.
    private val scroll = HorizontalScrollView(context)
    private var items = DockItems.NONE
    private var shortcuts = emptyList<DockShortcut>()
    /** Why the Mac's Dock is empty or partial, shown in the bar when it has no apps to show. */
    private var note: String? = null
    private val side get() = dp(46)
    /** The current tile is scrolled into view at the next layout that has room: after new tiles, and on opening. */
    private var revealPending = false

    init {
        background = GradientDrawable().apply {
            cornerRadius = dp(26).toFloat()
            setColor(GLASS)
            setStroke(dp(1), EDGE)
        }
        elevation = dp(10).toFloat()
        isClickable = true
        contentDescription = "Dock"
        scroll.isHorizontalScrollBarEnabled = false
        scroll.overScrollMode = OVER_SCROLL_NEVER
        scroll.isFillViewport = false
        row.setPadding(dp(10), dp(8), dp(10), dp(4))
        scroll.addView(row, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
        addView(scroll, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT, Gravity.CENTER))
    }

    val shown get() = items

    /** Opening the Dock shows the current tile, even if the tiles came while it was hidden and had no size. */
    override fun setVisibility(visibility: Int) {
        if (visibility == VISIBLE && this.visibility != VISIBLE) revealPending = true
        super.setVisibility(visibility)
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        super.onLayout(changed, left, top, right, bottom)
        if (revealPending && scroll.width > 0) {
            revealPending = false
            revealCurrent()
        }
    }

    /** Every touch on the Dock stays on it: none reaches the picture under it. */
    @SuppressLint("ClickableViewAccessibility")
    override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
        touched()
        super.dispatchTouchEvent(ev)
        return true
    }

    fun show(next: DockItems, nextShortcuts: List<DockShortcut>, nextNote: String? = null) {
        if (next == items && nextShortcuts == shortcuts && nextNote == note) return
        val revealCurrent = next.current?.key != items.current?.key || next.tiles.map { it.key } != items.tiles.map { it.key }
        items = next
        shortcuts = nextShortcuts
        note = nextNote
        row.removeAllViews()
        if (next.leading.isEmpty() && nextNote != null) row.addView(noteView(nextNote))
        next.leading.forEach { row.addView(tileView(it)) }
        if (next.divided) row.addView(divider())
        next.trailing.forEach { row.addView(tileView(it)) }
        if (nextShortcuts.isNotEmpty() && (!next.isEmpty || (next.leading.isEmpty() && nextNote != null))) row.addView(divider())
        nextShortcuts.forEach { row.addView(shortcutView(it)) }
        if (revealCurrent) revealPending = true
    }

    /** An app's icon arrived: redraw the window and Mac Dock tiles with it. */
    fun refreshIcons() {
        if (items.leading.none { it.bundleID != null || it.action is DockAction.App }) return
        val (shownItems, shownShortcuts) = items to shortcuts
        items = DockItems.NONE
        show(shownItems, shownShortcuts, note)
    }

    private fun noteView(text: String) = TextView(context).apply {
        this.text = text
        textSize = 12f
        setTextColor(Color.argb(0xE6, 0xFF, 0xFF, 0xFF))
        maxWidth = dp(220)
        gravity = Gravity.CENTER_VERTICAL
        minHeight = side
        setPadding(dp(6), 0, dp(6), 0)
        tag = "note"
    }

    private fun revealCurrent() {
        val key = items.current?.key ?: return
        val child = (0 until row.childCount).map { row.getChildAt(it) }.firstOrNull { it.tag == key } ?: return
        val target = child.left + child.width / 2 - scroll.width / 2
        scroll.scrollTo(target.coerceAtLeast(0), 0)
    }

    private fun divider() = View(context).apply {
        setBackgroundColor(Color.argb(0x48, 0xFF, 0xFF, 0xFF))
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        layoutParams = LinearLayout.LayoutParams(dp(1), (side * 0.8f).toInt()).apply {
            topMargin = (side * 0.1f).toInt()
            marginStart = dp(4)
            marginEnd = dp(4)
        }
    }

    private fun tileView(tile: DockTile): View {
        val face: View = when (val action = tile.action) {
            is DockAction.Desktop -> TextView(context).apply {
                text = tile.label
                gravity = Gravity.CENTER
                setTextColor(Color.WHITE)
                textSize = 18f
                typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
                importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
            }
            is DockAction.Window -> ImageView(context).apply {
                val bitmap = tile.bundleID?.let(icon)
                if (bitmap != null) setImageBitmap(bitmap) else setImageDrawable(glyph(ViewerGlyph.WINDOW))
                scaleType = if (bitmap != null) ImageView.ScaleType.FIT_CENTER else ImageView.ScaleType.CENTER
                val inset = dp(5)
                setPadding(inset, inset, inset, inset)
                importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
            }
            is DockAction.Display -> glyphView(ViewerGlyph.MIRROR)
            DockAction.OtherApps -> glyphView(ViewerGlyph.VIEWS)
            // The Mac app's own icon; until it comes (or when the Mac has none), its initial on the plate.
            is DockAction.App -> appIcon(action.id)?.let { bitmap ->
                ImageView(context).apply {
                    setImageBitmap(bitmap)
                    scaleType = ImageView.ScaleType.FIT_CENTER
                    val inset = dp(3)
                    setPadding(inset, inset, inset, inset)
                    importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
                }
            } ?: TextView(context).apply {
                text = tile.label.trim().let { if (it.isEmpty()) "" else it.substring(0, it.offsetByCodePoints(0, 1)) }.uppercase()
                gravity = Gravity.CENTER
                setTextColor(Color.WHITE)
                textSize = 18f
                typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
                importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
            }
        }
        val caption = if (tile.action is DockAction.Desktop) null else tile.label
        return column(face, caption, tile.current, tile.current || tile.running, tile.description) { pick(tile) }.apply {
            tag = tile.key
            isEnabled = tile.enabled
            alpha = if (tile.enabled || tile.current) 1f else 0.5f
            isSelected = tile.current
        }
    }

    private fun shortcutView(item: DockShortcut): View =
        column(glyphView(item.glyph), item.label, item.on, false, item.description) { shortcut(item.key) }.apply {
            tag = "shortcut:${item.key}"
            isEnabled = item.enabled
            alpha = if (item.enabled) 1f else 0.5f
            isSelected = item.on
        }

    private fun glyphView(which: ViewerGlyph) = ImageView(context).apply {
        setImageDrawable(glyph(which))
        scaleType = ImageView.ScaleType.CENTER
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    private fun column(face: View, caption: String?, raised: Boolean, current: Boolean, description: String,
                       action: () -> Unit): LinearLayout = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        gravity = Gravity.CENTER_HORIZONTAL
        minimumWidth = dp(DesignTokens.MinTarget.ANDROID)
        minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
        contentDescription = description
        isFocusable = true
        val plate = FrameLayout(context).apply {
            background = RippleDrawable(ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY),
                GradientDrawable().apply {
                    cornerRadius = side * 0.24f
                    setColor(if (raised) TILE_CURRENT else TILE)
                    if (raised) setStroke(dp(1), Color.argb(0x73, 0xFF, 0xFF, 0xFF))
                }, null)
            addView(face, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
            isDuplicateParentStateEnabled = true
        }
        addView(plate, LinearLayout.LayoutParams(side, side))
        if (caption != null) addView(TextView(context).apply {
            text = caption
            textSize = 10f
            setTextColor(Color.argb(0xE6, 0xFF, 0xFF, 0xFF))
            isSingleLine = true
            ellipsize = android.text.TextUtils.TruncateAt.END
            gravity = Gravity.CENTER
            maxWidth = side + dp(22)
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        }, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(2)
        })
        addView(View(context).apply {
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.WHITE)
            }
            visibility = if (current) VISIBLE else INVISIBLE
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        }, LinearLayout.LayoutParams(dp(4), dp(4)).apply { topMargin = dp(3) })
        layoutParams = LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT).apply {
            marginStart = dp(3)
            marginEnd = dp(3)
        }
        setOnClickListener { if (isEnabled) action() }
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()
}

/**
 * The small handle under a hidden Dock: a tap on it, or a swipe upward that starts on it, shows the Dock. It sits
 * above the screen's edge, which stays the system's.
 */
@SuppressLint("ViewConstructor")
internal class DockGrip(context: Context, private val reveal: () -> Unit) : View(context) {
    private val slop = ViewConfiguration.get(context).scaledTouchSlop.toFloat()
    private var downX = 0f
    private var downY = 0f
    private val glass = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = GLASS }
    private val edge = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = EDGE
        style = Paint.Style.STROKE
        strokeWidth = resources.displayMetrics.density
    }
    private val bar = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.argb(0xD9, 0xFF, 0xFF, 0xFF) }
    private val pill = RectF()

    init {
        contentDescription = "Show Dock"
        isClickable = true
        isFocusable = true
        elevation = 6 * resources.displayMetrics.density
    }

    val widthPx get() = dp(88)
    val heightPx get() = dp(DesignTokens.MinTarget.ANDROID)

    override fun onDraw(canvas: Canvas) {
        val w = dp(64).toFloat()
        val h = dp(20).toFloat()
        pill.set((width - w) / 2, height - h - dp(6), (width + w) / 2, height - dp(6).toFloat())
        canvas.drawRoundRect(pill, h / 2, h / 2, glass)
        canvas.drawRoundRect(pill, h / 2, h / 2, edge)
        val line = dp(36).toFloat()
        val thick = dp(4).toFloat()
        canvas.drawRoundRect(pill.centerX() - line / 2, pill.centerY() - thick / 2, pill.centerX() + line / 2,
            pill.centerY() + thick / 2, thick / 2, thick / 2, bar)
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> { downX = event.x; downY = event.y }
            MotionEvent.ACTION_UP -> if (DockHandle.reveals(event.x - downX, event.y - downY, slop)) reveal()
        }
        return true
    }

    override fun performClick(): Boolean {
        super.performClick()
        reveal()
        return true
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()
}
