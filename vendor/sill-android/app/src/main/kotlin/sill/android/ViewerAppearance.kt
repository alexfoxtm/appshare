package sill.android

import android.content.Context
import android.content.ContextWrapper
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.drawable.RippleDrawable
import android.graphics.drawable.StateListDrawable
import android.view.Gravity
import android.view.Menu
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import android.widget.PopupMenu
import android.widget.TextView
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import sill.protocol.DesignTokens
import sill.protocol.DesignTokens.Appearance

internal fun Context.viewerPalette(): DesignTokens.Palette = when (this) {
    is MainActivity -> viewerAppearance.palette
    is ContextWrapper -> baseContext.viewerPalette()
    else -> DesignTokens.Palette.dark
}

internal class ViewerAppearance(private val context: Context, private val onChanged: () -> Unit) {
    private val preferences = context.getSharedPreferences("viewerAppearance", Context.MODE_PRIVATE)
    var selection by mutableStateOf(preferences.getString("selection", null).let { saved ->
        Appearance.entries.firstOrNull { it.name == saved } ?: Appearance.SYSTEM
    })
        private set
    private val systemIsDark: Boolean
        get() = (context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
            Configuration.UI_MODE_NIGHT_YES
    val palette: DesignTokens.Palette get() = selection.palette(systemIsDark)
    val usesLightScheme: Boolean get() = selection == Appearance.LIGHT || (selection == Appearance.SYSTEM && !systemIsDark)

    /** One summary row: Appearance on the left, the current value on the right, a menu on tap. */
    val rows = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        minimumHeight = GalaxyChrome.dp(context, DesignTokens.MinTarget.ANDROID)
        isFocusable = true
        isClickable = true
        defaultFocusHighlightEnabled = false
        setPaddingRelative(
            GalaxyChrome.dp(context, DesignTokens.Space.LG_DP),
            GalaxyChrome.dp(context, DesignTokens.Space.SM_DP),
            GalaxyChrome.dp(context, DesignTokens.Space.LG_DP),
            GalaxyChrome.dp(context, DesignTokens.Space.SM_DP),
        )
        setOnClickListener { openMenu() }
    }
    private val label = TextView(context).apply {
        text = "Appearance"
        gravity = Gravity.CENTER_VERTICAL
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        GalaxyType.BODY.style(this)
    }
    private val value = TextView(context).apply {
        gravity = Gravity.CENTER_VERTICAL or Gravity.END
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        GalaxyType.BODY.style(this)
    }
    private val menu = PopupMenu(context, rows).apply {
        val popup = this
        Appearance.entries.forEach { option -> popup.menu.add(Menu.NONE, option.ordinal, option.ordinal, option.label) }
        popup.menu.setGroupCheckable(Menu.NONE, true, false)
        setOnMenuItemClickListener { item ->
            choose(Appearance.entries[item.itemId])
            true
        }
    }

    init {
        rows.addView(label, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        rows.addView(value, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
    }

    fun restyle() {
        val palette = context.viewerPalette()
        label.setTextColor(palette.textPrimary)
        value.setTextColor(palette.textSecondary)
        value.text = selection.label
        rows.contentDescription = "Appearance, ${selection.label}"
        rows.background = rowChrome(palette)
        Appearance.entries.forEach { option -> menu.menu.findItem(option.ordinal).isChecked = (option == selection) }
    }

    private fun openMenu() {
        if (!rows.isAttachedToWindow) return
        restyle()
        menu.show()
    }

    internal fun choose(option: Appearance) {
        selection = option
        preferences.edit().putString("selection", option.name).apply()
        onChanged()
        restyle()
    }

    /** The row's face and press ripple on the chooser card shape: surface fill, hairline outline, 12 dp. */
    private fun rowChrome(palette: DesignTokens.Palette): RippleDrawable {
        val radius = DesignTokens.Layout.CARD_RADIUS_DP
        fun card() = GalaxyChrome.surface(context, palette.bgSurface, radius).apply {
            setStroke(GalaxyChrome.dp(context, DesignTokens.Layout.HAIRLINE_DP), palette.borderPrimary)
        }
        val face = StateListDrawable().apply {
            addState(intArrayOf(android.R.attr.state_focused), card().apply {
                setStroke(GalaxyChrome.dp(context, DesignTokens.Layout.HAIRLINE_DP) * 2, palette.borderFocus)
            })
            addState(intArrayOf(), card())
        }
        val ripple = DesignTokens.withAlpha(palette.textPrimary, (DesignTokens.State.PRESS_OVERLAY ushr 24) / 255f)
        return RippleDrawable(
            ColorStateList.valueOf(ripple),
            face,
            GalaxyChrome.surface(context, palette.actionPrimary, radius),
        )
    }

    internal fun label(option: Appearance): String = option.label

    private val Appearance.label: String
        get() = when (this) {
            Appearance.SYSTEM -> "System"
            Appearance.LIGHT -> "Light"
            Appearance.DARK -> "Dark"
            Appearance.CUSTOM -> "Lagoon"
        }
}
