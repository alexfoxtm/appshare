package sill.android

import android.content.Context
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.MotionEvent
import android.view.accessibility.AccessibilityEvent
import android.widget.LinearLayout
import android.widget.SeekBar
import android.widget.TextView
import sill.protocol.DesignTokens
import sill.protocol.ScopedSliderAdjuster

/**
 * The compact native adjustment for a Mac slider (kind 219): the slider's own label when it has one, the value, and a
 * platform [SeekBar] over the slider's positions (each allowed value, or a continuous scale). A drag only previews;
 * letting go, or one TalkBack or keyboard step, reports the position and where it began through [onRelease]. A
 * cancelled touch (the system took the gesture) reports nothing and puts the thumb back. The picture stays visible
 * around it, and it has no buttons: a picture tap, Back or any change of share closes it.
 */
internal class ScopedSliderPanel(context: Context, private val onRelease: (position: Int, from: Int) -> Unit) :
    LinearLayout(context) {
    private val title = TextView(context)
    private val valueText = TextView(context)
    val seekBar = SeekBar(context)
    private var shown: ScopedSliderAdjuster.Shown? = null
    private var tracking = false
    /** Where the touch under way began, and whether the system cancelled it. */
    private var touchStart = 0
    private var cancelled = false
    /** The bar's position before its latest change: where a TalkBack or keyboard step began. */
    private var lastProgress = 0

    init {
        orientation = VERTICAL
        visibility = GONE
        isClickable = true
        val pad = dp(DesignTokens.Space.MD_DP)
        setPadding(pad, dp(DesignTokens.Space.SM_DP), pad, dp(DesignTokens.Space.SM_DP))
        background = GradientDrawable().apply {
            setColor(DesignTokens.Neutral.SURFACE)
            cornerRadius = dp(DesignTokens.Layout.CARD_RADIUS_DP).toFloat()
        }
        val row = LinearLayout(context).apply { orientation = HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
        title.setTextColor(DesignTokens.Neutral.SUPPORTING)
        title.textSize = 14f
        title.maxLines = 1
        title.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        valueText.setTextColor(DesignTokens.Neutral.TEXT)
        valueText.textSize = 14f
        valueText.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        row.addView(title, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
        row.addView(valueText, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
        addView(row, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        seekBar.minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
        // SeekBar ends tracking the same way for a lift and a cancel; only the lift is a release.
        seekBar.setOnTouchListener { _, event ->
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> cancelled = false
                MotionEvent.ACTION_CANCEL -> cancelled = true
            }
            false
        }
        seekBar.setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
            override fun onProgressChanged(bar: SeekBar, progress: Int, fromUser: Boolean) {
                val before = lastProgress
                lastProgress = progress
                preview(progress)
                // TalkBack and keyboard steps arrive without a touch: each one is a release.
                if (fromUser && !tracking) onRelease(progress, before)
            }
            override fun onStartTrackingTouch(bar: SeekBar) {
                tracking = true
                touchStart = bar.progress
            }
            override fun onStopTrackingTouch(bar: SeekBar) {
                tracking = false
                if (cancelled) {
                    cancelled = false
                    show(shown)
                } else onRelease(bar.progress, touchStart)
            }
        })
        addView(seekBar, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
    }

    val isShowing: Boolean get() = visibility == VISIBLE

    /**
     * Shows [next] at the value last asked for while its result is pending, else at the Mac's own value; hides the
     * panel for null. A drag under way is left alone.
     */
    fun show(next: ScopedSliderAdjuster.Shown?) {
        val opened = next != null && next.open.target != shown?.open?.target
        shown = next
        if (next == null) {
            tracking = false
            visibility = GONE
            return
        }
        val label = next.open.label
        title.text = label.orEmpty()
        title.visibility = if (label == null) GONE else VISIBLE
        seekBar.contentDescription = label ?: "Mac slider"
        seekBar.max = next.steps
        seekBar.keyProgressIncrement = if (next.discrete) 1 else ScopedSliderAdjuster.CONTINUOUS_STEPS / 20
        if (tracking) preview(seekBar.progress)
        else {
            val value = next.requested?.takeIf { next.pending != null } ?: next.confirmed
            seekBar.progress = next.positionOf(value)
            // That number itself, which a continuous position only approximates.
            display(next.format(value))
        }
        if (opened) {
            visibility = VISIBLE
            seekBar.requestFocus()
            post { if (isShowing) seekBar.sendAccessibilityEvent(AccessibilityEvent.TYPE_VIEW_FOCUSED) }
        }
    }

    private fun preview(progress: Int) {
        val current = shown ?: return
        display(current.format(current.valueAt(progress)))
    }

    private fun display(text: String) {
        valueText.text = text
        seekBar.stateDescription = text
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()
}
