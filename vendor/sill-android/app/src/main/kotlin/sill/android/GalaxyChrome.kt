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
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView
import sill.protocol.DesignTokens
import kotlin.math.roundToInt

/**
 * The session pill, measured to sit on the picture instead of the shared full-width bars.
 * Capsule radius, a short height and a translucent fill replace [DesignTokens] on this screen.
 */
internal object SessionPill {
    const val HEIGHT_DP = 48
    const val BUTTON_DP = 40
    const val ICON_DP = 28
    const val PAD_H_DP = 8
    const val PAD_V_DP = 4
    const val GAP_DP = 4
    const val TOP_GAP_DP = 8
    const val HANDLE_WIDTH_DP = 72
    const val HANDLE_HEIGHT_DP = 28
    /** Idle time before the open pill tucks to the Show Controls handle. A stream touch tucks sooner. */
    const val TUCK_AFTER_MS = 3_000L
    /** Dark glass, lighter than the canvas so the capsule reads on the picture and on the bars. */
    const val FILL = 0xF03A3A3C.toInt()
    const val STROKE = 0x55FFFFFF
}

/** Material 3 presentation for AppShare's native Android Views. */
internal object GalaxyChrome {
    enum class Tone { FILLED, TONAL, TEXT }

    fun dp(context: Context, value: Int): Int =
        (value * context.resources.displayMetrics.density).roundToInt()

    fun surface(
        context: Context,
        color: Int = DesignTokens.Neutral.SURFACE,
        radiusDp: Int = DesignTokens.Layout.CARD_RADIUS_DP,
        outlined: Boolean = false,
    ): GradientDrawable = GradientDrawable().apply {
        setColor(color)
        cornerRadius = dp(context, radiusDp).toFloat()
        if (outlined) setStroke(dp(context, DesignTokens.Layout.HAIRLINE_DP), DesignTokens.Neutral.DIVIDER)
    }

    fun action(view: TextView, tone: Tone = Tone.TONAL) {
        val context = view.context
        val (fill, ink) = when (tone) {
            Tone.FILLED -> DesignTokens.Neutral.ACTION to DesignTokens.Neutral.ON_ACTION
            Tone.TONAL -> DesignTokens.Neutral.CONTROL to DesignTokens.Neutral.TEXT
            Tone.TEXT -> android.graphics.Color.TRANSPARENT to DesignTokens.Neutral.TEXT
        }
        val radius = DesignTokens.Space.XL_DP
        val face = StateListDrawable().apply {
            addState(intArrayOf(-android.R.attr.state_enabled), surface(
                context, if (tone == Tone.FILLED) DesignTokens.Neutral.CONTROL else fill, radius,
            ))
            addState(intArrayOf(android.R.attr.state_focused), surface(
                context, fill, radius, outlined = true,
            ).apply { setStroke(dp(context, DesignTokens.Layout.HAIRLINE_DP) * 2, ink) })
            addState(intArrayOf(), surface(context, fill, radius))
        }
        view.backgroundTintList = null
        view.background = RippleDrawable(
            ColorStateList.valueOf(if (tone == Tone.FILLED) DesignTokens.State.ACTION_PRESSED else DesignTokens.State.PRESS_OVERLAY),
            face, surface(context, DesignTokens.Neutral.ACTION, radius),
        )
        view.setTextColor(ColorStateList(
            arrayOf(intArrayOf(-android.R.attr.state_enabled), intArrayOf()),
            intArrayOf(DesignTokens.Neutral.SUPPORTING, ink),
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

    /** Present an app-owned dialog without taking over its cancel, dismiss or button callbacks. */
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
    ): AlertDialog {
        val firstShow = !dialog.isShowing
        if (firstShow) dialog.show()
        val window = dialog.window ?: return dialog
        if (firstShow) {
            window.setBackgroundDrawable(surface(dialog.context, radiusDp = DesignTokens.Space.XL_DP))
            window.setDimAmount(0.44f)
            if (sheet && (window.attributes.softInputMode and WindowManager.LayoutParams.SOFT_INPUT_MASK_ADJUST) == 0) {
                window.setSoftInputMode(window.attributes.softInputMode or WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
            }
            dialog.getButton(AlertDialog.BUTTON_POSITIVE)?.let { action(it, Tone.FILLED) }
            dialog.getButton(AlertDialog.BUTTON_NEGATIVE)?.let { action(it, Tone.TEXT) }
            dialog.getButton(AlertDialog.BUTTON_NEUTRAL)?.let { action(it, Tone.TEXT) }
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
    fun sessionCapsule(context: Context): GradientDrawable = GradientDrawable().apply {
        setColor(SessionPill.FILL)
        cornerRadius = dp(context, SessionPill.HEIGHT_DP).toFloat()
        setStroke(dp(context, 1).coerceAtLeast(1), SessionPill.STROKE)
    }

    /** Chevron for the open session pill. [up] is the control that collapses it. */
    fun chevron(context: Context, up: Boolean): Drawable = PillChevron(up, dp(context, 18))

    /** Window glyph and a short dash, drawn together for the tucked Show Controls handle. */
    fun showControlsMark(context: Context): Drawable = ShowControlsMark(dp(context, 36), dp(context, 16))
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

/** A small window and a short horizontal mark, centred as one group. */
private class ShowControlsMark(private val widthPx: Int, private val heightPx: Int) : Drawable() {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = DesignTokens.Neutral.TEXT
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }

    override fun draw(canvas: Canvas) {
        val h = bounds.height().toFloat()
        if (h <= 0f || bounds.width() <= 0) return
        paint.strokeWidth = (h / 8f).coerceAtLeast(2f)
        val icon = h * 0.72f
        val gap = h * 0.28f
        val dash = h * 0.46f
        val left = bounds.exactCenterX() - (icon + gap + dash) / 2f
        val top = bounds.exactCenterY() - icon / 2f
        canvas.drawRoundRect(left, top, left + icon, top + icon, icon * 0.18f, icon * 0.18f, paint)
        val title = top + icon * 0.30f
        canvas.drawLine(left, title, left + icon, title, paint)
        val dashLeft = left + icon + gap
        val dashY = bounds.exactCenterY()
        canvas.drawLine(dashLeft, dashY, dashLeft + dash, dashY, paint)
    }

    override fun getIntrinsicWidth() = widthPx
    override fun getIntrinsicHeight() = heightPx
    override fun setAlpha(alpha: Int) { paint.alpha = alpha }
    override fun setColorFilter(colorFilter: android.graphics.ColorFilter?) { paint.colorFilter = colorFilter }
    @Deprecated("Deprecated in Android")
    override fun getOpacity() = PixelFormat.TRANSLUCENT
}

internal class GalaxyTransferBanner(
    context: Context,
    title: String,
    detail: String,
    status: String,
    cancelLabel: String,
    cancelDescription: String,
    onCancel: () -> Unit,
) : LinearLayout(context) {
    private val bar = ProgressBar(context, null, android.R.attr.progressBarStyleHorizontal).apply {
        isIndeterminate = true
        max = 1000
        progressTintList = ColorStateList.valueOf(DesignTokens.Neutral.ACTION)
        progressBackgroundTintList = ColorStateList.valueOf(DesignTokens.Neutral.CONTROL)
    }
    private val statusText = TextView(context).apply {
        DiscoveryStyle.styleMuted(this)
        text = status
    }

    init {
        orientation = VERTICAL
        background = GalaxyChrome.surface(context, outlined = true)
        elevation = dp(DesignTokens.Space.SM_DP).toFloat()
        val pad = dp(DesignTokens.Space.MD_DP)
        setPadding(pad, dp(DesignTokens.Space.SM_DP), pad, dp(DesignTokens.Space.XS_DP))
        addView(TextView(context).apply {
            DiscoveryStyle.styleBody(this)
            isAccessibilityHeading = true
            text = title
        })
        addView(TextView(context).apply {
            DiscoveryStyle.styleMuted(this)
            text = detail
            maxLines = 2
            ellipsize = TextUtils.TruncateAt.END
        })
        addView(bar, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(DesignTokens.Space.SM_DP)
        })
        addView(LinearLayout(context).apply {
            gravity = Gravity.CENTER_VERTICAL
            addView(statusText, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
            addView(Button(context).apply {
                text = cancelLabel
                contentDescription = cancelDescription
                GalaxyChrome.action(this, GalaxyChrome.Tone.TEXT)
                setOnClickListener { onCancel() }
            }, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
        })
    }

    fun setProgress(received: Long, total: Long) {
        if (total > 0L) {
            bar.isIndeterminate = false
            bar.progress = ((received * 1000L) / total).toInt().coerceIn(0, 1000)
        }
        val bytes = "${Formatter.formatShortFileSize(context, received)} of ${Formatter.formatShortFileSize(context, total)}"
        if (statusText.text != bytes) statusText.text = bytes
    }

    private fun dp(value: Int) = GalaxyChrome.dp(context, value)
}
