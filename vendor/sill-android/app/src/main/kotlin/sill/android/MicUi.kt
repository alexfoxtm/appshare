package sill.android

import android.content.Context
import android.view.Gravity
import android.view.View
import android.widget.Button
import android.widget.LinearLayout
import android.widget.Switch
import android.widget.TextView
import sill.protocol.DesignTokens
import sill.protocol.MicPanel

/**
 * The activity owns permission and consent for the exact microphone scope. This row displays
 * its decision and forwards taps.
 */
class MicConsentRow(
    context: Context,
    private val onConsent: (Boolean) -> Unit,
    onChooseApp: () -> Unit,
) : LinearLayout(context) {
    private val title = TextView(context)
    private val detail = TextView(context)
    private val toggle = Switch(context)
    private val chooseApp = Button(context)
    /** C2/C7: while the mic is on, an error dot badge that says so in words. */
    private val micOn = GalaxyStyles.badge(context, MIC_ON, AppShareTone.ERROR, GalaxyStyles.BadgeKind.DOT).apply {
        visibility = View.GONE
    }
    private var rendering = false

    init {
        orientation = HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        val gutter = dp(DesignTokens.Layout.GUTTER_DP)
        val verticalInset = dp(DesignTokens.Space.MD_DP)
        setPadding(gutter, verticalInset, gutter, verticalInset)
        minimumHeight = dp(DesignTokens.MinTarget.ANDROID)

        val text = LinearLayout(context).apply { orientation = VERTICAL }
        GalaxyType.BODY.style(title)
        title.setTextColor(DesignTokens.Text.PRIMARY)
        DiscoveryStyle.styleMuted(detail)
        detail.setPadding(0, dp(DesignTokens.Space.XS_DP), 0, 0)
        text.addView(title)
        text.addView(micOn, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(DesignTokens.Layout.LINE_GAP_DP)
        })
        text.addView(detail)
        chooseApp.text = "Choose App"
        GalaxyChrome.action(chooseApp, GalaxyChrome.Tone.TONAL)
        chooseApp.setOnClickListener { onChooseApp() }
        chooseApp.visibility = View.GONE
        text.addView(chooseApp, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(DesignTokens.Space.SM_DP)
        })
        text.setOnClickListener {
            if (toggle.isEnabled) toggle.toggle()
        }
        addView(text, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))

        SessionSheet.styleSwitch(toggle)
        toggle.setOnCheckedChangeListener { _, checked ->
            if (!rendering) onConsent(checked)
        }
        toggle.minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
        toggle.minimumWidth = dp(DesignTokens.MinTarget.ANDROID)
        addView(toggle, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
            marginStart = dp(DesignTokens.Layout.ICON_GAP_DP)
        })
    }

    fun render(panel: MicPanel, chooseApp: Boolean) {
        rendering = true
        title.text = panel.title
        detail.text = panel.detail
        toggle.isEnabled = panel.enabled
        toggle.isChecked = panel.consent
        toggle.contentDescription = panel.title
        toggle.visibility = if (chooseApp) View.GONE else View.VISIBLE
        this.chooseApp.visibility = if (chooseApp) View.VISIBLE else View.GONE
        micOn.visibility = if (showsMicOn(panel)) View.VISIBLE else View.GONE
        rendering = false
        visibility = View.VISIBLE
    }

    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()

    companion object {
        /** The badge's word. Never empty: hue alone never says the mic is on. */
        const val MIC_ON = "Mic on"

        /** The mic is on while sharing is turned on and the row can act on it. */
        internal fun showsMicOn(panel: MicPanel): Boolean = panel.consent && panel.enabled
    }
}
