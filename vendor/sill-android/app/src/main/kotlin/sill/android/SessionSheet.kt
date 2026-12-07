package sill.android

import android.app.Activity
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Typeface
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.Switch
import android.widget.TextView
import java.util.concurrent.Executor
import sill.protocol.DesignTokens.Layout
import sill.protocol.DesignTokens.MinTarget
import sill.protocol.DesignTokens.Neutral
import sill.protocol.DesignTokens.Space

/** Native controls shared by the two session sheets. The caller owns capability and dismissal. */
internal class SessionSheet(context: Context) : LinearLayout(context) {
    private fun dp(value: Int) = GalaxyChrome.dp(context, value)
    private val gutter = dp(Layout.GUTTER_DP)
    val body = LinearLayout(context).apply {
        orientation = VERTICAL
        setPadding(gutter, dp(Space.MD_DP), gutter, dp(Space.MD_DP))
    }

    init {
        orientation = VERTICAL
        background = GalaxyChrome.surface(context, Neutral.CANVAS, Space.XL_DP, outlined = true)
        clipToOutline = true
        addView(ScrollView(context).apply { addView(body) }, LayoutParams(MATCH_PARENT, WRAP_CONTENT, 1f))
    }

    fun settingsHeader(host: String, done: () -> Unit) = header("Settings", host, done)

    fun header(title: String, detail: String, done: () -> Unit) {
        val heading = LinearLayout(context).apply {
            orientation = VERTICAL
            addView(TextView(context).apply {
                text = title
                textSize = 24f
                typeface = Typeface.create(Typeface.DEFAULT, 600, false)
                setTextColor(Neutral.TEXT)
                isAccessibilityHeading = true
            })
            addView(caption(detail).apply {
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
            })
        }
        val bar = LinearLayout(context).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(gutter, dp(Space.MD_DP), gutter, dp(Space.SM_DP))
            addView(heading, LayoutParams(0, WRAP_CONTENT, 1f))
            addView(command("Done", tone = GalaxyChrome.Tone.TONAL, action = done).apply {
                gravity = Gravity.CENTER
            })
        }
        addView(bar, 0)
    }

    fun disconnectFooter(label: String, action: () -> Unit) {
        val footer = command(label, ViewerGlyph.DISCONNECT, tone = GalaxyChrome.Tone.TONAL, action = action)
        footer.typeface = Typeface.create(Typeface.DEFAULT, 600, false)
        addView(footer, LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply {
            setMargins(gutter, 0, gutter, dp(Space.MD_DP))
        })
    }

    fun caption(label: String) = TextView(context).apply {
        text = label
        textSize = 13f
        setTextColor(Neutral.SUPPORTING)
    }

    fun group(label: String? = null): LinearLayout {
        if (label != null) body.addView(caption(label).apply {
            isAccessibilityHeading = true
            setPaddingRelative(gutter, dp(Space.SM_DP), gutter, 0)
        })
        return LinearLayout(context).apply {
            orientation = VERTICAL
            background = GalaxyChrome.surface(context)
            clipToOutline = true
            body.addView(this, LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply {
                if (body.childCount > 0) topMargin = dp(Space.SM_DP)
            })
        }
    }

    fun divider(group: LinearLayout, inset: Int = Layout.GUTTER_DP) {
        if (group.childCount == 0) return
        group.addView(View(context).apply {
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
            setBackgroundColor(Neutral.DIVIDER)
        }, LayoutParams(MATCH_PARENT, dp(Layout.HAIRLINE_DP)).apply {
            marginStart = dp(inset)
            marginEnd = gutter
        })
    }

    /** Reflow at the actual pane width and font scale, including when the fold moves. */
    fun commandStrip(group: LinearLayout): LinearLayout = object : LinearLayout(context) {
        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val column = View.MeasureSpec.getSize(widthMeasureSpec) /
                (resources.displayMetrics.density * resources.configuration.fontScale) < childCount * 96
            orientation = if (column) VERTICAL else HORIZONTAL
            for (i in 0 until childCount) {
                val params = getChildAt(i).layoutParams as LayoutParams
                params.width = if (column) MATCH_PARENT else 0
                params.weight = if (column) 0f else 1f
            }
            super.onMeasure(widthMeasureSpec, heightMeasureSpec)
        }
    }.also { group.addView(it, LayoutParams(MATCH_PARENT, WRAP_CONTENT)) }

    fun command(label: String, icon: ViewerGlyph? = null, nav: Boolean = false,
                tone: GalaxyChrome.Tone = GalaxyChrome.Tone.TEXT, tile: Boolean = false,
                action: () -> Unit) = Button(context, null, android.R.attr.borderlessButtonStyle).apply {
        text = label
        GalaxyChrome.action(this, tone)
        val primary = tone == GalaxyChrome.Tone.FILLED
        val ink = if (primary) Neutral.ON_ACTION else Neutral.TEXT
        typeface = Typeface.create(Typeface.DEFAULT, if (primary) 600 else 400, false)
        textSize = if (tile) 14f else 16f
        gravity = if (tile) Gravity.CENTER else Gravity.START or Gravity.CENTER_VERTICAL
        val glyph = icon?.let { glyph(it, ink) }
        val end = if (nav) glyph(ViewerGlyph.NEXT, if (primary) ink else Neutral.SUPPORTING) else null
        setCompoundDrawablesRelative(if (tile) null else glyph, if (tile) glyph else null, end, null)
        compoundDrawablePadding = dp(if (tile) Space.XS_DP else Layout.ICON_GAP_DP)
        val inset = if (tile) dp(Space.XS_DP) else gutter
        setPaddingRelative(inset, dp(Space.SM_DP), inset, dp(Space.SM_DP))
        setOnClickListener { action() }
    }

    fun toggle(label: String, checked: Boolean, icon: ViewerGlyph? = null, action: (Boolean) -> Unit) =
        Switch(context).apply {
            text = label
            textSize = 16f
            setTextColor(Neutral.TEXT)
            minimumHeight = dp(MinTarget.ANDROID)
            setPaddingRelative(gutter, dp(Space.SM_DP), gutter, dp(Space.SM_DP))
            switchPadding = dp(Layout.ICON_GAP_DP)
            compoundDrawablePadding = dp(Layout.ICON_GAP_DP)
            setCompoundDrawablesRelative(icon?.let { glyph(it, Neutral.TEXT) }, null, null, null)
            styleSwitch(this)
            isChecked = checked
            setOnCheckedChangeListener { _, on -> action(on) }
        }

    private fun glyph(icon: ViewerGlyph, ink: Int) = ViewerIcon(icon, dp(Space.XL_DP), ink).apply {
        val width = dp(if (icon == ViewerGlyph.NEXT) Space.LG_DP else Layout.ICON_SLOT_DP)
        setBounds(0, 0, width, dp(Space.XL_DP))
        isAutoMirrored = icon == ViewerGlyph.NEXT
    }

    companion object {
        /** Presents the sudo sheet. The reply is a signature or a decline. The Mac password is not typed. */
        fun presentApproval(
            activity: Activity,
            comparison: String,
            challenge: ByteArray,
            macID: String,
            executor: Executor,
            onApprove: (ByteArray) -> Unit,
            onDecline: () -> Unit,
        ) {
            ApprovalSheet(activity).show(comparison, challenge, macID, executor, onApprove, onDecline)
        }

        fun styleSwitch(view: Switch) {
            val states = arrayOf(intArrayOf(-android.R.attr.state_enabled), intArrayOf(android.R.attr.state_checked), intArrayOf())
            view.thumbTintList = ColorStateList(states, intArrayOf(Neutral.SUPPORTING, Neutral.ACTION, Neutral.SUPPORTING))
            view.trackTintList = ColorStateList(states, intArrayOf(Neutral.CONTROL, Neutral.SUPPORTING, Neutral.DIVIDER))
        }
    }
}
