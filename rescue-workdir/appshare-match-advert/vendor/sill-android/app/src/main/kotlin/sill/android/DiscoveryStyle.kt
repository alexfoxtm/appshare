package sill.android

import android.app.Activity
import android.content.res.ColorStateList
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Insets
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.InsetDrawable
import android.graphics.drawable.RippleDrawable
import android.graphics.drawable.StateListDrawable
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.ViewOutlineProvider
import android.view.WindowInsets
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.core.util.Consumer
import androidx.core.view.doOnLayout
import androidx.window.layout.FoldingFeature
import androidx.window.layout.WindowInfoTracker
import androidx.window.java.layout.WindowInfoTrackerCallbackAdapter
import sill.protocol.DesignTokens
import sill.protocol.FoldPose
import sill.protocol.FoldPosture
import sill.protocol.HingeBand

/**
 * Discovery column for the Fold. Colours and geometry are the shared AppShare tokens
 * ([DesignTokens], generated from design/tokens.json, the same values as the Mac and iPad), and
 * placement follows [FoldPosture], so the column stays off the hinge. Light and dark system settings
 * both use this palette.
 */
internal object DiscoveryStyle {
    const val MIN_TOUCH_DP = DesignTokens.MinTarget.ANDROID
    const val ROW_MIN_DP = DesignTokens.Layout.ROW_MIN_HEIGHT_DP
    const val COLUMN_MAX_DP = 680
    const val ICON_DP = DesignTokens.Layout.ICON_SLOT_DP
    const val ACCESSORY_DP = DesignTokens.Layout.ACCESSORY_SLOT_DP
    const val ICON_GAP_DP = DesignTokens.Layout.ICON_GAP_DP

    data class Palette(
        val canvas: Int,
        val surface: Int,
        val accent: Int,
        val accentPressed: Int,
        val actionInk: Int,
        val ink: Int,
        val muted: Int,
        val rule: Int,
        val wash: Int,
    ) {
        val channels: List<Int> = listOf(canvas, surface, accent, accentPressed, actionInk, ink, muted, rule, wash)
    }

    val palette = Palette(
        canvas = DesignTokens.Neutral.CANVAS,
        surface = DesignTokens.Neutral.SURFACE,
        accent = DesignTokens.Neutral.ACTION,
        accentPressed = DesignTokens.State.ACTION_PRESSED,
        actionInk = DesignTokens.Neutral.ON_ACTION,
        ink = DesignTokens.Neutral.TEXT,
        muted = DesignTokens.Neutral.SUPPORTING,
        rule = DesignTokens.Neutral.DIVIDER,
        wash = DesignTokens.State.PRESS_OVERLAY,
    )

    object Copy {
        const val YOUR_MACS = "Your Macs"
        const val LOOKING = "Looking for Macs on this network"
        const val LOOKING_NEARBY = "Looking for Macs on this network and nearby"
        const val SEARCH_NEARBY = "Search Nearby"
        const val SEARCH_STOPPED = "Nearby search stopped"
        const val ADD_MAC = "Add a Mac…"
        const val SHOW_TILES = "Show as tiles"
        const val SHOW_LIST = "Show as list"
        const val SIGNED_OUT = "Signed out"
        const val SIGN_IN = "Sign In"
        const val CONNECTED = "Connected through Tailscale"
        const val REQUIRES = "Requires AppShare on your Mac."
        const val SCAN = "Scan Mac QR"
        const val LOOK = "Look again"
        const val MANAGE = "Paired Macs…"
        const val OPEN = "Open"
        const val PAIR = "Pair"
        /** Add a Mac, the same words as the iPad card. The scan is one action; typing is the other. */
        const val SCAN_PROMPT = "On your Mac, choose Pair Device\u2026 in the AppShare menu, then scan the code."
        const val TYPE_PROMPT = "Enter the address and pairing code shown in AppShare on your Mac."
        const val SCAN_THE_CODE = "Scan the code"
        const val ENTER_INSTEAD = "Enter Code Instead"
        const val SCAN_INSTEAD = "Scan Code Instead"
        const val LOCAL_ONLY = "Use a local address or choose this Mac in AppShare Network."
        const val CODE_EXPIRED = "This code expired. Choose Pair Device\u2026 on your Mac for a new one."
        /** Labels that belong on the Add a Mac sheet, not on the chooser. */
        val ADD_MAC_ACTIONS = listOf(SCAN_THE_CODE, ENTER_INSTEAD, SCAN_INSTEAD)
    }

    data class Placement(
        val pose: FoldPose,
        val pageLeft: Int,
        val pageTop: Int,
        val pageWidth: Int,
        val pageHeight: Int,
        val columnWidth: Int,
        val columnX: Int,
        /** Top of the manual footer when it sits below a horizontal hinge. -1 when the footer stays in the column. */
        val footerTop: Int,
    ) {
        val columnLeft: Int get() = pageLeft + columnX
        val columnRight: Int get() = columnLeft + columnWidth
    }

    fun arrange(widthPx: Int, heightPx: Int, density: Float, hinge: HingeBand?): Placement {
        val scale = if (density <= 0f) 1f else density
        val layout = FoldPosture.layout(widthPx, heightPx, hinge)
        val page = layout.picture
        val (columnW, columnX) = column(page.width, scale)
        val footerTop = if (layout.pose == FoldPose.TABLETOP) layout.controls?.top ?: -1 else -1
        return Placement(
            pose = layout.pose,
            pageLeft = page.left,
            pageTop = page.top,
            pageWidth = page.width,
            pageHeight = page.height,
            columnWidth = columnW,
            columnX = columnX,
            footerTop = footerTop,
        )
    }

    internal fun column(pageWidthPx: Int, density: Float): Pair<Int, Int> {
        val pageDp = pageWidthPx / density
        val inset = if (pageDp >= 700f) 80f else 36f
        val columnDp = when {
            pageDp <= 32f -> pageDp.coerceAtLeast(1f)
            pageDp - inset < 1f -> (pageDp - 32f).coerceAtLeast(1f)
            else -> (pageDp - inset).coerceAtMost(COLUMN_MAX_DP.toFloat())
        }
        val columnPx = (columnDp * density).toInt().coerceIn(1, pageWidthPx.coerceAtLeast(1))
        val x = ((pageWidthPx - columnPx) / 2).coerceAtLeast(0)
        return columnPx to x
    }

    fun rgbEqual(color: Int): Boolean {
        val r = (color ushr 16) and 0xFF
        val g = (color ushr 8) and 0xFF
        val b = color and 0xFF
        return r == g && g == b
    }

    fun contrast(foreground: Int, background: Int): Double {
        val hi = maxOf(luminance(foreground), luminance(background))
        val lo = minOf(luminance(foreground), luminance(background))
        return (hi + 0.05) / (lo + 0.05)
    }

    private fun luminance(color: Int): Double {
        fun channel(bits: Int): Double {
            val s = bits / 255.0
            return if (s <= 0.04045) s / 12.92 else Math.pow((s + 0.055) / 1.055, 2.4)
        }
        val r = channel((color ushr 16) and 0xFF)
        val g = channel((color ushr 8) and 0xFF)
        val b = channel(color and 0xFF)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    fun styleTitle(view: TextView) = style(view, palette.ink, GalaxyType.SCREEN_TITLE, heading = true)
    fun styleSection(view: TextView, strong: Boolean) =
        style(view, if (strong) palette.ink else palette.muted, GalaxyType.HEADLINE, heading = true)
    fun styleBody(view: TextView) = style(view, palette.ink, GalaxyType.BODY, heading = false)
    fun styleMuted(view: TextView) = style(view, palette.muted, GalaxyType.CALLOUT, heading = false)
    fun styleCaption(view: TextView) = style(view, palette.muted, GalaxyType.CAPTION, heading = false)
    fun styleStatus(view: TextView) = style(view, palette.ink, GalaxyType.HEADLINE, heading = false)

    private fun style(view: TextView, color: Int, role: GalaxyType, heading: Boolean) {
        view.setTextColor(color)
        role.style(view)
        view.isAccessibilityHeading = heading
    }

    fun styleAction(view: TextView, primary: Boolean, compact: Boolean = false, capsule: Boolean = false) {
        val density = view.resources.displayMetrics.density
        view.minHeight = (MIN_TOUCH_DP * density).toInt()
        view.minWidth = (MIN_TOUCH_DP * density).toInt()
        GalaxyType.HEADLINE.style(view)
        view.isClickable = true
        view.isFocusable = true
        view.isFocusableInTouchMode = false
        view.defaultFocusHighlightEnabled = false
        val padX = (if (compact || primary) DesignTokens.Layout.GUTTER_DP.toFloat() else 0f) * density
        val padY = DesignTokens.Space.MD_DP * density
        view.setPadding(padX.toInt(), padY.toInt(), padX.toInt(), padY.toInt())
        if (primary || compact) {
            view.gravity = Gravity.CENTER
            view.textAlignment = View.TEXT_ALIGNMENT_CENTER
        } else {
            view.gravity = Gravity.CENTER_VERTICAL or Gravity.START
            view.textAlignment = View.TEXT_ALIGNMENT_VIEW_START
        }
        val radius = if (capsule || compact || primary) DesignTokens.Space.XL_DP * density
            else DesignTokens.Layout.CONTROL_RADIUS_DP * density
        val ring = if (primary) palette.actionInk else palette.accent
        if (primary) {
            view.setTextColor(palette.actionInk)
            view.background = buttonFaces(palette.accent, radius, density, ring)
        } else {
            view.setTextColor(palette.accent)
            val fill = if (compact) DesignTokens.Neutral.CONTROL else Color.TRANSPARENT
            view.background = buttonFaces(fill, radius, density, ring)
        }
        // A themed Button tints and elevates its background. The token drawable is the face.
        view.backgroundTintList = null
        view.stateListAnimator = null
        view.isAllCaps = false
    }

    /** A text field on the same 48dp center line as [styleAction]. Control fill, graphite stroke. */
    fun styleField(view: TextView) {
        val density = view.resources.displayMetrics.density
        view.minHeight = (MIN_TOUCH_DP * density).toInt()
        view.setTextColor(palette.ink)
        view.setHintTextColor(palette.muted)
        GalaxyType.BODY.style(view)
        view.gravity = Gravity.CENTER_VERTICAL or Gravity.START
        val padX = DesignTokens.Layout.GUTTER_DP * density
        val padY = DesignTokens.Space.MD_DP * density
        view.setPadding(padX.toInt(), padY.toInt(), padX.toInt(), padY.toInt())
        view.background = GradientDrawable().apply {
            setColor(DesignTokens.Neutral.CONTROL)
            cornerRadius = DesignTokens.Layout.CONTROL_RADIUS_DP * density
            setStroke((DesignTokens.Layout.HAIRLINE_DP * density).toInt().coerceAtLeast(1), palette.rule)
        }
    }

    fun card(density: Float): GradientDrawable = GradientDrawable().apply {
        setColor(palette.surface)
        cornerRadius = DesignTokens.Layout.CARD_RADIUS_DP * density
        setStroke((DesignTokens.Layout.HAIRLINE_DP * density).toInt().coerceAtLeast(1), palette.rule)
    }

    fun rowChrome(selected: Boolean, density: Float): StateListDrawable {
        val stroke = density.toInt().coerceAtLeast(1) * 2
        fun shape(pressed: Boolean, ring: Boolean) = GradientDrawable().apply {
            setColor(if (pressed) palette.wash else Color.TRANSPARENT)
            if (ring) setStroke(stroke, palette.accent)
        }
        return StateListDrawable().apply {
            addState(intArrayOf(android.R.attr.state_focused), shape(pressed = false, ring = true))
            addState(intArrayOf(android.R.attr.state_pressed), shape(pressed = true, ring = selected))
            addState(intArrayOf(), shape(pressed = false, ring = selected))
        }
    }

    fun chooserFeedback(view: View, radiusDp: Int = DesignTokens.Layout.CONTROL_RADIUS_DP) {
        val theme = view.context.viewerPalette()
        val wash = DesignTokens.withAlpha(theme.textPrimary, (DesignTokens.State.PRESS_OVERLAY ushr 24) / 255f)
        val density = view.resources.displayMetrics.density
        val inset = (DesignTokens.Space.XS_DP * density).toInt()
        val ring = (2f * density).toInt().coerceAtLeast(1)
        fun face(fill: Int, focused: Boolean = false) = InsetDrawable(GradientDrawable().apply {
            cornerRadius = radiusDp * density
            setColor(fill)
            if (focused) setStroke(ring, theme.borderFocus)
        }, inset)
        view.isFocusableInTouchMode = false
        view.defaultFocusHighlightEnabled = false
        val focus = StateListDrawable().apply {
            addState(intArrayOf(android.R.attr.state_focused), face(Color.TRANSPARENT, focused = true))
            addState(intArrayOf(android.R.attr.state_hovered), face(wash))
            addState(intArrayOf(), face(Color.TRANSPARENT))
        }
        view.foreground = RippleDrawable(ColorStateList.valueOf(wash), focus, face(theme.borderFocus))
    }

    private fun buttonFaces(fill: Int, radius: Float, density: Float, ringColor: Int): Drawable {
        val width = (2f * density).toInt().coerceAtLeast(1)
        fun shape(color: Int, ring: Boolean) = GradientDrawable().apply {
            setColor(color)
            cornerRadius = radius
            if (ring) setStroke(width, ringColor)
        }
        val faces = StateListDrawable().apply {
            addState(intArrayOf(android.R.attr.state_focused), shape(fill, true))
            addState(intArrayOf(), shape(fill, false))
        }
        val ripple = if (fill == palette.accent) ColorStateList.valueOf(palette.accentPressed)
            else ColorStateList.valueOf(palette.wash)
        return RippleDrawable(ripple, faces, shape(palette.accent, false))
    }

    fun desktopMark(
        density: Float,
        available: Boolean = true,
        color: Int = if (available) palette.ink else palette.muted,
    ): Drawable = DesktopMark(color, density)
    fun networkMark(context: android.content.Context): Drawable =
        requireNotNull(context.getDrawable(R.drawable.ic_appshare_network)).mutate().apply { setTint(palette.accent) }
    fun plusMark(density: Float, color: Int = palette.accent): Drawable = PlusMark(color, density)
    fun chevronMark(density: Float, color: Int = palette.accent): Drawable = ChevronMark(color, density)
    fun radioMark(density: Float, color: Int = palette.accent): Drawable = RadioMark(color, density)
    fun gridMark(density: Float, color: Int = palette.accent): Drawable = GridMark(color, density)
    fun listMark(density: Float, color: Int = palette.accent): Drawable = ListMark(color, density)

    /** A chooser action that is not the one primary: accent label, no fill. */
    fun stylePlain(view: TextView, enabled: Boolean = true) {
        val density = view.resources.displayMetrics.density
        view.background = null
        view.backgroundTintList = null
        view.stateListAnimator = null
        view.isAllCaps = false
        view.letterSpacing = 0f
        view.minHeight = (MIN_TOUCH_DP * density).toInt()
        view.minWidth = (MIN_TOUCH_DP * density).toInt()
        view.setTextColor(if (enabled) palette.accent else palette.muted)
        GalaxyType.HEADLINE.style(view)
        view.gravity = Gravity.CENTER_VERTICAL or Gravity.START
        view.textAlignment = View.TEXT_ALIGNMENT_VIEW_START
        view.setPadding(0, (DesignTokens.Space.SM_DP * density).toInt(), 0, (DesignTokens.Space.SM_DP * density).toInt())
    }

    fun applyCard(view: View) {
        view.background = GalaxyChrome.surface(view.context, outlined = true)
        view.outlineProvider = ViewOutlineProvider.BACKGROUND
        view.clipToOutline = true
    }
}

/** Stroke icon at the shared 28dp slot. Colour comes from the palette; the glyph does not pick its own. */
private abstract class Glyph(color: Int, private val density: Float) : Drawable() {
    protected val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
        this.color = color
    }

    final override fun draw(canvas: Canvas) {
        val w = bounds.width().toFloat()
        val h = bounds.height().toFloat()
        if (w <= 0f || h <= 0f) return
        paint.strokeWidth = (1.6f * density).coerceAtMost(minOf(w, h) * 0.09f)
        onDraw(canvas, w, h)
    }

    abstract fun onDraw(canvas: Canvas, w: Float, h: Float)

    override fun getIntrinsicWidth() = (DiscoveryStyle.ICON_DP * density).toInt().coerceAtLeast(1)
    override fun getIntrinsicHeight() = (DiscoveryStyle.ICON_DP * density).toInt().coerceAtLeast(1)
    override fun setAlpha(alpha: Int) { paint.alpha = alpha }
    override fun setColorFilter(colorFilter: android.graphics.ColorFilter?) { paint.colorFilter = colorFilter }
    @Deprecated("Deprecated in Java")
    override fun getOpacity() = PixelFormat.TRANSLUCENT
}

private class DesktopMark(color: Int, density: Float) : Glyph(color, density) {
    override fun onDraw(canvas: Canvas, w: Float, h: Float) {
        val radius = w * 0.08f
        canvas.drawRoundRect(w * 0.16f, h * 0.14f, w * 0.84f, h * 0.62f, radius, radius, paint)
        canvas.drawLine(w * 0.50f, h * 0.62f, w * 0.50f, h * 0.78f, paint)
        canvas.drawLine(w * 0.32f, h * 0.78f, w * 0.68f, h * 0.78f, paint)
    }
}

private class PlusMark(color: Int, density: Float) : Glyph(color, density) {
    override fun onDraw(canvas: Canvas, w: Float, h: Float) {
        canvas.drawLine(w * 0.50f, h * 0.22f, w * 0.50f, h * 0.78f, paint)
        canvas.drawLine(w * 0.22f, h * 0.50f, w * 0.78f, h * 0.50f, paint)
    }
}

private class ChevronMark(color: Int, density: Float) : Glyph(color, density) {
    override fun onDraw(canvas: Canvas, w: Float, h: Float) {
        val path = Path().apply {
            moveTo(w * 0.38f, h * 0.24f)
            lineTo(w * 0.66f, h * 0.50f)
            lineTo(w * 0.38f, h * 0.76f)
        }
        canvas.drawPath(path, paint)
    }
}

private class RadioMark(color: Int, density: Float) : Glyph(color, density) {
    override fun onDraw(canvas: Canvas, w: Float, h: Float) {
        val fill = Paint(paint).apply { style = Paint.Style.FILL }
        canvas.drawCircle(w * 0.28f, h * 0.50f, minOf(w, h) * 0.07f, fill)
        val sweep = android.graphics.RectF(w * 0.16f, h * 0.28f, w * 0.62f, h * 0.72f)
        canvas.drawArc(sweep, -50f, 100f, false, paint)
        sweep.inset(-w * 0.14f, -h * 0.14f)
        canvas.drawArc(sweep, -50f, 100f, false, paint)
    }
}

private class GridMark(color: Int, density: Float) : Glyph(color, density) {
    override fun onDraw(canvas: Canvas, w: Float, h: Float) {
        val radius = w * 0.06f
        val cells = arrayOf(
            floatArrayOf(0.18f, 0.18f, 0.46f, 0.46f),
            floatArrayOf(0.54f, 0.18f, 0.82f, 0.46f),
            floatArrayOf(0.18f, 0.54f, 0.46f, 0.82f),
            floatArrayOf(0.54f, 0.54f, 0.82f, 0.82f),
        )
        for (cell in cells) {
            canvas.drawRoundRect(w * cell[0], h * cell[1], w * cell[2], h * cell[3], radius, radius, paint)
        }
    }
}

private class ListMark(color: Int, density: Float) : Glyph(color, density) {
    override fun onDraw(canvas: Canvas, w: Float, h: Float) {
        val fill = Paint(paint).apply { style = Paint.Style.FILL }
        val r = minOf(w, h) * 0.045f
        for (y in floatArrayOf(0.28f, 0.50f, 0.72f)) {
            canvas.drawCircle(w * 0.24f, h * y, r, fill)
            canvas.drawLine(w * 0.38f, h * y, w * 0.80f, h * y, paint)
        }
    }
}

/**
 * One workspace column. Flat and cover screens centre it. A vertical hinge keeps it on the wider
 * page. A tabletop hinge keeps the list above the fold and the manual actions below it.
 */
internal class DiscoveryScaffold(private val activity: Activity) : FrameLayout(activity) {
    val column: LinearLayout = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
    val footer: LinearLayout = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
    var onConfigured: (() -> Unit)? = null
    var onPlaced: ((DiscoveryStyle.Placement) -> Unit)? = null

    private val adapter = WindowInfoTrackerCallbackAdapter(WindowInfoTracker.getOrCreate(activity))
    private val consumer = Consumer<androidx.window.layout.WindowLayoutInfo> { info ->
        feature = info.displayFeatures.filterIsInstance<FoldingFeature>().firstOrNull()
        schedulePlace()
    }
    private var feature: FoldingFeature? = null
    private var bars = Insets.NONE
    private var appliedKey: String? = null
    private var posted = false
    private var placing = false

    init {
        setBackgroundColor(context.viewerPalette().bgCanvas)
        setOnApplyWindowInsetsListener { _, insets ->
            bars = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
            schedulePlace()
            insets
        }
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        adapter.addWindowLayoutInfoListener(activity, activity.mainExecutor, consumer)
        applyAppearance()
        requestApplyInsets()
    }

    fun applyAppearance() {
        setBackgroundColor(context.viewerPalette().bgCanvas)
        if (!isAttachedToWindow) return
        val bars = android.view.WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or
            android.view.WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS
        val light = (activity as? MainActivity)?.viewerAppearance?.usesLightScheme == true
        activity.window.insetsController?.setSystemBarsAppearance(if (light) bars else 0, bars)
    }

    override fun onDetachedFromWindow() {
        adapter.removeWindowLayoutInfoListener(consumer)
        super.onDetachedFromWindow()
    }

    override fun onConfigurationChanged(newConfig: android.content.res.Configuration) {
        super.onConfigurationChanged(newConfig)
        appliedKey = null
        onConfigured?.invoke()
        schedulePlace()
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        schedulePlace()
    }

    private fun schedulePlace() {
        if (posted) return
        posted = true
        post {
            posted = false
            place()
        }
    }

    fun dialogWorkspace(): android.graphics.Rect? {
        if (!isAttachedToWindow || width <= 0 || height <= 0) return null
        val hinge = FoldWatch.hingeIn(this, feature) ?: return null
        val page = DiscoveryStyle.arrange(width, height, resources.displayMetrics.density, hinge)
        if (page.pageWidth == width && page.pageHeight == height) return null
        val origin = IntArray(2)
        getLocationOnScreen(origin)
        return android.graphics.Rect(
            page.pageLeft, page.pageTop, page.pageLeft + page.pageWidth, page.pageTop + page.pageHeight,
        ).apply { offset(origin[0], origin[1]) }
    }

    private fun place() {
        if (placing || width <= 0 || height <= 0) return
        val placement = DiscoveryStyle.arrange(width, height, resources.displayMetrics.density, FoldWatch.hingeIn(this, feature))
        val direction = resources.configuration.layoutDirection
        val key = listOf(
            placement.pose, placement.pageLeft, placement.pageTop, placement.pageWidth, placement.pageHeight,
            placement.columnWidth, placement.columnX, placement.footerTop, width, height,
            bars.left, bars.top, bars.right, bars.bottom, direction,
        ).joinToString(":")
        if (key == appliedKey) return
        val savedFocus = findFocus()?.takeIf(::keptAcrossRebuild)?.let { focused ->
            SavedFocus(
                target = focused,
                tag = focused.tag,
                inFooter = isDescendant(focused, footer),
                touchFocusable = focused.isFocusableInTouchMode,
            )
        }
        placing = true
        try {
            rebuild(placement)
            appliedKey = key
        } finally {
            placing = false
        }
        onPlaced?.invoke(placement)
        if (savedFocus != null) restoreFocus(savedFocus)
    }

    private data class SavedFocus(
        val target: View,
        val tag: Any?,
        val inFooter: Boolean,
        val touchFocusable: Boolean,
    )

    private fun rebuild(placement: DiscoveryStyle.Placement) {
        // New scroll views are built for the page, so read the old ones before they are detached.
        val columnHost = scrollAncestor(column)
        val columnOffset = columnHost?.scrollY ?: 0
        val footerHost = scrollAncestor(footer)
        val footerOffset = if (footerHost != null && footerHost !== columnHost) footerHost.scrollY else 0
        (footer.parent as? ViewGroup)?.removeView(footer)
        (column.parent as? ViewGroup)?.removeView(column)
        removeAllViews()
        val locale = resources.configuration.layoutDirection
        column.layoutDirection = locale
        footer.layoutDirection = locale
        val page = pageFrame(placement)
        addView(page.frame, page.params)
        if (placement.footerTop >= 0) {
            val footerFrame = FrameLayout(context)
            val footerParams = LayoutParams(LayoutParams.MATCH_PARENT, (height - placement.footerTop).coerceAtLeast(0))
            footerParams.topMargin = placement.footerTop
            val scroll = ScrollView(context).apply {
                isFocusable = false
                overScrollMode = OVER_SCROLL_IF_CONTENT_SCROLLS
            }
            footerFrame.addView(scroll, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
            mount(scroll, footer, placement, topPad = dp(12), bottomPad = bars.bottom + dp(12))
            addView(footerFrame, footerParams)
            restoreScroll(footer, footerOffset)
        }
        restoreScroll(column, columnOffset)
    }

    /** True when [view] is the list or the manual footer, both of which are reattached. */
    private fun keptAcrossRebuild(view: View): Boolean =
        isDescendant(view, column) || isDescendant(view, footer)

    private fun isDescendant(view: View, ancestor: View): Boolean {
        var current: View? = view
        while (current != null) {
            if (current === ancestor) return true
            current = current.parent as? View
        }
        return false
    }

    private fun scrollAncestor(view: View): ScrollView? {
        var parent = view.parent
        while (parent is View) {
            if (parent is ScrollView) return parent
            parent = parent.parent
        }
        return null
    }

    private fun restoreScroll(child: View, offset: Int, allowRetry: Boolean = true) {
        if (offset <= 0) return
        val scroll = scrollAncestor(child) ?: return
        scroll.doOnLayout {
            val content = scroll.getChildAt(0) ?: return@doOnLayout
            val viewport = (scroll.height - scroll.paddingTop - scroll.paddingBottom).coerceAtLeast(0)
            val max = (content.height - viewport).coerceAtLeast(0)
            // A layout before the column is measured reports no range. One later pass can see it.
            if (allowRetry && max == 0 && content.height == 0) {
                scroll.post { restoreScroll(child, offset, allowRetry = false) }
                return@doOnLayout
            }
            scroll.scrollTo(0, offset.coerceAtMost(max))
        }
    }

    private fun restoreFocus(saved: SavedFocus) {
        val container = if (saved.inFooter) footer else column
        val host = scrollAncestor(container) ?: container
        host.doOnLayout {
            val replacement = if (saved.target.isAttachedToWindow) saved.target
            else saved.tag?.let { container.findViewWithTag<View>(it) }
            if (replacement != null && replacement.isAttachedToWindow) {
                if (saved.touchFocusable && !replacement.isFocusableInTouchMode) {
                    replacement.isFocusableInTouchMode = true
                }
                replacement.requestFocus()
            }
        }
    }

    private fun pageFrame(placement: DiscoveryStyle.Placement): Mounted {
        val frame = FrameLayout(context)
        val params = LayoutParams(placement.pageWidth, placement.pageHeight)
        params.leftMargin = placement.pageLeft
        params.topMargin = placement.pageTop
        val scroll = ScrollView(context).apply {
            isFillViewport = true
            isFocusable = false
            overScrollMode = OVER_SCROLL_IF_CONTENT_SCROLLS
        }
        frame.addView(scroll, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        val topPad = if (placement.pageTop == 0) bars.top + dp(12) else dp(12)
        val bottomPad = if (placement.footerTop >= 0) dp(12) else bars.bottom + dp(16)
        if (placement.footerTop >= 0) {
            mount(scroll, column, placement, topPad, bottomPad)
        } else {
            // The stack is the ScrollView's own child at MATCH_PARENT. fillViewport then measures
            // that child EXACTLY to the viewport, and the weight spacer holds the footer down.
            // A WRAP_CONTENT child never receives that extra height. A taller column still scrolls.
            column.setPadding(0, 0, 0, 0)
            val stack = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
            stack.addView(column, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
            val spacer = View(context).apply { importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO }
            stack.addView(spacer, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, 0, 1f))
            stack.addView(footer, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
            mount(scroll, stack, placement, topPad, bottomPad, fill = true)
        }
        return Mounted(frame, params)
    }

    private fun mount(
        parent: ViewGroup,
        child: LinearLayout,
        placement: DiscoveryStyle.Placement,
        topPad: Int,
        bottomPad: Int,
        fill: Boolean = false,
    ) {
        val pageRight = placement.pageLeft + placement.pageWidth
        // Reserve space for the floating Galaxy side rail: the clearance is a floor, not a sum.
        val edgeClearance = dp(DesignTokens.Space.XXL_DP)
        val safeLeft = maxOf(placement.pageLeft, bars.left, edgeClearance)
        val safeRight = minOf(pageRight, width - maxOf(bars.right, edgeClearance))
        var left = placement.columnLeft.coerceAtLeast(safeLeft)
        var colW = placement.columnWidth
        if (left + colW > safeRight) colW = (safeRight - left).coerceAtLeast(0)
        val childHeight = if (fill) LayoutParams.MATCH_PARENT else LayoutParams.WRAP_CONTENT
        if (fill) {
            // Direct child, so ScrollView's fillViewport pass is the stack's EXACT height.
            val params = FrameLayout.LayoutParams(colW, childHeight)
            params.leftMargin = (left - placement.pageLeft).coerceAtLeast(0)
            child.setPadding(child.paddingLeft, topPad, child.paddingRight, bottomPad)
            parent.addView(child, params)
            return
        }
        val inner = FrameLayout(context).apply { layoutDirection = LAYOUT_DIRECTION_LTR }
        val childParams = FrameLayout.LayoutParams(colW, childHeight)
        childParams.leftMargin = (left - placement.pageLeft).coerceAtLeast(0)
        child.setPadding(0, topPad, 0, bottomPad)
        inner.addView(child, childParams)
        val innerParams = FrameLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT)
        parent.addView(inner, innerParams)
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()

    private class Mounted(val frame: FrameLayout, val params: LayoutParams)
}
