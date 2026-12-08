package sill.android

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.Button
import android.widget.LinearLayout
import android.widget.SeekBar
import android.widget.TextView
import sill.protocol.DesignTokens
import sill.protocol.ScopedSliderAdjuster

/**
 * The native adjustment for a Mac slider (kind 219), laid out like the iPhone card: a label, the value, a close
 * control, the minimum and maximum, a note line, and a platform [SeekBar] over the slider's positions. A drag only
 * previews; letting go, or one TalkBack or keyboard step, reports the position and where it began through [onRelease].
 * A cancelled touch (the system took the gesture) reports nothing and puts the thumb back. Close sends nothing: it
 * asks the picture to dismiss the adjustment. The picture stays visible around the card.
 */
internal class ScopedSliderPanel(context: Context, private val onRelease: (position: Int, from: Int) -> Unit) :
    LinearLayout(context) {
    private val title = TextView(context)
    private val valueText = TextView(context)
    private val minimumCaption = TextView(context)
    private val maximumCaption = TextView(context)
    private val note = TextView(context)
    private val closeButton = CloseButton(context) { requestClose() }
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
        // iPhone card: leading 16, trailing 6, vertical 8. Radius 16 and the open stroke are that card, not the
        // shared 12 dp card token.
        setPadding(dp(DesignTokens.Space.LG_DP), dp(DesignTokens.Space.SM_DP), dp(PAD_TRAILING_DP), dp(DesignTokens.Space.SM_DP))
        background = GradientDrawable().apply {
            setColor(DesignTokens.Neutral.SURFACE)
            cornerRadius = dp(RADIUS_DP).toFloat()
            setStroke(dp(DesignTokens.Layout.HAIRLINE_DP), DesignTokens.Neutral.DIVIDER)
        }
        dividerDrawable = GradientDrawable().apply {
            setColor(Color.TRANSPARENT)
            setSize(1, dp(SECTION_GAP_DP))
        }
        showDividers = SHOW_DIVIDER_MIDDLE

        val muted = DesignTokens.withAlpha(DesignTokens.Neutral.TEXT, MUTED_ALPHA)
        title.setTextColor(muted)
        title.textSize = SUBHEADLINE_SP
        title.maxLines = 1
        title.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        valueText.setTextColor(DesignTokens.Neutral.TEXT)
        valueText.textSize = TITLE2_SP
        valueText.typeface = Typeface.create(Typeface.MONOSPACE, SEMIBOLD, false)
        valueText.maxLines = 1
        valueText.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        val labels = LinearLayout(context).apply { orientation = VERTICAL }
        labels.addView(title, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply {
            bottomMargin = dp(LABEL_GAP_DP)
        })
        labels.addView(valueText, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        val header = LinearLayout(context).apply { orientation = HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
        header.addView(labels, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f).apply { marginEnd = dp(HEADER_GAP_DP) })
        val target = dp(DesignTokens.MinTarget.IOS)
        header.addView(closeButton, LayoutParams(target, target))
        addView(header, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))

        rangeCaption(minimumCaption, "Minimum", muted)
        rangeCaption(maximumCaption, "Maximum", muted)
        val range = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, 0, dp(RANGE_TRAILING_DP), 0)
        }
        range.addView(minimumCaption, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
        seekBar.minimumHeight = target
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
        range.addView(seekBar, LayoutParams(0, target, 1f).apply {
            marginStart = dp(RANGE_GAP_DP)
            marginEnd = dp(RANGE_GAP_DP)
        })
        range.addView(maximumCaption, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
        addView(range, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))

        note.setTextColor(muted)
        note.textSize = FOOTNOTE_SP
        note.maxLines = 2
        note.contentDescription = "Slider note"
        note.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        addView(note, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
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
        minimumCaption.text = next.format(next.open.min!!)
        maximumCaption.text = next.format(next.open.max!!)
        val line = if (next.pending != null) PENDING_NOTE else null
        note.text = line ?: " "
        note.alpha = if (line == null) 0f else 1f
        note.importantForAccessibility = if (line == null) IMPORTANT_FOR_ACCESSIBILITY_NO else IMPORTANT_FOR_ACCESSIBILITY_YES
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

    /** Close sends nothing. The picture drops the adjustment; a panel with no picture only hides. */
    private fun requestClose() {
        var node: android.view.ViewParent? = parent
        while (node != null) {
            if (node is StreamView) {
                node.dismissScopedSlider()
                return
            }
            node = node.parent
        }
        show(null)
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val cap = dp(MAX_WIDTH_DP)
        val mode = MeasureSpec.getMode(widthMeasureSpec)
        val size = MeasureSpec.getSize(widthMeasureSpec)
        val spec = when {
            mode == MeasureSpec.UNSPECIFIED -> MeasureSpec.makeMeasureSpec(cap, MeasureSpec.AT_MOST)
            size > cap -> MeasureSpec.makeMeasureSpec(cap, MeasureSpec.AT_MOST)
            else -> widthMeasureSpec
        }
        super.onMeasure(spec, heightMeasureSpec)
    }

    private fun preview(progress: Int) {
        val current = shown ?: return
        display(current.format(current.valueAt(progress)))
    }

    private fun display(text: String) {
        valueText.text = text
        seekBar.stateDescription = text
    }

    private fun rangeCaption(view: TextView, description: String, color: Int) {
        view.setTextColor(color)
        view.textSize = CAPTION_SP
        view.typeface = Typeface.create(Typeface.MONOSPACE, Typeface.NORMAL)
        view.maxLines = 1
        view.contentDescription = description
        view.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()

    /** The iPhone card's 44 pt close control: an X, and nothing is sent. */
    private class CloseButton(context: Context, private val onClose: () -> Unit) : View(context) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = DesignTokens.Neutral.TEXT
            style = Paint.Style.STROKE
            strokeCap = Paint.Cap.ROUND
            strokeWidth = 1.8f * resources.displayMetrics.density
        }

        init {
            contentDescription = "Close"
            isClickable = true
            minimumWidth = dp(DesignTokens.MinTarget.IOS)
            minimumHeight = dp(DesignTokens.MinTarget.IOS)
            setOnClickListener { onClose() }
        }

        override fun onDraw(canvas: Canvas) {
            val arm = width.coerceAtMost(height) * 0.16f
            val cx = width / 2f
            val cy = height / 2f
            canvas.drawLine(cx - arm, cy - arm, cx + arm, cy + arm, paint)
            canvas.drawLine(cx + arm, cy - arm, cx - arm, cy + arm, paint)
        }

        override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
            super.onInitializeAccessibilityNodeInfo(info)
            info.className = Button::class.java.name
        }

        private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()
    }

    private companion object {
        const val MAX_WIDTH_DP = 480
        const val RADIUS_DP = 16
        const val PAD_TRAILING_DP = 6
        const val SECTION_GAP_DP = 6
        const val HEADER_GAP_DP = 12
        const val LABEL_GAP_DP = 2
        const val RANGE_GAP_DP = 10
        const val RANGE_TRAILING_DP = 10
        const val SUBHEADLINE_SP = 15f
        const val TITLE2_SP = 22f
        const val CAPTION_SP = 12f
        const val FOOTNOTE_SP = 13f
        const val SEMIBOLD = 600
        const val MUTED_ALPHA = 0.75f
        const val PENDING_NOTE = "Setting on the Mac…"
    }
}
