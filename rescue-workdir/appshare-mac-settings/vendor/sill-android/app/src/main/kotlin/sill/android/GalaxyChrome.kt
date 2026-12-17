package sill.android

import android.app.AlertDialog
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.Rect
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.graphics.drawable.StateListDrawable
import android.text.TextUtils
import android.text.format.Formatter
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.ViewTreeObserver
import android.view.WindowInsets
import android.view.WindowManager
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.Button
import android.widget.FrameLayout
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import sill.protocol.DesignTokens
import kotlin.math.roundToInt

/**
 * The session pill, measured to sit on the picture instead of the shared full-width bars.
 * Capsule radius, a short height and a translucent fill replace [DesignTokens] on this screen.
 */
internal object SessionPill {
    /** 6 pt pad + 42 pt button + 6 pt pad. The capsule radius is half of whatever height is laid out. */
    const val HEIGHT_DP = 54
    const val BUTTON_DP = 42
    const val ICON_DP = 28
    const val SYMBOL_DP = 17
    const val PAD_H_DP = 6
    const val PAD_V_DP = 6
    const val GAP_DP = 4
    const val TOP_GAP_DP = 10
    const val DIVIDER_DP = 26
    const val TITLE_SP = 15
    const val SUBTITLE_SP = 12
    const val NAME_HIDE_DP = 340
    const val SWITCHER_RADIUS_DP = 22
    const val SWITCHER_MAX_DP = 440
    const val SWITCHER_MIN_DP = 160
    const val SWITCHER_GUTTER_DP = 48
    const val SWITCHER_GAP_DP = 10
    const val TAB_DP = 124
    const val HANDLE_ICON_DP = 18
    const val HANDLE_DASH_W_DP = 26
    const val HANDLE_DASH_H_DP = 4
    const val HANDLE_INNER_GAP_DP = 7
    const val HANDLE_PAD_H_DP = 12
    const val HANDLE_PAD_V_DP = 6
    const val HANDLE_OUTER_DP = 8
    const val HANDLE_GLASS_W_DP = HANDLE_ICON_DP + HANDLE_INNER_GAP_DP + HANDLE_DASH_W_DP + HANDLE_PAD_H_DP * 2
    const val HANDLE_GLASS_H_DP = HANDLE_ICON_DP + HANDLE_PAD_V_DP * 2
    const val HANDLE_WIDTH_DP = HANDLE_GLASS_W_DP + HANDLE_OUTER_DP * 2
    /** The glass is 30 pt. The button stays a full 48 dp target. */
    const val HANDLE_HEIGHT_DP = 48
    const val SHADOW_RADIUS_DP = 11
    const val SHADOW_Y_DP = 10
    /** Idle time before the open pill tucks to the Show Controls handle. A stream touch tucks sooner. */
    const val TUCK_AFTER_MS = 3_000L
    /** `#0A0A0C` at 45% over the blur, with a 1 dp edge at white 16%. */
    /** The near-black glass tint matches the iPhone pill and is not a Graphite step. */
    const val FILL = 0x730A0A0C // Pill glass tint, no token step. design-literal-ok
    /** White washes over video. Each alpha rounds to the same byte as before (41, 31, 242, 92, 191). */
    val STROKE = DesignTokens.withAlpha(DesignTokens.Fg.PRIMARY, 0.16f)
    const val DIVIDER = DesignTokens.Border.SECONDARY_ON_VIDEO
    val INK = DesignTokens.withAlpha(DesignTokens.Fg.PRIMARY, 0.95f)
    val MUTED = DesignTokens.withAlpha(DesignTokens.Text.PRIMARY, 0.36f)
    val DASH = DesignTokens.withAlpha(DesignTokens.Fg.PRIMARY, 0.75f)

    /** App name cap from the bar width: 96 / 150 / 260. Hidden by the caller under [NAME_HIDE_DP]. */
    fun nameLimit(barDp: Float): Int = when {
        barDp < 520f -> 96
        barDp < 760f -> 150
        else -> 260
    }
}

/** Material 3 presentation for AppShare's native Android Views. */
internal object GalaxyChrome {
    enum class Tone { FILLED, TONAL, TEXT }

    fun dp(context: Context, value: Int): Int =
        (value * context.resources.displayMetrics.density).roundToInt()

    fun surface(
        context: Context,
        color: Int = context.viewerPalette().bgSurface,
        radiusDp: Int = DesignTokens.Layout.CARD_RADIUS_DP,
        outlined: Boolean = false,
    ): GradientDrawable = GradientDrawable().apply {
        setColor(color)
        cornerRadius = dp(context, radiusDp).toFloat()
        if (outlined) setStroke(dp(context, DesignTokens.Layout.HAIRLINE_DP), context.viewerPalette().borderPrimary)
    }

    fun action(
        view: TextView,
        tone: Tone = Tone.TONAL,
        palette: DesignTokens.Palette = view.context.viewerPalette(),
    ) {
        val context = view.context
        val control = palette.bgControl
        val action = palette.actionPrimary
        val (fill, ink) = when (tone) {
            Tone.FILLED -> action to palette.textOnAction
            Tone.TONAL -> control to palette.textPrimary
            Tone.TEXT -> android.graphics.Color.TRANSPARENT to palette.textPrimary
        }
        val ripple = DesignTokens.withAlpha(ink, (DesignTokens.State.PRESS_OVERLAY ushr 24) / 255f)
        val radius = DesignTokens.Space.XL_DP
        val face = StateListDrawable().apply {
            addState(intArrayOf(-android.R.attr.state_enabled), surface(
                context, if (tone == Tone.FILLED) control else fill, radius,
            ))
            addState(intArrayOf(android.R.attr.state_focused), surface(
                context, fill, radius,
            ).apply { setStroke(dp(context, DesignTokens.Layout.HAIRLINE_DP) * 2, ink) })
            addState(intArrayOf(), surface(context, fill, radius))
        }
        view.backgroundTintList = null
        view.background = RippleDrawable(
            ColorStateList.valueOf(ripple), face, surface(context, action, radius),
        )
        view.setTextColor(ColorStateList(
            arrayOf(intArrayOf(-android.R.attr.state_enabled), intArrayOf()),
            intArrayOf(palette.textSecondary, ink),
        ))
        view.minWidth = dp(context, DesignTokens.MinTarget.ANDROID)
        view.minHeight = dp(context, DesignTokens.MinTarget.ANDROID)
        view.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
        view.typeface = Typeface.create(view.typeface ?: Typeface.DEFAULT, 600, false)
        view.setPaddingRelative(dp(context, DesignTokens.Space.LG_DP), dp(context, DesignTokens.Space.SM_DP),
            dp(context, DesignTokens.Space.LG_DP), dp(context, DesignTokens.Space.SM_DP))
        if (view is Button) {
            view.isAllCaps = false
            view.stateListAnimator = null
        }
    }

    /**
     * Present an app-owned dialog without taking over its cancel, dismiss or button callbacks.
     * [radiusDp] and [outlined] draw a card sheet, such as the radius.lg file offer.
     */
    fun show(
        dialog: AlertDialog,
        sheet: Boolean = false,
        anchor: View? = null,
        pane: Rect? = null,
        workspace: (() -> Rect?)? = null,
        keyboardInput: Boolean = false,
        maxWidthDp: Int = if (sheet) 480 else 420,
        keepKeyboardInPane: Boolean = false,
        alignEndOnWidePane: Boolean = false,
        radiusDp: Int = DesignTokens.Radius.XL_DP,
        outlined: Boolean = false,
        palette: DesignTokens.Palette = DesignTokens.Palette.dark,
    ): AlertDialog {
        val firstShow = !dialog.isShowing
        if (firstShow) dialog.show()
        val window = dialog.window ?: return dialog
        if (firstShow) {
            val context = dialog.context
            val background = surface(context, palette.bgSurface, radiusDp)
            if (outlined) {
                background.setStroke(dp(context, DesignTokens.Layout.HAIRLINE_DP), palette.borderPrimary)
            }
            window.setBackgroundDrawable(background)
            window.setDimAmount(0.44f)
            if (sheet && (window.attributes.softInputMode and WindowManager.LayoutParams.SOFT_INPUT_MASK_ADJUST) == 0) {
                window.setSoftInputMode(window.attributes.softInputMode or WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
            }
            dialog.getButton(AlertDialog.BUTTON_POSITIVE)?.let { action(it, Tone.FILLED, palette = palette) }
            dialog.getButton(AlertDialog.BUTTON_NEGATIVE)?.let { action(it, Tone.TEXT, palette = palette) }
            dialog.getButton(AlertDialog.BUTTON_NEUTRAL)?.let { action(it, Tone.TEXT, palette = palette) }
        }
        var current = workspace?.invoke() ?: pane
        position(dialog, sheet, anchor, current, keyboardInput, maxWidthDp, keepKeyboardInPane, alignEndOnWidePane)
        if (firstShow && workspace != null && anchor != null) {
            val initialObserver = anchor.viewTreeObserver
            var anchorWidth = anchor.width
            var anchorHeight = anchor.height
            var density = anchor.resources.configuration.densityDpi
            val listener = ViewTreeObserver.OnGlobalLayoutListener {
                val next = workspace()
                if (next != current || anchorWidth != anchor.width || anchorHeight != anchor.height ||
                    density != anchor.resources.configuration.densityDpi) {
                    current = next
                    anchorWidth = anchor.width
                    anchorHeight = anchor.height
                    density = anchor.resources.configuration.densityDpi
                    position(dialog, sheet, anchor, next, keyboardInput, maxWidthDp, keepKeyboardInPane, alignEndOnWidePane)
                }
            }
            initialObserver.addOnGlobalLayoutListener(listener)
            window.decorView.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
                override fun onViewAttachedToWindow(view: View) = Unit

                override fun onViewDetachedFromWindow(view: View) {
                    val observer = if (initialObserver.isAlive) initialObserver else anchor.viewTreeObserver
                    if (observer.isAlive) observer.removeOnGlobalLayoutListener(listener)
                    view.removeOnAttachStateChangeListener(this)
                }
            })
        }
        return dialog
    }

    private fun position(
        dialog: AlertDialog, sheet: Boolean, anchor: View?, pane: Rect?, keyboardInput: Boolean, maxWidthDp: Int,
        keepKeyboardInPane: Boolean, alignEndOnWidePane: Boolean,
    ) {
        val window = dialog.window ?: return
        val context = dialog.context
        val manager = (anchor?.context ?: context).getSystemService(WindowManager::class.java) ?: return
        val metrics = manager.currentWindowMetrics
        val insets = metrics.windowInsets.getInsets(
            WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout(),
        )
        val safe = Rect(metrics.bounds).apply {
            left += insets.left
            right -= insets.right
            top += insets.top
            bottom -= insets.bottom
        }
        val region = Rect(safe)
        if (pane != null && !region.intersect(pane)) region.set(safe)
        val sideMargin = dp(context, DesignTokens.Layout.GUTTER_DP)
        val gap = dp(context, DesignTokens.Space.SM_DP)
        val maxWidth = dp(context, maxWidthDp)
        val width = minOf(region.width() - sideMargin * 2, maxWidth).coerceAtLeast(1)
        val paneLimitsHeight = region.top != safe.top || region.bottom != safe.bottom
        if (keyboardInput) {
            val adjustMask = WindowManager.LayoutParams.SOFT_INPUT_MASK_ADJUST
            val oldMode = window.attributes.softInputMode
            val adjustMode = when {
                paneLimitsHeight && keepKeyboardInPane -> WindowManager.LayoutParams.SOFT_INPUT_ADJUST_NOTHING
                paneLimitsHeight -> WindowManager.LayoutParams.SOFT_INPUT_ADJUST_PAN
                else -> WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE
            }
            if ((oldMode and adjustMask) != adjustMode) window.setSoftInputMode((oldMode and adjustMask.inv()) or adjustMode)
        }
        val height = if (paneLimitsHeight) {
            val maxHeight = (region.height() - 2 * gap).coerceAtLeast(1)
            window.decorView.measure(
                View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(maxHeight, View.MeasureSpec.AT_MOST),
            )
            window.decorView.measuredHeight.coerceIn(1, maxHeight)
        } else ViewGroup.LayoutParams.WRAP_CONTENT
        val gravity = (if (sheet) Gravity.BOTTOM else Gravity.CENTER_VERTICAL) or Gravity.CENTER_HORIZONTAL
        val centerX = if (alignEndOnWidePane && region.width() >= dp(context, 600)) {
            if (anchor?.layoutDirection == View.LAYOUT_DIRECTION_RTL) region.left + sideMargin + width / 2
            else region.right - sideMargin - width / 2
        } else region.centerX()
        val x = centerX - safe.centerX()
        val y = if (sheet) safe.bottom - region.bottom + gap else region.centerY() - safe.centerY()
        val params = window.attributes
        if (params.width == width && params.height == height && params.gravity == gravity && params.x == x && params.y == y) return
        params.width = width
        params.height = height
        params.gravity = gravity
        params.x = x
        params.y = y
        window.attributes = params
    }

    /** A capsule. The corner is half the laid-out height so the pill stays round as it grows. */
    fun sessionCapsule(context: Context, radiusDp: Int = SessionPill.HEIGHT_DP): GradientDrawable = GradientDrawable().apply {
        setColor(SessionPill.FILL)
        cornerRadius = dp(context, radiusDp).toFloat()
        setStroke(dp(context, 1).coerceAtLeast(1), SessionPill.STROKE)
    }

    /** Chevron for the open session pill. [up] is the control that collapses it. */
    fun chevron(context: Context, up: Boolean): Drawable = PillChevron(up, dp(context, SessionPill.SYMBOL_DP))

    /** App icon and the 26×4 white dash, drawn together for the tucked Show Controls handle. */
    fun showControlsMark(context: Context, icon: Drawable? = null): Drawable = ShowControlsMark(
        icon,
        dp(context, SessionPill.HANDLE_ICON_DP),
        dp(context, SessionPill.HANDLE_DASH_W_DP),
        dp(context, SessionPill.HANDLE_DASH_H_DP),
        dp(context, SessionPill.HANDLE_INNER_GAP_DP),
    )

    /** Glass inset by the handle's outer pad, so the 48 dp target is larger than the capsule. */
    fun showControlsPlate(context: Context): Drawable {
        val glass = sessionCapsule(context)
        val side = dp(context, SessionPill.HANDLE_OUTER_DP)
        val vertical = dp(context, SessionPill.HANDLE_HEIGHT_DP - SessionPill.HANDLE_GLASS_H_DP) / 2
        return android.graphics.drawable.InsetDrawable(glass, side, vertical.coerceAtLeast(side), side, vertical.coerceAtLeast(side))
    }
}

private class PillChevron(private val up: Boolean, private val pixels: Int) : Drawable() {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = DesignTokens.Neutral.TEXT
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }

    override fun draw(canvas: Canvas) {
        val size = minOf(bounds.width(), bounds.height()).toFloat()
        if (size <= 0f) return
        paint.strokeWidth = (size / 10f).coerceAtLeast(2f)
        canvas.save()
        canvas.translate(bounds.exactCenterX(), bounds.exactCenterY())
        if (up) canvas.scale(1f, -1f)
        val w = size * 0.22f
        val h = size * 0.12f
        canvas.drawLine(-w, -h, 0f, h, paint)
        canvas.drawLine(0f, h, w, -h, paint)
        canvas.restore()
    }

    override fun getIntrinsicWidth() = pixels
    override fun getIntrinsicHeight() = pixels
    override fun setAlpha(alpha: Int) { paint.alpha = alpha }
    override fun setColorFilter(colorFilter: android.graphics.ColorFilter?) { paint.colorFilter = colorFilter }
    @Deprecated("Deprecated in Android")
    override fun getOpacity() = PixelFormat.TRANSLUCENT
}

/** The app icon at 18 pt and a 26×4 capsule at white 75%, centred as one group. */
private class ShowControlsMark(
    private val icon: Drawable?,
    private val iconPx: Int,
    private val dashW: Int,
    private val dashH: Int,
    private val gap: Int,
) : Drawable() {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = SessionPill.DASH
        style = Paint.Style.FILL
    }

    override fun draw(canvas: Canvas) {
        if (bounds.width() <= 0 || bounds.height() <= 0) return
        val groupW = iconPx + gap + dashW
        val left = bounds.exactCenterX() - groupW / 2f
        val iconTop = bounds.exactCenterY() - iconPx / 2f
        val drawn = icon?.constantState?.newDrawable()?.mutate()
        if (drawn != null) {
            drawn.setBounds(left.toInt(), iconTop.toInt(), (left + iconPx).toInt(), (iconTop + iconPx).toInt())
            drawn.draw(canvas)
        } else {
            paint.style = Paint.Style.STROKE
            paint.color = SessionPill.INK
            paint.strokeWidth = (iconPx / 10f).coerceAtLeast(2f)
            canvas.drawRoundRect(left, iconTop, left + iconPx, iconTop + iconPx, iconPx * 0.22f, iconPx * 0.22f, paint)
        }
        val dashLeft = left + iconPx + gap
        val dashTop = bounds.exactCenterY() - dashH / 2f
        paint.style = Paint.Style.FILL
        paint.color = SessionPill.DASH
        val radius = dashH / 2f
        canvas.drawRoundRect(dashLeft, dashTop, dashLeft + dashW, dashTop + dashH, radius, radius, paint)
    }

    override fun getIntrinsicWidth() = iconPx + gap + dashW
    override fun getIntrinsicHeight() = maxOf(iconPx, dashH)
    override fun setAlpha(alpha: Int) { paint.alpha = alpha }
    override fun setColorFilter(colorFilter: android.graphics.ColorFilter?) { paint.colorFilter = colorFilter }
    @Deprecated("Deprecated in Android")
    override fun getOpacity() = PixelFormat.TRANSLUCENT
}

/**
 * The docked transfer card (C14 with C13): bg.surface at radius.lg with a border.primary outline and no
 * shadow. A brand file icon (C12 sm), the title in headline and the file in callout, then the 4 dp
 * determinate bar with the percent and the byte count in mono, and a secondary Cancel.
 */
internal class GalaxyTransferBanner(
    context: Context,
    title: String,
    detail: String,
    status: String,
    cancelLabel: String,
    cancelDescription: String,
    onCancel: () -> Unit,
) : LinearLayout(context) {
    private val palette = context.viewerPalette()
    private val bar = GalaxyStyles.progressBar(context).apply { isIndeterminate = true }
    private val percentText = TextView(context).apply {
        setTextColor(palette.textPrimary)
        GalaxyType.MONO.style(this)
        maxLines = 1
        visibility = GONE
    }
    private val statusText = TextView(context).apply {
        setTextColor(palette.textSecondary)
        GalaxyType.FOOTNOTE.style(this)
        text = status
    }
    private var counting = false

    init {
        orientation = VERTICAL
        background = GalaxyChrome.surface(context, radiusDp = DesignTokens.Radius.LG_DP, outlined = true)
        val pad = dp(DesignTokens.Space.LG_DP)
        setPaddingRelative(pad, pad, dp(DesignTokens.Space.SM_DP), dp(DesignTokens.Space.XS_DP))
        val wrap = LayoutParams.WRAP_CONTENT
        addView(LinearLayout(context).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPaddingRelative(0, 0, dp(DesignTokens.Space.SM_DP), 0)
            addView(GalaxyStyles.featuredIcon(context,
                ViewerIcon(ViewerGlyph.FILE, dp(DesignTokens.Component.FeaturedIcon.GLYPH_SM_DP), AppShareTone.BRAND.featured.mark),
                GalaxyStyles.FeaturedSize.SM, brand = true), LayoutParams(wrap, wrap))
            addView(LinearLayout(context).apply {
                orientation = VERTICAL
                // The iPhone's card: what is happening in callout text.secondary, the file itself
                // in headline text.primary underneath it.
                addView(TextView(context).apply {
                    setTextColor(palette.textSecondary)
                    GalaxyType.CALLOUT.style(this)
                    text = title
                })
                addView(TextView(context).apply {
                    setTextColor(palette.textPrimary)
                    GalaxyType.HEADLINE.style(this)
                    isAccessibilityHeading = true
                    text = detail
                    maxLines = 2
                    ellipsize = TextUtils.TruncateAt.MIDDLE
                }, LayoutParams(LayoutParams.MATCH_PARENT, wrap).apply { topMargin = dp(DesignTokens.Layout.LINE_GAP_DP) })
            }, LayoutParams(0, wrap, 1f).apply { marginStart = dp(DesignTokens.Layout.ICON_GAP_DP) })
        })
        addView(bar, LayoutParams(LayoutParams.MATCH_PARENT, dp(DesignTokens.Component.Progress.HEIGHT_DP)).apply {
            topMargin = dp(DesignTokens.Space.MD_DP)
            marginEnd = dp(DesignTokens.Space.SM_DP)
        })
        addView(LinearLayout(context).apply {
            gravity = Gravity.CENTER_VERTICAL
            addView(percentText, LayoutParams(wrap, wrap).apply { marginEnd = dp(DesignTokens.Space.SM_DP) })
            addView(statusText, LayoutParams(0, wrap, 1f))
            addView(Button(context).apply {
                text = cancelLabel
                contentDescription = cancelDescription
                GalaxyStyles.button(this, ButtonHierarchy.SECONDARY, ButtonSize.SM, palette = palette)
                setOnClickListener { onCancel() }
            }, LayoutParams(wrap, wrap).apply { marginStart = dp(DesignTokens.Space.SM_DP) })
        }, LayoutParams(LayoutParams.MATCH_PARENT, wrap).apply { topMargin = dp(DesignTokens.Space.XS_DP) })
    }

    fun setProgress(received: Long, total: Long) {
        val percent = if (total > 0L) GalaxyStyles.percent(received, total) else null
        if (total > 0L) {
            bar.isIndeterminate = false
            bar.progress = ((received * GalaxyStyles.PROGRESS_MAX) / total).toInt().coerceIn(0, GalaxyStyles.PROGRESS_MAX)
            val text = "$percent%"
            if (percentText.text != text) percentText.text = text
            percentText.visibility = VISIBLE
        }
        // TalkBack reads the bar's own label and value, as VoiceOver does on the iPhone.
        bar.contentDescription = "File transfer progress"
        if (percent != null && android.os.Build.VERSION.SDK_INT >= 30) bar.stateDescription = "$percent%"
        if (!counting) {
            counting = true
            GalaxyType.MONO_CAPTION.style(statusText)
        }
        val bytes = "${Formatter.formatShortFileSize(context, received)} of ${Formatter.formatShortFileSize(context, total)}"
        if (statusText.text != bytes) statusText.text = bytes
    }

    private fun dp(value: Int) = GalaxyChrome.dp(context, value)
}

internal class GalaxyClipboardSwitch(
    context: Context,
    label: String,
    checked: Boolean,
    showLabel: Boolean,
    private val palette: DesignTokens.Palette,
    onChange: (Boolean) -> Boolean,
) : LinearLayout(context) {
    private var checked = checked
    private val track = FrameLayout(context)
    private val thumb = View(context)
    private val inset = dp(DesignTokens.Space.XS_DP)

    init {
        gravity = Gravity.CENTER_VERTICAL or Gravity.END
        minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
        isFocusable = true
        contentDescription = label
        if (showLabel) {
            val gutter = dp(DesignTokens.Layout.GUTTER_DP)
            setPaddingRelative(gutter, 0, gutter, 0)
            addView(TextView(context).apply {
                text = label
                setTextColor(palette.textPrimary)
                GalaxyType.BODY.style(this)
                importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
            }, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f).apply {
                marginEnd = dp(DesignTokens.Space.SM_DP)
            })
        }
        val height = dp(DesignTokens.MinTarget.ANDROID - DesignTokens.Space.MD_DP)
        val width = dp(DesignTokens.MinTarget.ANDROID + DesignTokens.Space.SM_DP)
        track.addView(thumb, FrameLayout.LayoutParams(height - inset * 2, height - inset * 2))
        thumb.background = GalaxyChrome.surface(context, palette.textPrimary, DesignTokens.Radius.FULL_DP)
        addView(track, LayoutParams(width, height))
        renderChecked()
        setOnClickListener {
            this.checked = onChange(!this.checked)
            renderChecked()
        }
    }

    override fun getAccessibilityClassName(): CharSequence = "android.widget.Switch"

    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        super.onInitializeAccessibilityNodeInfo(info)
        info.isCheckable = true
        info.isChecked = checked
    }

    private fun renderChecked() {
        val fill = if (checked) palette.fgBrand else palette.bgControl
        track.background = StateListDrawable().apply {
            fun face(border: Int) = GalaxyChrome.surface(context, fill, DesignTokens.Radius.FULL_DP).apply {
                setStroke(dp(DesignTokens.Layout.HAIRLINE_DP), border)
            }
            addState(intArrayOf(android.R.attr.state_focused), face(palette.borderFocus))
            addState(intArrayOf(), face(if (checked) fill else palette.borderPrimary))
        }
        track.isDuplicateParentStateEnabled = true
        thumb.layoutParams = (thumb.layoutParams as FrameLayout.LayoutParams).apply {
            gravity = Gravity.CENTER_VERTICAL or if (checked) Gravity.END else Gravity.START
            marginStart = inset
            marginEnd = inset
        }
    }

    private fun dp(value: Int) = GalaxyStyles.dp(context, value)
}

internal class GalaxyClipboardOffCard(context: Context, shareSwitch: GalaxyClipboardSwitch) : LinearLayout(context) {
    init {
        gravity = Gravity.CENTER_VERTICAL
        isClickable = true
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        background = GalaxyChrome.surface(context, context.viewerPalette().bgSurface, DesignTokens.Radius.LG_DP, outlined = true)
        val padding = dp(DesignTokens.Space.MD_DP)
        setPaddingRelative(padding, padding, padding, padding)

        val iconSize = dp(DesignTokens.Component.Icon.MD_DP)
        addView(ImageView(context).apply {
            setImageDrawable(ViewerIcon(ViewerGlyph.CLIPBOARD, iconSize, context.viewerPalette().textSecondary))
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        }, LayoutParams(iconSize, iconSize).apply { marginEnd = padding })

        addView(LinearLayout(context).apply {
            orientation = VERTICAL
            addView(TextView(context).apply {
                text = "Share clipboard off"
                setTextColor(context.viewerPalette().textPrimary)
                GalaxyType.CALLOUT.style(this, weight = 600)
            })
            addView(TextView(context).apply {
                text = "Text stays on this device while this is off."
                setTextColor(context.viewerPalette().textSecondary)
                GalaxyType.CAPTION.style(this)
            })
        }, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f).apply { marginEnd = padding })
        addView(shareSwitch, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
    }

    private fun dp(value: Int) = GalaxyStyles.dp(context, value)
}

/**
 * The clipboard chip over the picture, after the iPhone's ClipboardChip: a bg.surface capsule with a
 * border.primary hairline (depth from the surface step on OLED, no shadow), a clipboard glyph,
 * "Paste on <Mac>" and where the text goes, the Paste button and Dismiss. It never reads this
 * device's clipboard: Paste does, on the tap, through MainActivity's clipboard client.
 */
internal class GalaxyClipboardChip(
    context: Context,
    mac: String,
    subtitle: String,
    onPaste: () -> Unit,
    onDismiss: () -> Unit,
) : LinearLayout(context) {
    init {
        val home = mac.ifBlank { "the Mac" }
        orientation = HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
        isClickable = false
        background = GalaxyChrome.surface(context, context.viewerPalette().bgSurface, DesignTokens.Radius.FULL_DP, outlined = true)
        setPaddingRelative(dp(DesignTokens.Space.MD_DP), 0, dp(DesignTokens.Space.XS_DP), 0)

        addView(ImageView(context).apply {
            setImageDrawable(ViewerIcon(ViewerGlyph.CLIPBOARD, dp(DesignTokens.Component.Icon.MD_DP), context.viewerPalette().textSecondary))
            scaleType = ImageView.ScaleType.FIT_CENTER
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        }, LayoutParams(dp(DesignTokens.Component.Icon.MD_DP), dp(DesignTokens.Component.Icon.MD_DP)).apply {
            marginEnd = dp(DesignTokens.Space.SM_DP)
        })

        addView(LinearLayout(context).apply {
            orientation = VERTICAL
            // One element for the words; Paste and Dismiss are their own, as on the iPhone.
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_YES
            accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
            contentDescription = "Paste on $home. Sends the text you copied on this Galaxy to $home’s clipboard. $subtitle"
            addView(TextView(context).apply {
                text = "Paste on $home"
                setTextColor(context.viewerPalette().textPrimary)
                GalaxyType.CALLOUT.style(this, weight = 600)
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.MIDDLE
                importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
            })
            addView(TextView(context).apply {
                text = subtitle
                setTextColor(context.viewerPalette().textSecondary)
                GalaxyType.CAPTION.style(this)
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
                importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
            })
        }, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))

        addView(Button(context).apply {
            text = "Paste"
            GalaxyStyles.button(this, ButtonHierarchy.SECONDARY, ButtonSize.SM)
            setOnClickListener { onPaste() }
        }, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
            marginStart = dp(DesignTokens.Space.SM_DP)
        })

        addView(ImageButton(context).apply {
            contentDescription = "Dismiss"
            scaleType = ImageView.ScaleType.CENTER
            setImageDrawable(ViewerIcon(ViewerGlyph.CLOSE, dp(DesignTokens.Component.Icon.MD_DP), context.viewerPalette().textSecondary))
            setPadding(0, 0, 0, 0)
            background = RippleDrawable(
                ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY), null,
                GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(context.viewerPalette().bgControl) },
            )
            setOnClickListener { onDismiss() }
        }, LayoutParams(dp(DesignTokens.MinTarget.ANDROID), dp(DesignTokens.MinTarget.ANDROID)))
    }

    private fun dp(value: Int) = GalaxyChrome.dp(context, value)
}
