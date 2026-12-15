package sill.android

import android.animation.ObjectAnimator
import android.animation.ValueAnimator
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Canvas
import android.graphics.ColorFilter
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.InsetDrawable
import android.graphics.drawable.LayerDrawable
import android.graphics.drawable.ScaleDrawable
import android.graphics.drawable.StateListDrawable
import android.text.InputFilter
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView
import sill.protocol.DesignTokens as D
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.roundToInt

// AppShare's shared Galaxy components, the Android Views twin of the iPhone's AppShareStyles.swift:
// type roles, the button hierarchy, badges, featured icons, the empty state, chips, the six-digit
// code cells, the progress bar and the status banner. Every colour and size comes from the generated
// DesignTokens (design/tokens.json).
// This is the one Galaxy file that reads a status hue (success, warning, error), and each status
// component here requires a word, so hue never carries a status alone.

// MARK: Type roles

/** A type role at its Galaxy size and weight. Sizes are sp, so they scale with the font size. */
internal enum class GalaxyType(
    val sp: Int, val weight: Int, val lineHeight: Int,
    val tabular: Boolean = false, val mono: Boolean = false,
) {
    DISPLAY(D.TypeRole.DISPLAY_SP, D.TypeRole.DISPLAY_WEIGHT, D.TypeRole.DISPLAY_LINE_HEIGHT_SP, tabular = true),
    SCREEN_TITLE(D.TypeRole.SCREEN_TITLE_SP, D.TypeRole.SCREEN_TITLE_WEIGHT, D.TypeRole.SCREEN_TITLE_LINE_HEIGHT_SP),
    TITLE(D.TypeRole.TITLE_SP, D.TypeRole.TITLE_WEIGHT, D.TypeRole.TITLE_LINE_HEIGHT_SP),
    HEADLINE(D.TypeRole.HEADLINE_SP, D.TypeRole.HEADLINE_WEIGHT, D.TypeRole.HEADLINE_LINE_HEIGHT_SP),
    BODY(D.TypeRole.BODY_SP, D.TypeRole.BODY_WEIGHT, D.TypeRole.BODY_LINE_HEIGHT_SP),
    CALLOUT(D.TypeRole.CALLOUT_SP, D.TypeRole.CALLOUT_WEIGHT, D.TypeRole.CALLOUT_LINE_HEIGHT_SP),
    FOOTNOTE(D.TypeRole.FOOTNOTE_SP, D.TypeRole.FOOTNOTE_WEIGHT, D.TypeRole.FOOTNOTE_LINE_HEIGHT_SP),
    CAPTION(D.TypeRole.CAPTION_SP, D.TypeRole.CAPTION_WEIGHT, D.TypeRole.CAPTION_LINE_HEIGHT_SP),
    BAR_LABEL(D.TypeRole.BAR_LABEL_SP, D.TypeRole.BAR_LABEL_WEIGHT, D.TypeRole.BAR_LABEL_LINE_HEIGHT_SP),
    MONO(D.TypeRole.MONO_SP, D.TypeRole.MONO_WEIGHT, D.TypeRole.MONO_LINE_HEIGHT_SP, mono = true),
    /** File sizes and byte counts: the mono face at the caption size. */
    MONO_CAPTION(D.TypeRole.CAPTION_SP, D.TypeRole.MONO_WEIGHT, D.TypeRole.CAPTION_LINE_HEIGHT_SP, mono = true);

    /** Apply the role, line height included. [weight] overrides it for a variant, such as callout semibold. */
    fun style(view: TextView, weight: Int = this.weight) {
        view.setTextSize(TypedValue.COMPLEX_UNIT_SP, sp.toFloat())
        view.typeface = Typeface.create(if (mono) Typeface.MONOSPACE else Typeface.DEFAULT, weight, false)
        view.fontFeatureSettings = if (tabular) "tnum" else null
        // The generated line height (in sp, like the size) is the whole line box. Font padding only
        // sits above the first line and below the last, so it is not part of the gap between lines
        // and must not be subtracted from it; setLineHeight (API 28) applies the target to every line.
        val target = TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_SP, lineHeight.toFloat(), view.resources.displayMetrics)
        view.setLineHeight(target.roundToInt())
    }
}

// MARK: Tones

/** The colour family of a badge or featured icon. A status tone is reached only through calls that take a word. */
internal enum class AppShareTone {
    GRAY, BRAND, SUCCESS, WARNING, ERROR;

    /** A component's colours as ARGB tokens. [mark] is the badge dot or the featured icon's glyph. */
    data class Swatch(val fill: Int, val border: Int, val label: Int, val mark: Int)

    val badge: Swatch
        get() = when (this) {
            GRAY -> Swatch(D.Bg.CONTROL, D.Border.PRIMARY, D.Text.SECONDARY, D.Gray.S300)
            BRAND -> Swatch(D.Bg.BRAND_SUBTLE, D.Border.BRAND, D.Brand.S200, D.Fg.BRAND)
            SUCCESS -> Swatch(D.Bg.SUCCESS_SUBTLE, D.Success.S800, D.Success.S200, D.Success.S400)
            WARNING -> Swatch(D.Bg.WARNING_SUBTLE, D.Warning.S800, D.Warning.S200, D.Warning.S400)
            ERROR -> Swatch(D.Bg.ERROR_SUBTLE, D.Error.S800, D.Error.S200, D.Error.S400)
        }

    /** Circle fill, ring and glyph. `label` is unused. */
    val featured: Swatch
        get() = when (this) {
            GRAY -> Swatch(D.Bg.SURFACE, D.Border.PRIMARY, D.Text.SECONDARY, D.Fg.SECONDARY)
            BRAND -> Swatch(D.Bg.BRAND_SUBTLE, D.Border.BRAND, D.Text.BRAND, D.Fg.BRAND)
            SUCCESS -> Swatch(D.Bg.SUCCESS_SUBTLE, D.Success.S800, D.Text.SUCCESS, D.Text.SUCCESS)
            WARNING -> Swatch(D.Bg.WARNING_SUBTLE, D.Warning.S800, D.Text.WARNING, D.Text.WARNING)
            ERROR -> Swatch(D.Bg.ERROR_SUBTLE, D.Error.S800, D.Text.ERROR, D.Text.ERROR)
        }
}

/** A status a component reports in words as well as hue. */
internal enum class AppShareStatus(val tone: AppShareTone) {
    SUCCESS(AppShareTone.SUCCESS), WARNING(AppShareTone.WARNING), ERROR(AppShareTone.ERROR)
}

// MARK: Buttons

/** The button hierarchy. At most one primary (or destructive primary) per view, trailing in its row. */
internal enum class ButtonHierarchy { PRIMARY, SECONDARY, TERTIARY, LINK, DESTRUCTIVE_PRIMARY, DESTRUCTIVE_SECONDARY }

/** Galaxy visual heights. `SM` draws 36 dp and pads its hit area to the 48 dp target. */
internal enum class ButtonSize(val visualDp: Int) {
    SM(D.Component.Button.SM_DP),
    MD(D.Component.Button.MD_ANDROID_DP),
    LG(D.Component.Button.LG_ANDROID_DP),
}

/** What a button draws for a hierarchy and state. Disabled keeps the fill and dims only the label. */
internal data class ButtonLook(val fill: Int?, val border: Int?, val label: Int) {
    companion object {
        fun of(
            hierarchy: ButtonHierarchy,
            pressed: Boolean,
            enabled: Boolean,
            palette: D.Palette = D.Palette.dark,
        ): ButtonLook {
            val down = pressed && enabled
            val look = when (hierarchy) {
                ButtonHierarchy.PRIMARY ->
                    ButtonLook(if (down) palette.actionPrimaryPressed else palette.actionPrimary, null, palette.textOnAction)
                ButtonHierarchy.SECONDARY ->
                    ButtonLook(if (down) palette.bgControlOpen else palette.bgControl, palette.borderPrimary, palette.textPrimary)
                ButtonHierarchy.TERTIARY ->
                    ButtonLook(if (down) D.withAlpha(palette.textPrimary, (D.State.PRESS_OVERLAY ushr 24) / 255f) else null, null, palette.textPrimary)
                ButtonHierarchy.LINK ->
                    ButtonLook(null, null, if (down) palette.actionLinkPressed else palette.textBrand)
                ButtonHierarchy.DESTRUCTIVE_PRIMARY ->
                    ButtonLook(if (down) D.Action.DESTRUCTIVE_PRESSED else D.Action.DESTRUCTIVE, null, D.Text.ON_ACTION)
                ButtonHierarchy.DESTRUCTIVE_SECONDARY ->
                    ButtonLook(if (down) palette.bgControlOpen else palette.bgControl, palette.borderPrimary, palette.textError)
            }
            return if (enabled) look else look.copy(label = palette.textDisabled)
        }
    }
}

/** The six pairing-code cells' content: the typed text's ASCII digits, in order, at most six. */
internal data class CodeEntry(val digits: List<Char>) {
    val code: String get() = digits.joinToString("")
    val isComplete: Boolean get() = digits.size == COUNT
    /** The cell that takes the next digit, or null when every cell is filled. */
    val activeIndex: Int? get() = if (isComplete) null else digits.size
    fun digit(index: Int): Char? = digits.getOrNull(index)

    companion object {
        const val COUNT = D.Component.CodeCell.COUNT
        /** Cell index ranges, two groups of three. */
        val groups: List<IntRange> = listOf(0 until COUNT / 2, COUNT / 2 until COUNT)
        fun of(text: String): CodeEntry = CodeEntry(text.filter { it in '0'..'9' }.take(COUNT).toList())
    }
}

/** What the code cells show beyond their digits. */
internal sealed interface CodePhase {
    object Entry : CodePhase
    /** Every cell takes the error border; the words show below the cells. */
    data class Error(val message: String) : CodePhase
    /** Cells locked while the primary button shows its spinner. */
    object Verifying : CodePhase
}

internal object GalaxyStyles {
    fun dp(context: Context, value: Int): Int = (value * context.resources.displayMetrics.density).roundToInt()

    private fun hairline(context: Context) = dp(context, D.Layout.HAIRLINE_DP).coerceAtLeast(1)

    private fun animationsOn() = ValueAnimator.areAnimatorsEnabled()

    private fun rounded(context: Context, fill: Int?, radiusDp: Int, stroke: Int? = null, strokeWidth: Int = hairline(context)) =
        GradientDrawable().apply {
            setColor(fill ?: android.graphics.Color.TRANSPARENT)
            cornerRadius = dp(context, radiusDp).toFloat()
            if (stroke != null) setStroke(strokeWidth, stroke)
        }

    /**
     * Style [view] as a button in [hierarchy]. [icon], when given, leads the label at 20 dp with an 8 dp gap
     * and takes the label colour. The whole view is at least the 48 dp target; `SM` insets its face to 36 dp.
     */
    fun button(
        view: TextView,
        hierarchy: ButtonHierarchy,
        size: ButtonSize = ButtonSize.MD,
        fullWidth: Boolean = false,
        icon: Drawable? = null,
        palette: D.Palette = D.Palette.dark,
    ) {
        val context = view.context
        val target = dp(context, D.MinTarget.ANDROID)
        val inset = ((target - dp(context, size.visualDp)) / 2).coerceAtLeast(0)
        fun face(pressed: Boolean, enabled: Boolean, focused: Boolean = false): Drawable {
            val look = ButtonLook.of(hierarchy, pressed, enabled, palette)
            val shape = if (focused) {
                rounded(context, look.fill, D.Radius.SM_DP, palette.borderFocus, dp(context, D.Component.Focus.RING_DP))
            } else rounded(context, look.fill, D.Radius.SM_DP, look.border)
            return InsetDrawable(shape, 0, inset, 0, inset)
        }
        val faces = StateListDrawable().apply {
            if (animationsOn()) {
                setEnterFadeDuration(D.Motion.FAST_MS.toInt())
                setExitFadeDuration(D.Motion.FAST_MS.toInt())
            }
            addState(intArrayOf(-android.R.attr.state_enabled), face(pressed = false, enabled = false))
            addState(intArrayOf(android.R.attr.state_pressed), face(pressed = true, enabled = true))
            addState(intArrayOf(android.R.attr.state_focused), face(pressed = false, enabled = true, focused = true))
            addState(intArrayOf(), face(pressed = false, enabled = true))
        }
        view.backgroundTintList = null
        view.background = faces
        val labels = ColorStateList(
            arrayOf(intArrayOf(-android.R.attr.state_enabled), intArrayOf(android.R.attr.state_pressed), intArrayOf()),
            intArrayOf(
                ButtonLook.of(hierarchy, pressed = false, enabled = false, palette = palette).label,
                ButtonLook.of(hierarchy, pressed = true, enabled = true, palette = palette).label,
                ButtonLook.of(hierarchy, pressed = false, enabled = true, palette = palette).label,
            ),
        )
        view.setTextColor(labels)
        if (size == ButtonSize.SM) GalaxyType.CALLOUT.style(view, weight = 600) else GalaxyType.HEADLINE.style(view)
        val pad = when {
            hierarchy == ButtonHierarchy.LINK -> 0
            size == ButtonSize.SM -> dp(context, D.Component.Button.PAD_SM_DP)
            else -> dp(context, D.Component.Button.PAD_DP)
        }
        view.setPaddingRelative(pad, inset, pad, inset)
        view.minHeight = maxOf(target, dp(context, size.visualDp))
        view.minWidth = target
        view.gravity = Gravity.CENTER
        view.textAlignment = View.TEXT_ALIGNMENT_CENTER
        view.isAllCaps = false
        view.stateListAnimator = null
        view.defaultFocusHighlightEnabled = false
        if (icon != null) {
            val side = dp(context, D.Component.Button.ICON_DP)
            icon.mutate().setBounds(0, 0, side, side)
            view.setCompoundDrawablesRelative(icon, null, null, null)
            view.compoundDrawablePadding = dp(context, D.Component.Button.ICON_GAP_DP)
            view.compoundDrawableTintList = labels
        }
        if (fullWidth) {
            val params = view.layoutParams ?: ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
            params.width = ViewGroup.LayoutParams.MATCH_PARENT
            view.layoutParams = params
        }
    }

    // MARK: Badges

    enum class BadgeKind { PILL, DOT, ICON }
    enum class BadgeSize(val heightDp: Int) { SM(D.Component.Badge.SM_DP), MD(D.Component.Badge.MD_DP) }

    /**
     * A pill with a word: Live, View only, Paired, Signed in, Offline, Update, Mic on, Hidden, a count.
     * The word is required, so a status badge never relies on its hue. [icon] is drawn for [BadgeKind.ICON].
     */
    fun badge(
        context: Context,
        label: String,
        tone: AppShareTone = AppShareTone.GRAY,
        kind: BadgeKind = BadgeKind.PILL,
        size: BadgeSize = BadgeSize.SM,
        icon: Drawable? = null,
    ): TextView = TextView(context).apply {
        val swatch = tone.badge
        text = label
        contentDescription = label
        setTextColor(swatch.label)
        GalaxyType.CAPTION.style(this, weight = 500)
        gravity = Gravity.CENTER
        maxLines = 1
        minHeight = dp(context, size.heightDp)
        val padX = dp(context, D.Component.Badge.PAD_X_DP)
        setPaddingRelative(padX, 0, padX, 0)
        background = rounded(context, swatch.fill, D.Radius.FULL_DP, swatch.border)
        val lead: Drawable? = when (kind) {
            BadgeKind.PILL -> null
            BadgeKind.DOT -> GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(swatch.mark)
                val side = dp(context, D.Component.Badge.DOT_DP)
                setBounds(0, 0, side, side)
            }
            BadgeKind.ICON -> icon?.mutate()?.apply {
                val side = dp(context, D.Component.Badge.GLYPH_DP)
                setBounds(0, 0, side, side)
                setTint(swatch.label)
            }
        }
        if (lead != null) {
            setCompoundDrawablesRelative(lead, null, null, null)
            compoundDrawablePadding = dp(context, D.Space.XS_DP)
        }
    }

    // MARK: Featured icons

    enum class FeaturedSize(val circleDp: Int, val glyphDp: Int) {
        SM(D.Component.FeaturedIcon.SM_DP, D.Component.FeaturedIcon.GLYPH_SM_DP),
        MD(D.Component.FeaturedIcon.MD_DP, D.Component.FeaturedIcon.GLYPH_MD_DP),
        LG(D.Component.FeaturedIcon.LG_DP, D.Component.FeaturedIcon.GLYPH_LG_DP),
    }

    /** A gray or brand glyph in a circle. Decorative unless [label] is given. */
    fun featuredIcon(
        context: Context,
        glyph: Drawable,
        size: FeaturedSize = FeaturedSize.MD,
        brand: Boolean = false,
        label: String? = null,
    ): View = FeaturedIconView(context, glyph, size, if (brand) AppShareTone.BRAND else AppShareTone.GRAY, label)

    /** A status glyph in a circle. Its word is required, for TalkBack and so hue never stands alone. */
    fun featuredIcon(
        context: Context,
        glyph: Drawable,
        status: AppShareStatus,
        label: String,
        size: FeaturedSize = FeaturedSize.MD,
    ): View = FeaturedIconView(context, glyph, size, status.tone, label)

    // MARK: Empty state

    /**
     * AppShare's own empty state: featured icon, title, up to three lines of description, then [actions]
     * (one `LG` primary and an optional link). Centred, at most 360 dp wide.
     */
    fun emptyState(context: Context, glyph: Drawable, title: String, message: String, actions: List<View> = emptyList()): View =
        EmptyStateView(context, glyph, title, message, actions)

    // MARK: Chips

    /** A floating chip: glyph, a callout word or two, and an optional trailing action (a `LINK` button). */
    fun chip(context: Context, glyph: Drawable, label: String, trailing: View? = null): LinearLayout =
        LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(context, D.Component.Chip.HEIGHT_DP)
            val padX = dp(context, D.Space.MD_DP)
            setPaddingRelative(padX, 0, padX, 0)
            background = rounded(context, D.Bg.SURFACE, D.Radius.FULL_DP, D.Border.PRIMARY)
            val gap = dp(context, D.Space.SM_DP)
            val side = dp(context, D.Component.Icon.MD_DP)
            addView(ImageView(context).apply {
                setImageDrawable(glyph.mutate().apply { setTint(D.Fg.SECONDARY) })
                scaleType = ImageView.ScaleType.FIT_CENTER
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            }, LinearLayout.LayoutParams(side, side))
            addView(TextView(context).apply {
                text = label
                setTextColor(D.Text.PRIMARY)
                GalaxyType.CALLOUT.style(this)
            }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                marginStart = gap
            })
            if (trailing != null) {
                addView(trailing, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                    marginStart = gap
                })
            }
        }

    // MARK: Progress

    /** The steps of a [progressBar]. */
    const val PROGRESS_MAX = 1000

    /**
     * C13 determinate bar: a 4 dp capsule track on bg.control with an fg.brand fill out of [PROGRESS_MAX].
     * Lay it out at [D.Component.Progress.HEIGHT_DP] tall. Indeterminate takes the same fill colour.
     */
    fun progressBar(context: Context): ProgressBar =
        ProgressBar(context, null, android.R.attr.progressBarStyleHorizontal).apply {
            val track = rounded(context, D.Bg.CONTROL, D.Radius.FULL_DP)
            // Scaled rather than clipped, so the fill keeps its round end as it grows.
            val fill = ScaleDrawable(rounded(context, D.Fg.BRAND, D.Radius.FULL_DP), Gravity.START or Gravity.CENTER_VERTICAL, 1f, -1f)
            progressDrawable = LayerDrawable(arrayOf(track, fill)).apply {
                setId(0, android.R.id.background)
                setId(1, android.R.id.progress)
            }
            progressTintList = null
            progressBackgroundTintList = null
            indeterminateTintList = ColorStateList.valueOf(D.Fg.BRAND)
            max = PROGRESS_MAX
        }

    /** Whole percent of [received] out of [total], for the mono label beside a [progressBar]. */
    fun percent(received: Long, total: Long): Int =
        if (total <= 0L) 0 else ((received.coerceAtLeast(0L) * 100L) / total).toInt().coerceIn(0, 100)

    // MARK: Banners and toasts

    /** C14: a toast (a chip or a success banner) leaves after 4 s. An error banner stays until dismissed. */
    const val TOAST_MS = 4_000L

    /**
     * C14 inline banner: the status's subtle fill and 800 border at radius.md, a 20 dp glyph in the 300 step,
     * the words in the 200 step, and an optional trailing [action] (a `TERTIARY` button). The words are
     * required, so the hue never carries the status alone.
     */
    fun statusBanner(context: Context, status: AppShareStatus, message: String, action: View? = null): LinearLayout =
        LinearLayout(context).apply {
            val badge = status.tone.badge
            val glyph = status.tone.featured.mark
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(context, D.MinTarget.ANDROID)
            val pad = dp(context, D.Space.MD_DP)
            setPaddingRelative(pad, dp(context, D.Space.SM_DP), if (action == null) pad else dp(context, D.Space.XS_DP), dp(context, D.Space.SM_DP))
            background = rounded(context, badge.fill, D.Radius.MD_DP, badge.border)
            val side = dp(context, D.Component.Icon.MD_DP)
            addView(ImageView(context).apply {
                setImageDrawable(StatusMark(status, glyph))
                scaleType = ImageView.ScaleType.FIT_CENTER
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            }, LinearLayout.LayoutParams(side, side))
            addView(TextView(context).apply {
                text = message
                setTextColor(badge.label)
                GalaxyType.CALLOUT.style(this)
                accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
            }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                marginStart = dp(context, D.Space.SM_DP)
            })
            if (action != null) {
                addView(action, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                    marginStart = dp(context, D.Space.XS_DP)
                })
            }
        }

    // MARK: Code cells

    /**
     * The six pairing-code cells (3 + 3). Pair it with one hidden real EditText using
     * `AUTOFILL_HINT_SMS_OTP` and a number input type, which keeps input, paste and a hardware keyboard
     * native; these cells only draw that field's text and stay hidden from TalkBack.
     */
    fun codeCells(context: Context): CodeCellsView = CodeCellsView(context)
}

/** A glyph in a circle, sized to the featured icon's circle whatever the glyph's intrinsic size. */
internal class FeaturedIconView(
    context: Context,
    glyph: Drawable,
    size: GalaxyStyles.FeaturedSize,
    tone: AppShareTone,
    label: String?,
) : ImageView(context) {
    private val side = GalaxyStyles.dp(context, size.circleDp)

    init {
        val swatch = tone.featured
        background = GradientDrawable().apply {
            shape = GradientDrawable.OVAL
            setColor(swatch.fill)
            setStroke(GalaxyStyles.dp(context, D.Layout.HAIRLINE_DP).coerceAtLeast(1), swatch.border)
        }
        setImageDrawable(glyph.mutate().apply { setTint(swatch.mark) })
        scaleType = ScaleType.FIT_CENTER
        val pad = (side - GalaxyStyles.dp(context, size.glyphDp)) / 2
        setPadding(pad, pad, pad, pad)
        if (label == null) {
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        } else {
            contentDescription = label
        }
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val exact = MeasureSpec.makeMeasureSpec(side, MeasureSpec.EXACTLY)
        super.onMeasure(exact, exact)
    }
}

/** The empty-state stack, capped at 360 dp wide and centred in whatever holds it. */
internal class EmptyStateView(
    context: Context,
    glyph: Drawable,
    title: String,
    message: String,
    actions: List<View>,
) : LinearLayout(context) {
    private val maxWidth = GalaxyStyles.dp(context, D.Component.EmptyState.MAX_WIDTH_DP)

    init {
        orientation = VERTICAL
        gravity = Gravity.CENTER_HORIZONTAL
        val wrap = ViewGroup.LayoutParams.WRAP_CONTENT
        val match = ViewGroup.LayoutParams.MATCH_PARENT
        addView(GalaxyStyles.featuredIcon(context, glyph, GalaxyStyles.FeaturedSize.LG),
            LayoutParams(wrap, wrap).apply { bottomMargin = GalaxyStyles.dp(context, D.Space.XXL_DP) })
        addView(TextView(context).apply {
            text = title
            setTextColor(D.Text.PRIMARY)
            GalaxyType.TITLE.style(this)
            gravity = Gravity.CENTER
            isAccessibilityHeading = true
        }, LayoutParams(match, wrap).apply { bottomMargin = GalaxyStyles.dp(context, D.Space.SM_DP) })
        addView(TextView(context).apply {
            text = message
            setTextColor(D.Text.SECONDARY)
            GalaxyType.BODY.style(this)
            gravity = Gravity.CENTER
            // Three lines at ordinary sizes; large font scales reflow instead of truncating.
            if (resources.configuration.fontScale < LARGE_FONT_SCALE) {
                maxLines = 3
                ellipsize = android.text.TextUtils.TruncateAt.END
            }
        }, LayoutParams(match, wrap))
        if (actions.isNotEmpty()) {
            val stack = LinearLayout(context).apply {
                orientation = VERTICAL
                gravity = Gravity.CENTER_HORIZONTAL
                actions.forEachIndexed { index, action ->
                    addView(action, LayoutParams(match, wrap).apply {
                        if (index > 0) topMargin = GalaxyStyles.dp(context, D.Space.SM_DP)
                    })
                }
            }
            addView(stack, LayoutParams(match, wrap).apply { topMargin = GalaxyStyles.dp(context, D.Space.XL_DP) })
        }
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val available = MeasureSpec.getSize(widthMeasureSpec)
        val capped = if (MeasureSpec.getMode(widthMeasureSpec) == MeasureSpec.UNSPECIFIED) maxWidth else minOf(available, maxWidth)
        super.onMeasure(MeasureSpec.makeMeasureSpec(capped, MeasureSpec.EXACTLY), heightMeasureSpec)
    }

    private companion object {
        /** Android's first accessibility font scale step. */
        const val LARGE_FONT_SCALE = 1.3f
    }
}

/**
 * Six 48×56 dp cells in two groups of three, with the error words below. Call [render] on every text change.
 * [words] false draws the row alone, for a row stacked above another that shows the words.
 */
internal class CodeCellsView(context: Context, words: Boolean = true) : LinearLayout(context) {
    private val row = LinearLayout(context)
    private val cells = List(CodeEntry.COUNT) { TextView(context) }
    private val grouped = GroupedCodeText(context)
    private val caret = Caret(GalaxyStyles.dp(context, D.Component.Focus.RING_DP),
        GalaxyStyles.dp(context, D.Component.Button.ICON_DP + D.Space.XS_DP))
    private val groupedCaret = Caret(GalaxyStyles.dp(context, D.Component.Focus.RING_DP),
        GalaxyStyles.dp(context, D.Component.Button.ICON_DP + D.Space.XS_DP))
    private val error = TextView(context)
    private val fullCell = GalaxyStyles.dp(context, D.Component.CodeCell.WIDTH_DP)
    private val baseHeight = GalaxyStyles.dp(context, D.Component.CodeCell.HEIGHT_DP)
    private val fullGap = GalaxyStyles.dp(context, D.Space.SM_DP)
    private val fullGroupGap = GalaxyStyles.dp(context, D.Space.LG_DP)
    private val minGap = GalaxyStyles.dp(context, MIN_GAP_DP)
    private val minGroupGap = GalaxyStyles.dp(context, MIN_GROUP_GAP_DP)
    private val minCellPad = GalaxyStyles.dp(context, MIN_CELL_PAD_DP)

    init {
        orientation = VERTICAL
        gravity = Gravity.CENTER_HORIZONTAL
        row.orientation = HORIZONTAL
        row.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        for ((g, group) in CodeEntry.groups.withIndex()) {
            for (index in group) {
                val cell = cells[index]
                cell.gravity = Gravity.CENTER
                cell.setTextColor(D.Text.PRIMARY)
                GalaxyType.DISPLAY.style(cell)
                cell.includeFontPadding = false
                val gap = when {
                    // The gap between the two groups of three is twice the gap inside one: 3 + 3 at a glance.
                    index == group.first && g > 0 -> fullGroupGap
                    index == group.first -> 0
                    else -> fullGap
                }
                row.addView(cell, LayoutParams(fullCell, baseHeight).apply { marginStart = gap })
            }
        }
        addView(row, LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        grouped.setTextColor(D.Text.PRIMARY)
        GalaxyType.DISPLAY.style(grouped)
        grouped.includeFontPadding = false
        grouped.gravity = Gravity.CENTER
        grouped.maxLines = 1
        grouped.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        grouped.visibility = GONE
        // Shrinks to fit instead of cropping a digit when even the narrowest cells cannot hold one.
        grouped.setAutoSizeTextTypeUniformWithConfiguration(
            MIN_GROUPED_SP, D.TypeRole.DISPLAY_SP, 1, TypedValue.COMPLEX_UNIT_SP)
        addView(grouped, LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        error.setTextColor(D.Text.ERROR)
        GalaxyType.FOOTNOTE.style(error)
        error.gravity = Gravity.CENTER
        error.visibility = GONE
        val mark = ErrorMark(D.Text.ERROR).apply {
            val side = GalaxyStyles.dp(context, D.Component.Icon.SM_DP)
            setBounds(0, 0, side, side)
        }
        error.setCompoundDrawablesRelative(mark, null, null, null)
        error.compoundDrawablePadding = GalaxyStyles.dp(context, D.Space.XS_DP)
        if (words) {
            addView(error, LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                topMargin = GalaxyStyles.dp(context, D.Space.SM_DP)
            })
        }
        render("")
    }

    /** Draw [text]'s digits. [focused] is whether the hidden field has focus. */
    fun render(text: String, phase: CodePhase = CodePhase.Entry, focused: Boolean = true) {
        val entry = CodeEntry.of(text)
        val failed = phase is CodePhase.Error
        cells.forEachIndexed { index, cell ->
            val active = phase == CodePhase.Entry && focused && entry.activeIndex == index
            val (border, strokeDp) = when {
                failed -> D.Border.ERROR to D.Layout.HAIRLINE_DP
                active -> D.Border.FOCUS to D.Component.Focus.RING_DP
                else -> D.Border.PRIMARY to D.Layout.HAIRLINE_DP
            }
            cell.background = GradientDrawable().apply {
                setColor(D.Bg.CONTROL)
                cornerRadius = GalaxyStyles.dp(context, D.Radius.SM_DP).toFloat()
                setStroke(GalaxyStyles.dp(context, strokeDp).coerceAtLeast(1), border)
            }
            cell.text = entry.digit(index)?.toString().orEmpty()
            cell.foreground = if (active && entry.digit(index) == null) caret else null
        }
        val code = entry.code
        val half = CodeEntry.COUNT / 2
        grouped.text = if (code.length > half) code.take(half) + " " + code.drop(half) else code
        // The cells' caret lives in a cell foreground, so the grouped line draws its own.
        grouped.caret = if (phase == CodePhase.Entry && focused && !entry.isComplete) groupedCaret else null
        if (phase is CodePhase.Error) {
            error.text = phase.message
            error.visibility = VISIBLE
        } else {
            error.visibility = GONE
        }
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val available = if (MeasureSpec.getMode(widthMeasureSpec) == MeasureSpec.UNSPECIFIED) {
            Int.MAX_VALUE
        } else {
            MeasureSpec.getSize(widthMeasureSpec)
        }
        fit(available)
        super.onMeasure(widthMeasureSpec, heightMeasureSpec)
    }

    /**
     * Fits the six cells to [available]: gaps shrink first, then cell widths. When even the narrowest
     * cell cannot hold one digit at the current font scale, grouped text replaces the row.
     */
    private fun fit(available: Int) {
        val gutters = (CodeEntry.COUNT - 2) * fullGap + fullGroupGap
        val natural = CodeEntry.COUNT * fullCell + gutters
        var cell = fullCell
        var gap = fullGap
        var groupGap = fullGroupGap
        if (available < natural) {
            val overflow = natural - available
            val slack = (CodeEntry.COUNT - 2) * (fullGap - minGap) + (fullGroupGap - minGroupGap)
            if (overflow <= slack) {
                val share = overflow.toFloat() / slack
                gap = fullGap - ((fullGap - minGap) * share).roundToInt()
                groupGap = fullGroupGap - ((fullGroupGap - minGroupGap) * share).roundToInt()
            } else {
                gap = minGap
                groupGap = minGroupGap
                val room = available - ((CodeEntry.COUNT - 2) * minGap + minGroupGap)
                cell = floor(room.toFloat() / CodeEntry.COUNT).toInt()
            }
        }
        val showCells = cell >= digitWidth() + minCellPad * 2
        if ((row.visibility == VISIBLE) != showCells) {
            row.visibility = if (showCells) VISIBLE else GONE
            grouped.visibility = if (showCells) GONE else VISIBLE
        }
        if (!showCells) return
        val metrics = cells.first().paint.fontMetrics
        val fittedHeight = max(baseHeight, ceil((metrics.bottom - metrics.top).toDouble()).toInt() + minCellPad)
        val rtl = layoutDirection == View.LAYOUT_DIRECTION_RTL
        cells.forEachIndexed { index, view ->
            (view.layoutParams as LayoutParams).apply {
                width = cell
                height = fittedHeight
                val margin = when {
                    index == 0 -> 0
                    index == CodeEntry.COUNT / 2 -> groupGap
                    else -> gap
                }
                marginStart = margin
                marginEnd = 0
                // This runs after the row is attached, when nothing resolves relative margins again;
                // LinearLayout measures the physical ones, so write both sides to match the direction.
                leftMargin = if (rtl) 0 else margin
                rightMargin = if (rtl) margin else 0
            }
        }
    }

    /** The widest digit's advance at the current type and font scale. */
    private fun digitWidth(): Int {
        val paint = cells.first().paint
        return "0123456789".maxOf { paint.measureText(it.toString()) }.roundToInt()
    }

    /** Shake the cells once, for a new error. Zero animator duration scale skips it. */
    fun shake() {
        if (!ValueAnimator.areAnimatorsEnabled()) return
        val travel = GalaxyStyles.dp(context, D.Space.SM_DP).toFloat()
        val target = if (grouped.visibility == VISIBLE) grouped else row
        ObjectAnimator.ofFloat(target, View.TRANSLATION_X, 0f, travel, -travel, travel, -travel, travel, -travel, 0f).apply {
            duration = D.Motion.BASE_MS
            start()
        }
    }

    private companion object {
        const val MIN_GAP_DP = 2
        const val MIN_GROUP_GAP_DP = 4
        const val MIN_CELL_PAD_DP = 2
        const val MIN_GROUPED_SP = 12
    }
}

/**
 * The grouped fallback line: all six digits on one auto-sized line. The cell row that normally
 * carries the caret is gone here, so it draws the caret after its text (centred while empty).
 */
internal class GroupedCodeText(context: Context) : TextView(context) {
    var caret: Drawable? = null
        set(value) {
            field = value
            invalidate()
        }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val bar = caret ?: return
        val line = layout ?: return
        val half = bar.intrinsicWidth / 2
        val cx = if (text.isEmpty()) {
            width / 2
        } else {
            (line.getLineRight(0).roundToInt() + half).coerceAtMost(width - half)
        }
        val cy = height / 2
        bar.setBounds(cx - half, cy - bar.intrinsicHeight / 2, cx + half, cy + bar.intrinsicHeight / 2)
        bar.draw(canvas)
    }
}

/**
 * The typed six-digit pairing code: one [CodeCellsView] row of six cells (3 + 3, with a clear gap), with its
 * error words under it. Draws the text of one hidden real field and keeps that text, phase and focus between
 * renders; the Mac and the iPhone show the same code as the same 3 + 3 boxes.
 */
internal class PairCodeRow(context: Context) : LinearLayout(context) {
    val row = CodeCellsView(context)
    private var text = ""
    private var phase: CodePhase = CodePhase.Entry
    private var focused = true

    init {
        orientation = VERTICAL
        gravity = Gravity.CENTER_HORIZONTAL
        addView(row, LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        render()
    }

    /** Draw [text]'s digits; the caret sits in the cell that takes the next digit. */
    fun render(text: String = this.text, phase: CodePhase = this.phase, focused: Boolean = this.focused) {
        this.text = text
        this.phase = phase
        this.focused = focused
        row.render(text, phase, focused)
    }

    /** Shake the row once, for a new error. */
    fun shake() = row.shake()

    companion object {
        const val DIGITS = CodeEntry.COUNT

        /** Keeps ASCII digits only, at most [DIGITS], so a pasted `482 913` fills every cell. */
        fun digitsFilter(): InputFilter = InputFilter { source, start, end, dest, dstart, dend ->
            val typed = source.subSequence(start, end)
            val room = (DIGITS - (dest.length - (dend - dstart))).coerceAtLeast(0)
            val kept = typed.filter { it in '0'..'9' }.take(room)
            if (kept.length == typed.length) null else kept
        }
    }
}

/** The active code cell's caret: a brand bar centred in the cell. */
private class Caret(private val widthPx: Int, private val heightPx: Int) : Drawable() {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = D.Fg.BRAND }

    override fun draw(canvas: Canvas) {
        val cx = bounds.exactCenterX()
        val cy = bounds.exactCenterY()
        canvas.drawRect(cx - widthPx / 2f, cy - heightPx / 2f, cx + widthPx / 2f, cy + heightPx / 2f, paint)
    }

    override fun getIntrinsicWidth() = widthPx
    override fun getIntrinsicHeight() = heightPx

    override fun setAlpha(alpha: Int) { paint.alpha = alpha }
    override fun setColorFilter(colorFilter: ColorFilter?) { paint.colorFilter = colorFilter }
    @Deprecated("Deprecated in Android")
    override fun getOpacity() = PixelFormat.TRANSLUCENT
}

/** A status banner's 20 dp glyph: a check in a circle, a triangle with a bang, or a bang in a circle. */
private class StatusMark(private val status: AppShareStatus, color: Int) : Drawable() {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        this.color = color
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }

    override fun draw(canvas: Canvas) {
        val size = minOf(bounds.width(), bounds.height()).toFloat()
        if (size <= 0f) return
        canvas.save()
        canvas.translate(bounds.exactCenterX() - size / 2f, bounds.exactCenterY() - size / 2f)
        canvas.scale(size / 24f, size / 24f)
        paint.strokeWidth = 2f
        when (status) {
            AppShareStatus.SUCCESS -> {
                canvas.drawCircle(12f, 12f, 9f, paint)
                canvas.drawPath(android.graphics.Path().apply { moveTo(8f, 12.2f); lineTo(10.8f, 15f); lineTo(16f, 9.5f) }, paint)
            }
            AppShareStatus.WARNING -> {
                canvas.drawPath(android.graphics.Path().apply { moveTo(12f, 3.5f); lineTo(21f, 19.5f); lineTo(3f, 19.5f); close() }, paint)
                canvas.drawLine(12f, 9.5f, 12f, 13.5f, paint)
                canvas.drawPoint(12f, 16.5f, paint)
            }
            AppShareStatus.ERROR -> {
                canvas.drawCircle(12f, 12f, 9f, paint)
                canvas.drawLine(12f, 7.5f, 12f, 12.5f, paint)
                canvas.drawPoint(12f, 16f, paint)
            }
        }
        canvas.restore()
    }

    override fun getIntrinsicWidth() = -1
    override fun getIntrinsicHeight() = -1
    override fun setAlpha(alpha: Int) { paint.alpha = alpha }
    override fun setColorFilter(colorFilter: ColorFilter?) { paint.colorFilter = colorFilter }
    @Deprecated("Deprecated in Android")
    override fun getOpacity() = PixelFormat.TRANSLUCENT
}

/** A stroked circle with an exclamation mark, the error words' leading glyph. */
private class ErrorMark(color: Int) : Drawable() {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        this.color = color
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
    }

    override fun draw(canvas: Canvas) {
        val size = minOf(bounds.width(), bounds.height()).toFloat()
        if (size <= 0f) return
        val stroke = size / 12f
        paint.strokeWidth = stroke
        val cx = bounds.exactCenterX()
        val cy = bounds.exactCenterY()
        canvas.drawCircle(cx, cy, size / 2f - stroke, paint)
        canvas.drawLine(cx, cy - size * 0.22f, cx, cy + size * 0.04f, paint)
        canvas.drawPoint(cx, cy + size * 0.2f, paint)
    }

    override fun setAlpha(alpha: Int) { paint.alpha = alpha }
    override fun setColorFilter(colorFilter: ColorFilter?) { paint.colorFilter = colorFilter }
    @Deprecated("Deprecated in Android")
    override fun getOpacity() = PixelFormat.TRANSLUCENT
}
