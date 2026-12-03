package sill.android

import android.app.AlertDialog
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Rect
import android.graphics.Typeface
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

/** Material 3 presentation for AppShare's native Android Views. */
internal object GalaxyChrome {
    enum class Tone { FILLED, TONAL, OUTLINED, TEXT }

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
            Tone.OUTLINED, Tone.TEXT -> android.graphics.Color.TRANSPARENT to DesignTokens.Neutral.TEXT
        }
        val radius = DesignTokens.Space.XL_DP
        val face = StateListDrawable().apply {
            addState(intArrayOf(-android.R.attr.state_enabled), surface(
                context, if (tone == Tone.FILLED) DesignTokens.Neutral.CONTROL else fill, radius,
                outlined = tone == Tone.OUTLINED,
            ))
            addState(intArrayOf(android.R.attr.state_focused), surface(
                context, fill, radius, outlined = true,
            ).apply { setStroke(dp(context, DesignTokens.Layout.HAIRLINE_DP) * 2, ink) })
            addState(intArrayOf(), surface(context, fill, radius, outlined = tone == Tone.OUTLINED))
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
