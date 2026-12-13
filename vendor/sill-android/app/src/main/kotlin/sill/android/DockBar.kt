package sill.android

import android.annotation.SuppressLint
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Outline
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.RectF
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.ViewOutlineProvider
import android.view.ViewPropertyAnimator
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import sill.protocol.DesignTokens

/**
 * The client glass dock: the bar, the grip, and any catcher.
 * Full Screen Mirror is full-screen, and on this client that picture fills the window (full-window).
 * An app-window share keeps the dock. A false result draws nothing and reserves no inset.
 */
internal object GlassDock {
    fun renders(fullScreenMirror: Boolean, appWindow: Boolean): Boolean = !fullScreenMirror && appWindow
}

/** A Dock action after the tiles (Full Screen Mirror's Fill/Fit, Keyboard and Settings): the toolbar's action. */
internal data class DockShortcut(
    val key: String, val glyph: ViewerGlyph, val label: String, val description: String,
    val on: Boolean = false, val enabled: Boolean = true,
)

/**
 * The Dock shelf (design S5): `bg.surface` at [SHELF] over the [MATERIAL] frost, `radius.xl`, a
 * `border.secondary` hairline. The iPhone dock's layout (DockView.swift) stays: shadow radius 12, tiles 46 with a
 * 10 dp gap, and an 88 by 44 grip that fades in 0.25 s. [BLACK] is the shadow's colour only.
 * The picture is a sibling in this window, so the bar cannot sample it.
 */
internal object DockChrome {
    const val RADIUS_DP = DesignTokens.Radius.XL_DP
    const val SHELF = 0.92f
    const val BLACK = 0.35f
    const val MATERIAL = 0.12f
    const val SHADOW_RADIUS_DP = 12
    const val SHADOW_DY_DP = 4
    const val PAD_H_DP = 12
    const val PAD_TOP_DP = 8
    const val PAD_BOTTOM_DP = 4
    const val GAP_DP = 10
    const val TILE_DP = 46
    const val TILE_FILL = 0.13f
    const val TILE_FILL_CURRENT = 0.30f
    const val TILE_STROKE = 0.10f
    const val TILE_STROKE_CURRENT = 0.45f
    const val GRIP_WIDTH_DP = 88
    const val GRIP_HEIGHT_DP = 44
    const val GRIP_BAR_W_DP = 36
    const val GRIP_BAR_H_DP = 4
    const val GRIP_PAD_H_DP = 14
    const val GRIP_PAD_V_DP = 8
    const val GRIP_RADIUS_DP = 10
    const val GRIP_BAR = 0.85f
    const val GRIP_FADE_MS = 250L

    fun wash(alpha: Float, white: Boolean): Int = DesignTokens.withAlpha(if (white) 0xFFFFFF else 0x000000, alpha)
}

/** A tile plate that keeps the stroke it draws, so a test can read the iPhone's 10% and 45% edges. */
internal class TilePlateDrawable : GradientDrawable() {
    var strokeColor: Int = Color.TRANSPARENT
        private set

    fun stroke(width: Int, color: Int) {
        strokeColor = color
        setStroke(width, color)
    }
}

/** The shelf: a white frost, `bg.surface` at 92 %, and the `border.secondary` hairline. [shadow] draws the grip's drop shadow. */
internal class DockGlassDrawable(
    private val density: Float,
    radiusDp: Int = DockChrome.RADIUS_DP,
    private val shadow: Boolean = false,
) : Drawable() {
    val radiusPx = radiusDp * density
    val materialColor: Int = DockChrome.wash(DockChrome.MATERIAL, white = true)
    val washColor: Int = DesignTokens.withAlpha(DesignTokens.Bg.SURFACE, DockChrome.SHELF)
    val strokeColor: Int = DesignTokens.Border.SECONDARY
    private val rect = RectF()
    private val materialPaint: Paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = materialColor }
    private val washPaint: Paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = washColor }
    private val strokePaint: Paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = strokeColor
        style = Paint.Style.STROKE
        strokeWidth = density.coerceAtLeast(1f)
    }
    private val shadowPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.TRANSPARENT
        if (shadow) {
            setShadowLayer(DockChrome.SHADOW_RADIUS_DP * density, 0f, DockChrome.SHADOW_DY_DP * density,
                DockChrome.wash(DockChrome.BLACK, white = false))
        }
    }

    override fun draw(canvas: Canvas) {
        rect.set(bounds)
        if (shadow) canvas.drawRoundRect(rect, radiusPx, radiusPx, shadowPaint)
        canvas.drawRoundRect(rect, radiusPx, radiusPx, materialPaint)
        canvas.drawRoundRect(rect, radiusPx, radiusPx, washPaint)
        val half = strokePaint.strokeWidth / 2f
        rect.inset(half, half)
        val inner = (radiusPx - half).coerceAtLeast(0f)
        canvas.drawRoundRect(rect, inner, inner, strokePaint)
    }

    override fun getOutline(outline: Outline) {
        outline.setRoundRect(bounds, radiusPx)
    }

    override fun setAlpha(alpha: Int) = Unit

    override fun setColorFilter(colorFilter: android.graphics.ColorFilter?) = Unit

    @Deprecated("Deprecated in Java")
    override fun getOpacity(): Int = PixelFormat.TRANSLUCENT
}

/**
 * The Dock drawn (MirrorDock.kt): rounded tiles on the shelf, an `fg.brand` dot under the current tile,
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
    private val side get() = dp(DockChrome.TILE_DP)
    /** The current tile is scrolled into view at the next layout that has room: after new tiles, and on opening. */
    private var revealPending = false

    init {
        background = DockGlassDrawable(resources.displayMetrics.density)
        outlineProvider = ViewOutlineProvider.BACKGROUND
        clipToOutline = true
        val density = resources.displayMetrics.density
        elevation = DockChrome.SHADOW_RADIUS_DP * density
        outlineSpotShadowColor = DockChrome.wash(DockChrome.BLACK, white = false)
        outlineAmbientShadowColor = DockChrome.wash(DockChrome.BLACK, white = false)
        isClickable = true
        contentDescription = "Dock"
        scroll.isHorizontalScrollBarEnabled = false
        scroll.overScrollMode = OVER_SCROLL_NEVER
        scroll.isFillViewport = false
        row.setPadding(dp(DockChrome.PAD_H_DP), dp(DockChrome.PAD_TOP_DP), dp(DockChrome.PAD_H_DP), dp(DockChrome.PAD_BOTTOM_DP))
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
        spaceRow()
        if (revealCurrent) revealPending = true
    }

    /** The iPhone row is an HStack with one gap. The first child keeps the row's own padding. */
    private fun spaceRow() {
        for (index in 0 until row.childCount) {
            val child = row.getChildAt(index)
            val params = child.layoutParams as LinearLayout.LayoutParams
            params.marginStart = if (index == 0) 0 else dp(DockChrome.GAP_DP)
            params.marginEnd = 0
            child.layoutParams = params
        }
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
        }
    }

    private fun tileView(tile: DockTile): View {
        val face: View = when (val action = tile.action) {
            is DockAction.Desktop -> TextView(context).apply {
                text = tile.label
                gravity = Gravity.CENTER
                // The desktop selector: the shown desktop in fg.primary, the others in fg.secondary.
                setTextColor(if (tile.current) DesignTokens.Fg.PRIMARY else DesignTokens.Fg.SECONDARY)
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
        return column(face, caption, if (tile.current) DockChrome.TILE_FILL_CURRENT else DockChrome.TILE_FILL,
            if (tile.current) DockChrome.TILE_STROKE_CURRENT else DockChrome.TILE_STROKE,
            when {
                tile.current -> DesignTokens.Fg.BRAND
                tile.running -> DesignTokens.Fg.PRIMARY
                else -> null
            }, tile.description) { pick(tile) }.apply {
            tag = tile.key
            isEnabled = tile.enabled
            alpha = if (tile.enabled || tile.current) 1f else 0.5f
            isSelected = tile.current
        }
    }

    private fun shortcutView(item: DockShortcut): View =
        column(glyphView(item.glyph), item.label, if (item.on) DockChrome.TILE_FILL_CURRENT else DockChrome.TILE_FILL,
            if (item.on) DockChrome.TILE_STROKE_CURRENT else null, null, item.description) { shortcut(item.key) }.apply {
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

    /** [dot] is the colour of the dot under the tile, `fg.brand` for the current one; null leaves the slot empty. */
    private fun column(face: View, caption: String?, fillAlpha: Float, strokeAlpha: Float?, dot: Int?,
                       description: String, action: () -> Unit): LinearLayout = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        gravity = Gravity.CENTER_HORIZONTAL
        minimumWidth = dp(DesignTokens.MinTarget.ANDROID)
        minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
        contentDescription = description
        isFocusable = true
        val plate = FrameLayout(context).apply {
            background = RippleDrawable(ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY),
                TilePlateDrawable().apply {
                    cornerRadius = side * 0.24f
                    setColor(DockChrome.wash(fillAlpha, white = true))
                    if (strokeAlpha != null) stroke(dp(1).coerceAtLeast(1), DockChrome.wash(strokeAlpha, white = true))
                }, null)
            addView(face, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
            isDuplicateParentStateEnabled = true
        }
        addView(plate, LinearLayout.LayoutParams(side, side))
        if (caption != null) addView(TextView(context).apply {
            text = caption
            GalaxyType.BAR_LABEL.style(this)
            setTextColor(DesignTokens.Text.SECONDARY)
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
                setColor(dot ?: DesignTokens.Fg.BRAND)
            }
            visibility = if (dot != null) VISIBLE else INVISIBLE
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        }, LinearLayout.LayoutParams(dp(4), dp(4)).apply { topMargin = dp(3) })
        layoutParams = LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT)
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
    private val density = resources.displayMetrics.density
    private val glass = DockGlassDrawable(density, DockChrome.GRIP_RADIUS_DP, shadow = true)
    private val bar = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = DockChrome.wash(DockChrome.GRIP_BAR, white = true) }

    init {
        contentDescription = "Show Dock"
        isClickable = true
        isFocusable = true
        // The pill's shadow is drawn with setShadowLayer, which software layers honor.
        setLayerType(LAYER_TYPE_SOFTWARE, null)
    }

    val widthPx get() = dp(DockChrome.GRIP_WIDTH_DP)
    val heightPx get() = dp(DockChrome.GRIP_HEIGHT_DP)

    /** StreamView fades the handle. A caller's duration is put back to 0.25 s before the next frame. */
    override fun animate(): ViewPropertyAnimator {
        val animator = super.animate().setDuration(DockChrome.GRIP_FADE_MS)
        post { animator.setDuration(DockChrome.GRIP_FADE_MS) }
        return animator
    }

    override fun onDraw(canvas: Canvas) {
        val glassW = dp(DockChrome.GRIP_BAR_W_DP + DockChrome.GRIP_PAD_H_DP * 2)
        val glassH = dp(DockChrome.GRIP_BAR_H_DP + DockChrome.GRIP_PAD_V_DP * 2)
        val left = (width - glassW) / 2
        val top = (height - glassH) / 2
        glass.setBounds(left, top, left + glassW, top + glassH)
        glass.draw(canvas)
        val line = dp(DockChrome.GRIP_BAR_W_DP).toFloat()
        val thick = dp(DockChrome.GRIP_BAR_H_DP).toFloat()
        val cx = width / 2f
        val cy = height / 2f
        canvas.drawRoundRect(cx - line / 2f, cy - thick / 2f, cx + line / 2f, cy + thick / 2f, thick / 2f, thick / 2f, bar)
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
