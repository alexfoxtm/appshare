package sill.android

import android.content.Context
import android.graphics.Typeface
import android.util.TypedValue
import android.view.View
import android.widget.LinearLayout
import android.widget.TextView
import sill.protocol.DesignTokens
import sill.protocol.WindowPicker

/**
 * The Hidden pill for a minimized or off-screen window on the main Galaxy list.
 *
 * The list shows it by calling [show] on the row's label column. The pill is not a control:
 * the row stays, and its existing choose still brings that window forward or unminimizes it.
 * [kept] does not remove titled minimized windows or windows on another Space.
 */
internal object HiddenWindowPill {
    const val LABEL = "Hidden"
    /** Porthole's pick hint. The row's choose does this; the pill only names the state. */
    const val HINT = "Brings this window forward and shows it"
    /** SwiftUI `.caption`. Type sizes are not design tokens. */
    private const val CAPTION_SP = 12f
    /** White edge, the same 16 percent as the iPhone capsule stroke. */
    private const val STROKE_ALPHA = 0.16f
    /** Taller than the caption, so the drawable clamps it to a capsule. */
    private const val CAPSULE_RADIUS_DP = 1000

    fun applies(choice: WindowPicker.Choice, galleryOnly: Boolean = false): Boolean =
        !galleryOnly &&
            choice.kind == WindowPicker.WINDOW_KIND &&
            choice.detailMatchesWire &&
            (choice.detail == "Minimized" || choice.detail == "Off-screen")

    /** Every choice, same order. Minimized and other-Space rows stay. */
    fun kept(choices: List<WindowPicker.Choice>): List<WindowPicker.Choice> = choices.toList()

    /** What the row can append when it speaks a marked window. */
    fun spoken(choice: WindowPicker.Choice, galleryOnly: Boolean = false): String? =
        if (applies(choice, galleryOnly)) "$LABEL, $HINT" else null

    fun view(context: Context): TextView = TextView(context).apply {
        text = LABEL
        setTextColor(DesignTokens.Neutral.TEXT)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, CAPTION_SP)
        typeface = Typeface.create(Typeface.DEFAULT, 600, false)
        maxLines = 1
        isClickable = false
        isLongClickable = false
        isFocusable = false
        isFocusableInTouchMode = false
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        contentDescription = spokenLabel()
        val padH = GalaxyChrome.dp(context, DesignTokens.Space.SM_DP)
        val padV = GalaxyChrome.dp(context, DesignTokens.Space.XS_DP)
        setPadding(padH, padV, padH, padV)
        background = GalaxyChrome.surface(
            context,
            color = DesignTokens.Neutral.CONTROL,
            radiusDp = CAPSULE_RADIUS_DP,
        ).apply {
            setStroke(
                GalaxyChrome.dp(context, DesignTokens.Layout.HAIRLINE_DP),
                DesignTokens.withAlpha(DesignTokens.Neutral.TEXT, STROKE_ALPHA),
            )
        }
    }

    /**
     * Adds the pill when [choice] is minimized or off-screen on the main list.
     * Returns false for a window the list should leave unmarked, without removing the row.
     */
    fun show(labels: LinearLayout, choice: WindowPicker.Choice, galleryOnly: Boolean = false): Boolean {
        if (!applies(choice, galleryOnly)) return false
        labels.addView(view(labels.context), LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT,
        ))
        return true
    }

    private fun spokenLabel(): String = "$LABEL, $HINT"
}
