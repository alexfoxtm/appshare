package sill.android

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.ComposeView
import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.annotation.SuppressLint
import android.app.AlertDialog
import android.app.Dialog
import android.content.Context
import android.content.res.Configuration
import android.content.res.ColorStateList
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Typeface
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.LayerDrawable
import android.graphics.drawable.RippleDrawable
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.text.Editable
import android.text.InputType
import android.text.TextUtils
import android.text.TextWatcher
import android.util.TypedValue
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.WindowInsets
import android.view.WindowManager
import android.view.ViewConfiguration
import android.view.ViewGroup
import android.view.ViewOutlineProvider
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityManager
import android.view.accessibility.AccessibilityNodeInfo
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.ScrollView
import android.widget.TextView
import androidx.compose.foundation.layout.padding
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.viewinterop.AndroidView
import sill.android.kit.KitDivider
import sill.android.kit.KitListRow
import sill.android.kit.KitSelect
import sill.android.kit.KitSymbol
import androidx.window.layout.FoldingFeature
import androidx.core.view.doOnLayout
import sill.protocol.AppUpdate
import sill.protocol.ClipboardWire
import sill.protocol.DesignTokens
import sill.protocol.Composer
import sill.protocol.Draft
import sill.protocol.FieldComposer
import sill.protocol.Source
import sill.protocol.FoldLayout
import sill.protocol.FoldPose
import sill.protocol.FoldPosture
import sill.protocol.HostScope
import sill.protocol.InlineField
import sill.protocol.InlineFieldEditor
import sill.protocol.Input
import sill.protocol.PenAxes
import sill.protocol.MacDock
import sill.protocol.DividerMotion
import sill.protocol.ScopedDivider
import sill.protocol.ScopedDividerDrag
import sill.protocol.ScopedField
import sill.protocol.MirrorFieldKeyboard
import sill.protocol.ScopedFieldFocus
import sill.protocol.ScopedFieldTap
import sill.protocol.ScopedFit
import sill.protocol.ScopedFrameRate
import sill.protocol.ScreenSignIn
import sill.protocol.SessionThumbnails
import sill.protocol.ScopedPointer
import sill.protocol.ScopedSelectDrag
import sill.protocol.ScopedSlider
import sill.protocol.ScopedSliderAdjuster
import sill.protocol.Shortcuts
import sill.protocol.TerminalShortcut
import sill.protocol.WindowPicker
import sill.protocol.Surfaces
import sill.protocol.WindowList
import sill.protocol.Modifiers
import sill.protocol.PhoneText
import sill.protocol.PictureScroll
import sill.protocol.PictureStroke
import sill.protocol.PixelRect
import sill.protocol.PointerAction
import sill.protocol.PointerTilt
import sill.protocol.RelativeCursor
import java.util.UUID
import sill.protocol.SafeText
import sill.protocol.ScrollPhase
import sill.protocol.TrackpadMath
import sill.protocol.ViewerModes
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/** Book pages in reading order, clipped to the space this particular bar can occupy. */
internal fun headerPages(bounds: PixelRect, controls: FoldLayout, rtl: Boolean): List<PixelRect> {
    if (controls.pose != FoldPose.BOOK) return emptyList()
    val pages = controls.clearPanes(bounds).sortedBy { it.left }
    return if (rtl) pages.asReversed() else pages
}

/** Pages arrive in preferred order, already clipped to the system insets and keyboard. */
internal fun controlsPane(panes: List<PixelRect>, minWidth: Int, minHeight: Int): PixelRect? {
    val wide = panes.filter { it.width >= minWidth }
    return wide.firstOrNull { it.height >= minHeight } ?: wide.maxByOrNull { it.height }
        ?: panes.maxByOrNull { it.width }
}

/** Session controls always owns the last full slot. */
internal fun inlineActionCount(room: Int, step: Int, offered: Int): Int =
    (room / step - 1).coerceIn(0, offered)

private const val FIELD_IME_WINDOW_MS = 1_200L
private const val FOCUSED_FIELD_GRACE_MS = 900L

/**
 * The stream screen: the Mac's picture, letterboxed, with touch on it.
 *
 * Direct touch (the default, on the cover, flat, and either half-open posture): tap clicks, a drag
 * scrolls, a hold drags or right-clicks, a pinch zooms the picture on this phone. Trackpad is off
 * until it is turned on in Session controls. On a half-open fold the picture stays off the hinge
 * and the other pane is that trackpad only while Trackpad is on.
 *
 * Two or three fingers moving together pan a cropped shared window on this phone. A pinch zooms it.
 * When the host says `WindowList.scopedScroll` 1, one finger scrolls the shared window continuously.
 * Two fingers moving together also scroll it when the picture fits. An older scoped host keeps
 * one vertical page at the lift.
 *
 * A live unlocked Claude window can also advertise its sidebar seam. One finger that moves
 * sideways on that seam drags it. The Mac draws its own pointer for that stroke. A vertical
 * move, a tap, a pinch, and the trackpad stay on their existing paths.
 *
 * A granted Mac field takes inline edits from Android's native keyboard while that list
 * carries an inline grant. A generic field token, or a later list that omits inline, uses
 * native committed text for older field implementations. A current inline grant takes precedence.
 */
private enum class Mode { NONE, PENDING, SCROLL, HELD, DRAG, TWO }

private enum class Rel { NONE, PENDING, MOVE, HELD, DRAG, SCROLL }

private data class PanShare(val session: Long, val launchID: String?, val source: Source, val display: String? = null)

private data class AccessiblePan(
    val share: PanShare,
    val slot: PixelRect,
    val directions: List<PicturePanDirection>,
)

@SuppressLint("ViewConstructor")
class StreamView(
    context: Context,
    send: (Map<String, Any?>) -> Unit,
    private val onWindows: () -> Unit,
    private val onDisconnect: () -> Unit,
    private val onMenus: () -> Unit,
    private val onPaste: () -> Unit,
    private val onClipboardShareChanged: (Boolean) -> Unit = {},
    private val onSoundCheck: () -> Unit = {},
    private val onAppAudio: (String, Boolean) -> Unit = { _, _ -> },
    /** Start (true) or Stop (false) combined voice chat for this audio grant. */
    private val onVoiceChat: (String, Boolean) -> Unit = { _, _ -> },
    private val iconForApp: (String) -> Bitmap? = { null },
) : FrameLayout(context) {

    private val writeInput = send
    private val viewerStore = Store(context)
    private var touchScrollQuarters = viewerStore.touchScrollQuarters
    private val viewerPreferences = context.getSharedPreferences("sill", Context.MODE_PRIVATE)
    internal var fitWindowAboveKeyboard = viewerPreferences.getBoolean("fitWindowAboveKeyboard", false)
        set(value) {
            if (field == value) return
            field = value
            viewerPreferences.edit().putBoolean("fitWindowAboveKeyboard", value).apply()
        }

    var onVirtualDesktopCustom: ((Double?, Double?) -> Unit)? = null
    var virtualDesktopCustomWidth: Double? = null
    var virtualDesktopCustomHeight: Double? = null
    val surface = SurfaceView(context)
    private val touch = TouchLayer(context)
    private val draft = Draft()
    private val field = FieldComposer()
    private var fieldInput: InlineInput? = null
    private var fieldPosition: Pair<Double, Double>? = null
    private var fieldTimeout: Runnable? = null
    private var fieldResume: Pair<FieldComposer.Pin, Boolean>? = null
    private var fieldForeground = true
    private val inlineEditor = InlineFieldEditor()
    private var inlineInput: InlineInput? = null
    private var fieldImeRequest: Runnable? = null
    private var fieldImeTarget: View? = null
    private var inlineResume: Pair<InlineFieldEditor.Target, Boolean>? = null
    private var terminalInput: TerminalInput? = null
    private var terminalKeyboardOnFocus: (() -> Boolean)? = null
    private val focusedKeyboard = ScopedKeyboardState()
    private var scopedInput: TerminalInput? = null
    private var inlineTap: InlineTap? = null
    private var fieldTapOpenUntil = 0L
    private var inlineAnchor: InlineAnchor? = null
    private val inlineNotice = TextView(context)
    /** Kind 219: the Mac slider a tagged tap opened, shown in [sliderPanel] until a tap, Back or a share change. */
    private val scopedSlider = ScopedSliderAdjuster()
    private val sliderPanel = ScopedSliderPanel(context) { position, from -> releaseScopedSlider(position, from) }
    private var inlineNoticeMessage: String? = null
    private var sessionInputNotice: String? = null
    private var inputNoticeRevision = 0L
    private var inlineTimeout: Runnable? = null
    private var fieldStamp = 0L
    private var writingComposer = false
    private val cursorModel = RelativeCursor()
    private val bar = LinearLayout(context)
    private val appIcon = ImageView(context)
    private val headerActions = LinearLayout(context)
    private var headerDensity = resources.configuration.densityDpi
    private var offeredHeaderActions = emptyList<ImageButton>()
    private var macTerminalAvailable = false
    private val titleGroup = LinearLayout(context)
    private val minimumWindowTabWidth get() = dp(96)
    private val windowTabsScroll = HorizontalScrollView(context)
    private val windowTabsRow = LinearLayout(context)
    private val hostFlipButton = Button(context, null, android.R.attr.borderlessButtonStyle)
    private val chooseHeaderButton = Button(context, null, android.R.attr.borderlessButtonStyle)
    private var windowTabs = emptyList<WindowPicker.Tab>()
    private var rememberedWindow: Long? = null
    private var tileJpegs: Map<Long, ByteArray> = emptyMap()
    private val chooseHeaderWidth get() = dp(128)
    private data class PendingScopedSwitch(val target: Long, val timeout: Runnable)
    private var pendingScopedSwitch: PendingScopedSwitch? = null
    private val appTitle = TextView(context)
    private val windowTitle = TextView(context)
    private val menusButton = ImageButton(context)
    private val mirrorGalleryButton = ImageButton(context)
    private val mirrorDisplayButton = ImageButton(context)
    private val mirrorControlButton = ImageButton(context)
    private val mirrorKeyboardButton = ImageButton(context)
    private val mirrorScaleButton = ImageButton(context)
    private var defaultBarChildren = emptyList<Pair<View, LinearLayout.LayoutParams>>()
    private var defaultHeaderChildren = emptyList<Pair<View, LinearLayout.LayoutParams>>()
    private var mirrorHeaderActive = false
    private var mirrorToolbarState by mutableStateOf<MirrorToolbarState?>(null)
    private val mirrorToolbar by lazy {
        ComposeView(context).apply {
            setContent {
                val state = mirrorToolbarState ?: return@setContent
                ViewerMaterialTheme(context.viewerPalette()) {
                    MirrorToolbar(
                        state,
                        onView = ::showViewerModeOptions,
                        onScale = ::toggleMirrorScale,
                        onDisplay = ::showMirrorDisplays,
                        onTrackpad = { if (canSendMirrorInput() && it != trackpadMode) toggleTrackpad() },
                        onKeyboard = { toggleMirrorKeyboard(fromSheet = true) },
                        onSpaces = ::showMirrorSpaces,
                        onControl = ::requestMirrorControl,
                        onMore = ::showMirrorControls,
                        onSettings = ::showSettings,
                        onDisconnect = { if (viewerMirrorMode && !signInOpen) onDisconnect() },
                    )
                }
            }
        }
    }
    private var viewerMirrorPictureScope: String? = null
    private val hiddenMirrorCover = FrameLayout(context)
    private val hiddenMirrorShow = Button(context)
    private var pendingMirrorHide: Any? = null
    internal val mirrorViewerHidden: Boolean get() = hiddenMirrorCover.visibility == VISIBLE
    internal val mirrorViewerInputSuspended: Boolean get() = mirrorViewerHidden || pendingMirrorHide != null
    internal var afterMirrorInputWrites: (() -> Unit) -> Unit = { it() }
    private var mirrorGalleryAvailable = false
    private var mirrorPicturePresented = false
    /** The Dock over the picture's bottom edge (MirrorDock.kt): hidden until its handle or the desktop control. */
    private val dockBar = DockBar(context, pick = ::pickDock, shortcut = ::dockShortcut,
        touched = { if (dockPresence.wantsDockTouch(dockClock())) setDockPresence(dockPresence.touchedDock(dockClock())) },
        glyph = { viewerIcon(it) },
        icon = { iconForApp(it) },
        appIcon = { macDockIcons[it] })
    private val dockGrip = DockGrip(context) { setDockPresence(dockPresence.reveal(dockClock())) }
    private var dockPresence = DockPresence()
    /** The Mac's Dock (kind 218) as MainActivity last got it for this session, and its decoded icons by app id. */
    private var macDockCatalog: MacDock.Catalog? = null
    private var macDockIcons: Map<String, Bitmap> = emptyMap()
    /** The Dock opened: MainActivity asks the Mac for a fresh catalog (throttled there). */
    var onMacDockRequest: () -> Unit = {}
    /** A Dock app tapped: MainActivity sends the open for (offer, id), in windows mode as a window choice. */
    var onMacDockOpen: (offer: String, id: String, windows: Boolean) -> Boolean = { _, _, _ -> false }
    /** The Dock is there to open: it has tiles, or (Full Screen Mirror) a shortcut that can act. */
    private var dockOffered = false
    private var dockSwallowing = false
    private var stylusOwnsTouch = false
    private var stylusPointerId: Int? = null
    /** A deadline came: apply it and schedule the next one, even when the model is unchanged (the handle's fade). */
    private val dockTick = Runnable {
        val page = dockPresence.secondary
        dockPresence = dockPresence.tick(dockClock())
        if (page != dockPresence.secondary) refreshDock() else applyDock()
    }
    private var mirrorControls: ViewerModes.Mirror? = null
    private var mirrorPending = false
    private var mirrorHostControlActive = false
    private var mirrorSpacePending = false
    private var mirrorOverviewCloseAvailable = false
    private var mirrorSpacePicker: AlertDialog? = null
    private var mirrorInputEnabled = false
    private var mirrorRequestedControl: Boolean? = null
    private var mirrorRequestedDisplay: String? = null
    private var mirrorInput: TerminalInput? = null
    private var mirrorKeyboardOnFocus = false
    /** The Mac's Mirror field hints and the keyboard they open, as App Windows keeps its own (MirrorFieldKeyboard). */
    private val mirrorFieldKeyboard = MirrorFieldKeyboard()
    /** Whether the session still holds this hint for the picture's control scope (Session.scopedFieldFocusForPicture). */
    internal var mirrorFieldFocusCurrent: (ScopedFieldFocus) -> Boolean = { false }
    private var mirrorDisplayPicker: MirrorDisplayPopover? = null
    private val mirrorKeys = KeyCaps.scroller(context)
    private val mirrorModifiers = mutableMapOf<Long, Button>()
    private var mirrorModifierFlags = 0L
    private val heldMirrorKeys = mutableMapOf<Pair<Int, Int>, Int>()
    private val keyboardButton = ImageButton(context)
    private val trackpadButton = ImageButton(context)
    private val macTerminalButton = ImageButton(context)
    private val viewerModeButton = ImageButton(context)
    private var macTerminalPane: MacTerminalPane? = null
    private val heldSharedKeys = mutableMapOf<Pair<Int, Int>, Int>()
    private val sessionButton = ImageButton(context)
    private val switcherButton = ImageButton(context)
    private val disconnectPillButton = ImageButton(context)
    private val collapseButton = ImageButton(context)
    private val pillHandle = ImageButton(context)
    private val switcherPanel = LinearLayout(context)
    private val switcherEmpty = TextView(context)
    private var pillCollapsed = false
    /** True while the idle tuck is waiting. Layout does not start a second wait. */
    private var pillTuckArmed = false
    /**
     * The open pill's rect for the rest of a stream touch that tucks, and for that tap's ripple.
     * The picture slot keeps this rect so the tap is not cancelled by the picture moving.
     */
    private var streamTuckHold: PixelRect? = null
    private var streamTuckActive = false
    private var switcherOpen = false
    /** Opens the system picker for a file the Mac has offered to receive. Null hides the row. */
    var onSendFile: (() -> Unit)? = null
    private lateinit var dockOverflow: Button
    private lateinit var terminalOverflow: Button
    private lateinit var fileOverflow: Button
    private lateinit var micOverflow: Button
    private lateinit var sessionOverflow: Button
    private var controlsMenu: AlertDialog? = null
    private var refreshOverflowRows: (() -> Unit)? = null
    private var settingsDialog: Dialog? = null
    private val keyRow = LinearLayout(context)
    private val keyRowScroll = KeyCaps.scroller(context)
    private val terminalKeys = KeyCaps.scroller(context)
    private var terminalControl: Button? = null
    private var terminalControlArmed = false
    private val terminalShortcutButtons = ArrayList<Button>(3)
    private val chrome = LinearLayout(context)
    private val editorBackdrop = View(context)
    private val editorTitle = TextView(context)
    private val editorHelp = TextView(context)
    private val composerRow = LinearLayout(context)
    private val composer = EditText(context)
    private val rejection = TextView(context)
    private val returnButton = Button(context)
    private val controlC = Button(context)
    private val accessory = LinearLayout(context)
    private val padHint = TextView(context)
    /** Fit, over a shared window's picture while it is zoomed or panned off its aspect fit. */
    private val fitButton = Button(context)
    private val waitBox = LinearLayout(context)
    private val waitScroll = ScrollView(context)
    private val waitCard = object : LinearLayout(context) {
        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            if (inlineListShowing()) {
                super.onMeasure(widthMeasureSpec, heightMeasureSpec)
                return
            }
            val cap = dp(420)
            val mode = MeasureSpec.getMode(widthMeasureSpec)
            val size = MeasureSpec.getSize(widthMeasureSpec)
            val width = if (mode == MeasureSpec.UNSPECIFIED) cap else min(size, cap)
            super.onMeasure(MeasureSpec.makeMeasureSpec(width, MeasureSpec.AT_MOST), heightMeasureSpec)
        }
    }
    /** C17 locked shade: a gray featured lock above the status words. */
    private val lockMark = GalaxyStyles.featuredIcon(
        context,
        ViewerIcon(ViewerGlyph.LOCK, dp(DesignTokens.Component.FeaturedIcon.GLYPH_MD_DP), AppShareTone.GRAY.featured.mark),
        GalaxyStyles.FeaturedSize.MD,
    )
    private val waitLabel = TextView(context)
    private val signInNotice = TextView(context)
    private val chooseWindowButton = Button(context)
    private val inlinePicker = FrameLayout(context)
    private var inlineChooser = false
    private val unlockButton = Button(context)
    private val unlockDisclosure = TextView(context)
    private val signInSlot = FrameLayout(context)
    private val viewerModeLanding = FrameLayout(context)
    private var viewerModeChoices: ViewerModeChoices? = null
    private data class ViewerModeSheet(val dialog: AlertDialog, val content: FrameLayout)
    private var viewerModeSheet: ViewerModeSheet? = null
    private var viewerModeFade: ValueAnimator? = null
    internal val viewerModeLandingVisible: Boolean get() = viewerModeLanding.visibility == VISIBLE
    private val canChangeViewerMode: Boolean get() = !viewerModeLandingVisible && !signInOpen &&
        viewerModeChoices?.offered?.isNotEmpty() == true
    internal var onChooseViewerMode: (ViewerMode) -> Unit = {}
    /** One non-modal transfer card. It never changes the picture slot. */
    private var transferBanner: View? = null
    private var clipboardOffCard: GalaxyClipboardOffCard? = null
    private val clipboardAccessibility by lazy { context.getSystemService(AccessibilityManager::class.java) }
    private val clipboardTouchExploration = AccessibilityManager.TouchExplorationStateChangeListener {
        refreshClipboardChip()
    }
    /**
     * The clipboard chip over the picture, as on the iPhone: kept while something modal hides it,
     * and gone after Dismiss or its run.
     */
    private var clipboardChip: GalaxyClipboardChip? = null
    private var clipboardChipSignature: String? = null
    /** The launch:generation this chip was offered for, and the one already dealt with. */
    private var clipboardChipOffered: String? = null
    private var clipboardChipHandled: String? = null
    private var clipboardChipLaunch: String? = null
    private var clipboardChipRun: Runnable? = null
    private val status = TextView(context)
    /** C13 indeterminate spinner above [status] while the first picture is on its way. */
    private val waitSpinner = ProgressBar(context)
    /** C7 brand dot badge with its word, beside the identity heading while the picture is live. */
    private val liveBadge: TextView = GalaxyStyles.badge(context, "Live", AppShareTone.BRAND, GalaxyStyles.BadgeKind.DOT)
    private val main = Handler(Looper.getMainLooper())
    private val cursorFill = Paint(Paint.ANTI_ALIAS_FLAG)
    private val cursorStroke = Paint(Paint.ANTI_ALIAS_FLAG)
    private val tapRingStroke = Paint(Paint.ANTI_ALIAS_FLAG)
    private val cursorPath = Path()
    private var tapRippleX = 0f
    private var tapRippleY = 0f
    private var tapRippleStarted = 0L
    private val drawTapRipple = object : Runnable {
        override fun run() {
            val started = tapRippleStarted
            if (started == 0L) return
            invalidate()
            if (tapRippleStarted != started) return
            val elapsed = SystemClock.uptimeMillis() - started
            if (elapsed < TapRipple.DURATION_MS) main.postDelayed(this, 16L)
            else if (tapRippleStarted == started) {
                tapRippleStarted = 0L
                invalidate()
            }
        }
    }

    private var videoW = 16
    private var videoH = 10
    private var zoom = 1f
    private var panX = 0f
    private var panY = 0f
    private var keyboardPanX = 0f
    private var keyboardPanY = 0f
    private var composerOpen = false
    private var imeBottom = 0
    private var imeVisible = false
    private var systemBottom = 0
    private var safeLeft = 0
    private var safeRight = 0
    private var safeTop = 0
    private var chromeInPicture = false
    private var terminalKeysBounds: PixelRect? = null
    private var laidOutTerminalPicture = false
    private var keyboardViewport: Pair<Double, Double>? = null
    private var displayedSlot = PixelRect(0, 0, 0, 0)
    private var displayedPicture = StreamPicture(displayedSlot, displayedSlot)
    private var displayedPanShare: PanShare? = null
    private var displayedPad: PixelRect? = null
    private var wholeHost = true
    private var allowsText = false
    private var waiting = false
    private var hostList: WindowList? by mutableStateOf(null)
    /** Whether the host applies kind 8's pen fields ([WindowList.pointerTilt]): the stylus sends them only then. */
    private var hostPointerTilt: Int? = null
    /**
     * The pen fields of the stylus touch being dispatched, if any: set around one MotionEvent's
     * dispatch and cleared after, so every pointer event it produces carries the same pressure and
     * tilt. Null for a finger, mouse or trackpad.
     */
    private var stylusPenFields: Map<String, Any?>? = null
    private var appAudio = VoiceUi(null, listening = false, voice = false, muted = false)
    private var menuReady = false
    private var iconBundle: String? = null
    /** A mouse or stylus is using the picture. A finger does not draw the trackpad dot. */
    private var precisePointer = false
    internal var windowFeature: FoldingFeature? = null
        private set
    private var receivedWindowFeature = false
    private var foldLayout = FoldLayout(FoldPose.FULL, PixelRect(0, 0, 0, 0), null)
    private var terminalFoldLayout = foldLayout

    private val latched = LinkedHashSet<Long>()
    private val latchButtons = HashMap<Long, Button>()
    private val streamWindowManager = context.getSystemService(WindowManager::class.java)
    private val locationInWindow = IntArray(2)

    /** The window keeps its size even on Android builds that shorten the content view for the IME. */
    internal val streamWindowHeight: Int
        get() {
            val manager = streamWindowManager ?: return height
            getLocationInWindow(locationInWindow)
            val fullHeight = manager.currentWindowMetrics.bounds.height() - locationInWindow[1]
            return if (fullHeight > 0) fullHeight else height
        }

    /** Raw terminal Ctrl. The Mac-shortcut option sends Ctrl as ⌘ and Meta as ⌃. */
    var macShortcuts = false

    var onMacShortcutsChange: (Boolean) -> Unit = {}
    var onTrackpadChange: (Boolean) -> Unit = {}
    var onViewportChanged: () -> Unit = {}
    var onScopedFieldTap: (Long, WindowList, Double, Double, String) -> Boolean = { _, _, _, _, _ -> false }
    /** Sends one kind 219 `set` for the list it was opened under; false when it could not be sent. */
    var onScopedSlider: (Long, WindowList, ScopedSlider) -> Boolean = { _, _, _ -> false }
    var onTerminalInput: (Long, WindowList, List<Map<String, Any?>>, () -> Boolean) -> Boolean = { _, _, _, _ -> false }
    var onScopedFieldInput: (Long, ScopedFieldFocus, Boolean, List<Map<String, Any?>>, () -> Boolean) -> Boolean = { _, _, _, _, _ -> false }
    var onFieldInsert: (Long, ByteArray, stillAllowed: () -> Boolean, onUnsent: () -> Unit) -> Boolean = { _, _, _, _ -> false }
    var onInlineEdit: (Long, InlineField.Edit, stillAllowed: () -> Boolean, onUnsent: () -> Unit) -> Boolean = { _, _, _, _ -> false }
    /** The session menu and the waiting screen call this. The label comes from the Choose App slot. */
    var onChooseWindow: () -> Unit = {}
    var onMirrorGallery: () -> Unit = {}
    var onMirrorWindow: (String, String) -> Unit = { _, _ -> }
    var onMirrorDisplay: (String) -> Unit = {}
    var onMirrorControl: (Boolean) -> Unit = {}
    var onMirrorInput: (List<Map<String, Any?>>) -> Boolean = { false }
    var onMirrorSpace: (ViewerModes.Spaces, String) -> Unit = { _, _ -> }
    var onMirrorWorkspace: (ViewerModes.Workspaces, String, String) -> Unit = { _, _, _ -> }
    var onMirrorGesture: (String) -> Unit = {}
    /** Kind 28. Three- and four-finger swipes, pinch, and spread, when the host already takes them. */
    var onMacGesture: (String, Int) -> Unit = { _, _ -> }
    var onCloseMirrorOverview: () -> Unit = {}
    /** Whole-host Desktop or window. The caller still has to pass [HostScope.wholeHost]. */
    var onSelectSource: (Source) -> Unit = {}
    /**
     * The Mac is already in whole-desktop mode on a local paired session. A scoped or remote
     * share leaves this false, so the header never asks for the Desktop.
     */
    var localPairedDesktop = false
        set(value) {
            if (field == value) return
            field = value
            if (!value) rememberedWindow = null
            updateWindowTabs()
            bar.requestLayout()
        }
    var onSwitchWindow: (WindowList, Long) -> Boolean = { _, _ -> false }
    var onSiblingWindowPreviews: (WindowList, Boolean) -> Unit = { _, _ -> }
    var onUnlockMac: () -> Unit = {}
    var onMacTerminal: () -> Unit = {}
    var windowPickerOffered = false
        set(value) {
            field = value
            refreshChooseWindow()
        }
    /** The inline Running / All Apps list fills this while a capable Mac is waiting. */
    internal val inlinePickerHost: FrameLayout get() = inlinePicker
    internal val inlinePickerVisible: Boolean get() = inlineChooser

    /**
     * Shows the app list in the waiting picture, under the existing session header.
     * Hides Choose App until the host is not offering the inline list.
     */
    fun setInlinePicker(on: Boolean) {
        val changed = inlineChooser != on
        inlineChooser = on
        if (changed && !on) inlinePicker.removeAllViews()
        applyInlineFrame()
        refreshWaitCopy()
        refreshChooseWindow()
    }

    /** Lock, opening, and switching keep the wait copy and take the list off screen. */
    private fun inlineListShowing() =
        inlineChooser && !switching && !opening && hostList?.locked != true

    private fun applyInlineFrame() {
        val show = inlineListShowing()
        val next = if (show) VISIBLE else GONE
        val changed = inlinePicker.visibility != next
        inlinePicker.visibility = next
        status.alpha = if (show) 0f else 1f
        waitSpinner.alpha = status.alpha
        status.importantForAccessibility = if (show) IMPORTANT_FOR_ACCESSIBILITY_NO else IMPORTANT_FOR_ACCESSIBILITY_AUTO
        refreshWaitChrome()
        if (changed && isAttachedToWindow) {
            updateAppBar()
            refreshClipboardChip()
        }
    }
    private var unlockOffered = false
    private var interactiveSignInOffered = false
    private var signInHandoffOffered = false
    private var signInOpen = false
    /** The cover says [WindowPicker.OPENING] while the Mac resolves a choice on this socket. */
    private var opening = false
    /** The Mac's explanation or the local send/timeout message. */
    var pickerNotice: String? = null
        set(value) {
            if (field == value) return
            field = value
            refreshWaitCopy()
        }
    private var switching = false
    private var gesturesLive = false
    private lateinit var sendButton: Button

    var trackpadMode = false
        set(v) {
            field = v
            if (isAttachedToWindow) updateAppBar()
            requestLayout()
            invalidate()
        }

    /** Sets the pad and reports a new fit size when the picture pane changes. Does not persist it. */
    fun applyTrackpadMode(on: Boolean) {
        if (trackpadMode == on) return
        val before = if (width > 0) panelSizeDp() else null
        trackpadMode = on
        if (viewerMirrorMode) refreshMirrorToolbar()
        if (before != null && panelSizeDp() != before) onViewportChanged()
    }

    var drawMode = false
    var onDrawModeChange: (Boolean) -> Unit = {}
    /** Kind 16's bitrate for this session. Settings reads it and does not send it back. */
    var pictureBitrate: Int? by mutableStateOf(null)
    /** The chosen picture preset, only after the viewer taps. MainActivity sends kind 17. */
    var onPictureQuality: (Int) -> Unit = {}
    /** Fill or Fit for Full Screen Mirror; the viewer remembers the last choice (MainActivity's preferences). */
    internal var mirrorScale = PictureScale.DEFAULT
        set(value) {
            if (field == value) return
            field = value
            resetZoom()
            updateAppBar()
        }
    internal var onMirrorScaleChange: (PictureScale) -> Unit = {}

    init {
        setBackgroundColor(DesignTokens.Bg.CANVAS)
        isForceDarkAllowed = false
        clipChildren = true
        isSaveEnabled = false
        addView(surface, LayoutParams(1, 1))
        padHint.text = "Trackpad · Drag to move · Tap to click · 2-finger scroll or right-click"
        padHint.gravity = Gravity.CENTER
        padHint.setTextColor(DesignTokens.Text.SECONDARY)
        padHint.textSize = 13f
        val padInset = dp(DesignTokens.Layout.GUTTER_DP)
        padHint.setPadding(padInset, padInset / 2, padInset, padInset / 2)
        padHint.background = pill(DesignTokens.Neutral.SURFACE, dp(DesignTokens.Layout.CARD_RADIUS_DP).toFloat())
        padHint.visibility = GONE
        addView(padHint, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        addView(touch, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        val fitLabel = context.getString(R.string.viewer_toolbar_fit)
        fitButton.text = fitLabel
        fitButton.contentDescription = fitLabel
        fitButton.gravity = Gravity.CENTER
        GalaxyChrome.action(fitButton, GalaxyChrome.Tone.TONAL)
        fitButton.setCompoundDrawablesRelativeWithIntrinsicBounds(
            ViewerIcon(ViewerGlyph.FIT, dp(DesignTokens.Component.Icon.SM_DP), context.viewerPalette().textPrimary),
            null, null, null,
        )
        fitButton.compoundDrawablePadding = dp(DesignTokens.Space.XS_DP)
        fitButton.setOnClickListener { fitSharedWindow() }
        fitButton.visibility = GONE
        addView(fitButton, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
        dockBar.visibility = GONE
        addView(dockBar, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
        dockGrip.visibility = GONE
        addView(dockGrip, LayoutParams(1, 1))

        status.setTextColor(DesignTokens.Text.SECONDARY)
        GalaxyType.CALLOUT.style(status)
        status.gravity = Gravity.CENTER
        status.text = "Waiting for the picture…"
        status.accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
        addView(status, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT, Gravity.CENTER))
        waitSpinner.isIndeterminate = true
        waitSpinner.indeterminateTintList = ColorStateList.valueOf(DesignTokens.Fg.SECONDARY)
        waitSpinner.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        addView(waitSpinner, LayoutParams(dp(DesignTokens.Layout.ICON_SLOT_DP), dp(DesignTokens.Layout.ICON_SLOT_DP)))

        inlineNotice.setTextColor(DesignTokens.Neutral.TEXT)
        inlineNotice.setBackgroundColor(DesignTokens.Neutral.SURFACE)
        inlineNotice.textSize = 14f
        inlineNotice.gravity = Gravity.CENTER
        inlineNotice.setPadding(dp(12), dp(8), dp(12), dp(8))
        inlineNotice.accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
        inlineNotice.visibility = GONE
        addView(inlineNotice, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
        addView(sliderPanel, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))

        waitBox.orientation = LinearLayout.VERTICAL
        waitBox.gravity = Gravity.CENTER
        waitBox.setBackgroundColor(DesignTokens.Bg.CANVAS)
        waitBox.visibility = GONE
        waitBox.isClickable = true
        waitScroll.overScrollMode = OVER_SCROLL_IF_CONTENT_SCROLLS
        waitCard.orientation = LinearLayout.VERTICAL
        waitCard.gravity = Gravity.CENTER_HORIZONTAL
        val cardPad = dp(DesignTokens.Layout.GUTTER_DP)
        waitCard.setPadding(cardPad, cardPad, cardPad, cardPad)
        lockMark.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        lockMark.visibility = GONE
        waitCard.addView(lockMark, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
            gravity = Gravity.CENTER_HORIZONTAL
            bottomMargin = dp(DesignTokens.Space.LG_DP)
        })
        waitLabel.setTextColor(DesignTokens.Neutral.TEXT)
        waitLabel.textSize = 18f
        waitLabel.gravity = Gravity.CENTER
        waitLabel.accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
        waitCard.addView(waitLabel, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        val chooseLabel = Surfaces.SESSION_MORE.firstOrNull { it.id == "chooseWindow" }?.label ?: "Choose App"
        initEditorButton(chooseWindowButton, chooseLabel, primary = true) { onChooseWindow() }
        GalaxyChrome.action(chooseWindowButton, GalaxyChrome.Tone.FILLED)
        chooseWindowButton.visibility = GONE
        waitCard.addView(chooseWindowButton, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(DesignTokens.Space.LG_DP)
            gravity = Gravity.CENTER_HORIZONTAL
        })
        inlinePicker.visibility = GONE
        signInNotice.setTextColor(DesignTokens.Neutral.TEXT)
        signInNotice.textSize = 16f
        signInNotice.gravity = Gravity.CENTER
        signInNotice.visibility = GONE
        signInNotice.accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
        waitCard.addView(signInNotice, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(DesignTokens.Space.MD_DP)
        })
        initEditorButton(unlockButton, ScreenSignIn.UNLOCK, primary = true) { onUnlockMac() }
        GalaxyChrome.action(unlockButton, GalaxyChrome.Tone.FILLED)
        unlockButton.visibility = GONE
        waitCard.addView(unlockButton, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(DesignTokens.Space.LG_DP)
            gravity = Gravity.CENTER_HORIZONTAL
        })
        unlockDisclosure.setTextColor(DesignTokens.Neutral.SUPPORTING)
        unlockDisclosure.textSize = 14f
        unlockDisclosure.gravity = Gravity.CENTER
        unlockDisclosure.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        unlockDisclosure.maxWidth = dp(560)
        unlockDisclosure.visibility = GONE
        waitCard.addView(unlockDisclosure, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(DesignTokens.Space.SM_DP)
        })
        waitScroll.addView(waitCard, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT, Gravity.CENTER_HORIZONTAL))
        waitBox.addView(waitScroll, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        waitBox.addView(inlinePicker, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, 0, 1f).apply {
            topMargin = dp(DesignTokens.Space.SM_DP)
        })
        addView(waitBox, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))

        buildAppBar()

        accessory.orientation = LinearLayout.VERTICAL

        buildChrome()
        buildTerminalKeys()
        mirrorKeys.visibility = GONE
        addView(mirrorKeys, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        cursorFill.color = DesignTokens.Fg.PRIMARY
        cursorStroke.color = DesignTokens.Bg.CANVAS
        cursorStroke.style = Paint.Style.STROKE
        // Drawn under the fill and centred on the outline, so 2 × hairline leaves a 1 dp halo outside the glyph.
        cursorStroke.strokeWidth = 2f * DesignTokens.Layout.HAIRLINE_DP * resources.displayMetrics.density
        cursorStroke.strokeJoin = Paint.Join.ROUND
        cursorStroke.strokeCap = Paint.Cap.ROUND
        tapRingStroke.color = DesignTokens.withAlpha(DesignTokens.Neutral.TEXT, 0.9f)
        tapRingStroke.style = Paint.Style.STROKE
        tapRingStroke.strokeWidth = 1.5f * resources.displayMetrics.density
        viewerModeLanding.setBackgroundColor(DesignTokens.Neutral.CANVAS)
        viewerModeLanding.clipToPadding = true
        viewerModeLanding.visibility = GONE
        viewerModeLanding.isClickable = true
        viewerModeLanding.isFocusableInTouchMode = true
        viewerModeLanding.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        viewerModeLanding.setOnGenericMotionListener { _, _ -> true }
        addView(viewerModeLanding, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        // C17 privacy cover: opaque bg.canvas, the two-window mark at 64 in fg.secondary, a title, one
        // text.secondary body line and the single primary that reveals the Mac again. No hue.
        hiddenMirrorCover.setBackgroundColor(DesignTokens.Bg.CANVAS)
        hiddenMirrorCover.visibility = GONE
        hiddenMirrorCover.isClickable = true
        hiddenMirrorCover.setOnGenericMotionListener { _, _ -> true }
        val coverStack = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            val gutter = dp(DesignTokens.Layout.GUTTER_DP)
            setPadding(gutter, gutter, gutter, gutter)
        }
        val coverMark = ViewerIcon(ViewerGlyph.MARK, dp(COVER_MARK_DP), DesignTokens.Fg.SECONDARY)
        coverStack.addView(ImageView(context).apply {
            setImageDrawable(coverMark)
            scaleType = ImageView.ScaleType.FIT_CENTER
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        }, LinearLayout.LayoutParams(dp(COVER_MARK_DP), dp(COVER_MARK_DP)).apply { gravity = Gravity.CENTER_HORIZONTAL })
        coverStack.addView(TextView(context).apply {
            text = "Mac Desktop hidden"
            GalaxyType.TITLE.style(this)
            setTextColor(DesignTokens.Text.PRIMARY)
            gravity = Gravity.CENTER
            isAccessibilityHeading = true
        }, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
            gravity = Gravity.CENTER_HORIZONTAL
            topMargin = dp(DesignTokens.Space.XL_DP)
        })
        coverStack.addView(TextView(context).apply {
            text = "AppShare stays connected to the Mac."
            GalaxyType.BODY.style(this)
            setTextColor(DesignTokens.Text.SECONDARY)
            gravity = Gravity.CENTER
        }, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
            gravity = Gravity.CENTER_HORIZONTAL
            topMargin = dp(DesignTokens.Space.SM_DP)
        })
        initEditorButton(hiddenMirrorShow, "Show Mac Desktop", primary = true) { recallMirrorViewer(fade = true) }
        GalaxyChrome.action(hiddenMirrorShow, GalaxyChrome.Tone.FILLED)
        coverStack.addView(hiddenMirrorShow, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
            gravity = Gravity.CENTER_HORIZONTAL
            topMargin = dp(DesignTokens.Space.XL_DP)
        })
        hiddenMirrorCover.addView(coverStack, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT, Gravity.CENTER))
        addView(hiddenMirrorCover, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        signInSlot.setBackgroundColor(DesignTokens.Neutral.CANVAS)
        signInSlot.visibility = GONE
        signInSlot.isClickable = true
        addView(signInSlot, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))

        setOnApplyWindowInsetsListener { _, insets ->
            val before = if (width > 0) panelSizeDp() else null
            val ime = insets.getInsets(WindowInsets.Type.ime()).bottom
            val sys = insets.getInsetsIgnoringVisibility(
                WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
            val visible = insets.isVisible(WindowInsets.Type.ime())
            val mirror = mirrorInput
            if (!imeVisible && visible && mirror != null && fieldImeTarget === mirror && mirror.hasFocus() && hasWindowFocus()) {
                // The keyboard came up for the Mirror input: its request is done now, not at its next retry, so a hide
                // from here on is the person's and keeps the keyboard down.
                cancelFieldImeRequest(mirror)
            }
            if (imeVisible && !visible) {
                retireTerminalInput()
                if (mirrorInput != null && fieldImeTarget !== mirrorInput) dismissMirrorKeyboard(hide = false, byPerson = true)
                if (scopedInput != null && fieldImeTarget !== scopedInput) dismissScopedKeyboard(hide = false, manual = true)
            }
            if (imeVisible != visible) keyboardViewport = before.takeIf { visible }
            imeVisible = visible
            imeBottom = ime
            systemBottom = sys.bottom
            safeLeft = sys.left
            safeRight = sys.right
            safeTop = sys.top
            updateChrome()
            requestLayout()
            // Layout publishes the live slot. The insets restore the closed fit when the IME hides.
            if (!canOpenTerminalKeyboard() && !usesLiveWindowViewport() && before != null && panelSizeDp() != before) {
                onViewportChanged()
            }
            insets
        }
    }

    private fun buildAppBar() {
        bar.visibility = INVISIBLE
        bar.orientation = LinearLayout.HORIZONTAL
        bar.gravity = Gravity.CENTER_VERTICAL
        bar.minimumHeight = dp(DesignTokens.MinTarget.ANDROID + 2 * DesignTokens.Space.XS_DP)
        bar.background = dockedBarBackground()
        val barPadding = dp(DesignTokens.Space.XS_DP)
        val barInset = dp(DesignTokens.Space.MD_DP)
        bar.setPadding(barInset, barPadding, barInset, barPadding)
        bar.isClickable = true
        bar.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO

        val iconSize = dp(DesignTokens.Layout.ICON_SLOT_DP)
        appIcon.scaleType = ImageView.ScaleType.FIT_CENTER
        appIcon.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        appIcon.setImageDrawable(viewerIcon(ViewerGlyph.WINDOW))

        titleGroup.orientation = LinearLayout.VERTICAL
        titleGroup.isAccessibilityHeading = true
        titleGroup.isScreenReaderFocusable = true
        titleGroup.setOnClickListener { if (chooseWindowSlot() != null && !waiting && !inlineChooser) onChooseWindow() }
        appIcon.setOnClickListener { if (chooseWindowSlot() != null && !waiting && !inlineChooser) onChooseWindow() }
        appTitle.text = "AppShare"
        GalaxyType.HEADLINE.style(appTitle)
        appTitle.setTextColor(DesignTokens.Text.PRIMARY)
        GalaxyType.CAPTION.style(windowTitle)
        windowTitle.setTextColor(DesignTokens.Text.SECONDARY)
        windowTitle.visibility = GONE
        listOf(appTitle, windowTitle).forEach { title ->
            title.isSingleLine = true
            title.ellipsize = TextUtils.TruncateAt.END
            title.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
            titleGroup.addView(title, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        }
        for (slot in Surfaces.visible(Surfaces.SESSION_HEADER, setOf("window", "menus", "composer"))) {
            when (slot.id) {
                "identity" -> {
                    bar.addView(appIcon, LinearLayout.LayoutParams(iconSize, iconSize))
                    bar.addView(titleGroup, LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT).apply {
                        marginStart = dp(DesignTokens.Layout.ICON_GAP_DP)
                    })
                    windowTabsScroll.isHorizontalScrollBarEnabled = false
                    windowTabsScroll.isFocusable = false
                    windowTabsScroll.minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
                    windowTabsScroll.addView(windowTabsRow, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
                    windowTabsScroll.addOnLayoutChangeListener { _, left, _, right, _, oldLeft, _, oldRight, _ ->
                        if (right - left != oldRight - oldLeft) revealActiveTab()
                    }
                    styleHeaderChoice(hostFlipButton) { selectWholeHost() }
                    styleHeaderChoice(chooseHeaderButton) {
                        if (chooseWindowSlot() == null || waiting || inlineChooser) return@styleHeaderChoice
                        onChooseWindow()
                    }
                    val chooseLabel = Surfaces.SESSION_MORE.firstOrNull { it.id == "chooseWindow" }?.label ?: "Choose App"
                    chooseHeaderButton.text = chooseLabel
                    chooseHeaderButton.contentDescription = chooseLabel
                    hostFlipButton.visibility = GONE
                    chooseHeaderButton.visibility = GONE
                    val choiceGap = dp(DesignTokens.Space.SM_DP)
                    bar.addView(hostFlipButton, LinearLayout.LayoutParams(minimumWindowTabWidth, LayoutParams.WRAP_CONTENT).apply {
                        marginStart = choiceGap
                    })
                    bar.addView(windowTabsScroll, LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
                    bar.addView(chooseHeaderButton, LinearLayout.LayoutParams(chooseHeaderWidth, LayoutParams.WRAP_CONTENT).apply {
                        marginStart = choiceGap
                    })
                    bar.addView(headerActions, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
                }
                "macMenus" -> headerAction(menusButton, ViewerGlyph.APP_MENU, slot.label, onMenus)
                "compose" -> {
                    headerAction(keyboardButton, ViewerGlyph.KEYBOARD, slot.label, ::toggleKeyboard)
                    headerAction(trackpadButton, ViewerGlyph.POINTER, "Show trackpad and pointer", ::toggleTrackpad)
                }
                "sessionControls" -> {
                    headerAction(mirrorGalleryButton, ViewerGlyph.WINDOW, "") { onMirrorGallery() }
                    mirrorGalleryButton.visibility = GONE
                    headerAction(mirrorKeyboardButton, ViewerGlyph.KEYBOARD, "") { toggleMirrorKeyboard() }
                    headerAction(mirrorDisplayButton, ViewerGlyph.MIRROR, "", ::toggleDock)
                    headerAction(mirrorScaleButton, ViewerGlyph.FIT, "", ::toggleMirrorScale)
                    headerAction(mirrorControlButton, ViewerGlyph.POINTER, "", ::requestMirrorControl)
                    headerAction(viewerModeButton, ViewerGlyph.VIEWS, "", ::showViewerModeOptions)
                    viewerModeButton.visibility = GONE
                    headerAction(macTerminalButton, ViewerGlyph.TERMINAL, "Terminal") { onMacTerminal() }
                    macTerminalButton.tooltipText = "Terminal"
                    macTerminalButton.visibility = GONE
                    headerAction(sessionButton, ViewerGlyph.MORE, slot.label, ::showAppControls)
                }
            }
        }
        installSessionPill()
        defaultBarChildren = (0 until bar.childCount).map { index ->
            val child = bar.getChildAt(index)
            child to LinearLayout.LayoutParams(child.layoutParams as LinearLayout.LayoutParams)
        }
        defaultHeaderChildren = (0 until headerActions.childCount).map { index ->
            val child = headerActions.getChildAt(index)
            child to LinearLayout.LayoutParams(child.layoutParams as LinearLayout.LayoutParams)
        }
        addView(bar, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT, Gravity.TOP or Gravity.CENTER_HORIZONTAL))
        addView(switcherPanel, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT, Gravity.TOP or Gravity.CENTER_HORIZONTAL))
        addView(pillHandle, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT, Gravity.TOP or Gravity.CENTER_HORIZONTAL))
        updateAppBar()
    }

    private fun configureMirrorHeader(active: Boolean) {
        if (mirrorHeaderActive == active) return
        mirrorHeaderActive = active
        bar.removeAllViews()
        bar.isClickable = active
        if (!active) {
            for ((child, params) in defaultHeaderChildren) {
                (child.parent as? ViewGroup)?.removeView(child)
                headerActions.addView(child, LinearLayout.LayoutParams(params))
                if (child is ImageButton) {
                    child.background = RippleDrawable(ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY), null,
                        pill(DesignTokens.Neutral.TEXT, dp(DesignTokens.MinTarget.ANDROID).toFloat() / 2))
                }
            }
            for ((child, params) in defaultBarChildren) {
                (child.parent as? ViewGroup)?.removeView(child)
                bar.addView(child, LinearLayout.LayoutParams(params))
            }
            sessionButton.setImageDrawable(viewerIcon(ViewerGlyph.MORE))
            sessionButton.background = RippleDrawable(ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY), null,
                pill(DesignTokens.Neutral.TEXT, dp(DesignTokens.MinTarget.ANDROID).toFloat() / 2))
            return
        }
        bar.setPadding(0, 0, 0, 0)
        bar.background = null
        bar.addView(mirrorToolbar, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        switcherOpen = false
        switcherPanel.visibility = GONE
        pillHandle.visibility = GONE
        pillCollapsed = false
        disarmPillTuck()
        cancelStreamTuckHold()
        refreshMirrorToolbar()
    }

    private fun refreshMirrorToolbar() {
        val mirror = mirrorControls
        val canStop = canStopMirrorControl()
        val controlLabel = if (mirror?.canControl == true && mirrorActionsAvailable() && !mirrorChanging() &&
            (!mirror.automaticControl || !canStop)) {
            if (canStop) R.string.viewer_mirror_stop_control else R.string.viewer_mirror_start_control
        } else null
        mirrorToolbarState = MirrorToolbarState(
            canChangeView = canChangeViewerMode,
            canScale = hasMirrorPicture() && !waiting,
            fill = mirrorScale == PictureScale.FILL,
            canChooseDisplay = canOpenMirrorDisplays(),
            controlling = canSendMirrorInput(),
            trackpad = trackpadMode,
            keyboard = mirrorInput != null,
            canChooseSpace = (mirror?.spaces?.ids?.size ?: 0) > 1,
            controlLabel = controlLabel,
            canDisconnect = viewerMirrorMode && !signInOpen,
        )
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        if (headerDensity == newConfig.densityDpi) return
        headerDensity = newConfig.densityDpi
        val target = dp(DesignTokens.MinTarget.ANDROID)
        for (button in listOf(viewerModeButton, menusButton, keyboardButton, trackpadButton, macTerminalButton, sessionButton)) {
            (button.layoutParams as LinearLayout.LayoutParams).apply {
                width = target
                height = target
                marginStart = dp(DesignTokens.Space.XS_DP)
            }
        }
        val icon = dp(DesignTokens.Layout.ICON_SLOT_DP)
        appIcon.layoutParams.width = icon
        appIcon.layoutParams.height = icon
        (titleGroup.layoutParams as LinearLayout.LayoutParams).marginStart = dp(DesignTokens.Layout.ICON_GAP_DP)
        bar.minimumHeight = target + 2 * dp(DesignTokens.Space.XS_DP)
        for (i in 0 until windowTabsRow.childCount) {
            val tab = windowTabsRow.getChildAt(i) as? WindowTile ?: continue
            tab.minimumHeight = target
            tab.minimumWidth = dp(SessionPill.TAB_DP)
            tab.caption.maxWidth = dp(88)
            tab.image.layoutParams.width = dp(48)
            tab.image.layoutParams.height = dp(32)
        }
        hostFlipButton.minHeight = target
        chooseHeaderButton.minHeight = target
        (hostFlipButton.layoutParams as? LinearLayout.LayoutParams)?.width = minimumWindowTabWidth
        (chooseHeaderButton.layoutParams as? LinearLayout.LayoutParams)?.width = chooseHeaderWidth
        viewerModeChoices?.let { choices ->
            if (viewerModeLandingVisible) renderViewerModeLanding(choices)
            viewerModeSheet?.let { renderViewerModeSheet(it, choices) }
        }
        requestLayout()
    }

    internal fun setMacTerminalAvailable(available: Boolean) {
        if (macTerminalAvailable == available) return
        macTerminalAvailable = available
        updateAppBar()
    }

    internal fun setMacTerminalPane(pane: MacTerminalPane?) {
        if (macTerminalPane === pane) return
        if (pane != null && viewerMirrorMode) cancelMirrorInput(notify = true)
        macTerminalPane?.let(::removeView)
        macTerminalPane = pane
        refreshClipboardChip()
        macTerminalButton.isSelected = pane != null
        styleBarToggle(macTerminalButton, pane != null, dp(DesignTokens.MinTarget.ANDROID).toFloat() / 2)
        macTerminalButton.contentDescription = if (pane == null) "Terminal" else "Close Terminal"
        if (pane != null) {
            stopGestures()
            cancelFieldOpening()
            dismissInlineKeyboard()
            dismissTerminalKeyboard()
            dismissScopedKeyboard(manual = true)
            dismissComposer()
            addView(pane, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
            if (viewerModeLandingVisible) viewerModeLanding.bringToFront()
            else {
                pane.requestFocus()
                pane.sendAccessibilityEvent(AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED)
            }
            if (signInOpen) signInSlot.bringToFront()
        }
        updateAppBar()
        requestLayout()
        post { onViewportChanged() }
    }

    private fun headerAction(button: ImageButton, icon: ViewerGlyph, label: String, action: () -> Unit) {
        initIconButton(button, icon, label) {
            if (!viewerModeLandingVisible && bar.visibility == VISIBLE &&
                (button === sessionButton || button === keyboardButton || button in offeredHeaderActions)) action()
        }
        val touchSize = dp(DesignTokens.MinTarget.ANDROID)
        headerActions.addView(button, LinearLayout.LayoutParams(touchSize, touchSize).apply {
            marginStart = dp(DesignTokens.Space.XS_DP)
        })
    }

    private fun viewerIcon(glyph: ViewerGlyph) = ViewerIcon(glyph, dp(DesignTokens.Space.XL_DP))

    private fun initIconButton(button: ImageButton, glyph: ViewerGlyph, label: String, action: () -> Unit) {
        button.contentDescription = label
        button.scaleType = ImageView.ScaleType.CENTER
        button.setImageDrawable(viewerIcon(glyph))
        button.setPadding(0, 0, 0, 0)
        button.background = RippleDrawable(ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY), null,
            pill(DesignTokens.Neutral.TEXT, dp(DesignTokens.MinTarget.ANDROID).toFloat() / 2))
        button.setOnClickListener { action() }
    }

    /**
     * One floating pill: icon, name, keyboard, switcher, session, disconnect, and a chevron.
     * The switcher is the glass panel of window tabs. Dock, Terminal, file send, and the
     * microphone stay off that panel.
     */
    private fun installSessionPill() {
        listOf(headerActions, windowTabsScroll, hostFlipButton, chooseHeaderButton).forEach {
            (it.parent as? ViewGroup)?.removeView(it)
        }
        (keyboardButton.parent as? ViewGroup)?.removeView(keyboardButton)
        (sessionButton.parent as? ViewGroup)?.removeView(sessionButton)
        liveBadge.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        liveBadge.visibility = GONE
        (liveBadge.parent as? android.view.ViewGroup)?.removeView(liveBadge)
        titleGroup.addView(liveBadge, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(DesignTokens.Space.XS_DP)
        })
        val button = dp(SessionPill.BUTTON_DP)
        val gap = dp(SessionPill.GAP_DP)
        fun slot(view: View, lead: Boolean = false) = LinearLayout.LayoutParams(button, button).apply {
            if (!lead) marginStart = gap
        }
        val symbol = dp(SessionPill.SYMBOL_DP)
        val controls = LinearLayout(context)
        controls.orientation = LinearLayout.HORIZONTAL
        controls.gravity = Gravity.CENTER_VERTICAL
        controls.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        controls.background = GradientDrawable().apply {
            setColor(DesignTokens.Bg.CONTROL)
            cornerRadius = dp(DesignTokens.Radius.MD_DP).toFloat()
        }
        controls.setPadding(dp(DesignTokens.Space.XS_DP), dp(DesignTokens.Space.XS_DP), dp(DesignTokens.Space.XS_DP), dp(DesignTokens.Space.XS_DP))
        keyboardButton.setImageDrawable(ViewerIcon(ViewerGlyph.KEYBOARD, symbol, SessionPill.INK))
        keyboardButton.setPadding(0, 0, 0, 0)
        bar.addView(pillDivider(), dividerSlot())
        controls.addView(keyboardButton, slot(keyboardButton, lead = true))
        pillIcon(switcherButton, ViewerGlyph.WINDOW, "Switcher") { toggleSwitcher() }
        (switcherButton.parent as? android.view.ViewGroup)?.removeView(switcherButton)
        controls.addView(switcherButton, slot(switcherButton, lead = false))
        sessionButton.setImageDrawable(ViewerIcon(ViewerGlyph.MORE, symbol, SessionPill.INK))
        sessionButton.setPadding(0, 0, 0, 0)
        sessionButton.scaleType = ImageView.ScaleType.CENTER
        sessionButton.background = pillRipple()
        controls.addView(sessionButton, slot(sessionButton, lead = false))
        bar.addView(controls, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
            marginStart = gap
        })
        bar.addView(pillDivider(), dividerSlot())
        pillIcon(disconnectPillButton, ViewerGlyph.DISCONNECT, context.getString(R.string.viewer_mode_disconnect)) { onDisconnect() }
        bar.addView(disconnectPillButton, slot(disconnectPillButton))
        pillIcon(collapseButton, null, "Collapse") { setPillCollapsed(true) }
        collapseButton.setImageDrawable(GalaxyChrome.chevron(context, up = true))
        bar.addView(collapseButton, slot(collapseButton))
        bar.orientation = LinearLayout.HORIZONTAL
        bar.gravity = Gravity.CENTER_VERTICAL
        bar.background = floatingBarBackground()
        raiseGlass(bar)
        bar.minimumHeight = dp(SessionPill.HEIGHT_DP)
        val padH = dp(SessionPill.PAD_H_DP)
        val padV = dp(SessionPill.PAD_V_DP)
        bar.setPadding(padH, padV, padH, padV)
        refreshHandleMark()
        pillHandle.contentDescription = "Show Controls"
        pillHandle.tooltipText = "Show Controls"
        pillHandle.scaleType = ImageView.ScaleType.CENTER
        pillHandle.background = RippleDrawable(
            ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY),
            GalaxyChrome.showControlsPlate(context), null,
        )
        val outer = dp(SessionPill.HANDLE_OUTER_DP)
        val vertical = dp(SessionPill.HANDLE_HEIGHT_DP - SessionPill.HANDLE_GLASS_H_DP) / 2
        pillHandle.setPadding(outer, vertical.coerceAtLeast(outer), outer, vertical.coerceAtLeast(outer))
        pillHandle.setOnClickListener { setPillCollapsed(false) }
        pillHandle.visibility = GONE
        raiseGlass(pillHandle)
        switcherPanel.orientation = LinearLayout.VERTICAL
        switcherPanel.background = floatingBarBackground()
        switcherPanel.setPadding(0, 0, 0, 0)
        switcherPanel.isClickable = true
        switcherPanel.visibility = GONE
        raiseGlass(switcherPanel)
        switcherEmpty.text = "No other windows"
        switcherEmpty.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
        switcherEmpty.typeface = Typeface.create(Typeface.DEFAULT, 500, false)
        switcherEmpty.setTextColor(DesignTokens.Text.SECONDARY)
        switcherEmpty.setPadding(dp(16), dp(12), dp(16), dp(12))
        windowTabsScroll.minimumHeight = 0
        windowTabsScroll.setPadding(dp(4), dp(6), dp(4), dp(6))
        switcherPanel.addView(switcherEmpty, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
        switcherPanel.addView(windowTabsScroll, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        dockOverflow = overflowRow("Dock") { toggleDock() }
        terminalOverflow = overflowRow("Terminal") { onMacTerminal() }
        fileOverflow = overflowRow("Send File") { onSendFile?.invoke() }
        micOverflow = overflowRow("Microphone") { showSettings() }
        sessionOverflow = overflowRow("Session controls") { showAppControls() }
    }

    private fun pillDivider() = View(context).apply {
        setBackgroundColor(SessionPill.DIVIDER)
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    private fun dividerSlot() = LinearLayout.LayoutParams(
        dp(1).coerceAtLeast(1), dp(SessionPill.DIVIDER_DP),
    ).apply {
        marginStart = dp(SessionPill.GAP_DP)
        marginEnd = dp(SessionPill.GAP_DP)
        gravity = Gravity.CENTER_VERTICAL
    }

    private fun pillRipple() = RippleDrawable(
        ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY), null,
        pill(SessionPill.INK, dp(SessionPill.BUTTON_DP).toFloat() / 2),
    )

    /** S3 floating bar over the video: bg.surface at 92 % with a border.secondary edge and radius.xl. */
    private fun floatingBarBackground() = GradientDrawable().apply {
        setColor(DesignTokens.withAlpha(DesignTokens.Bg.SURFACE, 0.92f))
        cornerRadius = dp(DesignTokens.Radius.XL_DP).toFloat()
        setStroke(dp(DesignTokens.Layout.HAIRLINE_DP).coerceAtLeast(1), DesignTokens.Border.SECONDARY_ON_VIDEO)
    }

    /** S3 docked stream bar: bg.surface at 92 % with a border.secondary top edge and square corners. */
    private fun dockedBarBackground() = LayerDrawable(arrayOf(
        ColorDrawable(DesignTokens.withAlpha(DesignTokens.Bg.SURFACE, 0.92f)),
        ColorDrawable(DesignTokens.Border.SECONDARY),
    )).apply {
        setLayerGravity(1, Gravity.TOP or Gravity.FILL_HORIZONTAL)
        setLayerHeight(1, dp(DesignTokens.Layout.HAIRLINE_DP).coerceAtLeast(1))
    }

    /** C2 toggle: on is a bg.brandSubtle plate with an fg.brand glyph; off has no fill and keeps the neutral glyph. */
    private fun styleBarToggle(button: ImageButton, active: Boolean, radius: Float) {
        button.isActivated = active
        button.background = RippleDrawable(ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY),
            if (active) pill(DesignTokens.Bg.BRAND_SUBTLE, radius) else null, pill(DesignTokens.Fg.PRIMARY, radius))
        if (active) button.setColorFilter(DesignTokens.Fg.BRAND) else button.clearColorFilter()
    }

    private fun raiseGlass(view: View) {
        view.elevation = dp(SessionPill.SHADOW_RADIUS_DP).toFloat() + dp(SessionPill.SHADOW_Y_DP) / 4f
        view.outlineProvider = ViewOutlineProvider.BACKGROUND
    }

    private fun refreshHandleMark() {
        val icon = appIcon.drawable?.constantState?.newDrawable()?.mutate()
        pillHandle.setImageDrawable(GalaxyChrome.showControlsMark(context, icon))
    }

    private fun pillIcon(button: ImageButton, glyph: ViewerGlyph?, label: String, action: () -> Unit) {
        button.contentDescription = label
        button.scaleType = ImageView.ScaleType.CENTER
        button.setPadding(0, 0, 0, 0)
        if (glyph != null) button.setImageDrawable(ViewerIcon(glyph, dp(SessionPill.SYMBOL_DP), SessionPill.INK))
        button.background = pillRipple()
        button.setOnClickListener {
            if (!viewerModeLandingVisible && bar.visibility == VISIBLE) action()
        }
    }

    private fun overflowRow(label: String, action: () -> Unit) = Button(context).apply {
        text = label
        contentDescription = label
        isAllCaps = false
        gravity = Gravity.START or Gravity.CENTER_VERTICAL
        GalaxyChrome.action(this, GalaxyChrome.Tone.TEXT)
        setOnClickListener {
            if (viewerModeLandingVisible || bar.visibility != VISIBLE) return@setOnClickListener
            closeSwitcher()
            action()
        }
    }

    private fun toggleSwitcher() {
        switcherOpen = !switcherOpen
        if (!switcherOpen) switcherPanel.visibility = GONE
        requestLayout()
    }

    private fun closeSwitcher() {
        if (!switcherOpen) return
        switcherOpen = false
        switcherPanel.visibility = GONE
        requestLayout()
    }

    private fun setPillCollapsed(collapsed: Boolean) {
        if (!collapsed) cancelStreamTuckHold()
        if (pillCollapsed == collapsed) {
            if (!collapsed) armPillTuck(reset = true)
            return
        }
        pillCollapsed = collapsed
        if (collapsed) {
            closeSwitcher()
            disarmPillTuck()
        } else {
            armPillTuck(reset = true)
        }
        requestLayout()
    }

    /** Tuck is the resting state. The open pill waits a few seconds, then collapses on its own. */
    private val tuckPill = Runnable {
        pillTuckArmed = false
        if (!canAutoTuck()) return@Runnable
        if (switcherOpen || streamTuckActive) {
            armPillTuck()
            return@Runnable
        }
        setPillCollapsed(true)
    }

    private val releaseStreamTuckHold = Runnable {
        if (streamTuckActive) return@Runnable
        streamTuckHold = null
        requestLayout()
    }

    private fun canAutoTuck(): Boolean =
        !viewerMirrorMode && !pillCollapsed && !viewerModeLandingVisible && !signInOpen && macTerminalPane == null

    private fun armPillTuck(reset: Boolean = false) {
        if (!canAutoTuck()) {
            disarmPillTuck()
            return
        }
        if (pillTuckArmed && !reset) return
        pillTuckArmed = true
        main.removeCallbacks(tuckPill)
        main.postDelayed(tuckPill, SessionPill.TUCK_AFTER_MS)
    }

    private fun disarmPillTuck() {
        pillTuckArmed = false
        main.removeCallbacks(tuckPill)
    }

    private fun cancelStreamTuckHold() {
        streamTuckActive = false
        streamTuckHold = null
        main.removeCallbacks(releaseStreamTuckHold)
    }

    /** A finger on the picture tucks. The picture stays put until that tap's ripple has finished. */
    private fun noteStreamTouch(x: Int, y: Int) {
        if (!streamTouchTucks(x, y)) {
            if (!pillCollapsed && !viewerMirrorMode && (hits(bar, x, y) || hits(switcherPanel, x, y))) {
                armPillTuck(reset = true)
            }
            return
        }
        main.removeCallbacks(releaseStreamTuckHold)
        streamTuckHold = if (bar.width > 0 && bar.height > 0) {
            PixelRect(bar.left, bar.top, bar.right, bar.bottom)
        } else {
            null
        }
        streamTuckActive = true
        setPillCollapsed(true)
    }

    private fun endStreamTuck() {
        if (!streamTuckActive && streamTuckHold == null) return
        streamTuckActive = false
        if (streamTuckHold == null || !pillCollapsed) {
            streamTuckHold = null
            return
        }
        main.removeCallbacks(releaseStreamTuckHold)
        main.postDelayed(releaseStreamTuckHold, TapRipple.DURATION_MS)
    }

    private fun streamTouchTucks(x: Int, y: Int): Boolean {
        if (!canAutoTuck()) return false
        if (hits(bar, x, y) || hits(pillHandle, x, y) || hits(switcherPanel, x, y) || hits(chrome, x, y)) return false
        if (hits(sliderPanel, x, y) || hits(dockBar, x, y) || hits(dockGrip, x, y)) return false
        if (displayedPad?.contains(x, y) == true) return false
        return displayedPicture.contains(x.toFloat(), y.toFloat())
    }

    /** What the pill shows. Window chips stay in the switcher, never in a row of their own. */
    private fun applySessionPillContents(barPx: Int = width) {
        if (viewerMirrorMode) return
        // Mirror emptied the bar. These views are not children again until this runs.
        configureMirrorHeader(false)
        appIcon.visibility = VISIBLE
        val icon = dp(SessionPill.ICON_DP)
        appIcon.layoutParams?.let {
            it.width = icon
            it.height = icon
        }
        val density = resources.displayMetrics.density
        val barDp = if (density > 0f) barPx / density else barPx.toFloat()
        val showName = barDp >= SessionPill.NAME_HIDE_DP
        titleGroup.visibility = if (showName) VISIBLE else GONE
        (titleGroup.layoutParams as? LinearLayout.LayoutParams)?.apply {
            width = LayoutParams.WRAP_CONTENT
            weight = 0f
            marginStart = dp(10)
        }
        // The titles were match-parent inside a weighted bar. A wrap-content pill needs them to size the name.
        appTitle.layoutParams?.width = LayoutParams.WRAP_CONTENT
        windowTitle.layoutParams?.width = LayoutParams.WRAP_CONTENT
        val nameCap = dp(SessionPill.nameLimit(barDp))
        appTitle.maxWidth = nameCap
        GalaxyType.HEADLINE.style(appTitle)
        appTitle.setTextColor(DesignTokens.Text.PRIMARY)
        GalaxyType.CAPTION.style(windowTitle)
        windowTitle.setTextColor(DesignTokens.Text.SECONDARY)
        liveBadge.visibility = if (showName && hasPicture() && !waiting) VISIBLE else GONE
        val subtitle = windowTitle.text?.toString().orEmpty()
        val title = appTitle.text?.toString().orEmpty()
        windowTitle.visibility = if (showName && subtitle.isNotEmpty() && subtitle != title) VISIBLE else GONE
        val keyboardLabel = keyboardButton.contentDescription?.toString().orEmpty()
        if (keyboardLabel.isBlank() || keyboardLabel.contains('{')) keyboardButton.contentDescription = "Keyboard"
        keyboardButton.visibility = VISIBLE
        switcherButton.visibility = VISIBLE
        disconnectPillButton.visibility = VISIBLE
        collapseButton.visibility = VISIBLE
        sessionButton.visibility = VISIBLE
        for (i in 0 until headerActions.childCount) {
            val child = headerActions.getChildAt(i)
            if (child !== keyboardButton) child.visibility = GONE
        }
        hostFlipButton.visibility = GONE
        chooseHeaderButton.visibility = GONE
        val chips = windowTabs.isNotEmpty()
        windowTabsRow.visibility = if (chips) VISIBLE else GONE
        windowTabsScroll.visibility = if (chips) VISIBLE else GONE
        switcherEmpty.visibility = if (chips) GONE else VISIBLE
        windowTabsScroll.minimumHeight = if (chips) dp(SessionPill.TAB_DP) else 0
        dockOverflow.visibility = GONE
        terminalOverflow.visibility = GONE
        terminalOverflow.contentDescription = macTerminalButton.contentDescription
        if (!macTerminalButton.contentDescription.isNullOrEmpty()) terminalOverflow.text = macTerminalButton.contentDescription
        fileOverflow.visibility = GONE
        micOverflow.visibility = GONE
        sessionOverflow.visibility = GONE
        val open = switcherOpen && !pillCollapsed
        val toggleRadius = dp(SessionPill.BUTTON_DP) / 2f
        val keyboardShown = macTerminalPane == null && (scopedInput != null || imeVisible)
        if (keyboardButton.isActivated != keyboardShown) styleBarToggle(keyboardButton, keyboardShown, toggleRadius)
        if (switcherButton.isActivated != open) styleBarToggle(switcherButton, open, toggleRadius)
        switcherPanel.visibility = if (open) VISIBLE else GONE
        pillHandle.visibility = if (pillCollapsed) VISIBLE else GONE
        if (pillCollapsed) bar.visibility = GONE else if (bar.visibility != VISIBLE) bar.visibility = VISIBLE
        bar.clipChildren = false
        bar.background = floatingBarBackground()
        val padH = dp(SessionPill.PAD_H_DP)
        val padV = dp(SessionPill.PAD_V_DP)
        bar.setPadding(padH, padV, padH, padV)
        bar.minimumHeight = dp(SessionPill.HEIGHT_DP)
    }

    private fun chromeView(): View = when {
        viewerMirrorMode -> bar
        pillCollapsed -> pillHandle
        else -> bar
    }

    /** The picture page, inside the safe area. The pill is centred here and does not span a hinge. */
    private fun pillArea(closedKeyboard: Boolean): PixelRect {
        val bottomLimit = if (closedKeyboard) streamWindowHeight - systemBottom else liveBottom()
        val safe = PixelRect(safeLeft, safeTop, (width - safeRight).coerceAtLeast(safeLeft), bottomLimit.coerceAtLeast(safeTop))
        val picture = picturePane()
        val left = max(safe.left, picture.left)
        val top = max(safe.top, picture.top)
        val right = min(safe.right, picture.right).coerceAtLeast(left)
        val bottom = min(safe.bottom, picture.bottom).coerceAtLeast(top)
        return if (right > left && bottom > top) PixelRect(left, top, right, bottom) else safe
    }

    /** Wrap-content capsule, centred. A second pass shrinks only the name when the pane is narrow. */
    private fun sessionPillFrame(area: PixelRect): PixelRect {
        applySessionPillContents(area.width)
        val y = area.top + dp(SessionPill.TOP_GAP_DP)
        if (pillCollapsed || viewerModeLandingVisible || signInOpen) {
            val w = dp(SessionPill.HANDLE_WIDTH_DP)
            val h = dp(SessionPill.HANDLE_HEIGHT_DP)
            val left = area.left + (area.width - w) / 2
            return PixelRect(left, y, left + w, y + h)
        }
        val maxW = (area.width - 2 * dp(SessionPill.PAD_H_DP)).coerceAtLeast(dp(SessionPill.HEIGHT_DP))
        val density = resources.displayMetrics.density
        val nameCap = dp(SessionPill.nameLimit(if (density > 0f) area.width / density else area.width.toFloat()))
        appTitle.maxWidth = nameCap
        val measuredName = appTitle.paint.measureText(appTitle.text, 0, appTitle.text.length)
        val fallbackName = appTitle.text.length * appTitle.textSize * 0.56f
        val textWidth = max(measuredName, fallbackName).toInt().coerceIn(dp(48), nameCap)
        appTitle.layoutParams?.width = textWidth
        (titleGroup.layoutParams as? LinearLayout.LayoutParams)?.width = LayoutParams.WRAP_CONTENT
        val heightCap = dp(SessionPill.HEIGHT_DP + SessionPill.PAD_V_DP * 2)
        bar.measure(MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED),
            MeasureSpec.makeMeasureSpec(heightCap, MeasureSpec.AT_MOST))
        if (bar.measuredWidth > maxW) {
            val fitted = (textWidth - (bar.measuredWidth - maxW)).coerceAtLeast(dp(48))
            appTitle.maxWidth = fitted
            appTitle.layoutParams?.width = fitted
            bar.measure(MeasureSpec.makeMeasureSpec(maxW, MeasureSpec.AT_MOST),
                MeasureSpec.makeMeasureSpec(heightCap, MeasureSpec.AT_MOST))
        }
        val w = bar.measuredWidth.coerceIn(1, maxW)
        val h = bar.measuredHeight.coerceAtLeast(dp(SessionPill.HEIGHT_DP))
        val left = area.left + (area.width - w) / 2
        return PixelRect(left, y, left + w, y + h)
    }

    /** Lays the pill or its handle on the picture and returns the rect the picture starts under. */
    private fun placeSessionPill(): PixelRect? {
        if (width <= 0 || height <= 0) return null
        if (viewerModeLandingVisible || signInOpen) {
            bar.visibility = GONE
            pillHandle.visibility = GONE
            switcherPanel.visibility = GONE
            disarmPillTuck()
            cancelStreamTuckHold()
            return null
        }
        val frame = sessionPillFrame(pillArea(closedKeyboard = false))
        if (pillCollapsed) {
            bar.visibility = GONE
            pillHandle.visibility = VISIBLE
            switcherPanel.visibility = GONE
            pillHandle.measure(MeasureSpec.makeMeasureSpec(frame.width, MeasureSpec.EXACTLY),
                MeasureSpec.makeMeasureSpec(frame.height, MeasureSpec.EXACTLY))
            pillHandle.layout(frame.left, frame.top, frame.right, frame.bottom)
            val radius = frame.height / 2f
            (pillHandle.background as? GradientDrawable)?.cornerRadius = radius
            (pillHandle.background as? RippleDrawable)?.let { ripple ->
                (0 until ripple.numberOfLayers).forEach { index ->
                    (ripple.getDrawable(index) as? GradientDrawable)?.cornerRadius = radius
                }
            }
            return streamTuckHold ?: frame
        }
        pillHandle.visibility = GONE
        bar.visibility = VISIBLE
        bar.layout(frame.left, frame.top, frame.right, frame.bottom)
        (bar.background as? GradientDrawable)?.cornerRadius = min(frame.height / 2f, dp(DesignTokens.Radius.XL_DP).toFloat())
        if (switcherOpen) {
            val area = pillArea(closedKeyboard = false)
            val budget = area.width - dp(SessionPill.SWITCHER_GUTTER_DP)
            val w = min(dp(SessionPill.SWITCHER_MAX_DP), max(dp(SessionPill.SWITCHER_MIN_DP), budget)).coerceAtLeast(1)
            switcherPanel.measure(MeasureSpec.makeMeasureSpec(w, MeasureSpec.EXACTLY),
                MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED))
            val left = area.left + (area.width - w) / 2
            val top = frame.bottom + dp(SessionPill.SWITCHER_GAP_DP)
            switcherPanel.visibility = VISIBLE
            switcherPanel.layout(left, top, left + w, top + switcherPanel.measuredHeight)
            (switcherPanel.background as? GradientDrawable)?.cornerRadius = dp(DesignTokens.Radius.XL_DP).toFloat()
        } else {
            switcherPanel.visibility = GONE
            switcherPanel.layout(0, 0, 0, 0)
        }
        armPillTuck()
        return frame
    }

    private fun buildChrome() {
        editorBackdrop.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        editorBackdrop.setOnClickListener { dismissComposer() }
        addView(editorBackdrop, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))

        chrome.orientation = LinearLayout.VERTICAL
        chrome.isClickable = true
        // The panel takes the viewer appearance's surface, so Send Return's textPrimary label and the words
        // drawn straight on the panel keep their contrast in Light as in Dark.
        val palette = context.viewerPalette()
        chrome.background = pill(palette.bgSurface, dp(DesignTokens.Layout.CARD_RADIUS_DP).toFloat())
        chrome.clipToOutline = true
        val editorBar = FrameLayout(context)
        val barHeight = dp(DesignTokens.MinTarget.ANDROID)
        editorTitle.gravity = Gravity.CENTER
        editorTitle.setPadding(barHeight, 0, barHeight, 0)
        editorTitle.textSize = 16f
        editorTitle.setTextColor(palette.textPrimary)
        editorTitle.setTypeface(editorTitle.typeface, Typeface.BOLD)
        editorTitle.isAccessibilityHeading = true
        editorBar.addView(editorTitle, LayoutParams(LayoutParams.MATCH_PARENT, barHeight))
        val close = ImageButton(context)
        initIconButton(close, ViewerGlyph.CLOSE, "Close") { dismissComposer() }
        close.setImageDrawable(ViewerIcon(ViewerGlyph.CLOSE, dp(DesignTokens.Space.XL_DP), palette.textPrimary))
        editorBar.addView(close, LayoutParams(barHeight, barHeight, Gravity.START or Gravity.CENTER_VERTICAL))
        chrome.addView(editorBar, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))

        val body = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            val gutter = dp(DesignTokens.Layout.GUTTER_DP)
            setPadding(gutter, dp(DesignTokens.Space.SM_DP), gutter, gutter)
        }
        val scroll = ScrollView(context).apply { addView(body) }
        chrome.addView(scroll, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        editorHelp.setTextColor(palette.textSecondary)
        editorHelp.textSize = 14f
        body.addView(editorHelp, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))

        composer.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES or
            InputType.TYPE_TEXT_FLAG_AUTO_CORRECT or InputType.TYPE_TEXT_FLAG_MULTI_LINE
        composer.imeOptions = EditorInfo.IME_ACTION_SEND or EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_FLAG_NO_FULLSCREEN
        composer.isSaveEnabled = false
        composer.importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO
        composer.setTextColor(DesignTokens.Neutral.TEXT)
        composer.highlightColor = DesignTokens.withAlpha(DesignTokens.Neutral.TEXT, 0.333f)
        composer.minHeight = dp(120)
        composer.maxLines = 6
        composer.gravity = Gravity.TOP or Gravity.START
        composer.background = pill(DesignTokens.Neutral.CONTROL, dp(DesignTokens.Layout.CONTROL_RADIUS_DP).toFloat()).apply {
            val focused = arrayOf(intArrayOf(android.R.attr.state_focused), intArrayOf())
            setStroke(dp(DesignTokens.Layout.HAIRLINE_DP),
                ColorStateList(focused, intArrayOf(DesignTokens.Neutral.ACTION, DesignTokens.Neutral.DIVIDER)))
        }
        val inputPadding = dp(DesignTokens.Space.MD_DP)
        composer.setPadding(inputPadding, inputPadding, inputPadding, inputPadding)
        composer.setOnEditorActionListener { _, actionId, _ ->
            if (actionId != EditorInfo.IME_ACTION_SEND) false else {
                sendDraft()
                true
            }
        }
        composer.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
            override fun afterTextChanged(s: Editable?) {
                if (writingComposer) return
                val value = s?.toString() ?: ""
                draft.text = value
                syncFieldChrome()
            }
        })
        body.addView(composer, editorItem())

        composerRow.orientation = LinearLayout.HORIZONTAL
        composerRow.gravity = Gravity.CENTER_VERTICAL or Gravity.START
        composerRow.isBaselineAligned = false
        sendButton = Button(context)
        initComposerButton(sendButton, "Send Text", ButtonHierarchy.PRIMARY, ::sendDraft)
        composerRow.addView(sendButton, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.MATCH_PARENT))
        initComposerButton(returnButton, "Send Return", ButtonHierarchy.SECONDARY, ::sendEnter)
        composerRow.addView(returnButton, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.MATCH_PARENT).apply {
            marginStart = dp(DesignTokens.Space.SM_DP)
        })
        body.addView(composerRow, editorItem())

        keyRow.orientation = LinearLayout.HORIZONTAL
        keyRowScroll.addView(keyRow)
        keyRowScroll.background = KeyCaps.rowBackground(context)
        keyButton("esc", "Escape") { tapKey(0x29) }
        keyButton("tab", "Tab") { tapKey(0x2B) }
        latchButton("⌘", "Command", Modifiers.COMMAND)
        latchButton("⌃", "Control", Modifiers.CONTROL)
        latchButton("⌥", "Option", Modifiers.OPTION)
        latchButton("⇧", "Shift", Modifiers.SHIFT)
        keyButton("←", "Left arrow") { tapKey(0x50) }
        keyButton("↑", "Up arrow") { tapKey(0x52) }
        keyButton("↓", "Down arrow") { tapKey(0x51) }
        keyButton("→", "Right arrow") { tapKey(0x4F) }
        keyButton("⌫", "Delete") { tapKey(0x2A) }
        body.addView(keyRowScroll, editorItem())
        initEditorButton(controlC, "Send Control-C", primary = false) {
            if (field.pin == null && allowsText) chord(Shortcuts.HID_C, Modifiers.CONTROL)
        }
        body.addView(controlC, editorItem(LayoutParams.WRAP_CONTENT))

        rejection.setTextColor(palette.textPrimary)
        rejection.textSize = 13f
        rejection.accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
        body.addView(rejection, editorItem())
        addView(chrome, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT, Gravity.BOTTOM))
        syncFieldChrome()
        gesturesLive = true
    }

    private fun buildTerminalKeys() {
        val row = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            val x = dp(DesignTokens.Space.SM_DP)
            val y = dp(DesignTokens.Space.XS_DP)
            setPadding(x, y, x, y)
        }
        fun action(label: String, description: String, send: (TerminalInput) -> Unit) =
            keyButton(label, description, row, gap = DesignTokens.Space.XS_DP, flat = true) {
                terminalInput?.takeIf { it.hasFocus() }?.let(send)
            }.apply { tooltipText = description }
        fun key(label: String, description: String, keyCode: Int, modifiers: Long = 0) {
            val usage = HidKeys.usage(keyCode) ?: return
            action(label, description) { it.sendKey(usage, modifiers) }
        }
        key("Tab", "Tab", KeyEvent.KEYCODE_TAB)
        key("Shift+Tab", "Shift+Tab", KeyEvent.KEYCODE_TAB, Modifiers.SHIFT)
        terminalControl = keyButton("Ctrl", "Control next letter", row, gap = DesignTokens.Space.XS_DP, flat = true) {
            if (!canOpenTerminalKeyboard()) return@keyButton
            if (terminalControlArmed) {
                setTerminalControl(false)
            } else if (terminalInput?.prepareControl() == true) {
                setTerminalControl(true)
            }
        }
        key("Esc", "Escape", KeyEvent.KEYCODE_ESCAPE)
        key("←", "Left arrow", KeyEvent.KEYCODE_DPAD_LEFT)
        key("→", "Right arrow", KeyEvent.KEYCODE_DPAD_RIGHT)
        key("↑", "Up arrow", KeyEvent.KEYCODE_DPAD_UP)
        key("↓", "Down arrow", KeyEvent.KEYCODE_DPAD_DOWN)
        key("Ctrl-C", "Control-C", KeyEvent.KEYCODE_C, Modifiers.CONTROL)
        fun shortcut(label: String, description: String, shortcut: TerminalShortcut) {
            terminalShortcutButtons += action(label, description) { input ->
                if (hasTerminalKeyExtras()) input.sendShortcut(shortcut)
            }.apply { visibility = GONE }
        }
        shortcut("Ctrl+B,%", "tmux Split Left and Right", TerminalShortcut.TMUX_SPLIT_HORIZONTAL)
        shortcut("Ctrl+B,\"", "tmux Split Top and Bottom", TerminalShortcut.TMUX_SPLIT_VERTICAL)
        shortcut("Ctrl+B,o", "tmux Next Pane", TerminalShortcut.TMUX_NEXT_PANE)
        key("Home", "Home", KeyEvent.KEYCODE_MOVE_HOME)
        key("End", "End", KeyEvent.KEYCODE_MOVE_END)
        key("PgUp", "Page Up", KeyEvent.KEYCODE_PAGE_UP)
        key("PgDn", "Page Down", KeyEvent.KEYCODE_PAGE_DOWN)
        listOf('|' to "Pipe", '~' to "Tilde", '/' to "Slash", '-' to "Hyphen", '`' to "Backtick", '\\' to "Backslash")
            .forEach { (symbol, description) -> action(symbol.toString(), description) { it.sendSymbol(symbol) } }
        terminalKeys.layoutDirection = View.LAYOUT_DIRECTION_LTR
        terminalKeys.background = KeyCaps.rowBackground(context)
        terminalKeys.isFocusable = false
        terminalKeys.visibility = GONE
        terminalKeys.addView(row)
        addView(terminalKeys, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
    }

    private fun setTerminalControl(armed: Boolean) {
        if (terminalControlArmed == armed) return
        terminalControlArmed = armed
        terminalControl?.let { styleKey(it, armed, flat = true) }
    }

    private fun buildMirrorKeys() {
        val row = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            val x = dp(DesignTokens.Space.SM_DP)
            val y = dp(DesignTokens.Space.XS_DP)
            setPadding(x, y, x, y)
        }
        fun modifier(label: String, description: Int, flag: Long) {
            mirrorModifiers[flag] = keyButton(label, context.getString(description), row,
                gap = DesignTokens.Space.XS_DP, flat = true) {
                val input = mirrorInput ?: return@keyButton
                if (canSendMirrorInput() && (mirrorModifierFlags and flag != 0L || input.prepareControl())) {
                    setMirrorModifiers(mirrorModifierFlags xor flag)
                }
            }
        }
        fun key(label: String, description: Int, code: Int) {
            val usage = HidKeys.usage(code) ?: return
            keyButton(label, context.getString(description), row, gap = DesignTokens.Space.XS_DP, flat = true) {
                mirrorInput?.sendKey(usage, mirrorModifierFlags)
            }
        }
        modifier("⌘", R.string.viewer_mirror_command, Modifiers.COMMAND)
        modifier("⌥", R.string.viewer_mirror_option, Modifiers.OPTION)
        modifier("⌃", R.string.viewer_mirror_control_key, Modifiers.CONTROL)
        modifier("⇧", R.string.viewer_mirror_shift, Modifiers.SHIFT)
        key("Esc", R.string.viewer_mirror_escape, KeyEvent.KEYCODE_ESCAPE)
        key("Tab", R.string.viewer_mirror_tab, KeyEvent.KEYCODE_TAB)
        key("←", R.string.viewer_mirror_left, KeyEvent.KEYCODE_DPAD_LEFT)
        key("↑", R.string.viewer_mirror_up, KeyEvent.KEYCODE_DPAD_UP)
        key("↓", R.string.viewer_mirror_down, KeyEvent.KEYCODE_DPAD_DOWN)
        key("→", R.string.viewer_mirror_right, KeyEvent.KEYCODE_DPAD_RIGHT)
        key("Delete", R.string.viewer_mirror_forward_delete, KeyEvent.KEYCODE_FORWARD_DEL)
        mirrorKeys.layoutDirection = View.LAYOUT_DIRECTION_LTR
        mirrorKeys.background = KeyCaps.rowBackground(context)
        mirrorKeys.isFocusable = false
        mirrorKeys.addView(row)
    }

    private fun setMirrorModifiers(flags: Long) {
        if (mirrorModifierFlags == flags) return
        mirrorModifierFlags = flags
        for ((flag, button) in mirrorModifiers) {
            val armed = flags and flag != 0L
            button.isSelected = armed
            styleKey(button, armed, flat = true)
        }
    }

    private fun hasTerminalKeyExtras() = canOpenTerminalKeyboard() && TerminalShortcut.offered(hostList)

    override fun onWindowVisibilityChanged(visibility: Int) {
        super.onWindowVisibilityChanged(visibility)
        if (!gesturesLive) return
        if (visibility == VISIBLE) {
            post { resumeFieldKeyboards(); syncScopedKeyboard(); resumeMirrorKeyboard() }
        } else {
            touch.cancelGesture()
            if (viewerMirrorMode) cancelMirrorInput(notify = true, deliberate = false)
            terminalKeyboardOnFocus = null
            retireTerminalInput()
            dismissScopedKeyboard()
            suspendFieldKeyboards()
        }
    }

    override fun onWindowFocusChanged(hasWindowFocus: Boolean) {
        if (!hasWindowFocus && gesturesLive) {
            if (viewerMirrorMode) cancelMirrorInput(notify = true, deliberate = false)
            terminalKeyboardOnFocus = null
            retireTerminalInput()
            dismissScopedKeyboard()
            suspendFieldKeyboards(keepTap = true)
        }
        super.onWindowFocusChanged(hasWindowFocus)
        if (hasWindowFocus) post {
            if (!hasWindowFocus()) return@post
            if (mirrorKeyboardOnFocus) {
                mirrorKeyboardOnFocus = false
                openMirrorKeyboard()
            }
            resumeMirrorKeyboard()
            resumeFieldKeyboards()
            syncScopedKeyboard()
            val current = terminalKeyboardOnFocus
            terminalKeyboardOnFocus = null
            if (current?.invoke() == true && keyboardButton.isEnabled && keyboardButton in offeredHeaderActions &&
                scopedInput == null && windowVisibility == VISIBLE && isAttachedToWindow) {
                openTerminalKeyboard(soft = true)
            }
        }
    }

    fun setFieldForeground(foreground: Boolean) {
        if (!foreground && viewerMirrorMode) {
            cancelMirrorInput(notify = true, deliberate = false)
            mirrorSpacePicker?.dismiss()
        }
        fieldForeground = foreground
        refreshClipboardChip()
        if (!foreground) terminalKeyboardOnFocus = null
        if (foreground) resumeFieldKeyboards() else suspendFieldKeyboards()
        syncScopedKeyboard()
        if (viewerMirrorMode) updateAppBar()
    }

    private fun suspendFieldKeyboards(keepTap: Boolean = false) {
        val soft = imeVisible || imeBottom > systemBottom || fieldImeRequest != null
        if (keepTap) {
            if (inlineInput?.hasFocus() == true) inlineEditor.target?.let { inlineResume = it to soft }
            if (fieldInput?.hasFocus() == true) field.pin?.let { fieldResume = it to soft }
        } else cancelFieldOpening()
        val position = fieldPosition
        removeInlineInput(hideKeyboard = false)
        removeFieldInput(hideKeyboard = false)
        if (fieldResume != null) fieldPosition = position
        inlineEditor.discardDeferred()
    }

    private fun resumeFieldKeyboards() {
        if (macTerminalPane != null || !fieldForeground || !isAttachedToWindow || !hasWindowFocus() ||
            windowVisibility != VISIBLE || waiting || signInOpen || viewerModeLandingVisible) return
        if (fieldTapOpenUntil != 0L && SystemClock.uptimeMillis() >= fieldTapOpenUntil) cancelFieldOpening()
        inlineResume?.let { (target, soft) ->
            if (inlineEditor.target != target || inlineEditor.failure != null && fieldTapOpenUntil == 0L) inlineResume = null
            else if (inlineEditor.pending == null) openInlineKeyboard(soft)
        }
        fieldResume?.let { (pin, soft) ->
            if (field.pin != pin) fieldResume = null
            else if (field.acceptsCommit) openFieldKeyboard(soft)
        }
    }

    private fun cancelFieldOpening() {
        inlineTap = null
        fieldTapOpenUntil = 0L
        inlineResume = null
        fieldResume = null
        cancelFieldImeRequest()
    }

    private fun editorItem(width: Int = LayoutParams.MATCH_PARENT) =
        LinearLayout.LayoutParams(width, LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(DesignTokens.Space.MD_DP)
        }

    private fun initEditorButton(button: Button, label: String, primary: Boolean, action: () -> Unit) {
        button.text = label
        button.isAllCaps = false
        button.minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
        button.minimumWidth = dp(DesignTokens.MinTarget.ANDROID)
        val padding = dp(DesignTokens.Space.MD_DP)
        button.setPadding(padding, 0, padding, 0)
        styleEditorButton(button, primary)
        button.setOnClickListener { action() }
    }

    /**
     * The S8 composer's Send Text (primary, filled) and Send Return (secondary, outlined), in the viewer
     * appearance's palette, the one the Settings rows take.
     */
    private fun initComposerButton(button: Button, label: String, hierarchy: ButtonHierarchy, action: () -> Unit) {
        val palette = context.viewerPalette()
        val primary = hierarchy == ButtonHierarchy.PRIMARY
        val ink = when {
            !primary -> palette.textPrimary
            palette == DesignTokens.Palette.custom -> palette.bgCanvas
            else -> palette.textOnAction
        }
        // Compose's rounding, half up: the truncating dp() can leave the target a pixel short of 48 dp.
        val target = GalaxyStyles.dp(context, DesignTokens.MinTarget.ANDROID)
        val radius = dp(DesignTokens.Radius.FULL_DP).toFloat()
        val face = GradientDrawable().apply {
            cornerRadius = radius
            if (primary) setColor(palette.actionPrimary)
            else setStroke(GalaxyStyles.dp(context, DesignTokens.Layout.HAIRLINE_DP).coerceAtLeast(1), palette.borderPrimary)
        }
        val press = DesignTokens.withAlpha(ink, (DesignTokens.State.PRESS_OVERLAY ushr 24) / 255f)
        button.text = label
        button.isAllCaps = false
        button.backgroundTintList = null
        button.background = RippleDrawable(ColorStateList.valueOf(press), face, pill(ink, radius))
        button.setTextColor(
            ColorStateList(
                arrayOf(intArrayOf(-android.R.attr.state_enabled), intArrayOf()),
                intArrayOf(palette.textDisabled, ink),
            ),
        )
        GalaxyType.CALLOUT.style(button)
        val pad = dp(DesignTokens.Space.LG_DP)
        button.setPaddingRelative(pad, 0, pad, 0)
        button.minWidth = target
        button.minHeight = target
        button.minimumWidth = target
        button.minimumHeight = target
        button.gravity = Gravity.CENTER
        button.stateListAnimator = null
        button.setOnClickListener { action() }
    }

    fun placeAccessory(view: View) {
        if (view.parent === accessory) return
        (view.parent as? ViewGroup)?.removeView(view)
        accessory.addView(view, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        requestLayout()
    }

    /** Drops the field, the rejection, and the trackpad cursor. Preferences stay. */
    /**
     * A kind 219 message the session let through for the current scope: an `open` shows the adjustment when it answers
     * the latest tagged release; a `result` for the edit sent moves it to the Mac's value, or closes it when refused.
     * Anything else changes nothing.
     */
    fun presentScopedSlider(message: ScopedSlider) {
        when (message.op) {
            ScopedSlider.Op.OPEN -> scopedSlider.open(message, ScopedSlider.scope(hostList)) ?: return
            ScopedSlider.Op.RESULT -> if (scopedSlider.result(message) == ScopedSliderAdjuster.Outcome.IGNORED) return
            ScopedSlider.Op.SET -> return
        }
        showScopedSlider()
    }

    /** Back: closes a shown adjustment without a write. */
    fun dismissScopedSlider(): Boolean {
        if (!sliderPanel.isShowing) return false
        dropScopedSlider()
        return true
    }

    private fun dropScopedSlider() {
        scopedSlider.forget()
        showScopedSlider()
    }

    private fun showScopedSlider() = sliderPanel.show(scopedSlider.shown)

    /**
     * The person let go: one `set` unless the thumb did not move or it is the value last asked for, in which case the
     * panel shows that value again (not a nearby position's). An edit that cannot be sent closes the adjustment.
     */
    private fun releaseScopedSlider(position: Int, from: Int) {
        val list = hostList ?: return dropScopedSlider()
        val message = scopedSlider.release(position, from) ?: return showScopedSlider()
        if (onScopedSlider(fieldStamp, list, message)) showScopedSlider() else dropScopedSlider()
    }

    fun clearEphemeral() {
        stopTapRipple()
        recallMirrorViewer()
        if (viewerMirrorMode) setMirrorControls(null, pending = false, inputEnabled = false)
        dismissTerminalKeyboard()
        focusedKeyboard.observe(null)
        dismissScopedKeyboard()
        dropScopedSlider()
        clearInlineField()
        dismissComposer()
        field.disconnect()
        fieldStamp = 0L
        draft.text = ""
        draft.rejection = null
        setComposerText("")
        showRejection(null)
        syncFieldChrome()
        cursorModel.reset()
        invalidate()
    }

    /**
     * The latest list for [sessionStamp]. A new token, window, scope, lock, or session drops the
     * unsent draft. The same grant leaves it, including while an insert is waiting for its ack.
     */
    fun onHostList(list: WindowList, sessionStamp: Long) {
        val previous = hostList
        val sourceChanged = previous == null || previous.active != list.active ||
            previous.launchID != list.launchID || sessionStamp != fieldStamp
        if (sourceChanged || list.locked == true || list.offConsole == true) recallMirrorViewer()
        val gestureScopeChanged = previous?.scopedWindowSwitch != list.scopedWindowSwitch ||
            ScopedFieldTap.scope(previous) != ScopedFieldTap.scope(list)
        if (viewerMirrorMode && (sourceChanged || list.scopedWindow != previous?.scopedWindow ||
                previous?.viewerModes?.generation != list.viewerModes?.generation || list.locked == true || list.offConsole == true)) {
            cancelMirrorInput(notify = false)
        }
        if (sourceChanged || gestureScopeChanged || list.scopedWindow != previous.scopedWindow || list.locked == true) cancelFieldOpening()
        if (sourceChanged || gestureScopeChanged || ScopedSlider.scope(previous) != ScopedSlider.scope(list) ||
            list.scopedWindow != previous?.scopedWindow || list.locked == true) dropScopedSlider()
        if (TerminalShortcut.offered(previous) != TerminalShortcut.offered(list)) setTerminalControl(false)
        if (sourceChanged || ScopedFieldFocus.scope(list) != focusedKeyboard.hint?.scope) {
            focusedKeyboard.observe(null)
            dismissScopedKeyboard()
        }
        val scrollChanged = previous != null && PictureScroll.grant(previous) != PictureScroll.grant(list)
        val dividerChanged = previous != null && ScopedDivider.grant(previous) != ScopedDivider.grant(list)
        if (sourceChanged || gestureScopeChanged) touch.cancelGesture(notify = false)
        else {
            if (scrollChanged) touch.scrollGrantChanged(previous, list)
            if (dividerChanged) touch.dropDivider()
        }
        // Two fitted windows can have the same video dimensions.
        if (sourceChanged) resetZoom()
        if (previous == null || sourceChanged || previous.scopedWindow != list.scopedWindow || list.locked == true) {
            if (!sourceChanged) resetKeyboardPan()
            menuReady = false
            controlsMenu?.dismiss()
            settingsDialog?.dismiss()
            if (previous != null) dismissComposer()
        } else if (previous.clipboard != list.clipboard || previous.terminalInput != list.terminalInput ||
            previous.galaxyUpdate != list.galaxyUpdate ||
            previous.microphone != list.microphone ||
            previous.scopedField != list.scopedField ||
            previous.scopedFrameRate != list.scopedFrameRate) {
            controlsMenu?.dismiss()
            settingsDialog?.dismiss()
        }
        pendingScopedSwitch?.let { pending ->
            if (sessionStamp != fieldStamp ||
                !WindowPicker.isScopedSwitchPending(pending.target, previous?.scopedWindowSwitch, list)) {
                clearPendingScopedSwitch()
            }
        }
        hostList = list
        hostPointerTilt = list.pointerTilt
        if (viewerModeLandingVisible && previous?.macName != list.macName) {
            viewerModeChoices?.let(::renderViewerModeLanding)
        }
        if (localPairedDesktop && list.scopedWindow != true && list.locked != true && list.active is Source.Window) {
            rememberedWindow = (list.active as Source.Window).id
        }
        if (fieldStamp != sessionStamp || previous?.scopedWindowSwitch != list.scopedWindowSwitch ||
            list.locked == true || !list.sessionCheck) sessionInputNotice = null
        fieldStamp = sessionStamp
        inlineTap = inlineTap?.takeIf { it.current(sessionStamp, list) }
        setScope(list.scopedWindow == true, list.active == Source.None, HostScope.allowsText(list))
        if (sourceChanged || previous?.scopedWindowSwitch != list.scopedWindowSwitch ||
            previous?.offConsole != list.offConsole || !canOpenTerminalKeyboard()) dismissTerminalKeyboard()
        val extrasVisibility = if (TerminalShortcut.offered(list)) VISIBLE else GONE
        terminalShortcutButtons.forEach { it.visibility = extrasVisibility }
        observeInlineField(sessionStamp, list)
        observeFieldKeyboard(sessionStamp, list)
        syncScopedKeyboard()
        updateAppBar()
        syncFieldChrome()
        updateInputNotice()
        refreshClipboardChip()
    }

    private fun observeFieldKeyboard(session: Long, list: WindowList) {
        val previous = field.pin
        val input = fieldInput
        val hadUnconfirmedEdit = field.pending != null
        val continued = field.observe(session, PhoneText.fieldList(list))
        val pin = field.pin
        val tap = inlineTap?.takeIf {
            pin != null && it.confirmed(list, PhoneText.openFieldKeyboard(list, tapPending = true,
                grantChanged = pin != it.fieldBefore && pin != previous))
        }
        if (pin == previous && tap == null) return
        if (pin != previous) cancelFieldTimeout()
        val resume = fieldResume
        fieldResume = if (continued && pin != null && resume != null && resume.first == previous) pin to resume.second else null
        if (tap == null && fieldResume != null) {
            resumeFieldKeyboards()
            return
        }
        if (tap == null && continued && input?.hasFocus() == true && input.hasWindowFocus()) {
            input.flushChanges()
            return
        }
        if (pin != previous) removeFieldInput(hideKeyboard = tap == null && inlineInput?.hasFocus() != true)
        if (tap != null && pin != null) {
            inlineTap = null
            fieldPosition = tap.position
            fieldTapOpenUntil = SystemClock.uptimeMillis() + FIELD_IME_WINDOW_MS
            fieldResume = pin to true
            resetKeyboardPan()
            resumeFieldKeyboards()
        } else if ((input != null || resume != null) && inlineInput?.hasFocus() != true) {
            setInlineNotice(if (hadUnconfirmedEdit) "Your last edit may not have reached the Mac. Tap the field again to edit."
                else "Tap the Mac field again to edit.")
        }
    }

    /** Kind 201 sends only native committed text. A compatible Mac can prove a successor grant. */
    fun onFieldAck(sessionStamp: Long, payload: ByteArray) {
        if (sessionStamp != fieldStamp) return
        val reply = ScopedField.parseAck(payload) ?: return
        val result = field.ack(sessionStamp, reply) ?: return
        if (field.awaitingContinuation) return
        cancelFieldTimeout()
        if (fieldInput != null || fieldResume != null) {
            retireFieldKeyboard(when (result) {
                FieldComposer.AckResult.INSERTED -> "Tap the Mac field again to continue typing."
                FieldComposer.AckResult.REFUSED -> "The Mac refused the last edit. Tap the field again to edit."
                FieldComposer.AckResult.UNKNOWN -> "Your last edit may not have reached the Mac. Tap the field again to edit."
            })
        }
    }

    private fun openFieldKeyboard(soft: Boolean): Boolean {
        if (viewerMirrorMode || macTerminalPane != null) return false
        if (focusedKeyboard.hint?.state == ScopedFieldFocus.State.SECURE) return false
        if (!fieldForeground || !hasWindowFocus() || PhoneText.route(hostList) != PhoneText.Route.FIELD || !field.acceptsCommit) return false
        dismissScopedKeyboard(hide = !soft)
        dismissComposer()
        setInlineNotice(null)
        val input = fieldInput ?: InlineInput(context, multiline = false, segment = "", backspaceAllowed = { false },
            committedOnly = true) { origin, value, _, _ -> submitFieldCommit(origin, value) }.also {
            fieldInput = it
            addView(it, indexOfChild(touch), LayoutParams(1, 1))
        }
        if (!input.requestFocus() && !soft) return false
        fieldResume = null
        if (soft) requestFieldIme(input)
        return true
    }

    private fun submitFieldCommit(input: InlineInput, value: String) {
        if (input !== fieldInput || !input.hasWindowFocus() || !field.acceptsCommit) return
        field.edit(value)
        val body = field.submit(fieldStamp)
        input.clearCommit()
        if (body == null) {
            setInlineNotice(field.notice)
            return
        }
        val pending = field.pending ?: return
        if (!onFieldInsert(fieldStamp, body, input::permitsQueuedWrite) {
                main.post {
                    if (field.pending === pending) {
                        cancelFieldTimeout()
                        field.abandon()
                        resumeFieldKeyboards()
                    }
                }
            }) {
            field.abandon()
            retireFieldKeyboard("The edit could not be sent. Tap the field again to edit.")
            return
        }
        setInlineNotice(null)
        val timeout = Runnable {
            if (field.pending != null) retireFieldKeyboard("Your last edit may not have reached the Mac. Tap the field again to edit.")
            else if (field.awaitingContinuation) retireFieldKeyboard("Tap the Mac field again to continue typing.")
        }
        fieldTimeout = timeout
        main.postDelayed(timeout, 6_000)
    }

    private fun retireFieldKeyboard(message: String) {
        fieldResume = null
        cancelFieldTimeout()
        field.discardOutstanding()
        removeFieldInput(hideKeyboard = true)
        setInlineNotice(message)
        updateAppBar()
    }

    private fun cancelFieldTimeout() {
        fieldTimeout?.let(main::removeCallbacks)
        fieldTimeout = null
    }

    private fun removeFieldInput(hideKeyboard: Boolean) {
        val input = fieldInput
        fieldInput = null
        fieldPosition = null
        if (input == null) return
        cancelFieldImeRequest(input)
        input.retire()
        if (hideKeyboard) input.windowToken?.let {
            context.getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(it, 0)
        }
        removeView(input)
    }

    internal data class InlineTap(
        val session: Long,
        val source: Source.Window,
        val launchID: String?,
        val before: InlineFieldEditor.Target?,
        val fieldBefore: FieldComposer.Pin?,
        val position: Pair<Double, Double>,
        val tappedAt: Long,
        val expiresAt: Long,
        val id: String?,
        val scope: String?,
        val waitForTextGrant: Boolean,
    ) {
        fun current(stamp: Long, list: WindowList): Boolean = session == stamp && list.active == source &&
            list.launchID == launchID && list.scopedWindow == true && list.locked != true && ScopedFieldTap.scope(list) == scope &&
            retainingGrant(SystemClock.uptimeMillis()) != null

        fun retainingGrant(now: Long, explicitKeyboard: Boolean = false): InlineTap? =
            takeIf { !explicitKeyboard && now < expiresAt }

        fun blocksFocusedKeyboard(state: ScopedFieldFocus.State?, now: Long): Boolean =
            waitForTextGrant && state == ScopedFieldFocus.State.TEXT && now < tappedAt + FOCUSED_FIELD_GRACE_MS

        fun confirmed(list: WindowList, legacyNewGrant: Boolean): Boolean =
            if (id != null && scope != null) ScopedFieldTap.confirmed(list, id, scope)
            else legacyNewGrant && list.scopedFieldTap == null
    }

    private data class InlineAnchor(
        val target: InlineFieldEditor.Target,
        val launchID: String?,
        val position: Pair<Double, Double>,
    )

    private fun inlinePosition(): Pair<Double, Double>? = inlineAnchor?.takeIf {
        it.target == inlineEditor.target && it.launchID == hostList?.launchID
    }?.position ?: fieldPosition.takeIf { fieldInput != null }

    private fun expectInlineField(position: Pair<Double, Double>, list: WindowList?): InlineTap? {
        if (macTerminalPane != null) return null
        cancelFieldOpening()
        val source = list?.active as? Source.Window ?: return null
        if (list.scopedWindow != true || list.locked == true) return null
        val scope = ScopedFieldTap.scope(list)
        if (list.scopedFieldTap == ScopedFieldTap.GENERATION && scope == null) return null
        val id = scope?.let { UUID.randomUUID().toString() }
        val now = SystemClock.uptimeMillis()
        val expiry = now + if (id == null) 2_000L else ScopedFieldTap.MAX_AGE_MS
        val focusScope = ScopedFieldFocus.scope(list)
        val hadTextFocus = focusedKeyboard.hint?.let {
            it.state == ScopedFieldFocus.State.TEXT && it.scope == focusScope
        } == true
        val waitForTextGrant = scopedInput == null && !hadTextFocus
        return InlineTap(fieldStamp, source, list.launchID, inlineEditor.target, field.pin, position, now, expiry, id, scope,
            waitForTextGrant)
            .also { tap ->
                inlineTap = tap
                if (focusScope != null) {
                    main.postAtTime({
                        if (inlineTap === tap && focusedKeyboard.hint?.state == ScopedFieldFocus.State.TEXT) syncScopedKeyboard()
                    }, now + FOCUSED_FIELD_GRACE_MS)
                    main.postAtTime({
                        if (inlineTap === tap) {
                            inlineTap = null
                            syncScopedKeyboard()
                        }
                    }, expiry)
                }
            }
    }

    private fun observeInlineField(session: Long, list: WindowList) {
        val previous = inlineEditor.target
        val previousInput = inlineInput
        val wasFocused = previousInput?.hasFocus() == true || inlineResume != null
        val previousSegment = inlineEditor.segment
        val replacement = inlineEditor.observe(session, list)
        val target = inlineEditor.target
        val tap = inlineTap?.takeIf {
            target != null && it.confirmed(list, target != previous && target != it.before && list.inlineField?.replaces == null)
        }
        if (target != previous) {
            inlineResume = null
            val oldAnchor = inlineAnchor
            inlineAnchor = null
            cancelInlineTimeout()
            if (tap == null && replacement && target != null && previousInput?.canResetForReplacement(previousSegment) == true) {
                val grant = HostScope.inlineGrant(list)
                val sameTraits = (grant?.multiline ?: true) == previousInput.multilineMode &&
                    (grant?.literalInput == InlineField.LITERAL_INPUT_GENERATION) == previousInput.literalMode &&
                    (grant?.submit == InlineField.SUBMIT_GENERATION && grant.multiline == false) == previousInput.submitMode
                inlineAnchor = oldAnchor?.takeIf { it.target == previous }?.copy(target = target)
                if (sameTraits) {
                    previousInput.resetForNewBaseline()
                    return
                }
                inlineInput = null
                previousInput.retire()
                val opened = openInlineKeyboard(soft = imeVisible || imeBottom > systemBottom)
                removeView(previousInput)
                if (!opened) {
                    removeInlineInput(hideKeyboard = true)
                    setInlineNotice("Tap the Mac field again to edit.")
                }
                return
            }
            val lostEdit = inlineEditor.failure == InlineFieldEditor.Failure.TARGET_LOST
            removeInlineInput(hideKeyboard = tap == null)
            if (tap != null) {
                setInlineNotice(null)
            } else if (lostEdit) {
                setInlineNotice("Your last edit may not have reached the Mac. Tap the field again to edit.")
            } else if (wasFocused) {
                setInlineNotice("Tap the Mac field again to edit.")
            } else if (target != null) {
                setInlineNotice(null)
            }
        } else if (inlineEditor.failure == InlineFieldEditor.Failure.UNKNOWN && inlineInput != null) {
            failInline(InlineFieldEditor.Failure.UNKNOWN)
            return
        }
        if (tap != null && target != null) {
            inlineTap = null
            inlineAnchor = InlineAnchor(target, list.launchID, tap.position)
            fieldTapOpenUntil = SystemClock.uptimeMillis() + FIELD_IME_WINDOW_MS
            inlineResume = target to true
            resetKeyboardPan()
            resumeFieldKeyboards()
        }
    }

    private fun openInlineKeyboard(soft: Boolean): Boolean {
        if (viewerMirrorMode || macTerminalPane != null) return false
        if (focusedKeyboard.hint?.state == ScopedFieldFocus.State.SECURE) return false
        val existing = inlineInput
        if (!fieldForeground || !hasWindowFocus() || !inlineEditor.reopen(reusingInput = existing != null)) return false
        dismissScopedKeyboard(hide = !soft)
        dismissComposer()
        setInlineNotice(null)
        val input = existing ?: newInlineInput()
        // Back dismisses the keyboard by clearing focusability. A later tap has to restore it.
        input.isFocusable = true
        input.isFocusableInTouchMode = true
        if (!input.requestFocus() && !soft) return false
        inlineResume = null
        if (soft) requestFieldIme(input)
        return true
    }

    /** Focus can precede attachment to the IME. Stop once the served editor's keyboard is visible. */
    private fun requestFieldIme(input: View) {
        cancelFieldImeRequest()
        val deadline = (SystemClock.uptimeMillis() + FIELD_IME_WINDOW_MS).let { end ->
            if (fieldTapOpenUntil == 0L || scopedInput === input || mirrorInput === input) end else min(end, fieldTapOpenUntil)
        }
        val request = object : Runnable {
            private var tookFocus = input.hasFocus()

            override fun run() {
                if (fieldImeRequest !== this) return
                if ((!fieldForeground || waiting || signInOpen || !hasWindowFocus() || tookFocus && !input.hasFocus() ||
                        (inlineInput !== input && fieldInput !== input && scopedInput !== input && mirrorInput !== input) ||
                        (mirrorInput === input && !canSendMirrorInput())) || SystemClock.uptimeMillis() >= deadline) {
                    cancelFieldImeRequest(input)
                    return
                }
                val manager = context.getSystemService(InputMethodManager::class.java)
                if (imeVisible && manager?.isActive(input) == true) {
                    if (scopedInput !== input && mirrorInput !== input) fieldTapOpenUntil = 0L
                    cancelFieldImeRequest(input)
                    return
                }
                if (input.isAttachedToWindow && input.isLaidOut) {
                    if (!input.hasFocus()) input.requestFocus()
                    if (input.hasFocus()) {
                        tookFocus = true
                        showNativeKeyboard(input)
                    }
                }
                main.postDelayed(this, 100)
            }
        }
        fieldImeTarget = input
        fieldImeRequest = request
        main.post(request)
    }

    private fun cancelFieldImeRequest(input: View? = null) {
        if (input != null && fieldImeTarget !== input) return
        fieldImeRequest?.let(main::removeCallbacks)
        fieldImeTarget = null
        fieldImeRequest = null
    }

    /** The tap that focused the field may already have ended, so ask the window as well as the IME. */
    private fun showNativeKeyboard(input: View) {
        input.windowInsetsController?.show(WindowInsets.Type.ime())
        context.getSystemService(InputMethodManager::class.java)
            ?.showSoftInput(input, InputMethodManager.SHOW_IMPLICIT)
    }

    fun onScopedFieldFocus(hint: ScopedFieldFocus) {
        if (viewerMirrorMode) {
            presentMirrorFieldFocus(hint)
            return
        }
        if (!hint.follows(focusedKeyboard.hint, ScopedFieldFocus.scope(hostList))) return
        focusedKeyboard.observe(hint)
        if (hint.state == ScopedFieldFocus.State.SECURE) clearInlineField()
        dismissScopedKeyboard(hide = hint.state == ScopedFieldFocus.State.NONE)
        resetKeyboardPan()
        syncScopedKeyboard()
        updateAppBar()
        requestLayout()
    }

    private fun presentMirrorFieldFocus(hint: ScopedFieldFocus) {
        val offer = hostList?.viewerModes?.mirror ?: return
        if (offer.controlScope != hint.scope) return
        val controlOn = canSendMirrorInput() && mirrorControls?.controlScope == hint.scope
        val change = mirrorFieldKeyboard.observe(hint, controlOn, mirrorInput != null, tagged = offer.fieldTap)
        if (change.close) dismissMirrorKeyboard() else if (change.open) openMirrorKeyboard(automatic = true)
    }

    /**
     * Local input may be ready again (window focus back, the grant presented, a sheet closed, the view shown): the
     * Mac's current text hint opens the keyboard it could not open, or opens again one that went with input, unless
     * the person dismissed it. Only the hint the session still holds for this control scope counts.
     */
    private fun resumeMirrorKeyboard() {
        if (!viewerMirrorMode) return
        val hint = mirrorFieldKeyboard.hint ?: return
        val ready = canSendMirrorInput() && mirrorControls?.controlScope == hint.scope
        if (mirrorFieldKeyboard.resumes(ready && mirrorFieldFocusCurrent(hint), mirrorInput != null)) {
            openMirrorKeyboard(automatic = true)
        }
    }

    private fun canOpenScopedKeyboard(): Boolean = !viewerMirrorMode && macTerminalPane == null && !waiting && !signInOpen &&
        !viewerModeLandingVisible && hasPicture() &&
        fieldForeground && hasWindowFocus() && isAttachedToWindow && windowVisibility == VISIBLE &&
        pendingScopedSwitch == null && controlsMenu == null && settingsDialog == null &&
        !composerOpen && inlineInput == null && fieldInput == null &&
        inlineTap?.blocksFocusedKeyboard(focusedKeyboard.hint?.state, SystemClock.uptimeMillis()) != true &&
        focusedKeyboard.hint?.let { it.scope == ScopedFieldFocus.scope(hostList) } == true

    private fun syncScopedKeyboard(explicit: Boolean = false) {
        if (!focusedKeyboard.shouldOpen(canOpenScopedKeyboard(), explicit)) {
            dismissScopedKeyboard()
            return
        }
        if (scopedInput != null) return
        val hint = focusedKeyboard.hint ?: return
        val manual = hint.state == ScopedFieldFocus.State.NONE
        val input = TerminalInput(context,
            current = { it === scopedInput && focusedKeyboard.hint == hint && canOpenScopedKeyboard() },
            send = { editor, events -> onScopedFieldInput(fieldStamp, hint, manual, events) { editor.isLive } },
            controlArmed = { false }, takeControl = { false }, controlUsage = { null },
            scopedHint = hint.state,
        )
        scopedInput = input
        addView(input, indexOfChild(touch), LayoutParams(1, 1))
        input.requestFocus()
        requestFieldIme(input)
        updateAppBar()
    }

    fun dismissScopedKeyboard(hide: Boolean = true, manual: Boolean = false): Boolean {
        val input = scopedInput ?: return false
        focusedKeyboard.close(manually = manual)
        val token = input.windowToken
        val ownedFocus = input.hasFocus()
        scopedInput = null
        cancelFieldImeRequest(input)
        input.retire()
        removeView(input)
        if (hide && ownedFocus && token != null) {
            context.getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(token, 0)
        }
        updateAppBar()
        return true
    }

    private fun canOpenTerminalKeyboard() = !viewerMirrorMode && macTerminalPane == null && !waiting && !signInOpen &&
        !viewerModeLandingVisible && hasPicture() && PhoneText.openTerminalComposerOnTap(hostList)

    private fun terminalImeShowing() = imeVisible || imeBottom > systemBottom

    private fun openTerminalKeyboard(soft: Boolean): Boolean {
        if (!fieldForeground || !hasWindowFocus() || !canOpenTerminalKeyboard()) return false
        val input = terminalInput ?: TerminalInput(context,
            current = { it === terminalInput && fieldForeground && canOpenTerminalKeyboard() },
            send = ::sendTerminalInput,
            controlArmed = { terminalControlArmed },
            takeControl = { terminalControlArmed.also { setTerminalControl(false) } },
            controlUsage = { TerminalShortcut.controlUsage(it, hasTerminalKeyExtras()) },
        ).also {
            terminalInput = it
            addView(it, indexOfChild(touch), LayoutParams(1, 1))
        }
        if (!input.requestFocus()) return false
        if (soft) input.post {
            if (input === terminalInput && input.hasFocus() && hasWindowFocus() && fieldForeground && canOpenTerminalKeyboard()) {
                showNativeKeyboard(input)
            }
        }
        return true
    }

    private fun sendTerminalInput(origin: TerminalInput, events: List<Map<String, Any?>>): Boolean {
        val list = hostList ?: return false
        return origin === terminalInput && canOpenTerminalKeyboard() && onTerminalInput(fieldStamp, list, events) {
            origin.isLive
        }
    }

    private fun retireTerminalInput(): TerminalInput? {
        setTerminalControl(false)
        val input = terminalInput ?: return null
        terminalInput = null
        input.retire()
        removeView(input)
        return input
    }

    fun dismissTerminalKeyboard(): Boolean {
        val pending = terminalKeyboardOnFocus != null
        terminalKeyboardOnFocus = null
        val token = terminalInput?.windowToken ?: return retireTerminalInput() != null || pending
        retireTerminalInput()
        context.getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(token, 0)
        return true
    }

    private fun toggleMirrorKeyboard(fromSheet: Boolean = false) {
        if (!canSendMirrorInput() || dismissMirrorKeyboard(byPerson = true)) return
        // A Session controls row dismisses its dialog before the stream regains window focus.
        if (fromSheet && !hasWindowFocus()) mirrorKeyboardOnFocus = true else openMirrorKeyboard()
    }

    /** [automatic]: a Mac text hint opens it, so a later none or secure hint closes it. */
    private fun openMirrorKeyboard(automatic: Boolean = false) {
        if (!canSendMirrorInput() || !hasWindowFocus() || !isAttachedToWindow || windowVisibility != VISIBLE) return
        if (mirrorKeys.childCount == 0) buildMirrorKeys()
        val input = TerminalInput(context,
            current = { it === mirrorInput && canSendMirrorInput() },
            send = ::sendMirrorKeyboardInput,
            controlArmed = { false }, takeControl = { false }, controlUsage = { null },
        )
        mirrorInput = input
        addView(input, indexOfChild(touch), LayoutParams(1, 1))
        if (!input.requestFocus()) {
            dismissMirrorKeyboard(hide = false, deliberate = false)
            return
        }
        if (automatic) mirrorFieldKeyboard.opened()
        updateAppBar()
        // As App Windows asks for its field keyboard: again until the keyboard shows for this input.
        requestFieldIme(input)
    }

    private fun sendMirrorKeyboardInput(origin: TerminalInput, events: List<Map<String, Any?>>): Boolean {
        if (origin !== mirrorInput || !canSendMirrorInput()) return false
        val flags = mirrorModifierFlags
        if (flags == 0L) return onMirrorInput(events)
        val batch = events.flatMap { event ->
            val key = event["key"] as? Map<*, *>
            val usage = (key?.get("hidUsage") as? Number)?.toInt()
            val down = key?.get("down") as? Boolean
            if (usage != null && down != null) return@flatMap listOf(Input.key(usage, down, flags))
            val text = (event["text"] as? Map<*, *>)?.get("_0") as? String
            val letter = text?.singleOrNull()?.lowercaseChar()?.takeIf { it in 'a'..'z' }
            val letterUsage = letter?.let { HidKeys.usage(KeyEvent.KEYCODE_A + (it - 'a')) }
            if (letterUsage == null) listOf(event) else listOf(Input.key(letterUsage, true, flags), Input.key(letterUsage, false, flags))
        }
        val sent = onMirrorInput(batch)
        if (sent) setMirrorModifiers(0)
        return sent
    }

    /**
     * [deliberate]: the person dismissed the keyboard or changed what the Mac shows, so the current text hint no longer
     * opens it; otherwise local input only went away and the hint opens it again when input comes back. [byPerson]:
     * the person put it away (the system's Hide, the keyboard button, Back), so a text hint opens it again only after
     * their next picture tap, even one answering a tap they made before.
     */
    fun dismissMirrorKeyboard(hide: Boolean = true, deliberate: Boolean = true, byPerson: Boolean = false): Boolean {
        val pending = mirrorKeyboardOnFocus
        if (byPerson && mirrorInput == null && !pending) return false
        if (byPerson) mirrorFieldKeyboard.putAway() else mirrorFieldKeyboard.closed(deliberate)
        mirrorKeyboardOnFocus = false
        val input = mirrorInput ?: return pending
        mirrorInput = null
        cancelFieldImeRequest(input)
        val token = input.windowToken
        input.retire()
        removeView(input)
        setMirrorModifiers(0)
        if (hide && token != null) {
            context.getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(token, 0)
        }
        updateAppBar()
        requestLayout()
        return true
    }

    /** [deliberate] as for [dismissMirrorKeyboard]. */
    private fun cancelMirrorInput(notify: Boolean, deliberate: Boolean = true) {
        val release = notify && canSendMirrorInput()
        touch.cancelGesture(notify = release)
        if (release) heldMirrorKeys.values.forEach { send(Input.key(it, down = false, modifiers = 0L)) }
        heldMirrorKeys.clear()
        if (deliberate) mirrorFieldKeyboard.forgetTap()
        dismissMirrorKeyboard(deliberate = deliberate)
    }

    private fun newInlineInput(): InlineInput {
        val grant = HostScope.inlineGrant(hostList)
        val input = InlineInput(
            context,
            grant?.multiline ?: true,
            inlineEditor.segment,
            backspaceAllowed = { origin -> inlineInput === origin && inlineEditor.canBackspace },
            literalInput = grant?.literalInput == InlineField.LITERAL_INPUT_GENERATION,
            submitAllowed = { origin -> inlineInput === origin && inlineEditor.canSubmit },
        ) { origin, value, backspaces, submit ->
            if (inlineInput === origin && origin.hasWindowFocus()) {
                val edit = inlineEditor.change(value, backspaces, submit)
                setInlineNotice(if (inlineEditor.failure == InlineFieldEditor.Failure.INVALID_TEXT) {
                    "Use printable text up to 8 KB to continue editing the Mac field."
                } else null)
                sendInline(edit)
            }
        }
        inlineInput = input
        // Pointer hit testing stays on TouchLayer. Only the native input connection uses this view.
        addView(input, indexOfChild(touch), LayoutParams(1, 1))
        return input
    }

    fun onInlineFieldAck(session: Long, ack: InlineField.Ack) {
        if (session != fieldStamp) return
        val waiting = inlineEditor.pending ?: return
        val next = inlineEditor.acknowledge(session, ack)
        if (inlineEditor.pending === waiting) return
        cancelInlineTimeout()
        when (inlineEditor.failure) {
            InlineFieldEditor.Failure.REFUSED -> failInline(InlineFieldEditor.Failure.REFUSED)
            InlineFieldEditor.Failure.UNKNOWN -> failInline(InlineFieldEditor.Failure.UNKNOWN)
            else -> {
                sendInline(next)
                resumeFieldKeyboards()
            }
        }
    }

    private fun sendInline(edit: InlineField.Edit?) {
        if (edit == null) return
        val input = inlineInput
        if (input == null || !hasWindowFocus()) {
            inlineEditor.discardUnsent(edit)
            return
        }
        if (!onInlineEdit(fieldStamp, edit, input::permitsQueuedWrite) {
                main.post {
                    if (inlineEditor.discardUnsent(edit)) {
                        cancelInlineTimeout()
                        resumeFieldKeyboards()
                    }
                }
            }) {
            failInline(InlineFieldEditor.Failure.UNAVAILABLE)
            return
        }
        val timeout = Runnable {
            if (inlineEditor.pending === edit) failInline(InlineFieldEditor.Failure.UNKNOWN)
        }
        inlineTimeout = timeout
        main.postDelayed(timeout, 6_000)
    }

    private fun failInline(failure: InlineFieldEditor.Failure) {
        inlineEditor.stop(failure)
        inlineResume = null
        inlineTap = null
        cancelInlineTimeout()
        removeInlineInput(hideKeyboard = true)
        setInlineNotice(when (failure) {
            InlineFieldEditor.Failure.UNAVAILABLE -> "The edit could not be sent. Tap the Mac field again to continue."
            InlineFieldEditor.Failure.REFUSED -> "The Mac refused the last edit. Tap the field again to continue."
            else -> "Check the Mac field before editing again. The last edit was not confirmed."
        })
        updateAppBar()
    }

    private fun setInlineNotice(message: String?) {
        inlineNoticeMessage = message
        updateInputNotice()
    }

    fun showSessionInputNotice(message: String) {
        sessionInputNotice = message
        val revision = ++inputNoticeRevision
        updateInputNotice()
        main.postDelayed({
            if (inputNoticeRevision == revision) {
                sessionInputNotice = null
                updateInputNotice()
            }
        }, 4_000)
    }

    private fun updateInputNotice() {
        val message = if (PhoneText.terminalInputUnavailable(hostList)) {
            "iTerm2 keyboard unavailable. Reopen the share. On the Mac, check iTerm2’s Python API and AppShare’s Automation permission."
        } else inlineNoticeMessage ?: sessionInputNotice
        if (inlineNotice.text.toString() == message.orEmpty()) return
        inlineNotice.text = message.orEmpty()
        inlineNotice.visibility = if (message == null) GONE else VISIBLE
        requestLayout()
    }

    private fun cancelInlineTimeout() {
        inlineTimeout?.let(main::removeCallbacks)
        inlineTimeout = null
    }

    fun dismissInlineKeyboard(): Boolean {
        cancelFieldOpening()
        if (fieldInput?.hasFocus() == true) {
            removeFieldInput(hideKeyboard = true)
            return true
        }
        val input = inlineInput?.takeIf { it.hasFocus() } ?: return false
        cancelFieldImeRequest(input)
        input.flushChanges()
        if (inlineInput !== input) return true
        input.windowToken?.let { context.getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(it, 0) }
        input.isFocusable = false
        input.clearFocus()
        return true
    }

    private fun removeInlineInput(hideKeyboard: Boolean) {
        val input = inlineInput ?: return
        inlineInput = null
        cancelFieldImeRequest(input)
        input.retire()
        if (hideKeyboard) {
            input.windowToken?.let { context.getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(it, 0) }
        }
        removeView(input)
    }

    private fun clearInlineField() {
        inlineEditor.observe(fieldStamp, null)
        cancelFieldOpening()
        inlineAnchor = null
        inlineResume = null
        fieldResume = null
        cancelInlineTimeout()
        cancelFieldTimeout()
        field.discardOutstanding()
        removeFieldInput(hideKeyboard = true)
        removeInlineInput(hideKeyboard = true)
        setInlineNotice(null)
    }

    /** The session object changed or ended. The draft is not carried onto the next one. */
    fun onFieldSession(sessionStamp: Long) {
        if (sessionStamp == fieldStamp) return
        dropScopedSlider()
        setViewerMirror(null, gallery = false)
        setMirrorControls(null, pending = false, inputEnabled = false)
        dismissTerminalKeyboard()
        focusedKeyboard.observe(null)
        dismissScopedKeyboard()
        touch.cancelGesture(notify = false)
        clearInlineField()
        field.disconnect()
        hostList = null
        hostPointerTilt = null
        stylusPenFields = null
        sessionInputNotice = null
        rememberedWindow = null
        tileJpegs = emptyMap()
        releaseTileBitmaps()
        clearPendingScopedSwitch()
        updateInputNotice()
        menuReady = false
        setViewerModePresentation(ViewerModeChoices(null, emptySet()), landing = false)
        controlsMenu?.dismiss()
        settingsDialog?.dismiss()
        dismissComposer()
        updateAppBar()
        fieldStamp = sessionStamp
        draft.text = ""
        draft.rejection = null
        setComposerText("")
        showRejection(null)
        syncFieldChrome()
    }

    /**
     * [scoped] hides Desktop, window, and app commands. [activeNone] covers the picture until the
     * Mac shares a window. [textOk] is whether Send may type.
     */
    fun setScope(scoped: Boolean, activeNone: Boolean, textOk: Boolean) {
        val lostTerminal = allowsText && !textOk && field.pin == null
        wholeHost = !scoped
        allowsText = textOk
        val covered = switching || opening || (scoped && (activeNone || hostList?.locked == true))
        if (covered && !waiting) stopGestures()
        waiting = covered
        if (covered || !scoped || !textOk) dismissTerminalKeyboard()
        if (covered || !scoped) dismissScopedKeyboard()
        surface.visibility = if (scoped && hostList?.locked == true) INVISIBLE else VISIBLE
        waitBox.visibility = if (waiting) VISIBLE else GONE
        applyInlineFrame()
        refreshWaitCopy()
        refreshChooseWindow()
        refreshUnlock()
        val pointer = scoped && !viewerMirrorMode && !waiting && hasPicture()
        touch.contentDescription = when {
            viewerMirrorMode && hasMirrorPicture() -> context.getString(R.string.viewer_mirror_picture)
            pointer -> "Pointer for this window"
            else -> null
        }
        touch.updatePanActions()
        padHint.contentDescription = if (scoped) "Pointer for this window" else null
        if (lostTerminal) {
            draft.text = ""
            draft.rejection = null
            setComposerText("")
            showRejection(null)
            dismissComposer()
        }
    }

    /** Covers the picture until the new scoped stream is confirmed. Does not drop [windowPickerOffered]. */
    fun showSwitching(on: Boolean) {
        switching = on
        updateWindowTabs()
        val list = hostList
        setScope(list?.scopedWindow == true, list?.active == Source.None, HostScope.allowsText(list))
    }

    /** Covers the waiting picture while a queued choose has not been admitted. */
    fun showOpening(on: Boolean) {
        if (opening == on) {
            refreshWaitCopy()
            return
        }
        opening = on
        val list = hostList
        setScope(list?.scopedWindow == true, list?.active == Source.None, HostScope.allowsText(list))
    }

    private fun refreshWaitCopy() {
        if (!waiting) return
        val text = when {
            hostList?.locked == true && hostList?.offConsole == true -> "Connected. Sign in to your account on the Mac to choose an app."
            hostList?.locked == true -> "Connected. Your Mac is locked."
            switching -> WindowPicker.SWITCHING
            opening -> WindowPicker.OPENING
            !pickerNotice.isNullOrBlank() -> pickerNotice
            viewerMirrorMode -> context.getString(R.string.viewer_mirror_waiting)
            else -> HostScope.WAITING
        }
        val hideForList = inlineListShowing() && pickerNotice.isNullOrBlank()
        waitLabel.visibility = if (hideForList) GONE else VISIBLE
        waitLabel.text = text
        waitLabel.contentDescription = text
    }

    private fun chooseWindowSlot(): Surfaces.Slot? {
        if (viewerMirrorMode || !windowPickerOffered || switching || opening || hostList?.locked == true) return null
        return Surfaces.visible(Surfaces.SESSION_MORE, setOf("windowPicker")).firstOrNull { it.id == "chooseWindow" }
    }

    private fun refreshChooseWindow() {
        val slot = chooseWindowSlot()
        val show = waiting && !switching && !opening && slot != null && !inlineChooser
        chooseWindowButton.visibility = if (show) VISIBLE else GONE
        if (slot != null) {
            chooseWindowButton.text = slot.label
            chooseWindowButton.contentDescription = slot.label
        }
        if (show && pickerNotice.isNullOrBlank()) {
            waitLabel.text = "Choose an app here or share a window from the Mac."
            waitLabel.contentDescription = waitLabel.text
        }
    }

    /** Unlock stays on the locked on-console wait, and only while this session still offers it. */
    fun setUnlockOffer(on: Boolean, interactive: Boolean = false, handoff: Boolean = false) {
        if (unlockOffered == on && interactiveSignInOffered == interactive && signInHandoffOffered == handoff) {
            refreshUnlock()
            return
        }
        unlockOffered = on
        interactiveSignInOffered = interactive
        signInHandoffOffered = handoff
        unlockButton.text = if (interactive) "Open Mac Lock Screen…" else ScreenSignIn.UNLOCK
        val disclosure = "Temporarily shows and controls your Mac screen. Your desktop may briefly appear."
        unlockDisclosure.text = if (handoff) {
            "$disclosure The Lock Screen view closes at unlock. Apple Screen Sharing stays connected while you choose or use an app."
        } else disclosure
        unlockButton.contentDescription = if (interactive) "${unlockButton.text} ${unlockDisclosure.text}" else null
        refreshUnlock()
    }

    /** A fixed sign-in sentence. Null clears it. This does not replace the lock line. */
    fun setSignInNotice(text: String?) {
        val shown = text?.takeIf { it.isNotBlank() }.orEmpty()
        if (signInNotice.text.toString() != shown) {
            signInNotice.text = shown
            signInNotice.contentDescription = shown.ifBlank { null }
        }
        refreshUnlock()
    }

    fun showSignIn(view: View) {
        if (viewerMirrorMode) cancelMirrorInput(notify = true)
        signInOpen = true
        if (viewerMirrorMode) refreshMirrorToolbar()
        viewerModeSheet?.dialog?.dismiss()
        viewerModeFade?.cancel()
        stopGestures()
        dismissTerminalKeyboard()
        dismissScopedKeyboard()
        (view.parent as? ViewGroup)?.removeView(view)
        signInSlot.removeAllViews()
        signInSlot.addView(view, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        signInSlot.visibility = VISIBLE
        signInSlot.bringToFront()
        touch.updatePanActions()
        refreshUnlock()
        refreshClipboardChip()
    }

    fun clearSignIn() {
        signInOpen = false
        if (viewerMirrorMode) refreshMirrorToolbar()
        signInSlot.removeAllViews()
        signInSlot.visibility = GONE
        if (viewerModeLandingVisible) viewerModeLanding.requestFocus()
        touch.updatePanActions()
        refreshUnlock()
        refreshClipboardChip()
    }

    internal fun setViewerModePresentation(choices: ViewerModeChoices, landing: Boolean) {
        val previous = viewerModeChoices
        val wasLanding = viewerModeLandingVisible
        val next = choices.takeIf { landing || it.active != null || it.offered.isNotEmpty() }
        if (previous == next && wasLanding == landing) return
        if (next?.active != ViewerMode.MIRROR || landing) recallMirrorViewer()
        if (viewerMirrorMode && (next?.active != ViewerMode.MIRROR || landing || next.pending != null)) {
            cancelMirrorInput(notify = true)
            mirrorDisplayPicker?.dismiss()
            controlsMenu?.dismiss()
        } else if (next?.active == ViewerMode.MIRROR && !viewerMirrorMode) {
            touch.cancelGesture(notify = false)
            clearLatches()
            dismissComposer()
            dismissTerminalKeyboard()
            dismissScopedKeyboard()
            clearInlineField()
            removeFieldInput(hideKeyboard = true)
            controlsMenu?.dismiss()
            settingsDialog?.dismiss()
        }
        viewerModeChoices = next
        if (next != null && previous == null) {
            val changeView = context.getString(R.string.viewer_change_view)
            viewerModeButton.contentDescription = changeView
            viewerModeButton.tooltipText = changeView
        }
        viewerModeLanding.visibility = if (landing) VISIBLE else GONE
        refreshClipboardChip()
        if (next == null || landing && !wasLanding) viewerModeFade?.cancel()

        val activeChanged = previous?.active != choices.active
        if (!canChangeViewerMode || activeChanged) viewerModeSheet?.dialog?.dismiss()
        else viewerModeSheet?.let { renderViewerModeSheet(it, choices) }

        if (landing) {
            renderViewerModeLanding(choices)
            if (!wasLanding) {
                controlsMenu?.dismiss()
                settingsDialog?.dismiss()
                stopGestures()
                cancelFieldOpening()
                dismissInlineKeyboard()
                dismissTerminalKeyboard()
                dismissScopedKeyboard(manual = true)
                dismissComposer()
                positionTransferBanner()
                viewerModeLanding.bringToFront()
                if (signInOpen) signInSlot.bringToFront() else viewerModeLanding.requestFocus()
                touch.updatePanActions()
            }
        } else if (wasLanding) {
            viewerModeLanding.removeAllViews()
            if (!signInOpen) macTerminalPane?.let { pane ->
                pane.requestFocus()
                pane.sendAccessibilityEvent(AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED)
            }
        }
        updateAppBar()
        if (previous != null && choices.active != null && (activeChanged || wasLanding != landing)) fadeViewerMode()
        requestLayout()
    }

    private fun renderViewerModeLanding(choices: ViewerModeChoices) {
        val host = SafeText.label(hostList?.macName.orEmpty()).takeIf { it.isNotBlank() }
        val picker = viewerModePicker(context, choices, landing = true, host = host, onDisconnect = onDisconnect) { mode ->
            if (viewerModeLandingVisible && !signInOpen && viewerModeChoices == choices) onChooseViewerMode(mode)
        }
        replaceViewerModePicker(viewerModeLanding, picker)
    }

    internal fun showViewerModeOptions() {
        val choices = viewerModeChoices ?: return
        if (!canChangeViewerMode || !isAttachedToWindow || viewerModeSheet?.dialog?.isShowing == true) return
        controlsMenu?.dismiss()
        val content = FrameLayout(context)
        val dialog = AlertDialog.Builder(context).setView(content).create()
        val sheet = ViewerModeSheet(dialog, content)
        viewerModeSheet = sheet
        renderViewerModeSheet(sheet, choices)
        dialog.setOnDismissListener { if (viewerModeSheet === sheet) viewerModeSheet = null }
        GalaxyChrome.show(
            dialog, sheet = true, anchor = this, workspace = ::sessionSheetWorkspace,
            palette = context.viewerPalette(),
        )
    }

    private fun renderViewerModeSheet(sheet: ViewerModeSheet, choices: ViewerModeChoices) {
        val picker = viewerModePicker(context, choices, landing = false) { mode ->
            if (viewerModeSheet === sheet && sheet.dialog.isShowing && viewerModeChoices == choices) {
                if (mode == choices.active) sheet.dialog.dismiss() else onChooseViewerMode(mode)
            }
        }
        replaceViewerModePicker(sheet.content, picker)
    }

    private fun replaceViewerModePicker(parent: FrameLayout, picker: ScrollView) {
        val scrollY = parent.getChildAt(0)?.scrollY ?: 0
        parent.removeAllViews()
        parent.addView(picker, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT, Gravity.TOP or Gravity.CENTER_HORIZONTAL))
        if (scrollY != 0) picker.doOnLayout { picker.scrollTo(0, scrollY) }
    }

    private fun fadeViewerMode() {
        viewerModeFade?.cancel()
        if (signInOpen || !isAttachedToWindow || !ValueAnimator.areAnimatorsEnabled()) return
        val veil = ColorDrawable(DesignTokens.Neutral.CANVAS)
        foreground = veil
        viewerModeFade = ValueAnimator.ofInt(255, 0).apply {
            duration = 160L
            addUpdateListener { veil.alpha = it.animatedValue as Int }
            addListener(object : AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: Animator) {
                    foreground = null
                    viewerModeFade = null
                }
            })
        }.also { it.start() }
    }

    private fun refreshUnlock() {
        val onLock = waiting && hostList?.locked == true && hostList?.offConsole != true && !signInOpen
        unlockButton.visibility = if (onLock && unlockOffered) VISIBLE else GONE
        unlockDisclosure.visibility = if (onLock && unlockOffered && interactiveSignInOffered) VISIBLE else GONE
        signInNotice.visibility = if (onLock && signInNotice.text.isNotBlank()) VISIBLE else GONE
        refreshWaitChrome()
    }

    /** Centered lock and wait card. The inline app list keeps the full pane instead. */
    private fun refreshWaitChrome() {
        val list = inlineListShowing()
        val onLock = waiting && hostList?.locked == true && hostList?.offConsole != true && !signInOpen
        lockMark.visibility = if (onLock && !list) VISIBLE else GONE
        // C17 locked shade: bg.scrim behind the card. The picture under it is already hidden on lock.
        waitBox.setBackgroundColor(if (onLock && !list) DesignTokens.Bg.SCRIM else DesignTokens.Bg.CANVAS)
        val inset = if (list) 0 else dp(DesignTokens.Layout.GUTTER_DP)
        waitCard.setPadding(inset, inset, inset, inset)
        waitCard.background = if (!list && waiting) GalaxyChrome.surface(context, outlined = true) else null
    }

    fun setRemoteMenusAvailable(available: Boolean) {
        if (menuReady == available) return
        menuReady = available
        updateAppBar()
    }

    internal fun setAppAudio(state: VoiceUi) {
        if (appAudio == state) return
        appAudio = state
        refreshOverflowRows?.invoke()
        settingsDialog?.dismiss()
    }

    private fun activeWindow() = hostList?.takeUnless { it.locked == true }?.let { list ->
        val window = list.active as? Source.Window ?: return@let null
        list.windows.singleOrNull { it.id == window.id }
    }

    private val viewerMirrorMode: Boolean get() = viewerModeChoices?.active == ViewerMode.MIRROR

    private fun hasMirrorPicture(): Boolean {
        val list = hostList ?: return false
        return viewerMirrorMode && viewerMirrorPictureScope != null &&
            list.viewerModes?.mirrorPictureScope == viewerMirrorPictureScope &&
            list.scopedWindow == true && list.active == Source.Desktop && list.locked != true && list.offConsole != true
    }

    internal fun setViewerMirror(pictureScope: String?, gallery: Boolean, presented: Boolean = false) {
        val scopeChanged = viewerMirrorPictureScope != pictureScope
        if (!scopeChanged && mirrorGalleryAvailable == gallery && mirrorPicturePresented == presented) return
        if (scopeChanged) setMirrorControls(null, pending = false, inputEnabled = false)
        viewerMirrorPictureScope = pictureScope
        mirrorGalleryAvailable = gallery
        mirrorPicturePresented = presented
        refreshDock()
        requestLayout()
        if (gallery) {
            val label = context.getString(R.string.viewer_window_gallery)
            mirrorGalleryButton.contentDescription = label
            mirrorGalleryButton.tooltipText = label
        }
        updateAppBar()
    }

    internal fun setMirrorControls(
        mirror: ViewerModes.Mirror?, pending: Boolean, inputEnabled: Boolean,
        hostControlActive: Boolean = mirror?.controlScope != null, spacePending: Boolean = false,
        overviewCloseAvailable: Boolean = false,
    ) {
        val previous = mirrorControls
        if (previous == mirror && mirrorPending == pending && mirrorInputEnabled == inputEnabled &&
            mirrorHostControlActive == hostControlActive && mirrorSpacePending == spacePending &&
            mirrorOverviewCloseAvailable == overviewCloseAvailable &&
            (pending || !mirrorChanging())) {
            resumeMirrorKeyboard()
            return
        }
        val displayChanged = previous?.display != mirror?.display
        if (displayChanged || previous?.controlScope != mirror?.controlScope ||
            mirrorInputEnabled != inputEnabled || mirrorPending != pending || previous?.canControl != mirror?.canControl) {
            // The writer may already have moved to another grant. Never close an old stroke on it. The hint opens
            // the keyboard again only for its own control scope, once input is back.
            cancelMirrorInput(notify = false, deliberate = false)
        }
        // Another display, grant or picture: no answer to a release made before it opens the keyboard.
        if (displayChanged || previous?.controlScope != mirror?.controlScope) mirrorFieldKeyboard.forgetTap()
        if (displayChanged || previous?.displays != mirror?.displays || pending) mirrorDisplayPicker?.dismiss()
        if (previous?.spaces != mirror?.spaces || pending || spacePending || !inputEnabled) mirrorSpacePicker?.dismiss()
        mirrorControls = mirror
        mirrorPending = pending
        mirrorInputEnabled = inputEnabled
        mirrorHostControlActive = hostControlActive
        mirrorSpacePending = spacePending
        mirrorOverviewCloseAvailable = overviewCloseAvailable
        if (!pending) {
            mirrorRequestedDisplay = null
            mirrorRequestedControl = null
        }
        if (displayChanged) {
            cursorModel.reset()
            resetZoom()
        }
        refreshDock()
        if (viewerMirrorMode) refreshFold()
        updateAppBar()
        touch.updatePanActions()
        resumeMirrorKeyboard()
    }

    private fun mirrorActionsAvailable() = hasMirrorPicture() && !waiting && !signInOpen &&
        !mirrorViewerInputSuspended && !viewerModeLandingVisible && viewerModeChoices?.pending == null && macTerminalPane == null

    private fun hideMirrorViewer() {
        if (!mirrorActionsAvailable()) return
        cancelMirrorInput(notify = true)
        setDockPresence(dockPresence.tappedOutside(dockClock()))
        val request = Any()
        pendingMirrorHide = request
        afterMirrorInputWrites {
            if (pendingMirrorHide === request) {
                pendingMirrorHide = null
                if (mirrorActionsAvailable()) {
                    // The cover takes input at once and fades in over motion.slow (instant at a zero animator scale).
                    hiddenMirrorCover.animate().cancel()
                    hiddenMirrorCover.alpha = 0f
                    hiddenMirrorCover.visibility = VISIBLE
                    hiddenMirrorCover.bringToFront()
                    hiddenMirrorCover.animate().alpha(1f).setDuration(DesignTokens.Motion.SLOW_MS).withEndAction(null)
                    hiddenMirrorShow.requestFocus()
                    hiddenMirrorCover.sendAccessibilityEvent(AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED)
                }
            }
        }
    }

    /** [fade] is the person's Show: the cover fades out over motion.slow. Every other recall is instant. */
    internal fun recallMirrorViewer(fade: Boolean = false) {
        pendingMirrorHide = null
        hiddenMirrorCover.animate().cancel()
        if (!fade || hiddenMirrorCover.visibility != VISIBLE) {
            hiddenMirrorCover.alpha = 1f
            hiddenMirrorCover.visibility = GONE
            return
        }
        hiddenMirrorCover.animate().alpha(0f).setDuration(DesignTokens.Motion.SLOW_MS).withEndAction {
            hiddenMirrorCover.visibility = GONE
            hiddenMirrorCover.alpha = 1f
        }
    }

    private fun mirrorChanging() = mirrorPending || mirrorRequestedDisplay != null || mirrorRequestedControl != null

    // The Dock (MirrorDock.kt, DockBar.kt). It floats over the bottom of the picture pane, so a folded screen keeps it
    // on the picture's page, and it reserves no room: the picture keeps its size and place under it.

    private fun dockClock() = SystemClock.uptimeMillis()

    private fun talkBackOn() =
        (context.getSystemService(Context.ACCESSIBILITY_SERVICE) as? AccessibilityManager)?.isTouchExplorationEnabled == true

    /**
     * Full Screen Mirror's Dock follows the admitted picture, not its control metadata: an older Mac's view-only
     * Mirror offer has none, and its Dock still carries the toolbar's actions. Its tiles, the keyboard and every
     * remote action keep following the control grants ([DockModel.mirror], [canSendMirrorInput], [pickDock]).
     */
    /** App Windows keeps the glass dock. Full Screen Mirror (full-screen and full-window here) does not. */
    private fun glassDockRenders() = GlassDock.renders(
        fullScreenMirror = viewerMirrorMode,
        appWindow = !viewerMirrorMode && hostList?.scopedWindow == true)

    private fun dockEligible() = glassDockRenders() && fieldForeground && !signInOpen && !viewerModeLandingVisible &&
        macTerminalPane == null && !waiting && hostList?.locked != true && hostList?.scopedWindow == true

    /**
     * The tiles for what is shown now; none while the picture is not there to switch. With a Mac that serves its
     * Dock: the Mac's apps first (then, in windows mode, the picker), and the displays and desktops or the shared
     * app's windows on the second page. With an older Mac: Full Screen Mirror's displays and desktops, or windows
     * mode's shared app windows, then the picker.
     */
    private fun refreshDock() {
        val list = hostList
        val eligible = dockEligible()
        val windows = !viewerMirrorMode
        val navigation = when {
            !eligible -> DockItems.NONE
            !windows -> DockModel.mirror(mirrorControls,
                canPickDisplay = mirrorActionsAvailable() && !mirrorChanging(), canSwitchDesktop = canSendMirrorInput())
            else -> DockModel.windows(list,
                canSwitch = list?.scopedWindowSwitch != null && !switching && pendingScopedSwitch == null,
                canPick = chooseWindowSlot() != null && !inlineChooser)
        }
        val served = eligible && MacDock.advertised(list)
        val items = if (!eligible) DockItems.NONE else DockModel.page(
            apps = DockModel.apps(macDockCatalog, enabled = macDockAppsEnabled()), navigation = navigation,
            picker = if (windows) DockModel.otherApps(canPick = chooseWindowSlot() != null && !inlineChooser) else null,
            served = served, secondary = dockPresence.secondary, windows = windows)
        // With the Mac's apps on the first page, Display or Windows turns to the second page, and Apps back.
        val page = if (served && DockModel.hasSecondPage(navigation, windows)) listOf(pageShortcut(windows)) else emptyList()
        // Full Screen Mirror's toolbar actions follow the tiles, so one display with no Spaces still has a Dock.
        val shortcuts = page + if (!windows && eligible) dockShortcuts() else emptyList()
        val offered = items.offered(shortcuts)
        // The handle shows for a few seconds when the Dock comes, so it can be found, then fades.
        if (!dockOffered && offered) dockPresence = dockPresence.touchedScreen(dockClock())
        dockOffered = offered
        if (!offered) dockPresence = dockPresence.emptied(dockClock())
        dockBar.show(items, shortcuts, macDockCatalog?.note?.takeIf { served && !dockPresence.secondary })
        applyDock()
    }

    /** Whether a Dock app can open now: Full Screen Mirror's live control grant, or no other window choice under way. */
    private fun macDockAppsEnabled() = if (viewerMirrorMode) canSendMirrorInput() else
        !switching && pendingScopedSwitch == null && !waiting && viewerModeChoices?.pending == null

    private fun pageShortcut(windows: Boolean): DockShortcut {
        val second = dockPresence.secondary
        return when {
            second -> DockShortcut("page", ViewerGlyph.VIEWS, "Apps", "Show the Mac’s Dock apps", on = true)
            windows -> DockShortcut("page", ViewerGlyph.WINDOW, "Windows", "Show this app’s windows")
            else -> DockShortcut("page", ViewerGlyph.MIRROR, "Display", "Show desktops and displays")
        }
    }

    /**
     * The Mac's Dock for this session (kind 218), or none. A new catalog redraws the apps in place; its icons come
     * decoded, cached by MainActivity for this Mac and session.
     */
    fun setMacDock(catalog: MacDock.Catalog?, icons: Map<String, Bitmap>) {
        if (catalog == macDockCatalog && icons == macDockIcons) return
        val iconsChanged = icons != macDockIcons
        macDockCatalog = catalog
        macDockIcons = icons
        refreshDock()
        if (iconsChanged) dockBar.refreshIcons()
    }

    /** Fill or Fit, the keyboard and the Mirror controls: the header's actions, reachable from the Dock too. */
    private fun dockShortcuts(): List<DockShortcut> {
        val fill = mirrorScale == PictureScale.FILL
        val keyboard = mirrorInput != null
        return listOfNotNull(
            DockShortcut("scale", if (fill) ViewerGlyph.FIT else ViewerGlyph.FILL, mirrorScaleLabel(),
                context.getString(if (fill) R.string.viewer_mirror_scale_to_fit else R.string.viewer_mirror_scale_to_fill),
                enabled = hasMirrorPicture() && !waiting),
            // View only hides the keyboard shortcut rather than drawing it disabled (S10).
            DockShortcut("keyboard", ViewerGlyph.KEYBOARD, context.getString(R.string.viewer_toolbar_keyboard),
                context.getString(if (keyboard) R.string.viewer_mirror_hide_keyboard else R.string.viewer_mirror_show_keyboard),
                on = keyboard, enabled = true).takeIf { canSendMirrorInput() },
            DockShortcut("settings", ViewerGlyph.SETTINGS, context.getString(R.string.viewer_toolbar_settings),
                context.getString(R.string.viewer_toolbar_settings)),
        )
    }

    private fun setDockPresence(next: DockPresence) {
        if (next == dockPresence) return
        val previous = dockPresence
        dockPresence = next
        if (previous.secondary != next.secondary) refreshDock() else applyDock()
        // Each opening asks the Mac for its Dock as it is now.
        if (!previous.shown && next.shown && MacDock.advertised(hostList)) onMacDockRequest()
    }

    private fun applyDock() {
        val now = dockClock()
        val bar = dockPresence.shown && dockOffered
        if ((dockBar.visibility == VISIBLE) != bar) dockBar.visibility = if (bar) VISIBLE else GONE
        val grip = dockOffered && dockPresence.handleVisible(now, talkBackOn())
        when {
            !dockOffered -> {
                dockGrip.animate().cancel()
                dockGrip.visibility = GONE
            }
            grip -> if (dockGrip.visibility != VISIBLE || dockGrip.alpha < 1f) {
                if (dockGrip.visibility != VISIBLE) {
                    dockGrip.alpha = 0f
                    dockGrip.visibility = VISIBLE
                }
                dockGrip.animate().alpha(1f).setDuration(200L).withEndAction(null)
            }
            dockGrip.visibility == VISIBLE -> dockGrip.animate().alpha(0f).setDuration(250L).withEndAction {
                // A faded handle takes no touch: the picture under it is the Mac's.
                if (!dockPresence.handleVisible(dockClock(), talkBackOn())) dockGrip.visibility = INVISIBLE
            }
            dockGrip.visibility == GONE -> dockGrip.visibility = INVISIBLE
        }
        if (viewerMirrorMode) {
            // Full Screen Mirror's desktop control opens and closes the Dock.
            val label = context.getString(if (dockPresence.shown) R.string.viewer_dock_hide else R.string.viewer_dock_show)
            mirrorDisplayButton.contentDescription = label
            mirrorDisplayButton.tooltipText = label
        }
        removeCallbacks(dockTick)
        dockPresence.nextChange(now)?.let { postDelayed(dockTick, (it - now).coerceAtLeast(16L)) }
    }

    private fun toggleDock() {
        if (!dockOffered) return
        setDockPresence(dockPresence.toggled(dockClock()))
    }

    /** A display tile does what the display picker does; a desktop tile what the desktop rail did. */
    private fun pickDock(tile: DockTile) {
        when (val action = tile.action) {
            is DockAction.Display -> {
                val mirror = mirrorControls ?: return
                if (!mirrorActionsAvailable() || mirrorChanging() || action.id == mirror.display ||
                    mirror.displays.none { it.id == action.id }) return
                setDockPresence(dockPresence.picked(dockClock()))
                cancelMirrorInput(notify = true)
                mirrorRequestedDisplay = action.id
                onMirrorDisplay(action.id)
                if (!mirrorPending) mirrorRequestedDisplay = null
                updateAppBar()
            }
            is DockAction.Desktop -> {
                val mirror = mirrorControls ?: return
                if (!canSendMirrorInput() || action.display != mirror.display) return
                val workspaces = mirror.workspaces
                val group = workspaces?.displays?.firstOrNull { it.display == mirror.display }
                val spaces = mirror.spaces
                when {
                    workspaces != null && group != null -> {
                        if (action.space !in group.ids || action.space == group.current) return
                        setDockPresence(dockPresence.picked(dockClock()))
                        onMirrorWorkspace(workspaces, action.display, action.space)
                    }
                    spaces != null -> {
                        if (action.space !in spaces.ids || action.space == spaces.current) return
                        setDockPresence(dockPresence.picked(dockClock()))
                        onMirrorSpace(spaces, action.space)
                    }
                }
            }
            is DockAction.Window -> {
                val list = hostList ?: return
                if (switching || pendingScopedSwitch != null || list.active == Source.Window(action.id) ||
                    list.windows.none { it.id == action.id }) return
                setDockPresence(dockPresence.picked(dockClock()))
                requestScopedSwitch(list, action.id)
            }
            DockAction.OtherApps -> {
                if (chooseWindowSlot() == null || waiting || inlineChooser) return
                setDockPresence(dockPresence.picked(dockClock()))
                onChooseWindow()
            }
            // Full Screen Mirror: the Mac opens or brings up the app in the live picture, under the control grant.
            // Windows mode: the Mac shares that app's window, as a window choice.
            is DockAction.App -> {
                val catalog = macDockCatalog ?: return
                if (!MacDock.advertised(hostList) || catalog.apps.none { it.id == action.id } || !macDockAppsEnabled()) return
                setDockPresence(dockPresence.picked(dockClock()))
                onMacDockOpen(catalog.offer, action.id, !viewerMirrorMode)
            }
        }
    }

    private fun dockShortcut(key: String) {
        when (key) {
            "page" -> setDockPresence(dockPresence.flipPage(dockClock()))
            "scale" -> {
                setDockPresence(dockPresence.touchedDock(dockClock()))
                if (hasMirrorPicture() && !waiting) toggleMirrorScale()
            }
            "keyboard" -> if (canSendMirrorInput()) {
                setDockPresence(dockPresence.picked(dockClock()))
                toggleMirrorKeyboard()
            }
            "settings" -> {
                setDockPresence(dockPresence.picked(dockClock()))
                showAppControls()
            }
        }
    }

    /** At the bottom of the picture pane, centred; the handle above the screen's edge. */
    private fun positionDock(slot: PixelRect) {
        val gutter = dp(DesignTokens.Space.SM_DP) + dp(4)
        if (dockBar.visibility != GONE) {
            dockBar.measure(MeasureSpec.makeMeasureSpec((slot.width - 2 * gutter).coerceAtLeast(0), MeasureSpec.AT_MOST),
                MeasureSpec.makeMeasureSpec(slot.height.coerceAtLeast(0), MeasureSpec.AT_MOST))
            val left = slot.left + (slot.width - dockBar.measuredWidth) / 2
            val bottom = slot.bottom - dp(10)
            dockBar.layout(left, bottom - dockBar.measuredHeight, left + dockBar.measuredWidth, bottom)
        }
        if (dockGrip.visibility != GONE) {
            val w = dockGrip.widthPx
            val h = dockGrip.heightPx
            dockGrip.measure(MeasureSpec.makeMeasureSpec(w, MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(h, MeasureSpec.EXACTLY))
            val left = slot.left + (slot.width - w) / 2
            dockGrip.layout(left, slot.bottom - h, left + w, slot.bottom)
        }
    }

    // Filter before ViewGroup splits a palm and pen across the picture and other controls.
    override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
        touch.edgeHoldParentEvent(ev)
        val action = ev.actionMasked
        if (action == MotionEvent.ACTION_DOWN) {
            stylusOwnsTouch = false
            stylusPointerId = null
        }
        if (stylusPointerId == null && (action == MotionEvent.ACTION_DOWN || action == MotionEvent.ACTION_POINTER_DOWN)) {
            val tool = ev.getToolType(ev.actionIndex)
            if (tool == MotionEvent.TOOL_TYPE_STYLUS || tool == MotionEvent.TOOL_TYPE_ERASER) {
                if (action == MotionEvent.ACTION_POINTER_DOWN && !stylusOwnsTouch) {
                    val cancel = MotionEvent.obtainNoHistory(ev)
                    try {
                        cancel.action = MotionEvent.ACTION_CANCEL
                        dispatchViewerTouch(cancel)
                    } finally {
                        cancel.recycle()
                    }
                }
                stylusOwnsTouch = true
                stylusPointerId = ev.getPointerId(ev.actionIndex)
            }
        }
        if (!stylusOwnsTouch) return dispatchViewerTouch(ev)

        val penIndex = stylusPointerId?.let(ev::findPointerIndex) ?: -1
        if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL) {
            stylusOwnsTouch = false
            stylusPointerId = null
        }
        // A palm that outlives the pen never starts a gesture partway through its contact.
        if (penIndex < 0) return true
        val penAction = when (action) {
            MotionEvent.ACTION_POINTER_DOWN, MotionEvent.ACTION_POINTER_UP -> {
                if (penIndex != ev.actionIndex) return true
                if (action == MotionEvent.ACTION_POINTER_DOWN) MotionEvent.ACTION_DOWN else MotionEvent.ACTION_UP
            }
            else -> action
        }
        if (penAction == MotionEvent.ACTION_UP) stylusPointerId = null
        val routedAction = if (penAction == MotionEvent.ACTION_UP && ev.flags and MotionEvent.FLAG_CANCELED != 0) {
            MotionEvent.ACTION_CANCEL
        } else penAction
        stylusPenFields = if ((hostPointerTilt ?: 0) >= PointerTilt.GENERATION) penFields(ev, penIndex) else null
        try {
            if (ev.pointerCount == 1 && action == routedAction) {
                dispatchViewerTouch(ev)
            } else {
                val properties = MotionEvent.PointerProperties().also { ev.getPointerProperties(penIndex, it) }
                val coordinates = MotionEvent.PointerCoords().also { ev.getPointerCoords(penIndex, it) }
                val penEvent = MotionEvent.obtain(ev.downTime, ev.eventTime, routedAction, 1,
                    arrayOf(properties), arrayOf(coordinates), ev.metaState, ev.buttonState, ev.xPrecision,
                    ev.yPrecision, ev.deviceId, ev.edgeFlags, ev.source, ev.flags)
                try {
                    dispatchViewerTouch(penEvent)
                } finally {
                    penEvent.recycle()
                }
            }
        } finally {
            stylusPenFields = null
        }
        return true
    }

    /**
     * A stylus event's pen fields for kind 8 ([Input.pen]): its pressure, altitude (π/2 less the
     * tilt from upright) and azimuth. An axis the device does not report, or a NaN, is left out
     * rather than sent as zero. Null for a tool that is not a pen (a finger, a mouse).
     */
    private fun penFields(ev: MotionEvent, index: Int): Map<String, Any?>? {
        val tool = ev.getToolType(index)
        if (tool != MotionEvent.TOOL_TYPE_STYLUS && tool != MotionEvent.TOOL_TYPE_ERASER) return null
        return Input.pen(
            pressure = axisValue(ev, MotionEvent.AXIS_PRESSURE, index),
            altitude = axisValue(ev, MotionEvent.AXIS_TILT, index)?.let { Math.PI / 2 - it },
            azimuth = axisValue(ev, MotionEvent.AXIS_ORIENTATION, index)?.let(PenAxes::azimuth),
        ).takeIf { it.isNotEmpty() }
    }

    /** An axis's value at [index], or null when the device does not report it or it is NaN. */
    private fun axisValue(ev: MotionEvent, axis: Int, index: Int): Double? {
        if (ev.device?.getMotionRange(axis) == null) return null
        return ev.getAxisValue(axis, index).toDouble().takeUnless { it.isNaN() }
    }

    /**
     * With the Dock shown, a touch anywhere outside it hides the Dock. On the trackpad, and on windows mode's picture,
     * that is all it does: the touch goes no further, so nothing reaches the Mac. On Full Screen Mirror's picture the
     * same touch also goes on to the picture's input, once (owner, 2026-12-06). Elsewhere (the header,
     * its title, a button, a blank part of the screen) the touch goes on, so a control still acts in the same tap;
     * the shared window's Fit chip keeps the Dock until its click, which hides it;
     * Full Screen Mirror's desktop control opens and closes the Dock itself. Any touch on the picture brings the
     * handle back.
     */
    private fun dispatchViewerTouch(ev: MotionEvent): Boolean {
        if (mirrorViewerHidden) return super.dispatchTouchEvent(ev)
        if (pendingMirrorHide != null) return true
        if (ev.actionMasked == MotionEvent.ACTION_DOWN) {
            dockSwallowing = false
            val x = ev.x.toInt()
            val y = ev.y.toInt()
            val now = dockClock()
            val onPicture = dockOffered && displayedSlot.contains(x, y) &&
                !(viewerMirrorMode && hits(bar, x, y))
            if (switcherOpen && !viewerMirrorMode && !hits(switcherPanel, x, y) && !hits(switcherButton, x, y)) {
                switcherOpen = false
                switcherPanel.visibility = GONE
            }
            noteStreamTouch(x, y)
            if (dockOffered && dockPresence.shown) {
                val onDock = dockBar.visibility == VISIBLE && x >= dockBar.left && x < dockBar.right &&
                    y >= dockBar.top && y < dockBar.bottom
                val onPad = displayedPad?.contains(x, y) == true
                val onFit = fitButton.visibility == VISIBLE && x >= fitButton.left && x < fitButton.right &&
                    y >= fitButton.top && y < fitButton.bottom
                val onInput = onPicture || onPad
                // The Fit chip sits above the Dock, so a Dock that hid now would move the chip from under the
                // finger and the click would be lost. A touch on Fit is therefore not a tap outside: it holds
                // the Dock for its 3 s, and the click hides it (fitSharedWindow).
                if (onFit) setDockPresence(dockPresence.touchedDock(now))
                if (!onDock && !onFit && (onInput || !hits(if (viewerMirrorMode) bar else mirrorDisplayButton, x, y))) {
                    setDockPresence(dockPresence.tappedOutside(now))
                    // Full Screen Mirror (owner, 2026-12-06): a touch on the live picture hides the Dock and goes on
                    // to the picture's own input as it is, once, under its own grant and gestures. The trackpad and
                    // windows mode's picture only hide it.
                    if (onInput && !(viewerMirrorMode && onPicture && !onPad)) {
                        dockSwallowing = true
                        return true
                    }
                }
            }
            if (onPicture && dockPresence.wantsScreenTouch(now)) setDockPresence(dockPresence.touchedScreen(now))
        }
        if (dockSwallowing) {
            if (ev.actionMasked == MotionEvent.ACTION_UP || ev.actionMasked == MotionEvent.ACTION_CANCEL) {
                dockSwallowing = false
                endStreamTuck()
            }
            return true
        }
        val handled = super.dispatchTouchEvent(ev)
        if (ev.actionMasked == MotionEvent.ACTION_UP || ev.actionMasked == MotionEvent.ACTION_CANCEL) endStreamTuck()
        return handled
    }

    /** Whether a shown [view] of this layout covers the point, in this view's coordinates. */
    private fun hits(view: View, x: Int, y: Int): Boolean {
        if (!view.isShown) return false
        val box = Rect()
        view.getDrawingRect(box)
        offsetDescendantRectToMyCoords(view, box)
        return box.contains(x, y)
    }

    private fun canSendMirrorInput(): Boolean {
        val mirror = mirrorControls ?: return false
        return mirrorActionsAvailable() && fieldForeground && mirrorInputEnabled && !mirrorChanging() &&
            !mirrorSpacePending && mirror.canControl && !mirror.inputPaused && mirror.controlScope != null
    }

    private fun mirrorStatus(): String {
        val state = when {
            mirrorRequestedDisplay != null -> R.string.viewer_mirror_display_pending
            mirrorSpacePending -> R.string.viewer_mirror_space_pending
            mirrorRequestedControl == true -> R.string.viewer_mirror_control_pending
            mirrorChanging() -> R.string.viewer_mirror_updating
            canSendMirrorInput() -> R.string.viewer_mirror_controlling
            mirrorControls?.inputPaused == true -> R.string.viewer_mirror_input_paused
            mirrorControls?.controlScope != null -> R.string.viewer_mirror_control_pending
            mirrorControls?.let { it.automaticControl && !it.canControl } == true -> R.string.viewer_mirror_accessibility
            else -> R.string.viewer_mirror_view_only
        }
        val status = context.getString(state)
        return mirrorDisplayName()?.let { context.getString(R.string.viewer_mirror_display_status, it, status) } ?: status
    }

    private fun mirrorDisplayName() = mirrorControls?.let { mirror ->
        mirror.displays.firstOrNull { it.id == mirror.display }?.name
    }

    private fun mirrorAudioGrant(): String? = appAudio.grant?.takeIf {
        mirrorActionsAvailable() && !appAudio.voice && hostList?.scopedAudio == it
    }

    private fun mirrorAudioLabel() = context.getString(
        if (appAudio.listening) R.string.viewer_mirror_mute_audio else R.string.viewer_mirror_hear_audio,
    )

    private fun toggleMirrorAudio() {
        val grant = mirrorAudioGrant() ?: return
        onAppAudio(grant, !appAudio.listening)
    }

    private fun canStopMirrorControl() = mirrorHostControlActive || mirrorRequestedControl == true

    private fun requestMirrorControl() {
        val mirror = mirrorControls ?: return
        if (!mirrorActionsAvailable() || !mirror.canControl || mirrorChanging() ||
            (mirror.automaticControl && canStopMirrorControl())) return
        val start = !canStopMirrorControl()
        cancelMirrorInput(notify = true)
        mirrorRequestedControl = start
        onMirrorControl(start)
        if (!mirrorPending) mirrorRequestedControl = null
        updateAppBar()
    }

    private fun canOpenMirrorDisplays() = mirrorControls?.displays?.isNotEmpty() == true && mirrorActionsAvailable()

    private fun showMirrorDisplays() {
        val mirror = mirrorControls ?: return
        if (!canOpenMirrorDisplays() || mirrorDisplayPicker?.isShowing == true) return
        val picker = MirrorDisplayPopover(context, mirror.displays, mirror.display, !mirrorChanging()) { display ->
            if (mirrorActionsAvailable() && !mirrorChanging() && mirrorControls == mirror && display != mirror.display) {
                cancelMirrorInput(notify = true)
                mirrorRequestedDisplay = display
                onMirrorDisplay(display)
                if (!mirrorPending) mirrorRequestedDisplay = null
                updateAppBar()
            }
        }
        mirrorDisplayPicker = picker
        picker.setOnDismissListener { if (mirrorDisplayPicker === picker) mirrorDisplayPicker = null }
        picker.showAt(mirrorToolbar, sessionSheetWorkspace())
    }

    private fun showMirrorSpaces() {
        val mirror = mirrorControls ?: return
        val spaces = mirror.spaces ?: return
        if (!canSendMirrorInput() || spaces.ids.size < 2) return
        mirrorSpacePicker?.dismiss()
        val labels = spaces.ids.indices.map { context.getString(R.string.viewer_mirror_space_number, it + 1) }.toTypedArray()
        val picker = AlertDialog.Builder(context)
            .setTitle(R.string.viewer_mirror_choose_space)
            .setSingleChoiceItems(labels, spaces.ids.indexOf(spaces.current)) { dialog, index ->
                val selected = spaces.ids[index]
                dialog.dismiss()
                if (selected != spaces.current && mirrorControls == mirror && canSendMirrorInput()) {
                    cancelMirrorInput(notify = true)
                    onMirrorSpace(spaces, selected)
                }
            }.create()
        mirrorSpacePicker = picker
        picker.setOnDismissListener { if (mirrorSpacePicker === picker) mirrorSpacePicker = null }
        GalaxyChrome.show(picker, anchor = this, workspace = ::sessionSheetWorkspace)
    }

    private fun send(body: Map<String, Any?>) {
        if (!viewerMirrorMode || canSendMirrorInput()) writeInput(body)
    }

    private fun hasPicture(): Boolean = hasMirrorPicture() || activeWindow() != null || hostList?.let {
        it.locked != true && it.scopedWindow != true && it.active == Source.Desktop
    } == true

    private fun canCompose(): Boolean {
        return !viewerMirrorMode && hasPicture() && wholeHost && PhoneText.route(hostList) == PhoneText.Route.TERMINAL && allowsText
    }

    private fun updateAppBar() {
        val list = hostList?.takeUnless { it.locked == true }
        val window = activeWindow()
        val fromDesktop = list?.scopedWindow != true && list?.active == Source.Desktop
        val host = SafeText.label(hostList?.macName.orEmpty()).ifBlank { "Mac" }
        val target = if (viewerMirrorMode) context.getString(ViewerMode.MIRROR.title) else
            SafeText.label(window?.appName.orEmpty()).ifBlank { if (fromDesktop) "Desktop" else host }
        val detail = SafeText.label(if (fromDesktop) list.macName else window?.title.orEmpty(), 96)
        if (appTitle.text.toString() != target) appTitle.text = target
        val pending = viewerModeChoices?.pending?.let {
            context.getString(R.string.viewer_mode_opening, context.getText(it.title))
        }
        val subtitle = pending ?: when {
            viewerMirrorMode -> ""
            inlineListShowing() -> "Connected"
            else -> detail
        }
        if (windowTitle.text.toString() != subtitle) windowTitle.text = subtitle
        windowTitle.visibility = if (!viewerMirrorMode) GONE else if (subtitle.isNotEmpty() && subtitle != target) VISIBLE else GONE
        if (iconBundle != window?.bundleID) {
            iconBundle = window?.bundleID
            refreshAppIcon(iconBundle)
        }
        val caps = buildSet {
            if (hasPicture()) add("window")
            if (menuReady) add("menus")
            if (ScopedFieldFocus.scope(hostList) != null || canCompose() || canOpenTerminalKeyboard() || field.acceptsCommit || fieldInput != null ||
                (PhoneText.route(hostList) == PhoneText.Route.INLINE && inlineEditor.canEdit)) add("composer")
        }
        val slots = Surfaces.visible(Surfaces.SESSION_HEADER, caps)
        val controlling = canSendMirrorInput()
        refreshDock()
        if (viewerMirrorMode) {
            refreshMirrorToolbar()
            mirrorDisplayButton.isEnabled = dockOffered
            val controlLabel = context.getString(if (canStopMirrorControl()) R.string.viewer_mirror_stop_control
                else R.string.viewer_mirror_start_control)
            mirrorControlButton.contentDescription = controlLabel
            mirrorControlButton.tooltipText = controlLabel
            mirrorControlButton.isEnabled = mirrorControls?.let { it.canControl && !it.automaticControl } == true &&
                !mirrorChanging()
            if (mirrorControlButton.isSelected != controlling) {
                mirrorControlButton.isSelected = controlling
                styleBarToggle(mirrorControlButton, controlling, dp(DesignTokens.Radius.LG_DP).toFloat())
            }
            val keyboardLabel = context.getString(if (mirrorInput != null) R.string.viewer_mirror_hide_keyboard
                else R.string.viewer_mirror_show_keyboard)
            mirrorKeyboardButton.contentDescription = keyboardLabel
            mirrorKeyboardButton.tooltipText = keyboardLabel
            val scaleLabel = context.getString(if (mirrorScale == PictureScale.FILL) R.string.viewer_mirror_scale_to_fit
                else R.string.viewer_mirror_scale_to_fill)
            mirrorScaleButton.contentDescription = scaleLabel
            mirrorScaleButton.tooltipText = scaleLabel
            mirrorScaleButton.setImageDrawable(ViewerIcon(if (mirrorScale == PictureScale.FILL) ViewerGlyph.FIT else ViewerGlyph.FILL, dp(22)))
            touch.contentDescription = context.getString(R.string.viewer_mirror_picture)
        }
        offeredHeaderActions = buildList {
            if (mirrorGalleryAvailable && hasMirrorPicture() && !waiting && !signInOpen) add(mirrorGalleryButton)
            // Fill or Fit, as the button's own enabled state and the Dock's shortcut allow it.
            if (viewerMirrorMode && hasMirrorPicture() && !waiting) add(mirrorScaleButton)
            // The desktop control opens and closes the Dock whenever the Dock is offered, a pending mode change
            // included: its enabled state and its click agree. The Dock's display and desktop tiles keep their
            // own guards (DockModel.mirror, pickDock).
            if (viewerMirrorMode && dockOffered) add(mirrorDisplayButton)
            if (mirrorActionsAvailable()) {
                if (controlling) add(mirrorKeyboardButton)
                if (mirrorControls?.let { it.canControl && !it.automaticControl } == true) add(mirrorControlButton)
            }
            if (canChangeViewerMode) add(viewerModeButton)
            if (!viewerMirrorMode) {
                if (slots.any { it.id == "macMenus" }) add(menusButton)
                if (macTerminalPane == null && slots.any { it.id == "compose" }) add(keyboardButton)
                if (macTerminalAvailable) add(macTerminalButton)
                if (macTerminalPane == null && hasPicture() && !waiting && !signInOpen) add(trackpadButton)
            }
        }
        keyboardButton.isEnabled = ScopedFieldFocus.scope(hostList) == null ||
            (PhoneText.route(hostList) == PhoneText.Route.INLINE && inlineEditor.canEdit) || field.acceptsCommit ||
            focusedKeyboard.hint != null
        updateWindowTabs()
        bar.requestLayout()
        val padActive = trackpadVisible()
        trackpadButton.contentDescription = if (padActive) "Hide trackpad and pointer" else "Show trackpad and pointer"
        styleBarToggle(trackpadButton, padActive, dp(DesignTokens.MinTarget.ANDROID).toFloat() / 2)
        for (slot in slots) {
            when (slot.id) {
                "identity" -> titleGroup.contentDescription = slot.label.replace("{app}", target)
                    .replace("{*}", if (windowTitle.visibility == VISIBLE) ", ${windowTitle.text}" else "") +
                    if (chooseWindowSlot() != null && !waiting && !inlineChooser) ", choose another app" else ""
                "macMenus" -> menusButton.contentDescription = slot.label.replace("{app}", target)
                "compose" -> {
                    val composerLabel = when (PhoneText.route(hostList)) {
                        PhoneText.Route.INLINE, PhoneText.Route.FIELD -> "Show keyboard for the Mac field"
                        else -> when {
                            canOpenTerminalKeyboard() -> "Show terminal keyboard"
                            scopedInput != null -> "Hide the keyboard"
                            ScopedFieldFocus.scope(hostList) != null -> "Show the keyboard"
                            else -> "Compose terminal text"
                        }
                    }
                    keyboardButton.contentDescription = slot.label.replace("{composer}", composerLabel)
                }
            }
        }
        refreshOverflowRows?.invoke()
        if (!viewerMirrorMode && ::dockOverflow.isInitialized) applySessionPillContents()
    }

    private fun updateWindowTabs() {
        val list = hostList
        val tabs = if (viewerMirrorMode) emptyList() else if (localPairedDesktop && list != null && HostScope.wholeHost(list) &&
            (list.active == Source.Desktop || list.active is Source.Window) && list.windows.isNotEmpty()) {
            listOf(WindowPicker.Tab(0L, "Desktop", list.active == Source.Desktop)) +
                list.windows.take(24).map { window ->
                    val title = SafeText.label(window.title, WindowPicker.MAX_TITLE).ifBlank {
                        SafeText.label(window.appName, WindowPicker.MAX_TITLE).ifBlank { "Untitled Window" }
                    }
                    WindowPicker.Tab(window.id, title, list.active == Source.Window(window.id))
                }
        } else WindowPicker.scopedTabs(list).takeIf { it.size > 1 }.orEmpty()
        if (tabs != windowTabs) {
            if (tabs.map { it.id } != windowTabs.map { it.id }) {
                releaseTileBitmaps()
                windowTabsRow.removeAllViews()
                for (tab in tabs) {
                    val tile = WindowTile(context, tab.id)
                    tile.setOnClickListener {
                        if (bar.visibility != VISIBLE || !tile.isEnabled) return@setOnClickListener
                        val current = hostList ?: return@setOnClickListener
                        if (localPairedDesktop && HostScope.wholeHost(current)) {
                            val source = if (tile.windowId == 0L) Source.Desktop else Source.Window(tile.windowId)
                            if (source != current.active &&
                                (source == Source.Desktop || current.windows.any { it.id == tile.windowId })) onSelectSource(source)
                        } else {
                            requestScopedSwitch(current, tile.windowId)
                        }
                    }
                    windowTabsRow.addView(tile, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
                        marginEnd = dp(DesignTokens.Space.XS_DP)
                    })
                }
            }
            tabs.forEachIndexed { index, tab ->
                val tile = windowTabsRow.getChildAt(index) as WindowTile
                tile.windowId = tab.id
                if (tile.caption.text != tab.title) {
                    tile.caption.text = tab.title
                    tile.contentDescription = tab.title
                }
                if (tile.background == null || tile.isSelected != tab.selected) {
                    tile.isSelected = tab.selected
                    val radius = dp(DesignTokens.Layout.CONTROL_RADIUS_DP).toFloat()
                    val fill = if (tab.selected) DesignTokens.Neutral.DIVIDER else DesignTokens.Neutral.CONTROL
                    val plate = pill(fill, radius).apply {
                        if (tab.selected && list?.scopedWindow == true) {
                            setStroke(dp(DesignTokens.Layout.HAIRLINE_DP), DesignTokens.Neutral.ACTION)
                        }
                    }
                    tile.background = RippleDrawable(ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY), plate, null)
                }
                showTileFace(tile)
            }
            windowTabs = tabs
            bar.requestLayout()
            windowTabsRow.doOnLayout { revealActiveTab() }
        }
        for (index in tabs.indices) {
            windowTabsRow.getChildAt(index).isEnabled = !switching && pendingScopedSwitch == null
        }
        refreshDock()
    }

    /** Kind 3 and kind 213 bytes for the current listed windows. Absent ids keep the icon and caption. */
    fun setTileJpegs(pictures: Map<Long, ByteArray>) {
        if (samePictures(tileJpegs, pictures)) return
        tileJpegs = pictures
        refreshTileFaces()
    }

    private fun refreshTileFaces() {
        for (index in 0 until windowTabsRow.childCount) {
            (windowTabsRow.getChildAt(index) as? WindowTile)?.let(::showTileFace)
        }
    }

    private fun showTileFace(tile: WindowTile) {
        val jpeg = tileJpegs[tile.windowId]
        if (jpeg != null && (tile.bound === jpeg || tile.bound?.contentEquals(jpeg) == true) && tile.decoded?.isRecycled == false) return
        tile.decoded?.takeUnless { it.isRecycled }?.recycle()
        tile.decoded = null
        tile.bound = jpeg
        val bitmap = jpeg?.let(::decodeTile)
        if (bitmap != null) {
            tile.decoded = bitmap
            tile.image.setImageBitmap(bitmap)
            tile.image.scaleType = ImageView.ScaleType.FIT_CENTER
            return
        }
        val window = hostList?.windows?.firstOrNull { it.id == tile.windowId }
        val icon = window?.bundleID?.let(iconForApp)
        if (icon != null) {
            tile.image.setImageBitmap(icon)
            tile.image.scaleType = ImageView.ScaleType.FIT_CENTER
        } else {
            tile.image.setImageDrawable(viewerIcon(ViewerGlyph.WINDOW))
            tile.image.scaleType = ImageView.ScaleType.CENTER
        }
    }

    private fun decodeTile(jpeg: ByteArray): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        val edge = dp(160)
        var sample = 1
        while (bounds.outWidth / sample > edge * 2 || bounds.outHeight / sample > edge * 2) sample *= 2
        return BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size, BitmapFactory.Options().apply { inSampleSize = sample })
    }

    private fun releaseTileBitmaps() {
        for (index in 0 until windowTabsRow.childCount) {
            val tile = windowTabsRow.getChildAt(index) as? WindowTile ?: continue
            tile.decoded?.takeUnless { it.isRecycled }?.recycle()
            tile.decoded = null
            tile.bound = null
        }
    }

    private fun samePictures(current: Map<Long, ByteArray>, next: Map<Long, ByteArray>): Boolean {
        if (current.size != next.size) return false
        for ((id, bytes) in next) {
            val had = current[id] ?: return false
            if (had !== bytes && !had.contentEquals(bytes)) return false
        }
        return true
    }

    private fun selectWholeHost() {
        if (viewerMirrorMode) return
        val list = hostList ?: return
        if (!localPairedDesktop || !HostScope.wholeHost(list) || list.scopedWindow == true) return
        val flip = SessionThumbnails.hostFlip(list, rememberedWindow, localPaired = true) ?: return
        if (flip.source == Source.Desktop && list.scopedWindow == true) return
        onSelectSource(flip.source)
    }

    private fun styleHeaderChoice(button: Button, action: () -> Unit) {
        button.isAllCaps = false
        button.isSingleLine = true
        button.ellipsize = TextUtils.TruncateAt.END
        button.textSize = 14f
        button.setTextColor(DesignTokens.Neutral.TEXT)
        button.minHeight = dp(DesignTokens.MinTarget.ANDROID)
        button.minimumWidth = 0
        button.setPaddingRelative(dp(DesignTokens.Space.SM_DP), 0, dp(DesignTokens.Space.SM_DP), 0)
        val radius = dp(DesignTokens.Layout.CONTROL_RADIUS_DP).toFloat()
        button.background = RippleDrawable(ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY),
            pill(DesignTokens.Neutral.CONTROL, radius), null)
        button.setOnClickListener {
            if (bar.visibility == VISIBLE) action()
        }
    }

    private fun revealActiveTab() {
        val active = windowTabs.indexOfFirst { it.selected }
        if (active < 0) return
        val tab = windowTabsRow.getChildAt(active) ?: return
        windowTabsScroll.requestChildRectangleOnScreen(windowTabsRow,
            android.graphics.Rect(tab.left, 0, tab.right, tab.height), true)
    }

    private fun clearPendingScopedSwitch() {
        pendingScopedSwitch?.timeout?.let(::removeCallbacks)
        pendingScopedSwitch = null
    }

    private fun requestScopedSwitch(list: WindowList, id: Long) {
        if (switching || pendingScopedSwitch != null || list.active == Source.Window(id) || !onSwitchWindow(list, id)) return
        val timeout = Runnable {
            pendingScopedSwitch = null
            updateWindowTabs()
            syncScopedKeyboard()
        }
        pendingScopedSwitch = PendingScopedSwitch(id, timeout)
        dismissScopedKeyboard()
        postDelayed(timeout, WindowPicker.GRANT_MS)
        updateWindowTabs()
    }

    fun refreshAppIcon(bundle: String?) {
        dockBar.refreshIcons()
        val selected = activeWindow()?.bundleID
        if (bundle != null && bundle != selected) return
        val bitmap = selected?.let(iconForApp)
        if (bitmap != null) appIcon.setImageBitmap(bitmap)
        else appIcon.setImageDrawable(viewerIcon(ViewerGlyph.WINDOW))
        if (!viewerMirrorMode) refreshHandleMark()
    }

    var onUpdateFromMac: () -> Unit = {}
    var onCloseWindow: (WindowList, Long) -> Unit = { _, _ -> }
    var onQuitApp: (WindowList, Long) -> Unit = { _, _ -> }
    /** The host ack for this share, already gated on the live session. Null hides the row. */
    var frameRateOffer: () -> ScopedFrameRate? = { null }
    /** [full] is the toggled value. The check stays on the host ack until the next list. */
    var onFullFrameRate: (ScopedFrameRate, Boolean) -> Unit = { _, _ -> }

    /** A window change is in flight, so a cadence toggle would name a grant that is leaving. */
    fun changingSharedWindow(): Boolean = switching || opening || pendingScopedSwitch != null

    private fun sessionSheetWorkspace(): Rect? {
        val rowWidth = GalaxyChrome.dp(context, DesignTokens.MinTarget.ANDROID)
        val gutter = GalaxyChrome.dp(context, DesignTokens.Layout.GUTTER_DP)
        val pane = controlsPane(dockPanes(), rowWidth + 2 * gutter, dp(160)) ?: return null
        val origin = IntArray(2)
        getLocationOnScreen(origin)
        return Rect(pane.left + origin[0], pane.top + origin[1],
            pane.right + origin[0], pane.bottom + origin[1])
    }

    private fun showMirrorControls() {
        controlsMenu?.dismiss()
        val mirror = mirrorControls ?: return
        val panel = SessionSheet(context)
        val sheet = AlertDialog.Builder(context).setView(panel).create()
        panel.header(context.getString(R.string.viewer_mirror_controls), hostList?.macName.orEmpty()) { sheet.dismiss() }
        fun perform(action: () -> Unit) {
            if (controlsMenu === sheet && sheet.isShowing && viewerMirrorMode) {
                sheet.dismiss()
                action()
            }
        }
        fun command(group: LinearLayout, label: String, glyph: ViewerGlyph, action: () -> Unit): Button =
            panel.command(label, glyph) { perform(action) }.also {
                group.addView(it, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
            }
        fun choice(group: LinearLayout, label: String, action: () -> Unit): android.widget.RadioButton =
            android.widget.RadioButton(context).apply {
                text = label
                textSize = 16f
                setTextColor(DesignTokens.Neutral.TEXT)
                buttonTintList = ColorStateList.valueOf(DesignTokens.Neutral.TEXT)
                minHeight = dp(DesignTokens.MinTarget.ANDROID)
                val gutter = dp(DesignTokens.Layout.GUTTER_DP)
                setPaddingRelative(gutter, dp(DesignTokens.Space.SM_DP), gutter, dp(DesignTokens.Space.SM_DP))
                setOnClickListener { perform(action) }
                group.addView(this, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
            }
        val input = panel.group(context.getString(R.string.viewer_mirror_input_title))
        val status = panel.caption(mirrorStatus()).apply {
            val gutter = dp(DesignTokens.Layout.GUTTER_DP)
            setPaddingRelative(gutter, dp(DesignTokens.Space.SM_DP), gutter, 0)
            accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
            input.addView(this)
        }
        val control = command(input, "", ViewerGlyph.POINTER, ::requestMirrorControl)
        val keyboard = command(input, context.getString(R.string.viewer_mirror_show_keyboard), ViewerGlyph.KEYBOARD) {
            toggleMirrorKeyboard(fromSheet = true)
        }
        val direct = choice(input, context.getString(R.string.viewer_mirror_direct_touch)) {
            if (canSendMirrorInput() && trackpadMode) toggleTrackpad()
        }
        val trackpad = choice(input, context.getString(R.string.viewer_mirror_trackpad)) {
            if (canSendMirrorInput() && !trackpadMode) toggleTrackpad()
        }
        val help = panel.caption(context.getString(R.string.viewer_mirror_gesture_help)).apply {
            val gutter = dp(DesignTokens.Layout.GUTTER_DP)
            setPaddingRelative(gutter, 0, gutter, dp(DesignTokens.Space.SM_DP))
            input.addView(this)
        }
        val closeOverview = command(input, context.getString(R.string.viewer_mirror_close_overview), ViewerGlyph.CLOSE) {
            if (mirrorOverviewCloseAvailable) onCloseMirrorOverview()
        }
        val displays = panel.group(context.getString(R.string.viewer_mirror_displays_title))
        val displayRows = mirror.displays.associate { display -> display.id to choice(displays, display.name) {
            val current = mirrorControls
            if (mirrorActionsAvailable() && !mirrorChanging() && current?.displays == mirror.displays &&
                display.id != current.display) onMirrorDisplay(display.id)
        } }
        val spaces = panel.group(context.getString(R.string.viewer_mirror_spaces_title))
        // SessionSheet.group puts its heading just before its card.
        val spacesHeading = (spaces.parent as? ViewGroup)?.let { it.getChildAt(it.indexOfChild(spaces) - 1) }
        val spaceOffer = mirror.spaces
        val spaceRows = spaceOffer?.ids?.mapIndexed { index, id -> id to choice(spaces,
            context.getString(R.string.viewer_mirror_space_number, index + 1)) {
            val current = mirrorControls?.spaces
            if (canSendMirrorInput() && current == spaceOffer && id != current.current) onMirrorSpace(current, id)
        } }?.toMap().orEmpty()
        if (spaceRows.isEmpty()) {
            spaces.addView(panel.caption(context.getString(R.string.viewer_mirror_spaces_unavailable)).apply {
                val gutter = dp(DesignTokens.Layout.GUTTER_DP)
                setPadding(gutter, gutter, gutter, gutter)
            })
        }
        val gestureRows = listOf(
            R.string.viewer_mirror_previous_space to "swipeRight",
            R.string.viewer_mirror_next_space to "swipeLeft",
            R.string.viewer_mirror_mission_control to "swipeUp",
        ).map { (label, gesture) -> command(spaces, context.getString(label), ViewerGlyph.VIEWS) {
            if (canSendMirrorInput()) onMirrorGesture(gesture)
        } }
        val zoom = panel.group(context.getString(R.string.viewer_mirror_zoom_title))
        command(zoom, context.getString(if (mirrorScale == PictureScale.FILL) R.string.viewer_mirror_fit
            else R.string.viewer_mirror_fill), if (mirrorScale == PictureScale.FILL) ViewerGlyph.FIT else ViewerGlyph.FILL,
            ::toggleMirrorScale)
        command(zoom, context.getString(R.string.viewer_mirror_zoom_in), ViewerGlyph.ZOOM_IN) { changeZoom(1.25f) }
        command(zoom, context.getString(R.string.viewer_mirror_zoom_out), ViewerGlyph.ZOOM_OUT) { changeZoom(0.8f) }
        val audio = panel.group(context.getString(R.string.viewer_mirror_audio_title))
        val audioRow = command(audio, mirrorAudioLabel(), ViewerGlyph.SPEAKER, ::toggleMirrorAudio)
        val navigation = panel.group()
        val hide = command(navigation, "Hide Mac Desktop", ViewerGlyph.MIRROR, ::hideMirrorViewer)
        command(navigation, context.getString(R.string.viewer_window_gallery), ViewerGlyph.WINDOW) {
            if (mirrorGalleryAvailable && hasMirrorPicture()) onMirrorGallery()
        }
        if (canChangeViewerMode) command(navigation, context.getString(R.string.viewer_change_view), ViewerGlyph.VIEWS,
            ::showViewerModeOptions)
        command(navigation, "Settings", ViewerGlyph.SETTINGS, ::showSettings)
        panel.disconnectFooter(context.getString(R.string.viewer_mode_disconnect)) { perform(onDisconnect) }
        val refreshRows = {
            val current = mirrorControls
            if (!viewerMirrorMode || current == null) sheet.dismiss()
            else {
                val controlling = canSendMirrorInput()
                hide.isEnabled = mirrorActionsAvailable()
                status.text = mirrorStatus()
                control.visibility = if (current.automaticControl && canStopMirrorControl()) GONE else VISIBLE
                control.text = context.getString(if (canStopMirrorControl()) R.string.viewer_mirror_stop_control
                    else R.string.viewer_mirror_start_control)
                control.isEnabled = current.canControl && mirrorActionsAvailable() && !mirrorChanging() &&
                    (!current.automaticControl || !canStopMirrorControl())
                // S10: view only hides the input rows; it does not draw them disabled.
                val input = if (controlling) VISIBLE else GONE
                keyboard.visibility = input
                keyboard.text = context.getString(if (mirrorInput != null) R.string.viewer_mirror_hide_keyboard
                    else R.string.viewer_mirror_show_keyboard)
                direct.isChecked = !trackpadMode
                trackpad.isChecked = trackpadMode
                direct.visibility = input
                trackpad.visibility = input
                help.text = context.getString(if (!current.canControl) R.string.viewer_mirror_accessibility_required
                    else R.string.viewer_mirror_gesture_help)
                help.visibility = if (controlling || !current.canControl) VISIBLE else GONE
                spaces.visibility = input
                spacesHeading?.visibility = input
                closeOverview.visibility = if (mirrorOverviewCloseAvailable) VISIBLE else GONE
                for ((id, row) in displayRows) {
                    row.isChecked = id == current.display
                    row.isEnabled = mirrorActionsAvailable() && !mirrorChanging() &&
                        current.displays == mirror.displays && id != current.display
                }
                for ((id, row) in spaceRows) {
                    row.isChecked = id == current.spaces?.current
                    row.isEnabled = controlling && current.spaces == spaceOffer && id != current.spaces?.current
                }
                gestureRows.forEach { it.isEnabled = controlling }
                audioRow.text = if (mirrorAudioGrant() == null) context.getString(R.string.viewer_mirror_audio_unavailable)
                    else mirrorAudioLabel()
                audioRow.isEnabled = mirrorAudioGrant() != null
            }
        }
        controlsMenu = sheet
        refreshOverflowRows = refreshRows
        refreshRows()
        sheet.setOnDismissListener {
            if (controlsMenu === sheet) controlsMenu = null
            if (refreshOverflowRows === refreshRows) refreshOverflowRows = null
        }
        GalaxyChrome.show(sheet, sheet = true, anchor = this, workspace = ::sessionSheetWorkspace,
            alignEndOnWidePane = true)
    }

    private fun showAppControls() {
        if (viewerModeLandingVisible) return
        if (viewerMirrorMode) {
            showMirrorControls()
            return
        }
        controlsMenu?.dismiss()
        val list = hostList
        val renderedStamp = fieldStamp
        val windows = WindowPicker.scopedWindows(list)
        val canSwitch = !switching && pendingScopedSwitch == null && list != null && windows.size > 1
        val frameOffer = if (!changingSharedWindow()) frameRateOffer() else null
        val caps = buildSet {
            if (hasPicture()) add("window")
            if (trackpadVisible()) add("trackpadShown")
            if (!viewerMirrorMode && windowPickerOffered && !switching && !inlineListShowing()) add("windowPicker")
            if (!viewerMirrorMode && canSwitch) add("windowSwitch")
            if (!viewerMirrorMode && !switching && !opening && pendingScopedSwitch == null && list != null &&
                list.scopedWindow == true && list.active is Source.Window &&
                list.locked != true && list.offConsole != true && list.scopedWindowSwitch != null) {
                add("windowActions")
            }
            if (list?.galaxyUpdate == AppUpdate.GENERATION) add("macUpdate")
            if (!viewerMirrorMode && frameOffer != null) add("fullFrameRate")
        }
        val menu = PillMenu(context)
        val sheet = AlertDialog.Builder(context).setView(menu).create()
        val view = menu.section("View")
        val app = menu.section("App")
        val session = menu.section("Session")
        fun current() = hostList?.launchID == list?.launchID &&
            hostList?.active == list?.active && hostList?.scopedWindowSwitch == list?.scopedWindowSwitch &&
            hostList?.locked == list?.locked && hostList?.offConsole == list?.offConsole
        fun perform(action: () -> Unit) {
            if (controlsMenu === sheet && sheet.isShowing) {
                sheet.dismiss()
                action()
            }
        }
        fun windowChoices() {
            if (list == null || !current()) return
            val choices = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
            val picker = AlertDialog.Builder(context).setTitle("Switch Window")
                .setView(ScrollView(context).apply { addView(choices) })
                .setNegativeButton("Back") { _, _ -> if (current()) showAppControls() }
                .create()
            for (window in windows) {
                val active = list.active == Source.Window(window.id)
                val button = android.widget.CheckBox(context).apply {
                    text = window.title.ifBlank { "Untitled Window" }
                    textSize = 16f
                    setTextColor(DesignTokens.Neutral.TEXT)
                    buttonTintList = ColorStateList.valueOf(DesignTokens.Neutral.TEXT)
                    isChecked = active
                    isEnabled = !active
                    minHeight = dp(DesignTokens.MinTarget.ANDROID)
                    val gutter = dp(DesignTokens.Layout.GUTTER_DP)
                    setPaddingRelative(gutter, dp(DesignTokens.Space.SM_DP), gutter, dp(DesignTokens.Space.SM_DP))
                    setOnClickListener {
                        if (!current()) { picker.dismiss(); return@setOnClickListener }
                        picker.dismiss()
                        requestScopedSwitch(list, window.id)
                    }
                }
                choices.addView(button, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
            }
            controlsMenu = picker
            picker.setOnDismissListener { if (controlsMenu === picker) controlsMenu = null }
            GalaxyChrome.show(picker, sheet = true, anchor = this, workspace = ::sessionSheetWorkspace)
        }
        if (canChangeViewerMode) {
            view.row(context.getString(R.string.viewer_change_view), ViewerGlyph.VIEWS, nav = true) {
                perform(::showViewerModeOptions)
            }
        }
        val slots = Surfaces.visible(Surfaces.SESSION_MORE, caps)
        for (slot in slots) {
            when (slot.id) {
                "chooseWindow" -> app.row(slot.label, ViewerGlyph.WINDOW, nav = true) { perform(onChooseWindow) }
                // The pill already shows the switcher. This row is the explicit window list.
                "switchWindow" -> app.row(slot.label, ViewerGlyph.WINDOW, nav = true) { perform(::windowChoices) }
                "fitWindow" -> view.row(slot.label, ViewerGlyph.FIT) { perform(::resetZoom) }
                "zoomIn" -> view.row(slot.label, ViewerGlyph.ZOOM_IN) { perform { changeZoom(1.25f) } }
                "zoomOut" -> view.row(slot.label, ViewerGlyph.ZOOM_OUT) { perform { changeZoom(0.8f) } }
                "showTrackpad", "hideTrackpad" -> view.row(slot.label, ViewerGlyph.TRACKPAD) { perform(::toggleTrackpad) }
                "fullFrameRate" -> if (frameOffer != null) {
                    view.toggle(slot.label, frameOffer.full, ViewerGlyph.FRAME_RATE) { full ->
                        perform { if (current()) onFullFrameRate(frameOffer, full) }
                    }
                }
                "settings" -> session.row(slot.label, ViewerGlyph.SETTINGS, nav = true) { perform(::showSettings) }
                "update" -> session.row(slot.label, ViewerGlyph.DOWNLOAD) { perform(onUpdateFromMac) }
                "closeWindow" -> menu.footerRow(slot.label, ViewerGlyph.CLOSE) {
                    perform { if (list != null && fieldStamp == renderedStamp) onCloseWindow(list, renderedStamp) }
                }
                "quitApp" -> menu.footerRow(slot.label, ViewerGlyph.POWER) {
                    perform { if (list != null && fieldStamp == renderedStamp) onQuitApp(list, renderedStamp) }
                }
                "disconnect" -> menu.footerRow(slot.label, ViewerGlyph.DISCONNECT) { perform(onDisconnect) }
            }
        }
        if (viewerModeChoices == null && slots.any { it.id == "switchWindow" } && list != null &&
            list.siblingWindowPreviews != null) {
            val enabled = list.siblingWindowPreviews == true
            view.row(if (enabled) "Hide Other Window Previews" else "Show More Window Previews", ViewerGlyph.WINDOW) {
                perform { if (current() && fieldStamp == renderedStamp) onSiblingWindowPreviews(list, !enabled) }
            }
        }
        if (slots.any { it.id == "disconnect" } && list?.virtualDesktop == 1) {
            view.row("Fit the panel", ViewerGlyph.WINDOW) {
                perform {
                    if (current()) {
                        virtualDesktopCustomWidth = null
                        virtualDesktopCustomHeight = null
                        onVirtualDesktopCustom?.invoke(null, null)
                    }
                }
            }
            for ((label, width, height) in listOf(
                Triple("1280×800", 1280.0, 800.0),
                Triple("1600×900", 1600.0, 900.0),
                Triple("1920×1080", 1920.0, 1080.0),
            )) {
                view.row(label, ViewerGlyph.WINDOW) {
                    perform {
                        if (current()) {
                            virtualDesktopCustomWidth = width
                            virtualDesktopCustomHeight = height
                            onVirtualDesktopCustom?.invoke(width, height)
                        }
                    }
                }
            }
        }
        fun overflowRow(button: ImageButton, glyph: ViewerGlyph) = app.row(button.contentDescription?.toString().orEmpty(), glyph) {
            perform {
                if (current() && fieldStamp == renderedStamp && bar.visibility == VISIBLE &&
                    button.visibility == GONE && button in offeredHeaderActions && button.isEnabled) {
                    if (button === keyboardButton) toggleKeyboard { current() && fieldStamp == renderedStamp }
                    else button.performClick()
                }
            }
        }
        val menusRow = overflowRow(menusButton, ViewerGlyph.APP_MENU)
        app.row("Microphone", ViewerGlyph.SPEAKER) { perform(::showSettings) }
        val overflowRows = listOf(
            menusButton to menusRow,
            keyboardButton to overflowRow(keyboardButton, ViewerGlyph.KEYBOARD),
            macTerminalButton to overflowRow(macTerminalButton, ViewerGlyph.TERMINAL),
        )
        val refreshRows = {
            for ((button, item) in overflowRows) {
                val offered = button in offeredHeaderActions && button.visibility == GONE
                item.visibility = if (offered) VISIBLE else GONE
                item.isEnabled = button.isEnabled
                val label = button.contentDescription?.toString().orEmpty()
                if (label.isNotEmpty() && item.text != label) {
                    item.text = label
                    item.contentDescription = label
                }
            }
            view.sync()
            app.sync()
            session.sync()
        }
        controlsMenu = sheet
        refreshOverflowRows = refreshRows
        sheet.setOnDismissListener {
            if (controlsMenu === sheet) controlsMenu = null
            if (refreshOverflowRows === refreshRows) refreshOverflowRows = null
        }
        refreshRows()
        menu.place(sheet, bar, ::sessionSheetWorkspace)
    }

    fun chooseAppFromSettings() {
        if (viewerMirrorMode || !windowPickerOffered || switching || inlineListShowing()) return
        settingsDialog?.dismiss()
        onChooseWindow()
    }

    private fun showSettings() {
        if (settingsDialog != null) return
        val list = hostList?.takeUnless { it.locked == true }
        val picture = hasPicture()
        val canControl = !viewerMirrorMode && picture && (wholeHost || menuReady || allowsText || field.pin != null)
        val activity = context as? MainActivity
        val network = activity?.settingsNetwork()
        lateinit var dialog: GalaxySettingsDialog
        fun runAndClose(action: () -> Unit) {
            dialog.dismiss()
            action()
        }
        dialog = GalaxySettingsDialog(
            context,
            subtitle = SafeText.label(hostList?.macName.orEmpty()).ifBlank { "Mac" },
            picture = pictureGroup@{
                SettingsPictureQuality(pictureBitrate, hostList?.scopedWindow == true && !viewerMirrorMode) { bitrate ->
                    val current = hostList
                    if (pictureBitrate != null && current != null && current.locked != true &&
                        (current.scopedWindow != true || viewerMirrorMode)
                    ) runAndClose { onPictureQuality(bitrate) }
                }
                if (viewerMirrorMode) {
                    if (mirrorAudioGrant() != null) {
                        KitDivider()
                        SettingsRow(mirrorAudioLabel(), onClick = { runAndClose(::toggleMirrorAudio) })
                    }
                    return@pictureGroup
                }
                val grant = appAudio.grant
                val audioLabels = appAudio.labels(MicScopes.micGrant(list) != null)
                if (picture && list?.sessionCheck == true) {
                    KitDivider()
                    KitListRow("Check Sound", trailing = KitSymbol.CHEVRON_RIGHT, onClick = { runAndClose(onSoundCheck) })
                }
                if (picture && grant != null) {
                    for (label in audioLabels) {
                        val action: () -> Unit = when (label) {
                            VoiceUi.START_VOICE -> { { onVoiceChat(grant, true) } }
                            VoiceUi.STOP_VOICE -> { { onVoiceChat(grant, false) } }
                            VoiceUi.HEAR, VoiceUi.UNMUTE -> { { onAppAudio(grant, true) } }
                            VoiceUi.MUTE -> { { onAppAudio(grant, false) } }
                            else -> continue
                        }
                        KitDivider()
                        KitListRow(label, onClick = { runAndClose(action) })
                    }
                }
                if (picture && (list?.scopedWindow == true || list?.microphone == 1) && accessory.childCount != 0) {
                    KitDivider()
                    AndroidView(factory = {
                        FrameLayout(context).apply {
                            (accessory.parent as? ViewGroup)?.removeView(accessory)
                            addView(accessory)
                        }
                    })
                }
            },
            appearance = {
                if (activity != null) activity.SettingsAppearance()
            },
            input = {
                if (!viewerMirrorMode && wholeHost && list != null) {
                    KitListRow("Switch Window", trailing = KitSymbol.CHEVRON_RIGHT, onClick = { runAndClose(onWindows) })
                }
                if (canControl) {
                    var draw by remember { mutableStateOf(drawMode) }
                    SettingsToggle("Draw mode", draw, { drawMode = it; draw = it; onDrawModeChange(it) })
                    KitListRow("Scroll Up", onClick = { runAndClose { scrollStep(0.2) } })
                    KitListRow("Scroll Down", onClick = { runAndClose { scrollStep(-0.2) } })
                }
                if (!viewerMirrorMode && picture && allowsText && field.pin == null) {
                    var shortcuts by remember { mutableStateOf(macShortcuts) }
                    SettingsToggle("Ctrl sends Command", shortcuts, { macShortcuts = it; shortcuts = it; onMacShortcutsChange(it) })
                }
                if (ordinaryWindowForKeyboardReflow()) {
                    var fit by remember { mutableStateOf(fitWindowAboveKeyboard) }
                    SettingsToggle("Fit Window Above Keyboard", fit, { setKeyboardWindowFit(it); fit = it })
                }
                if (picture) {
                    val speeds = Store.MIN_TOUCH_SCROLL_QUARTERS..Store.MAX_TOUCH_SCROLL_QUARTERS
                    var speed by remember { mutableStateOf(touchScrollQuarters) }
                    KitSelect(
                        "Touch scroll speed", speeds.map { "${it * 25}%" }, speed - speeds.first,
                        onSelect = {
                            speed = it + speeds.first
                            touchScrollQuarters = speed
                            viewerStore.touchScrollQuarters = speed
                        },
                        modifier = Modifier.padding(
                            horizontal = DesignTokens.Layout.GUTTER_DP.dp,
                            vertical = DesignTokens.Space.SM_DP.dp,
                        ),
                    )
                }
                if (list != null && clipboardPasteAvailable(list) && ClipboardWire.hostTakes(list.clipboard)) {
                    KitDivider()
                    AndroidView(factory = {
                        clipboardShareSwitch("Share clipboard with the Mac", context.viewerPalette(), showLabel = true) {
                            dialog.dismiss()
                        }
                    })
                    if (viewerStore.shareClipboard) KitListRow("Paste from Device", onClick = { runAndClose(onPaste) })
                    KitListRow("Text only", detail = "Nothing is read from this device’s clipboard until you paste.")
                }
            },
            network = { if (network != null) SettingsNetwork(network, dialog::dismiss) },
        )
        settingsDialog = dialog
        updateClipboardChipTimer()
        dialog.setOnDismissListener {
            (accessory.parent as? FrameLayout)?.removeView(accessory)
            if (settingsDialog === dialog) settingsDialog = null
            refreshClipboardChip()
        }
        dialog.show()
    }

    private fun setKeyboardWindowFit(enabled: Boolean) {
        val before = if (imeVisible) panelSizeDp() else null
        fitWindowAboveKeyboard = enabled
        if (before != null) {
            if (usesLiveWindowViewport()) {
                keyboardViewport = before
                requestLayout()
            } else if (panelSizeDp() != before) {
                onViewportChanged()
            }
        }
    }

    private fun scrollStep(dy: Double) {
        val room = displayedPicture.visible.toRectF()
        val point = if (showCursor()) cursorModel.x to cursorModel.y
                    else normalized(room.centerX(), room.centerY(), false) ?: return
        send(Input.scroll(point.first, point.second, 0.0, dy))
    }

    internal fun onWindowFeature(feature: FoldingFeature?) {
        windowFeature = feature
        receivedWindowFeature = true
        refreshFold()
    }

    internal fun refreshFold() {
        if (!receivedWindowFeature || width <= 0 || height <= 0) return
        val hinge = FoldWatch.hingeIn(this, windowFeature)
        val terminalLayout = FoldPosture.layout(width, streamWindowHeight, hinge)
        // A flat continuous crease can still behave like one direct-touch surface.
        // A half-open hinge separates the live picture and controls even with Trackpad off.
        val trackpad = if (viewerMirrorMode) trackpadVisible() else trackpadMode
        val layout = if (!wholeHost && !trackpad && hinge?.halfOpen != true) {
            FoldPosture.layout(width, streamWindowHeight, hinge, directTouch = true)
        } else terminalLayout
        val terminalChanged = terminalFoldLayout != terminalLayout
        terminalFoldLayout = terminalLayout
        val pictureChanged = foldLayout != layout
        if (!pictureChanged && !terminalChanged && bar.visibility == VISIBLE) return
        val before = if (pictureChanged && width > 0) panelSizeDp() else null
        foldLayout = layout
        bar.visibility = VISIBLE
        updateChrome()
        // FoldWatch can report the pages from our own layout callback, before the first draw.
        if (terminalChanged && width > 0 && height > 0) positionFoldChrome()
        if (!pictureChanged) post { onViewportChanged() }
        requestLayout()
        invalidate()
        if (before != null && panelSizeDp() != before) onViewportChanged()
    }

    private fun updateChrome() {
        val terminal = composerOpen && allowsText && field.pin == null
        val open = if (composerOpen) VISIBLE else GONE
        editorBackdrop.visibility = open
        chrome.visibility = open
        returnButton.visibility = if (terminal) VISIBLE else GONE
        keyRowScroll.visibility = returnButton.visibility
        controlC.visibility = returnButton.visibility
        rejection.visibility = if (composerOpen && !rejection.text.isNullOrEmpty()) VISIBLE else GONE
        bar.importantForAccessibility = if (composerOpen) IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
                                        else IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    private fun syncFieldChrome() {
        editorTitle.text = "Terminal input"
        chrome.accessibilityPaneTitle = editorTitle.text
        editorHelp.text = "Type or dictate one line. Send Text adds it to the terminal. Return submits it."
        val terminalDraft = Composer.assess(draft.text)
        sendButton.isEnabled = allowsText && draft.text.isNotEmpty() && terminalDraft is Composer.Assessment.Ok
        returnButton.isEnabled = draft.text.isEmpty()
        composer.contentDescription = "Terminal text"
        val terminalNotice = (terminalDraft as? Composer.Assessment.Rejected)?.reason?.takeIf { draft.text.isNotEmpty() }
        showRejection(terminalNotice)
    }

    private fun setComposerText(value: String) {
        writingComposer = true
        composer.setText(value)
        composer.setSelection(composer.text?.length ?: 0)
        writingComposer = false
    }

    private fun focusComposer() {
        if (!canCompose()) return
        composerOpen = true
        updateChrome()
        requestLayout()
        composer.requestFocus()
        composer.post { if (composerOpen && composer.hasFocus()) showNativeKeyboard(composer) }
    }

    fun dismissComposer(): Boolean {
        if (!composerOpen) return false
        composerOpen = false
        hideComposerKeyboard()
        clearLatches()
        updateChrome()
        requestLayout()
        return true
    }

    fun stopGestures() {
        if (viewerMirrorMode) cancelMirrorInput(notify = true) else touch.cancelGesture()
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        clipboardAccessibility?.addTouchExplorationStateChangeListener(clipboardTouchExploration)
        refreshClipboardChip()
    }

    override fun onDetachedFromWindow() {
        clipboardAccessibility?.removeTouchExplorationStateChangeListener(clipboardTouchExploration)
        clearPendingScopedSwitch()
        updateWindowTabs()
        stopGestures()
        dismissTerminalKeyboard()
        dismissScopedKeyboard()
        controlsMenu?.dismiss()
        mirrorDisplayPicker?.dismiss()
        mirrorSpacePicker?.dismiss()
        settingsDialog?.dismiss()
        viewerModeSheet?.dialog?.dismiss()
        viewerModeFade?.cancel()
        stopTapRipple()
        disarmPillTuck()
        cancelStreamTuckHold()
        clearInlineField()
        dismissComposer()
        hideClipboardChip()
        clipboardOffCard?.visibility = GONE
        super.onDetachedFromWindow()
    }

    private fun hideComposerKeyboard() {
        composer.windowToken?.let { context.getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(it, 0) }
        composer.clearFocus()
    }

    private fun showRejection(text: String?) {
        rejection.text = text ?: ""
        if (field.pin == null) draft.rejection = text
        updateChrome()
    }

    private fun sendDraft() {
        draft.text = composer.text?.toString() ?: ""
        if (!canCompose()) {
            showRejection(if (wholeHost) "This Mac is not taking text." else "This window is not taking typed text.")
            return
        }
        val events = draft.send()
        if (draft.rejection != null) {
            showRejection(draft.rejection)
            return
        }
        showRejection(null)
        if (events.isEmpty()) return
        events.forEach { send(it) }
        setComposerText("")
        syncFieldChrome()
    }

    /** HID Return, down then up. Not used while a shared text field is granted. */
    private fun sendEnter() {
        if (field.pin != null || !allowsText) return
        Composer.enterEvents().forEach { send(it) }
    }

    fun setVideoSize(w: Int, h: Int) {
        if (w <= 0 || h <= 0) return
        status.visibility = GONE
        waitSpinner.visibility = GONE
        if (w == videoW && h == videoH) return
        videoW = w; videoH = h
        surface.holder.setFixedSize(w, h)
        resetZoom()
        touch.refitPicture()
        refreshClipboardChip()
    }

    private fun picturePane() = foldLayout.picture.takeIf {
        foldLayout.pose != FoldPose.FULL && it.width > 0 && it.height > 0
    } ?: PixelRect(0, 0, width, streamWindowHeight)

    private fun liveBottom() = StreamPicture.liveBottom(height, streamWindowHeight, systemBottom, imeBottom)

    private fun pictureSlot(): PixelRect {
        val safe = PixelRect(safeLeft, safeTop, width - safeRight, liveBottom())
        val chrome = chromeView()
        val held = streamTuckHold
        val barRect = if (held != null && held.width > 0) held else PixelRect(chrome.left, chrome.top, chrome.right, chrome.bottom)
        return StreamPicture.usableSlot(picturePane(), safe, barRect, controlBand(), terminalKeysBounds)
    }

    private fun modalWorkspace(preferTabletopPicture: Boolean = false): PixelRect {
        val safe = PixelRect(safeLeft, safeTop, width - safeRight, liveBottom())
        if (preferTabletopPicture && terminalFoldLayout.pose == FoldPose.TABLETOP) {
            // Terminal's header, transcript and key row share the upper page, above the IME.
            terminalFoldLayout.clearPanes(safe)
                .firstOrNull { it.bottom <= terminalFoldLayout.picture.bottom }?.let { return it }
        }
        return terminalFoldLayout.largestPane(safe)
    }

    /** Keep the picker on the tabletop controls page when it fits above the IME. */
    internal fun pickerDialogPane(): PixelRect? {
        if (terminalFoldLayout.pose == FoldPose.FULL) return null
        return pickerPane(inline = false)
    }

    private fun pickerPane(inline: Boolean): PixelRect? {
        val safe = PixelRect(safeLeft, safeTop, width - safeRight, liveBottom())
        val clear = terminalFoldLayout.clearPanes(safe)
        val chrome = chromeView()
        val barRect = PixelRect(chrome.left, chrome.top, chrome.right, chrome.bottom)
        val panes = if (inline) clear.map { StreamPicture.usableSlot(it, safe, barRect, null, null) } else clear
        if (terminalFoldLayout.pose == FoldPose.TABLETOP) {
            return controlsPane(panes.asReversed(), minWidth = dp(DesignTokens.MinTarget.ANDROID),
                minHeight = dp(if (inline) 200 else 240))
        }
        return panes.maxByOrNull { it.width.toLong() * it.height }
    }

    private fun PixelRect.toRectF() = RectF(left.toFloat(), top.toFloat(), right.toFloat(), bottom.toFloat())

    private fun pictureRoom(): RectF = pictureSlot().toRectF()

    /** Software keyboard over a shared window or the full picture. The terminal keeps its own reflow. */
    private fun keyboardCropsPicture() = macTerminalPane == null &&
        (imeBottom > systemBottom || height < streamWindowHeight - systemBottom)

    private fun keyboardCrop(slot: PixelRect, fit: RectF = pictureFitRoom()): Boolean {
        if (!keyboardCropsPicture()) return false
        return slot.height <= fit.height()
    }

    private fun caretFraction(): Float? {
        inlinePosition()?.second?.toFloat()?.let { return it.coerceIn(0f, 1f) }
        val frame = focusedKeyboard.hint?.frame?.takeIf { it.valid && scopedInput != null } ?: return null
        return (frame.y + frame.height).toFloat().coerceIn(0f, 1f)
    }

    /** Full Screen Mirror keeps its Fill/Fit choice. A window share covers the slot ([PictureFill.windowShareScale]). */
    private fun pictureScale() = if (viewerMirrorMode) mirrorScale else PictureFill.windowShareScale

    private fun RectF.toBox() = PictureBox(left, top, right, bottom)

    /** The live slot under the pill, already clear of the keyboard. Layout refits when it changes. */
    private fun pictureFitRoom() = pictureRoom()

    private fun projectPicture(slot: PixelRect, applyKeyboardPan: Boolean = true): StreamPicture {
        if (keyboardCropsPicture() && videoW > 0 && videoH > 0 && slot.width > 0 && slot.height > 0) {
            // The keyboard's slot keeps the picture's own scale: a shared window is FIT at its minimum, so
            // it is not cropped just because the keyboard made the slot shorter. Mirror keeps its choice;
            // the whole-host Desktop and the other sources keep the full slot width.
            val fitted = KeyboardPicture.open(
                slot.toRectF().toBox(), videoW, videoH, caretFraction(),
                KeyboardPicture.scale(viewerMirrorMode, mirrorScale, activeWindow() != null), zoom,
            )
            val base = PixelRect(fitted.left.toInt(), fitted.top.toInt(), fitted.right.toInt(), fitted.bottom.toInt())
            val picture = StreamPicture.place(base, slot, false, null, 0)
            return if (applyKeyboardPan && (keyboardPanX != 0f || keyboardPanY != 0f)) {
                picture.pan(slot, keyboardPanX, keyboardPanY)
            } else picture
        }
        val room = pictureFitRoom()
        val base = PictureFill.frame(room.toBox(), videoW, videoH, pictureScale(), zoom, panX, panY)
        val cropped = keyboardCrop(slot, room)
        // Leave room for the line being edited and its controls on either side of the tap.
        val focusedBottom = focusedKeyboard.hint?.frame?.takeIf { scopedInput != null }?.let { it.y + it.height }
        val picture = StreamPicture.place(base, slot, cropped,
            inlinePosition()?.second ?: focusedBottom, dp(DesignTokens.MinTarget.ANDROID))
        return if (cropped && applyKeyboardPan && (keyboardPanX != 0f || keyboardPanY != 0f)) {
            picture.pan(slot, keyboardPanX, keyboardPanY)
        } else picture
    }

    private fun videoRect(): RectF = displayedPicture.frame.toRectF()

    /** The letterboxed, zoomed, panned picture. Divider hits use this same rectangle. */
    private fun videoBox(): ScopedPointer.Box {
        val v = videoRect()
        return ScopedPointer.Box(v.left.toDouble(), v.top.toDouble(), v.right.toDouble(), v.bottom.toDouble())
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        super.onLayout(changed, l, t, r, b)
        positionFoldChrome()
        val slot = pictureSlot()
        macTerminalPane?.let { pane ->
            val workspace = modalWorkspace(preferTabletopPicture = true)
            pane.setPadding(workspace.left, workspace.top, width - workspace.right, height - workspace.bottom)
            pane.measure(MeasureSpec.makeMeasureSpec(width, MeasureSpec.EXACTLY),
                MeasureSpec.makeMeasureSpec(height, MeasureSpec.EXACTLY))
            pane.layout(0, 0, width, height)
            if (!viewerModeLandingVisible && !signInOpen) pane.bringToFront()
        }
        if (!keyboardCrop(slot)) resetKeyboardPan()
        clampPan(slot)
        if (!wholeHost && slot != displayedSlot) touch.cancelGesture()
        displayedSlot = slot
        laidOutTerminalPicture = canOpenTerminalKeyboard()
        if (laidOutTerminalPicture) post { onViewportChanged() }
        val picture = projectPicture(slot)
        if (!wholeHost && picture != displayedPicture) touch.pictureChangedUnderTap()
        displayedPicture = picture
        displayedPanShare = panShare()
        touch.updatePanActions()
        val rect = displayedPicture.frame
        if (surface.left != rect.left || surface.top != rect.top || surface.width != rect.width || surface.height != rect.height) {
            surface.measure(MeasureSpec.makeMeasureSpec(rect.width, MeasureSpec.EXACTLY),
                MeasureSpec.makeMeasureSpec(rect.height, MeasureSpec.EXACTLY))
            surface.layout(rect.left, rect.top, rect.right, rect.bottom)
        }
        positionDock(slot)
        positionInlineUi(videoRect(), slot.toRectF())
        positionSliderPanel(slot.toRectF())
        terminalInput?.let { input ->
            if (slot.width > 0 && slot.height > 0) input.layout(slot.left, slot.top, slot.left + 1, slot.top + 1)
        }
        scopedInput?.let { input ->
            if (slot.width > 0 && slot.height > 0) input.layout(slot.left, slot.top, slot.left + 1, slot.top + 1)
        }
        positionStatus()
        positionPadHint()
        positionTransferBanner()
        positionClipboardChip()
        positionFitControl(slot)
        invalidate()
        if (mirrorViewerHidden) {
            layoutModalCover(hiddenMirrorCover, modalWorkspace())
            hiddenMirrorCover.bringToFront()
        }
        if (viewerModeLandingVisible || signInSlot.visibility == VISIBLE) {
            val pane = modalWorkspace()
            if (viewerModeLandingVisible) {
                val inset = (pane.width - dp(480)).coerceAtLeast(0) / 2
                layoutModalCover(viewerModeLanding, pane.copy(left = pane.left + inset, right = pane.right - inset))
            }
            if (signInSlot.visibility == VISIBLE) {
                layoutModalCover(signInSlot, pane)
                signInSlot.bringToFront()
            } else viewerModeLanding.bringToFront()
        }
        if (usesLiveWindowViewport()) {
            val viewport = fitPicture()?.let { it.widthDp to it.heightDp }
            if (viewport != null && viewport != keyboardViewport) {
                keyboardViewport = viewport
                onViewportChanged()
            }
        }
    }

    private fun layoutModalCover(cover: FrameLayout, pane: PixelRect) {
        cover.setPadding(pane.left, pane.top, width - pane.right, height - pane.bottom)
        cover.measure(MeasureSpec.makeMeasureSpec(width, MeasureSpec.EXACTLY),
            MeasureSpec.makeMeasureSpec(height, MeasureSpec.EXACTLY))
        cover.layout(0, 0, width, height)
    }

    private fun positionInlineUi(video: RectF, room: RectF) {
        if (room.isEmpty) return
        (inlineInput ?: fieldInput)?.let { input ->
            val anchor = inlinePosition()
            val x = (video.left + (anchor?.first ?: 0.5) * video.width()).toInt()
                .coerceIn(room.left.toInt(), room.right.toInt() - 1)
            val y = (video.top + (anchor?.second ?: 1.0) * video.height()).toInt()
                .coerceIn(room.top.toInt(), room.bottom.toInt() - 1)
            input.layout(x, y, x + 1, y + 1)
        }
        if (inlineNotice.visibility != VISIBLE) return
        val inset = dp(DesignTokens.Space.SM_DP)
        val maximum = (room.width().toInt() - 2 * inset).coerceAtLeast(0)
        inlineNotice.measure(MeasureSpec.makeMeasureSpec(maximum, MeasureSpec.AT_MOST),
            MeasureSpec.makeMeasureSpec(room.height().toInt(), MeasureSpec.AT_MOST))
        val x = room.centerX().toInt() - inlineNotice.measuredWidth / 2
        val y = (room.bottom.toInt() - inlineNotice.measuredHeight - inset).coerceAtLeast(room.top.toInt())
        inlineNotice.layout(x, y, x + inlineNotice.measuredWidth, y + inlineNotice.measuredHeight)
    }

    /** The adjustment sits at the bottom of the picture's room, above any inline notice, at most 360 dp wide. */
    private fun positionSliderPanel(room: RectF) {
        if (!sliderPanel.isShowing || room.isEmpty) return
        val inset = dp(DesignTokens.Space.SM_DP)
        val width = minOf(room.width().toInt() - 2 * inset, dp(360)).coerceAtLeast(0)
        sliderPanel.measure(MeasureSpec.makeMeasureSpec(width, MeasureSpec.EXACTLY),
            MeasureSpec.makeMeasureSpec(room.height().toInt(), MeasureSpec.AT_MOST))
        val bottom = if (inlineNotice.visibility == VISIBLE) inlineNotice.top - inset else room.bottom.toInt() - inset
        val x = room.centerX().toInt() - width / 2
        val y = (bottom - sliderPanel.measuredHeight).coerceAtLeast(room.top.toInt())
        sliderPanel.layout(x, y, x + width, y + sliderPanel.measuredHeight)
    }

    private fun positionFoldChrome() {
        val controls = foldLayout.controls
        val safeBottom = liveBottom()
        val safe = PixelRect(safeLeft, safeTop, width - safeRight, safeBottom)
        val keyStrip = if (terminalImeShowing()) when {
            mirrorInput?.hasFocus() == true && canSendMirrorInput() -> mirrorKeys
            terminalInput?.hasFocus() == true && canOpenTerminalKeyboard() -> terminalKeys
            else -> null
        } else null
        val target = dp(DesignTokens.MinTarget.ANDROID)
        val keysHeight = target + 2 * dp(DesignTokens.Space.XS_DP)
        val verticalGap = dp(DesignTokens.Space.SM_DP)
        val controlsKeys = if (keyStrip != null && controls != null) {
            StreamPicture.terminalKeyStrip(controls, safe, null, keysHeight, target, verticalGap)
        } else null
        val minimum = dp(if (composerOpen) 196 else 72) + (controlsKeys?.height ?: 0)
        // The bar needs its 48 dp target plus the toolbar's own 4 dp padding on each side.
        val barHeightNeeded = target + 2 * dp(DesignTokens.Space.XS_DP)
        // The terminal keys can sit next to the IME even if the app bar must move across the hinge.
        var pane = when {
            viewerMirrorMode && terminalFoldLayout.pose == FoldPose.TABLETOP -> terminalFoldLayout.controls
            viewerMirrorMode && terminalFoldLayout.pose == FoldPose.BOOK ->
                headerPages(safe, terminalFoldLayout, layoutDirection == View.LAYOUT_DIRECTION_RTL).maxByOrNull { it.width }
            else -> headerPane(safe, minimum)
        }
        // A pane too short for the bar cannot make Disconnect tappable. Use the largest pane instead,
        // which does not change the hinge split itself.
        if (viewerMirrorMode && pane != null &&
            min(safeBottom, pane.bottom) - max(safeTop, pane.top) < barHeightNeeded) {
            pane = terminalFoldLayout.clearPanes(safe).maxByOrNull { it.height } ?: pane
        }
        chromeInPicture = if (viewerMirrorMode) pane?.overlaps(foldLayout.picture) == true else true
        val availableLeft = max(safeLeft, pane?.left ?: 0)
        val availableRight = min(width - safeRight, pane?.right ?: width)
        val toolbarInset = if (viewerMirrorMode) {
            ((availableRight - availableLeft - dp(420)) / 2)
                .coerceAtLeast(dp(DesignTokens.Space.SM_DP))
        } else 0
        val paneLeft = availableLeft + toolbarInset
        val paneRight = availableRight - toolbarInset
        val paneTop = max(safeTop, pane?.top ?: 0)
        val paneBottom = min(safeBottom, pane?.bottom ?: height)
        val room = (paneBottom - paneTop).coerceAtLeast(0)
        // The gaps are decoration: give them up before the bar loses any of its target.
        val gap = if (viewerMirrorMode) {
            minOf(verticalGap, ((room - barHeightNeeded) / 2).coerceAtLeast(0))
        } else verticalGap
        val top = paneTop + gap
        val bottom = paneBottom - gap
        val barRect = if (!viewerMirrorMode) {
            // The Mirror branch is the only other caller. Restore the pill before it is measured.
            configureMirrorHeader(false)
            placeSessionPill()
        } else if (paneRight > paneLeft && bottom - top > 0) {
            configureMirrorHeader(true)
            // Slot widths and relative margins can change while the actual bar bounds stay identical.
            bar.forceLayout()
            val barHeight = barHeightNeeded.coerceAtMost(bottom - top)
            measureChrome(bar, paneRight - paneLeft, barHeight)
            bar.layout(paneLeft, top, paneRight, top + barHeight)
            PixelRect(bar.left, bar.top, bar.right, bar.bottom)
        } else {
            bar.layout(0, 0, 0, 0)
            null
        }
        val keys = if (keyStrip != null) {
            val panes = if (keyStrip === mirrorKeys && terminalFoldLayout.pose == FoldPose.TABLETOP)
                listOfNotNull(terminalFoldLayout.controls) else dockPanes()
            panes.firstNotNullOfOrNull { StreamPicture.terminalKeyStrip(it, safe, barRect, keysHeight, target, verticalGap) }
        } else null
        terminalKeysBounds = keys
        positionStrip(terminalKeys, keys.takeIf { keyStrip === terminalKeys })
        positionStrip(mirrorKeys, keys.takeIf { keyStrip === mirrorKeys })
        if (composerOpen && barRect != null) {
            val editor = terminalFoldLayout.largestPane(PixelRect(paneLeft, top, paneRight, bottom))
            val editorTop = if (barRect.overlaps(editor)) max(editor.top, barRect.bottom) else editor.top
            val (railWidth, offset) = DiscoveryStyle.column(editor.width, resources.displayMetrics.density)
            val editorWidth = min(railWidth, dp(560))
            val editorLeft = editor.left + offset + (railWidth - editorWidth) / 2
            measureChrome(chrome, editorWidth, editor.bottom - editorTop)
            chrome.layout(editorLeft, editor.bottom - chrome.measuredHeight, editorLeft + editorWidth, editor.bottom)
        }
    }

    private fun positionStrip(strip: View, bounds: PixelRect?) {
        strip.visibility = if (bounds == null) GONE else VISIBLE
        if (bounds == null) return
        strip.measure(MeasureSpec.makeMeasureSpec(bounds.width, MeasureSpec.EXACTLY),
            MeasureSpec.makeMeasureSpec(bounds.height, MeasureSpec.EXACTLY))
        strip.layout(bounds.left, bounds.top, bounds.right, bounds.bottom)
    }

    private fun measureChrome(view: View, width: Int, height: Int) {
        view.measure(MeasureSpec.makeMeasureSpec(width, MeasureSpec.EXACTLY),
            MeasureSpec.makeMeasureSpec(height.coerceAtLeast(0), MeasureSpec.AT_MOST))
    }

    /**
     * Docks one wrap-content transfer card in the safe pane: above the bottom inset and the
     * keyboard, off a book or tabletop hinge. The picture slot is unchanged. Touches outside the
     * card fall through. Terminal, secure sign-in, and the locked wait hide it from drawing and
     * from accessibility.
     */
    internal fun setTransferBanner(view: View?) {
        if (transferBanner === view) {
            requestLayout()
            return
        }
        transferBanner?.let { removeView(it) }
        transferBanner = view
        if (view == null) {
            syncTransferInset(0)
            requestLayout()
            refreshClipboardChip()
            return
        }
        (view.parent as? ViewGroup)?.removeView(view)
        view.isClickable = true
        view.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        val params = LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT)
        val sign = indexOfChild(signInSlot)
        if (sign >= 0) addView(view, sign, params) else addView(view, params)
        requestLayout()
        refreshClipboardChip()
    }

    private fun dockPanes(): List<PixelRect> {
        val safe = PixelRect(safeLeft, safeTop, width - safeRight, liveBottom())
        val pages = terminalFoldLayout.clearPanes(safe)
        return if (terminalFoldLayout.pose == FoldPose.TABLETOP || !chromeInPicture) pages.asReversed() else pages
    }

    private fun transferSuppressed() =
        viewerModeLandingVisible || macTerminalPane != null || signInOpen || (waiting && hostList?.locked == true)

    /** The stream bar, its handle and switcher, the Dock and the key strips laid out in [pane]. */
    private fun transferObstacles(pane: PixelRect): List<PixelRect> =
        listOf(bar, pillHandle, switcherPanel, dockBar, dockGrip, terminalKeys, mirrorKeys)
            .filter { it.visibility == VISIBLE && it.width > 0 && it.height > 0 }
            .map { PixelRect(it.left, it.top, it.right, it.bottom) }
            .filter { it.left < pane.right && it.right > pane.left && it.top < pane.bottom && it.bottom > pane.top }

    private fun positionTransferBanner() {
        val banner = transferBanner ?: return
        val gutter = dp(DesignTokens.Layout.GUTTER_DP)
        if (!transferSuppressed()) for (pane in dockPanes()) {
            val contentWidth = minOf(pane.width - 2 * gutter, dp(420))
            if (contentWidth <= 0) continue
            val keysTop = terminalKeysBounds?.takeIf { terminalKeys.visibility == VISIBLE && it.overlaps(pane) }?.top
            val composerTop = if (composerOpen && chrome.visibility == VISIBLE &&
                chrome.left < pane.right && chrome.right > pane.left &&
                chrome.top < pane.bottom && chrome.bottom > pane.top) chrome.top else null
            val left = pane.left + (pane.width - contentWidth) / 2
            val right = left + contentWidth
            // Never over the stream bar, the Dock or a key strip: stand on whatever is docked low in this pane.
            val obstacles = transferObstacles(pane).filter { it.left < right && it.right > left }
            val floor = obstacles.filter { it.top > pane.top + pane.height / 2 }.minOfOrNull { it.top }
            val bottom = minOf(pane.bottom, keysTop ?: pane.bottom, composerTop ?: pane.bottom, floor ?: pane.bottom) - gutter
            banner.measure(MeasureSpec.makeMeasureSpec(contentWidth, MeasureSpec.EXACTLY),
                MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED))
            val top = bottom - banner.measuredHeight
            if (top < pane.top) continue
            if (obstacles.any { it.top < bottom && it.bottom > top }) continue
            banner.visibility = VISIBLE
            banner.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
            banner.layout(left, top, right, bottom)
            val overlapsList = inlineListShowing() && top < waitBox.bottom && bottom > waitBox.top &&
                left < waitBox.right && right > waitBox.left
            syncTransferInset(if (overlapsList) waitBox.bottom - top else 0)
            return
        }
        banner.visibility = INVISIBLE
        banner.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        banner.layout(0, 0, 0, 0)
        syncTransferInset(0)
    }

    /** Keeps the last inline app row above the card. The picture size stays the one already fitted. */
    private fun syncTransferInset(inset: Int) {
        if (inlinePicker.paddingBottom == inset) return
        inlinePicker.setPadding(0, 0, 0, inset)
    }

    private fun clipboardPasteAvailable(list: WindowList): Boolean {
        val choices = viewerModeChoices
        val active = if (choices == null) ViewerMode.WINDOWS else choices.active
        return fieldForeground && !mirrorViewerHidden && hasPicture() &&
            permitsAppWindowInput(active, list, choices?.pending != null, negotiated = list.viewerModes != null)
    }

    private fun clipboardShareSwitch(
        label: String,
        palette: DesignTokens.Palette,
        showLabel: Boolean = false,
        afterChange: () -> Unit = {},
    ) =
        GalaxyClipboardSwitch(context, label, viewerStore.shareClipboard, showLabel, palette) { enabled ->
            if (changeClipboardShare(enabled)) afterChange()
            viewerStore.shareClipboard
        }

    private fun changeClipboardShare(enabled: Boolean): Boolean {
        val list = hostList ?: return false
        if (!clipboardPasteAvailable(list) || transferSuppressed() || !ClipboardWire.hostTakes(list.clipboard)) {
            return false
        }
        viewerStore.shareClipboard = enabled
        if (enabled) {
            clipboardChipOffered = null
            clipboardChipHandled = null
        }
        onClipboardShareChanged(enabled)
        refreshClipboardChip()
        return true
    }

    private fun refreshClipboardChip() {
        val list = hostList
        val generation = list?.clipboard
        val available = list != null && ClipboardWire.hostTakes(generation) && clipboardPasteAvailable(list) &&
            !transferSuppressed() && !inlineListShowing() && transferBanner == null
        if (available && !viewerStore.shareClipboard && clipboardOffCard == null) {
            val shareSwitch = clipboardShareSwitch("Share clipboard", palette = context.viewerPalette())
            clipboardOffCard = GalaxyClipboardOffCard(context, shareSwitch).also {
                addView(it, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
            }
        }
        if (viewerStore.shareClipboard) {
            clipboardOffCard?.let(::removeView)
            clipboardOffCard = null
        }
        clipboardOffCard?.visibility = if (available && !viewerStore.shareClipboard) VISIBLE else GONE
        if (!available || generation == null || !viewerStore.shareClipboard) {
            hideClipboardChip()
            return
        }
        if (clipboardChipLaunch != list.launchID) {
            clipboardChipLaunch = list.launchID
            clipboardChipOffered = null
            clipboardChipHandled = null
        }
        val key = "${list.launchID}:$generation"
        if (clipboardChipHandled != key && clipboardChipOffered == null) clipboardChipOffered = key
        if (clipboardChipOffered != key || clipboardChipHandled == key) {
            hideClipboardChip()
            return
        }
        showClipboardChip(list)
    }

    private fun showClipboardChip(list: WindowList) {
        val mac = SafeText.label(list.macName.orEmpty()).ifBlank { "Mac" }
        val rightAway = list.scopedWindow != true && viewerStore.pasteRightAway
        val subtitle = if (rightAway) "Where the cursor is." else "Then press ⌘V there."
        val signature = "$mac|$subtitle"
        if (clipboardChip == null || clipboardChipSignature != signature) {
            clipboardChip?.let { removeView(it) }
            clipboardChip = GalaxyClipboardChip(
                context, mac, subtitle,
                onPaste = { onPaste() },
                onDismiss = { dismissClipboardChip() },
            ).also {
                addView(it, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
            }
            clipboardChipSignature = signature
        }
        clipboardChip?.visibility = VISIBLE
        updateClipboardChipTimer()
        requestLayout()
    }

    private fun updateClipboardChipTimer() {
        if (clipboardChip?.visibility != VISIBLE || settingsDialog != null ||
            clipboardAccessibility?.isTouchExplorationEnabled == true) {
            clipboardChipRun?.let { removeCallbacks(it) }
            clipboardChipRun = null
        } else if (clipboardChipRun == null) {
            val run = Runnable {
                clipboardChipHandled = clipboardChipOffered
                clipboardChipRun = null
                hideClipboardChip()
                requestLayout()
            }
            clipboardChipRun = run
            postDelayed(run, CLIPBOARD_CHIP_MS)
        }
    }

    private fun hideClipboardChip() {
        clipboardChipRun?.let { removeCallbacks(it) }
        clipboardChipRun = null
        clipboardChip?.visibility = GONE
    }

    private fun dismissClipboardChip() {
        clipboardChipHandled = clipboardChipOffered
        hideClipboardChip()
        requestLayout()
    }

    /** The chip in the iPhone's corner: sideways under the bar, else at the picture's bottom trailing. */
    private fun positionClipboardChip() {
        val chip = clipboardOffCard?.takeIf { it.visibility == VISIBLE } ?: clipboardChip ?: return
        if (chip.visibility != VISIBLE) return
        val pane = dockPanes().firstOrNull() ?: return
        val gutter = dp(DesignTokens.Layout.GUTTER_DP)
        val gap = dp(DesignTokens.Space.SM_DP)
        val maxWidth = minOf(pane.width - 2 * gutter, dp(SessionOverlay.CHIP_MAX_DP))
        if (maxWidth <= 0) {
            chip.visibility = INVISIBLE
            updateClipboardChipTimer()
            return
        }
        chip.measure(MeasureSpec.makeMeasureSpec(maxWidth, MeasureSpec.AT_MOST),
            MeasureSpec.makeMeasureSpec(pane.height, MeasureSpec.AT_MOST))
        fun rect(view: View?): PixelRect? = view?.takeIf { it.visibility == VISIBLE && it.width > 0 && it.height > 0 }
            ?.let { PixelRect(it.left, it.top, it.right, it.bottom) }
        val obstacles = listOf(bar, pillHandle, switcherPanel, dockBar, dockGrip, terminalKeys, mirrorKeys, chrome)
            .filter { it.visibility == VISIBLE && it.width > 0 && it.height > 0 }
            .map { PixelRect(it.left, it.top, it.right, it.bottom) }
        val low = obstacles.filter { it.top >= pane.top + pane.height / 2 }.minByOrNull { it.top }
        val corner = SessionOverlay.chipCorner(landscape = width > height, linkLineShown = false)
        val placed = SessionOverlay.chip(pane, rect(bar), low, corner,
            chip.measuredWidth, chip.measuredHeight, gutter, gap,
            rightToLeft = layoutDirection == LAYOUT_DIRECTION_RTL, maxWidth = maxWidth)
        if (placed == null) {
            chip.visibility = INVISIBLE
            updateClipboardChipTimer()
            chip.layout(0, 0, 0, 0)
            return
        }
        chip.layout(placed.left, placed.top, placed.right, placed.bottom)
    }

    /**
     * Fit at the picture's bottom-leading corner, above whatever is docked low in the slot, while the
     * shared window is zoomed or panned. Hidden once the picture is back at its aspect fit.
     */
    private fun positionFitControl(slot: PixelRect) {
        if (!sharedWindowOffFit()) {
            fitButton.visibility = GONE
            fitButton.layout(0, 0, 0, 0)
            return
        }
        val gutter = dp(DesignTokens.Layout.GUTTER_DP)
        val gap = dp(DesignTokens.Space.SM_DP)
        val maxWidth = slot.width - 2 * gutter
        if (maxWidth <= 0 || slot.height <= 0) {
            fitButton.visibility = GONE
            fitButton.layout(0, 0, 0, 0)
            return
        }
        fitButton.measure(MeasureSpec.makeMeasureSpec(maxWidth, MeasureSpec.AT_MOST),
            MeasureSpec.makeMeasureSpec(slot.height, MeasureSpec.AT_MOST))
        val left = slot.left + gutter
        val right = left + fitButton.measuredWidth
        val obstacles = listOfNotNull(
            bar, pillHandle, switcherPanel, dockBar, dockGrip, terminalKeys, mirrorKeys, chrome,
            sliderPanel, clipboardOffCard, clipboardChip, transferBanner,
        ).filter { it.visibility == VISIBLE && it.width > 0 && it.height > 0 && it.left < right && it.right > left }
            .map { PixelRect(it.left, it.top, it.right, it.bottom) }
        val middle = slot.top + slot.height / 2
        val floor = minOf(slot.bottom, obstacles.filter { it.top >= middle }.minOfOrNull { it.top } ?: slot.bottom)
        val bottom = floor - gap
        val top = bottom - fitButton.measuredHeight
        if (fitButton.measuredWidth <= 0 || fitButton.measuredHeight <= 0 || top < slot.top) {
            fitButton.visibility = GONE
            fitButton.layout(0, 0, 0, 0)
            return
        }
        fitButton.visibility = VISIBLE
        fitButton.layout(left, top, right, bottom)
    }

    private fun positionStatus() {
        val room = pictureSlot()
        if (waitBox.visibility == VISIBLE) {
            val list = inlineListShowing()
            val bounds = if (list) pickerPane(inline = true) ?: room else room
            val pane = if (list) bounds else terminalFoldLayout.largestPane(bounds)
            val x = minOf(pane.width / 4, dp(if (list) DesignTokens.Layout.GUTTER_DP else DesignTokens.Layout.WINDOW_PADDING_DP))
            val y = minOf(pane.height / 4, dp(if (list) DesignTokens.Space.SM_DP else DesignTokens.Layout.WINDOW_PADDING_DP))
            waitBox.setPadding(pane.left - bounds.left + x, pane.top - bounds.top + y,
                bounds.right - pane.right + x, bounds.bottom - pane.bottom + y)
            waitBox.gravity = if (list) Gravity.TOP or Gravity.CENTER_HORIZONTAL else Gravity.CENTER
            waitBox.measure(MeasureSpec.makeMeasureSpec(bounds.width, MeasureSpec.EXACTLY),
                MeasureSpec.makeMeasureSpec(bounds.height, MeasureSpec.EXACTLY))
            waitBox.layout(bounds.left, bounds.top, bounds.right, bounds.bottom)
        } else if (status.visibility == VISIBLE) {
            status.measure(MeasureSpec.makeMeasureSpec(room.width, MeasureSpec.AT_MOST),
                MeasureSpec.makeMeasureSpec(room.height, MeasureSpec.AT_MOST))
            // C13: spinner, then the callout, centred together.
            val spin = if (waitSpinner.visibility == VISIBLE) dp(DesignTokens.Layout.ICON_SLOT_DP) else 0
            val gap = if (spin > 0) dp(DesignTokens.Space.SM_DP) else 0
            val stack = spin + gap + status.measuredHeight
            val top = room.top + room.height / 2 - stack / 2
            if (spin > 0) {
                waitSpinner.measure(MeasureSpec.makeMeasureSpec(spin, MeasureSpec.EXACTLY),
                    MeasureSpec.makeMeasureSpec(spin, MeasureSpec.EXACTLY))
                val spinLeft = room.left + room.width / 2 - spin / 2
                waitSpinner.layout(spinLeft, top, spinLeft + spin, top + spin)
            }
            val left = room.left + room.width / 2 - status.measuredWidth / 2
            val textTop = top + spin + gap
            status.layout(left, textTop, left + status.measuredWidth, textTop + status.measuredHeight)
        }
    }

    private fun positionPadHint() {
        val band = controlBand()
        displayedPad = band
        if (band == null) {
            padHint.visibility = GONE
            padHint.layout(0, 0, 0, 0)
            return
        }
        padHint.visibility = VISIBLE
        padHint.measure(MeasureSpec.makeMeasureSpec(band.width, MeasureSpec.EXACTLY),
            MeasureSpec.makeMeasureSpec(band.height, MeasureSpec.EXACTLY))
        padHint.layout(band.left, band.top, band.right, band.bottom)
    }

    /** The on-screen trackpad. It follows the keyboard so the pad stays reachable. */
    private fun controlBand(): PixelRect? = trackpadBand(keyboardClosed = false)

    /**
     * [keyboardClosed] measures the pad as it sits with the software keyboard hidden.
     * The host fit uses that rect. The live pad may move or disappear while the keyboard is open,
     * and that must not change the size sent to the Mac.
     */
    private fun trackpadBand(keyboardClosed: Boolean): PixelRect? {
        if ((!keyboardClosed && composerOpen) || !trackpadVisible()) return null
        val windowHeight = streamWindowHeight
        val c = foldLayout.controls
        val safeBottom = if (keyboardClosed) windowHeight - systemBottom else {
            terminalKeysBounds?.takeIf { c == null || it.overlaps(c) }?.top ?: liveBottom()
        }
        if (c == null) {
            val gap = dp(DesignTokens.Space.SM_DP)
            val bottom = safeBottom - gap
            val requestedHeight = (windowHeight * 0.2f).toInt().coerceIn(dp(84), dp(150))
            val picture = picturePane()
            val chrome = chromeView()
            val floor = if (keyboardClosed) hostChromeCut(picture) else chrome.bottom
            val top = (bottom - requestedHeight).coerceAtLeast(floor + gap)
            val left = if (keyboardClosed || !viewerMirrorMode) safeLeft else bar.left
            val right = if (keyboardClosed || !viewerMirrorMode) width - safeRight else bar.right
            if (bottom - top < dp(DesignTokens.MinTarget.ANDROID) || right <= left) return null
            return PixelRect(left, top, right, bottom)
        }
        val moved = if (keyboardClosed) hostHeaderPane()?.overlaps(foldLayout.picture) == true else chromeInPicture
        val barBottom = if (keyboardClosed) hostBarRect().bottom else chromeView().bottom
        val top = if (moved) c.top else max(c.top, barBottom)
        val bottom = min(c.bottom, safeBottom)
        val left = max(c.left, safeLeft)
        val right = min(c.right, width - safeRight)
        if (right <= left || bottom - top < dp(48)) return null
        return PixelRect(left, top, right, bottom)
    }

    private fun headerPane(safe: PixelRect, minHeight: Int): PixelRect? {
        if (foldLayout.pose == FoldPose.FULL) return null
        val width = 2 * dp(DesignTokens.Space.MD_DP) + dp(DesignTokens.Space.XS_DP) + dp(DesignTokens.MinTarget.ANDROID)
        return controlsPane(foldLayout.clearPanes(safe).asReversed(), width, minHeight)
    }

    private fun hostHeaderPane() = headerPane(
        PixelRect(safeLeft, safeTop, width - safeRight, streamWindowHeight - systemBottom), dp(72))

    /** Where the app bar sits with the software keyboard closed. */
    private fun hostBarRect(): PixelRect {
        if (!viewerMirrorMode && width > 0) return sessionPillFrame(pillArea(closedKeyboard = true))
        val gap = dp(DesignTokens.Space.SM_DP)
        val pane = hostHeaderPane()
        val paneLeft = max(safeLeft, pane?.left ?: 0)
        val paneRight = min(width - safeRight, pane?.right ?: width).coerceAtLeast(paneLeft)
        val top = max(safeTop, pane?.top ?: 0) + gap
        // Measure the closed-keyboard header, even if the live header has moved across the hinge.
        val paneBottom = min(streamWindowHeight - systemBottom, pane?.bottom ?: streamWindowHeight)
        measureChrome(bar, paneRight - paneLeft, paneBottom - gap - top)
        return PixelRect(paneLeft, top, paneRight, top + bar.measuredHeight)
    }

    /**
     * The app bar's bottom where it covers the picture, ignoring a keyboard that has pushed the
     * bar onto the picture. A bar in the other fold pane does not reduce the picture.
     */
    private fun hostChromeCut(picture: PixelRect): Int {
        val placed = hostBarRect()
        return if (placed.overlaps(picture)) placed.bottom else picture.top
    }

    private fun clampPan(slot: PixelRect) {
        val r = pictureFitRoom()
        val bounds = if (keyboardCrop(slot, r)) r else slot.toRectF()
        val (x, y) = PictureFill.clampPan(r.toBox(), bounds.toBox(), videoW, videoH, pictureScale(), zoom, panX, panY)
        panX = x
        panY = y
    }

    private fun panPicture(dx: Float, dy: Float, slot: PixelRect = pictureSlot()) {
        if (keyboardCrop(slot)) {
            val automatic = projectPicture(slot, applyKeyboardPan = false)
            val (x, y) = automatic.panOffset(slot, keyboardPanX, keyboardPanY)
            val (movedX, movedY) = automatic.panOffset(slot, x + dx, y + dy)
            keyboardPanX = movedX
            keyboardPanY = movedY
        } else {
            panX += dx
            panY += dy
            clampPan(slot)
        }
        requestLayout()
    }

    private fun panShare(): PanShare? {
        if (wholeHost || waiting || signInOpen || viewerModeLandingVisible) return null
        if (hasMirrorPicture()) return PanShare(fieldStamp, hostList?.launchID, Source.Desktop, mirrorControls?.display)
        val window = activeWindow() ?: return null
        return PanShare(fieldStamp, hostList?.launchID, Source.Window(window.id))
    }

    private fun resetZoom() {
        zoom = 1f; panX = 0f; panY = 0f
        resetKeyboardPan()
        requestLayout()
    }

    /** Zoom and both pans as they stand. The Fit control's test reads them. */
    internal val zoomAndPan: Triple<Float, Float, Float> get() = Triple(zoom, panX, panY)

    /** A shared window is off its fit while it is zoomed or panned: only then does the Fit control show. */
    private fun sharedWindowOffFit(): Boolean =
        !viewerMirrorMode && activeWindow() != null && macTerminalPane == null && !waiting &&
            !signInOpen && !viewerModeLandingVisible && !inlineListShowing() && !mirrorViewerHidden &&
            (zoom != 1f || panX != 0f || panY != 0f || keyboardPanX != 0f || keyboardPanY != 0f)

    /**
     * Fit: zoom back to 1 and centre the window. Only this phone's view changes; nothing goes to the Mac.
     * The Dock hides here, after the click has landed, so the chip kept its frame for the whole tap.
     */
    private fun fitSharedWindow() {
        touch.cancelGesture()
        resetZoom()
        fitButton.visibility = GONE
        setDockPresence(dockPresence.tappedOutside(dockClock()))
    }

    private fun resetKeyboardPan() {
        keyboardPanX = 0f
        keyboardPanY = 0f
    }

    private fun mirrorScaleLabel() = context.getString(
        if (mirrorScale == PictureScale.FILL) R.string.viewer_toolbar_fit else R.string.viewer_toolbar_fill)

    /** Fill and Fit swap with one tap. The picture starts whole in the new scale; a stroke in flight ends here. */
    private fun toggleMirrorScale() {
        if (!viewerMirrorMode) return
        touch.cancelGesture()
        mirrorScale = mirrorScale.toggled()
        onMirrorScaleChange(mirrorScale)
    }

    private fun changeZoom(factor: Float) {
        val room = displayedPicture.visible.toRectF()
        val focalX = room.centerX()
        val focalY = room.centerY()
        zoomPicture(zoom * factor, focalX, focalY, focalX, focalY)
    }

    internal fun zoomPicture(scale: Float, fromX: Float, fromY: Float, toX: Float, toY: Float) {
        val slot = pictureSlot()
        val before = projectPicture(slot).frame
        if (before.width <= 0 || before.height <= 0) return
        val x = (fromX - before.left) / before.width
        val y = (fromY - before.top) / before.height
        zoom = PictureFill.clampZoom(scale)
        val after = projectPicture(slot).frame
        panPicture(toX - (after.left + after.width * x), toY - (after.top + after.height * y), slot)
    }

    private fun normalized(x: Float, y: Float, clamped: Boolean): Pair<Double, Double>? =
        displayedPicture.point(x, y, clamped)

    private fun useRelative(x: Float, y: Float): Boolean {
        val band = displayedPad ?: return false
        return x >= band.left && x < band.right && y >= band.top && y < band.bottom
    }

    private fun trackpadVisible() = macTerminalPane == null && trackpadMode && hasPicture() && !waiting &&
        (!viewerMirrorMode || canSendMirrorInput())

    private fun toggleTrackpad() {
        val before = if (width > 0) panelSizeDp() else null
        trackpadMode = !trackpadMode
        if (viewerMirrorMode) refreshMirrorToolbar()
        onTrackpadChange(trackpadMode)
        if (!trackpadVisible()) clearLatches()
        requestLayout()
        invalidate()
        if (before != null && panelSizeDp() != before) onViewportChanged()
    }

    /** The trackpad dot, or the dot under a mouse or stylus. A finger tap draws a ripple. */
    private fun showCursor() = !waiting && hasPicture() && (!viewerMirrorMode || canSendMirrorInput()) &&
        (trackpadVisible() || precisePointer)

    private fun preciseTool(e: MotionEvent): Boolean {
        val index = e.actionIndex.coerceIn(0, (e.pointerCount - 1).coerceAtLeast(0))
        val tool = e.getToolType(index)
        if (tool == MotionEvent.TOOL_TYPE_MOUSE || tool == MotionEvent.TOOL_TYPE_STYLUS ||
            tool == MotionEvent.TOOL_TYPE_ERASER) return true
        val source = e.source
        return source and InputDevice.SOURCE_MOUSE == InputDevice.SOURCE_MOUSE ||
            source and InputDevice.SOURCE_STYLUS == InputDevice.SOURCE_STYLUS
    }

    override fun addChildrenForAccessibility(outChildren: ArrayList<View>) {
        when {
            mirrorViewerHidden -> hiddenMirrorCover.addChildrenForAccessibility(outChildren)
            signInOpen && (viewerModeLandingVisible || macTerminalPane != null) -> outChildren.add(signInSlot)
            viewerModeLandingVisible -> viewerModeLanding.addChildrenForAccessibility(outChildren)
            macTerminalPane != null -> macTerminalPane?.let(outChildren::add)
            else -> super.addChildrenForAccessibility(outChildren)
        }
    }

    override fun onRequestSendAccessibilityEvent(child: View, event: AccessibilityEvent): Boolean {
        if (mirrorViewerHidden && child !== hiddenMirrorCover) return false
        val modal = if (signInOpen) signInSlot else viewerModeLanding
        if (viewerModeLandingVisible && child !== modal) return false
        return super.onRequestSendAccessibilityEvent(child, event)
    }

    override fun addFocusables(views: ArrayList<View>, direction: Int, focusableMode: Int) {
        if (mirrorViewerHidden) {
            hiddenMirrorCover.addFocusables(views, direction, focusableMode)
        } else if (viewerModeLandingVisible) {
            val modal = if (signInOpen) signInSlot else viewerModeLanding
            modal.addFocusables(views, direction, focusableMode)
        } else super.addFocusables(views, direction, focusableMode)
    }

    override fun drawChild(canvas: Canvas, child: View, drawingTime: Long): Boolean {
        if (mirrorViewerHidden && child !== hiddenMirrorCover) return false
        if (viewerModeLandingVisible && child !== viewerModeLanding && child !== signInSlot) return false
        val pane = macTerminalPane
        if (pane != null && child !== pane && child !== signInSlot && child !== viewerModeLanding) return false
        if (child !== surface) return super.drawChild(canvas, child, drawingTime)
        // The decoder's SurfaceView is below the opaque window. Clip the hole it punches,
        // including on Android versions where View.clipBounds does not crop the surface layer.
        val clip = displayedPicture.visible
        val save = canvas.save()
        canvas.clipRect(clip.left, clip.top, clip.right, clip.bottom)
        val more = super.drawChild(canvas, child, drawingTime)
        canvas.restoreToCount(save)
        return more
    }

    override fun dispatchDraw(canvas: Canvas) {
        super.dispatchDraw(canvas)
        if (mirrorViewerHidden || waiting || viewerModeLandingVisible || macTerminalPane != null) return
        val v = videoRect()
        if (v.width() <= 0f) return
        val clip = displayedPicture.visible
        if (showCursor()) {
            val cx = (v.left + cursorModel.x.toFloat() * v.width()).coerceAtMost(v.right - 1f)
            val cy = (v.top + cursorModel.y.toFloat() * v.height()).coerceAtMost(v.bottom - 1f)
            if (displayedPicture.contains(cx, cy)) {
                val scale = dp(20).toFloat() / 20f
                cursorPath.reset()
                cursorPath.moveTo(cx, cy)
                cursorPath.lineTo(cx, cy + 16.5f * scale)
                cursorPath.lineTo(cx + 4.2f * scale, cy + 12.6f * scale)
                cursorPath.lineTo(cx + 7.4f * scale, cy + 19.2f * scale)
                cursorPath.lineTo(cx + 9.8f * scale, cy + 18.0f * scale)
                cursorPath.lineTo(cx + 6.6f * scale, cy + 11.4f * scale)
                cursorPath.lineTo(cx + 12.2f * scale, cy + 11.4f * scale)
                cursorPath.close()
                val save = canvas.save()
                canvas.clipRect(clip.left, clip.top, clip.right, clip.bottom)
                canvas.drawPath(cursorPath, cursorStroke)
                canvas.drawPath(cursorPath, cursorFill)
                canvas.restoreToCount(save)
            }
        } else if (tapRippleStarted != 0L) {
            val elapsed = SystemClock.uptimeMillis() - tapRippleStarted
            val alpha = TapRipple.alpha(elapsed)
            if (alpha > 0 && displayedPicture.contains(tapRippleX, tapRippleY)) {
                val density = resources.displayMetrics.density
                val radius = TapRipple.radiusPx(elapsed, density)
                val save = canvas.save()
                canvas.clipRect(clip.left, clip.top, clip.right, clip.bottom)
                val halo = cursorStroke.alpha
                val ring = tapRingStroke.alpha
                cursorStroke.alpha = (alpha * 0.9f).toInt().coerceIn(0, 255)
                tapRingStroke.alpha = alpha
                canvas.drawCircle(tapRippleX, tapRippleY, radius + 1.5f * density, cursorStroke)
                canvas.drawCircle(tapRippleX, tapRippleY, radius, tapRingStroke)
                cursorStroke.alpha = halo
                tapRingStroke.alpha = ring
                canvas.restoreToCount(save)
            }
        }
    }

    private fun stopTapRipple() {
        tapRippleStarted = 0L
        main.removeCallbacks(drawTapRipple)
    }

    /** A finger tap on the picture, at the point the click already uses. No cursor, no extra input. */
    private fun showTapRipple(p: Pair<Double, Double>) {
        if (showCursor() || waiting || viewerModeLandingVisible || macTerminalPane != null) return
        val v = videoRect()
        if (v.width() <= 0f || v.height() <= 0f) return
        val cx = (v.left + p.first.toFloat() * v.width()).coerceAtMost(v.right - 1f)
        val cy = (v.top + p.second.toFloat() * v.height()).coerceAtMost(v.bottom - 1f)
        if (!displayedPicture.contains(cx, cy)) return
        tapRippleX = cx
        tapRippleY = cy
        tapRippleStarted = SystemClock.uptimeMillis()
        main.removeCallbacks(drawTapRipple)
        main.post(drawTapRipple)
    }

    private fun flashTap(p: Pair<Double, Double>) {
        cursorModel.place(p.first, p.second)
        showTapRipple(p)
    }

    private fun pointer(action: PointerAction, p: Pair<Double, Double>) {
        if (viewerMirrorMode && action == PointerAction.LEFT_UP && canSendMirrorInput()) {
            // The Mac answers a Mirror release with a field hint, which may open a keyboard the person put away. A host
            // that echoes tagged releases names the release a text hint answers, so only this one's answer opens it.
            val scope = mirrorControls?.takeIf { it.fieldTap }?.controlScope
            val token = scope?.let { UUID.randomUUID().toString() }
            val tagged = if (scope != null && token != null) ScopedFieldTap.mirrorRelease(p.first, p.second, token, scope) else null
            mirrorFieldKeyboard.tapped(scope.takeIf { tagged != null }, token.takeIf { tagged != null })
            send(tagged ?: Input.pointer(action, p.first, p.second, stylusPenFields))
            return
        }
        send(Input.pointer(action, p.first, p.second, stylusPenFields))
    }

    /** A view point inside the letterboxed, zoomed picture. The margin is not a window point. */
    private fun scopedPicturePoint(x: Float, y: Float): Pair<Double, Double>? =
        displayedPicture.point(x, y, clamp = false)

    private fun park(p: Pair<Double, Double>) {
        cursorModel.place(p.first, p.second)
        invalidate()
    }

    /** One absolute leftUp. A terminal grant can open its composer without a field reply. */
    private fun exactLeft(p: Pair<Double, Double>) {
        val click = ScopedPointer.leftUp(p.first, p.second) ?: return
        flashTap(p)
        val list = hostList
        val tap = expectInlineField(p, list)
        if (list?.scopedFieldTap == ScopedFieldTap.GENERATION) {
            val id = tap?.id
            // Before the send: the Mac's open for this release can only answer the latest one.
            scopedSlider.tapped(tap?.scope, id)
            if (id != null && !onScopedFieldTap(fieldStamp, list, p.first, p.second, id)) {
                inlineTap = null
                scopedSlider.tapped(null, null)
            }
        } else {
            scopedSlider.tapped(null, null)
            send(click)
        }
        showScopedSlider()
        openTerminalKeyboard(soft = true)
    }

    private fun exactRight(p: Pair<Double, Double>) {
        cancelFieldOpening()
        dropScopedSlider()
        val click = ScopedPointer.rightUp(p.first, p.second) ?: return
        send(click)
        showTapRipple(p)
    }

    private fun scopedRight(p: Pair<Double, Double>) {
        performHapticFeedback(HapticFeedbackConstants.CONTEXT_CLICK)
        exactRight(p)
    }

    private fun withLatched(body: () -> Unit) {
        val mods = latched.toList()
        modifiersDown(mods)
        body()
        modifiersUp(mods)
        clearLatches()
    }

    private fun modifiersDown(mods: List<Long>) {
        var held = 0L
        for (m in mods) { held = held or m; send(Input.key(modifierUsage(m), true, held)) }
    }

    private fun modifiersUp(mods: List<Long>) {
        var held = mods.fold(0L) { a, m -> a or m }
        for (m in mods.reversed()) { held = held and m.inv(); send(Input.key(modifierUsage(m), false, held)) }
    }

    private fun modifierUsage(m: Long) = when (m) {
        Modifiers.COMMAND -> 0xE3; Modifiers.CONTROL -> 0xE0; Modifiers.OPTION -> 0xE2; else -> 0xE1
    }

    private fun latchedFlags() = latched.fold(0L) { a, m -> a or m }

    private fun tapKey(usage: Int) = chord(usage, 0)

    private fun chord(usage: Int, extra: Long) {
        val mods = latchedFlags() or extra
        val held = listOf(Modifiers.CONTROL, Modifiers.OPTION, Modifiers.SHIFT, Modifiers.COMMAND).filter { mods and it != 0L }
        modifiersDown(held)
        send(Input.key(usage, true, mods))
        send(Input.key(usage, false, mods))
        modifiersUp(held)
        clearLatches()
    }

    private fun clearLatches() {
        if (latched.isEmpty()) return
        latched.clear()
        latchButtons.values.forEach { styleKey(it, false) }
    }

    fun toggleKeyboard() = toggleKeyboard(null)

    private fun toggleKeyboard(overflowOwner: (() -> Boolean)?) {
        if (macTerminalPane != null) return
        inlineTap = inlineTap?.retainingGrant(SystemClock.uptimeMillis(), explicitKeyboard = true)
        if (canOpenTerminalKeyboard()) {
            if (!terminalImeShowing() || !dismissTerminalKeyboard()) {
                // The controls dialog can still own window focus after its row dismisses it.
                if (overflowOwner != null && !hasWindowFocus() &&
                    fieldForeground && windowVisibility == VISIBLE && isAttachedToWindow) {
                    terminalKeyboardOnFocus = overflowOwner
                } else openTerminalKeyboard(soft = true)
            }
        } else if (focusedKeyboard.hint?.state == ScopedFieldFocus.State.SECURE) {
            if (!dismissScopedKeyboard(manual = true)) syncScopedKeyboard(explicit = true)
        } else if (PhoneText.route(hostList) == PhoneText.Route.INLINE && inlineEditor.canEdit) {
            if ((!imeVisible && imeBottom <= 0) || !dismissInlineKeyboard()) openInlineKeyboard(soft = true)
        } else if (PhoneText.route(hostList) == PhoneText.Route.FIELD && field.acceptsCommit) {
            if ((!imeVisible && imeBottom <= systemBottom) || !dismissInlineKeyboard()) openFieldKeyboard(soft = true)
        } else if (ScopedFieldFocus.scope(hostList) != null) {
            if (!dismissScopedKeyboard(manual = true)) syncScopedKeyboard(explicit = true)
        } else if (!dismissComposer()) focusComposer()
    }

    /**
     * A granted field keeps hardware keys in the local editor. Enter does not insert and does not
     * send Return. iTerm takes printable keys in its native input connection and shortcuts as HID.
     */
    fun hardwareKey(event: KeyEvent): Boolean {
        if (viewerModeLandingVisible) return false
        if (viewerMirrorMode) return mirrorHardwareKey(event)
        scopedInput?.takeIf { it.hasFocus() }?.let { editor ->
            if (event.isCtrlPressed || event.isAltPressed || event.isMetaPressed || event.isFunctionPressed) return true
            val usage = HidKeys.usage(event.keyCode) ?: return false
            val mods = HidKeys.modifiers(event.metaState, macShortcuts)
            if (event.keyCode == KeyEvent.KEYCODE_DEL || event.keyCode == KeyEvent.KEYCODE_ENTER) {
                if (mods == 0L) return false
            }
            val hint = focusedKeyboard.hint ?: return true
            if (hint.encodeInput(Input.key(usage, true, mods), manual = hint.state == ScopedFieldFocus.State.NONE) == null) {
                return false
            }
            if (event.action == KeyEvent.ACTION_DOWN) editor.sendKey(usage, mods)
            return true
        }
        if (PhoneText.route(hostList) == PhoneText.Route.INLINE && inlineEditor.target != null) {
            if (inlineInput?.hasFocus() == true) return false
            if (event.isPrintingKey || event.keyCode == KeyEvent.KEYCODE_ENTER ||
                event.keyCode == KeyEvent.KEYCODE_DEL || event.keyCode == KeyEvent.KEYCODE_FORWARD_DEL) {
                return !openInlineKeyboard(soft = false)
            }
        }
        if (field.pin != null) {
            if (event.keyCode == KeyEvent.KEYCODE_ENTER) return true
            if (!event.isCtrlPressed && !event.isMetaPressed) {
                val editKey = event.keyCode in listOf(KeyEvent.KEYCODE_DEL, KeyEvent.KEYCODE_FORWARD_DEL,
                    KeyEvent.KEYCODE_DPAD_LEFT, KeyEvent.KEYCODE_DPAD_RIGHT)
                if (event.isPrintingKey || editKey) {
                    return fieldInput?.hasFocus() != true && !openFieldKeyboard(soft = false)
                }
            }
            return true
        }
        val plainSpace = event.keyCode == KeyEvent.KEYCODE_SPACE &&
            (event.hasNoModifiers() || event.hasModifiers(KeyEvent.META_SHIFT_ON))
        if (!wholeHost && !event.isCtrlPressed && !event.isMetaPressed && (event.isPrintingKey || plainSpace)) {
            return !openTerminalKeyboard(soft = false)
        }
        if (terminalInput?.hasFocus() == true && event.hasNoModifiers() &&
            (event.keyCode == KeyEvent.KEYCODE_DEL || event.keyCode == KeyEvent.KEYCODE_ENTER)) {
            return false
        }
        val usage = HidKeys.usage(event.keyCode) ?: return false
        if (event.action == KeyEvent.ACTION_MULTIPLE) return false
        if (event.repeatCount > 0 && event.action == KeyEvent.ACTION_DOWN) return true
        val down = event.action == KeyEvent.ACTION_DOWN
        val key = event.deviceId to event.keyCode
        val mapped = HidKeys.swapped(usage, macShortcuts)
        val ownedUsage = if (down) {
            heldSharedKeys[key] = mapped
            mapped
        } else heldSharedKeys.remove(key) ?: mapped
        send(Input.key(ownedUsage, down, HidKeys.modifiers(event.metaState, macShortcuts)))
        return true
    }

    private fun mirrorHardwareKey(event: KeyEvent): Boolean {
        if (!canSendMirrorInput() || !hasWindowFocus() || event.isSystem) return false
        val usage = HidKeys.usage(event.keyCode) ?: return false
        val key = event.deviceId to event.keyCode
        val down = event.action == KeyEvent.ACTION_DOWN
        val owned = when (event.action) {
            KeyEvent.ACTION_DOWN -> {
                if (event.repeatCount > 0 || event.isCanceled) return true
                HidKeys.swapped(usage, macShortcuts).also { heldMirrorKeys[key] = it }
            }
            // A new grant never receives an up or repeated down from an earlier press.
            KeyEvent.ACTION_UP -> heldMirrorKeys.remove(key) ?: return true
            else -> return false
        }
        val flags = heldMirrorKeys.values.fold(0L) { current, held ->
            current or when (held) {
                0xe0, 0xe4 -> Modifiers.CONTROL
                0xe1, 0xe5 -> Modifiers.SHIFT
                0xe2, 0xe6 -> Modifiers.OPTION
                0xe3, 0xe7 -> Modifiers.COMMAND
                else -> 0L
            }
        }
        send(Input.key(owned, down, flags))
        return true
    }

    /** Release the shared app's keys before keyboard ownership moves to the new shell. */
    fun releaseSharedKeysForTerminal(): Set<Pair<Int, Int>> {
        val keys = heldSharedKeys.keys.toSet()
        heldSharedKeys.values.forEach { send(Input.key(it, down = false, modifiers = 0L)) }
        heldSharedKeys.clear()
        return keys
    }

    private inner class TouchLayer(context: Context) : View(context) {
        private val slop = ViewConfiguration.get(context).scaledTouchSlop.toFloat()
        private val longPress = ViewConfiguration.getLongPressTimeout().toLong()

        private var mode = Mode.NONE
        private var downX = 0f; private var downY = 0f
        private var lastX = 0f; private var lastY = 0f
        private var downTime = 0L
        private var twoStartSpan = 0f; private var twoStartZoom = 1f
        private var twoLastCx = 0f; private var twoLastCy = 0f
        private var twoMoved = false
        private var twoDownTime = 0L
        private val velocity = VelocityTracker()
        private val momentum = Momentum()
        private var scrollGain = 1.0
        private val stroke = PictureStroke()
        private val macChord = MacGesture(dp(24).toFloat(), dp(40).toFloat(), dp(20).toFloat())
        private var macChordHeld = false
        private var selectStroke: ScopedSelectDrag.Recorder? = null
        private var selectMoved = false
        private var selectClosed = false
        private val divider = ScopedDividerDrag()
        /** The rest of this finger follows a divider cancel, so it cannot also tap or scroll. */
        private var swallowDivider = false
        private var scrollOpen = false
        private var scrollAnchor: Pair<Double, Double>? = null
        private var scrollRejected = false
        private var pinchTook = false
        private var secondFinger = false
        private var localNavigation = false
        private var localRightTap = false
        private var mirrorPointerRelease: PointerAction? = null
        private var mirrorPointerPoint: Pair<Double, Double>? = null
        private var accessiblePan: AccessiblePan? = null
        private var panActions = emptyMap<Int, PicturePanDirection>()

        private fun currentAccessiblePan(): AccessiblePan? {
            val share = panShare() ?: return null
            val slot = displayedSlot
            if (share != displayedPanShare || slot != pictureSlot()) return null
            val directions = PicturePanDirection.entries.filter { it.available(displayedPicture, slot) }
            return if (directions.isEmpty()) null else AccessiblePan(share, slot, directions)
        }

        fun updatePanActions() {
            val current = currentAccessiblePan()
            if (current == accessiblePan) return
            accessiblePan = current
            // Give each published set its own action IDs so cached nodes cannot pan a later share.
            panActions = current?.directions?.associateBy { 0x7f000000 or generateViewId() }.orEmpty() // Android action ID. design-literal-ok
            sendAccessibilityEvent(AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)
        }

        override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
            super.onInitializeAccessibilityNodeInfo(info)
            if (accessiblePan != currentAccessiblePan()) return
            panActions.forEach { (id, direction) ->
                info.addAction(AccessibilityNodeInfo.AccessibilityAction(id, direction.label))
            }
        }

        override fun performAccessibilityAction(action: Int, arguments: Bundle?): Boolean {
            val direction = panActions[action] ?: return super.performAccessibilityAction(action, arguments)
            if (!isShown || this@StreamView.isLayoutRequested) return false
            val current = currentAccessiblePan() ?: return false
            if (current != accessiblePan || !direction.available(projectPicture(current.slot), current.slot)) {
                return false
            }
            val (dx, dy) = direction.step(current.slot)
            panPicture(dx, dy, current.slot)
            return true
        }

        private var gestureRelative = false
        private var gestureAccepted = false
        private var rel = Rel.NONE
        private var relLastX = 0f; private var relLastY = 0f
        private var relMoved = false
        private var padW = 1.0; private var padH = 1.0
        private var relScrolling = false

        private val holdRunnable = Runnable {
            if (mode == Mode.PENDING) {
                mode = Mode.HELD
                performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
            }
        }
        private val relHold = Runnable {
            if (rel == Rel.PENDING) {
                rel = Rel.HELD
                performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
            }
        }

        private val edgeHold = EdgeHoldFinger()
        /** Fingers down on the whole view, the tab strip and the header included, as the parent last saw them. */
        private var parentPointers = 0
        /** The edge hold's long press. Posted before the picture's own hold, so it runs first and ends that one. */
        private val edgeHoldRunnable = Runnable {
            edgeHold.fire(edgeHoldStage(), edgeHoldContext()) ?: return@Runnable
            stopInFlight(true)
            performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
        }

        private fun edgeHoldStage() =
            EdgeHold.Stage(width.toFloat(), height.toFloat(), EdgeHold.BAND_DP * resources.displayMetrics.density)

        /** Window mode with a strip to move along. A switch on its way, mirror mode, or a lock gives none. */
        private fun edgeHoldContext(): EdgeHold.Context {
            val list = hostList
            if (viewerMirrorMode || waiting || list == null || list.scopedWindow != true ||
                list.locked == true || list.offConsole == true) return EdgeHold.Context.NONE
            return EdgeHold.context(list, !switching && !opening && pendingScopedSwitch == null)
        }

        /**
         * Every event as the parent sees it, before split dispatch hands each finger to its own child. A finger
         * that lands anywhere, the tab strip included, is a second finger to the edge hold: before the hold it
         * leaves the gesture to the picture, after it no window is asked for.
         */
        fun edgeHoldParentEvent(e: MotionEvent) {
            parentPointers = e.pointerCount
            if (e.actionMasked == MotionEvent.ACTION_POINTER_DOWN) {
                main.removeCallbacks(edgeHoldRunnable)
                edgeHold.extraFinger()
            }
        }

        /**
         * Window mode's edge hold, ahead of every other picture path. True when this event belongs to
         * it: from the hold to the lift nothing else sees the finger, and the lift asks for the window
         * through [requestScopedSwitch] instead of clicking. Trackpad strokes and precise pointers keep
         * their own paths.
         */
        private fun edgeHoldTouch(e: MotionEvent): Boolean {
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    main.removeCallbacks(edgeHoldRunnable)
                    edgeHold.reset()
                    if (parentPointers <= 1 && !gestureRelative && !preciseTool(e) &&
                        edgeHold.down(e.x, e.y, edgeHoldStage(), edgeHoldContext())) {
                        main.postDelayed(edgeHoldRunnable, longPress)
                    }
                    return false
                }
                MotionEvent.ACTION_POINTER_DOWN -> {
                    main.removeCallbacks(edgeHoldRunnable)
                    edgeHold.extraFinger()
                }
                MotionEvent.ACTION_MOVE -> {
                    edgeHold.moved(e.x, e.y, slop)
                    if (!edgeHold.armed) main.removeCallbacks(edgeHoldRunnable)
                }
                MotionEvent.ACTION_UP -> {
                    main.removeCallbacks(edgeHoldRunnable)
                    val owned = edgeHold.swallows
                    edgeHold.lift(edgeHoldContext())?.let { id -> hostList?.let { requestScopedSwitch(it, id) } }
                    return owned
                }
                MotionEvent.ACTION_CANCEL -> {
                    main.removeCallbacks(edgeHoldRunnable)
                    val owned = edgeHold.swallows
                    edgeHold.reset()
                    return owned
                }
            }
            return edgeHold.swallows
        }

        /**
         * Three or four fingers on a host that already takes kind 28. One and two fingers stay
         * on their existing paths. A host that omits `gestures` keeps the local picture pan.
         */
        private fun takeMacGesture(e: MotionEvent): Boolean {
            if (!MacGesture.accepts(hostList?.gestures) || preciseTool(e)) {
                if (macChordHeld) {
                    macChord.clear()
                    macChordHeld = false
                }
                return false
            }
            if (!macChordHeld) {
                if (e.actionMasked != MotionEvent.ACTION_POINTER_DOWN || e.pointerCount < 3) return false
                stopInFlight(true)
                for (i in 0 until e.pointerCount) {
                    macChord.down(e.getPointerId(i), e.getX(i), e.getY(i), e.eventTime)
                }
                macChordHeld = true
                return true
            }
            when (e.actionMasked) {
                MotionEvent.ACTION_POINTER_DOWN -> {
                    val index = e.actionIndex
                    macChord.down(e.getPointerId(index), e.getX(index), e.getY(index), e.eventTime)
                }
                MotionEvent.ACTION_MOVE -> {
                    for (i in 0 until e.pointerCount) {
                        macChord.move(e.getPointerId(i), e.getX(i), e.getY(i), e.eventTime)
                    }
                }
                MotionEvent.ACTION_POINTER_UP, MotionEvent.ACTION_UP -> {
                    val index = e.actionIndex
                    val id = e.getPointerId(index)
                    macChord.move(id, e.getX(index), e.getY(index), e.eventTime)
                    macChord.up(id, e.getX(index), e.getY(index), e.eventTime)?.let {
                        onMacGesture(it.name, it.fingers)
                    }
                    if (!macChord.active()) {
                        macChord.clear()
                        macChordHeld = false
                    }
                }
                MotionEvent.ACTION_CANCEL -> {
                    macChord.clear()
                    macChordHeld = false
                }
            }
            return true
        }

        @SuppressLint("ClickableViewAccessibility")
        override fun onTouchEvent(e: MotionEvent): Boolean {
            if (viewerModeLandingVisible) return true
            val mirror = viewerMirrorMode
            if (mirror && !hasMirrorPicture()) return true
            if (e.actionMasked == MotionEvent.ACTION_DOWN) {
                scrollGain = if (preciseTool(e)) 1.0 else touchScrollQuarters / 4.0
                gestureRelative = !waiting && (!mirror || canSendMirrorInput() && !preciseTool(e)) && useRelative(e.x, e.y)
                gestureAccepted = !waiting && (gestureRelative || displayedPicture.contains(e.x, e.y))
            }
            if (edgeHoldTouch(e)) return true
            if (!gestureAccepted || waiting) return true
            if (takeMacGesture(e)) return true
            if (!gestureRelative && e.actionMasked == MotionEvent.ACTION_POINTER_DOWN &&
                !displayedPicture.contains(e.getX(e.actionIndex), e.getY(e.actionIndex))) {
                val cancel = MotionEvent.obtain(e)
                cancel.action = MotionEvent.ACTION_CANCEL
                onTouchEvent(cancel)
                cancel.recycle()
                gestureAccepted = false
                return true
            }
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN, MotionEvent.ACTION_POINTER_DOWN -> {
                    precisePointer = preciseTool(e)
                    if (precisePointer) this@StreamView.invalidate()
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> if (precisePointer) {
                    precisePointer = false
                    this@StreamView.invalidate()
                }
            }
            if (mirror) {
                val enabled = canSendMirrorInput()
                if (enabled && preciseTool(e)) return mirrorPointerTouch(e)
                if (enabled && gestureRelative) return relativeTouch(e)
                if (navigatePicture(e, viewOnly = !enabled)) return true
                if (!enabled) return panMirrorPicture(e)
            } else if (hostList?.scopedWindow == true) {
                if (gestureRelative) return scopedRelative(e)
                if (navigatePicture(e)) return true
                return scopedDirect(e)
            }
            if (gestureRelative) return relativeTouch(e)
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    momentum.stop()
                    if (drawMode && !mirror) {
                        mode = Mode.NONE
                        lastX = e.x; lastY = e.y
                        normalized(e.x, e.y, false)?.let { p ->
                            mode = Mode.DRAG
                            downLatched()
                            pointer(PointerAction.MOVE, p); pointer(PointerAction.LEFT_DOWN, p)
                        }
                        return true
                    }
                    mode = Mode.PENDING
                    downX = e.x; downY = e.y; lastX = e.x; lastY = e.y
                    downTime = SystemClock.uptimeMillis()
                    velocity.clear(); velocity.add(e.eventTime, e.x, e.y)
                    main.postDelayed(holdRunnable, longPress)
                }
                MotionEvent.ACTION_POINTER_DOWN -> {
                    main.removeCallbacks(holdRunnable)
                    when (mode) {
                        Mode.SCROLL -> endScroll(coast = false)
                        Mode.DRAG -> normalized(lastX, lastY, true)?.let { p -> pointer(PointerAction.LEFT_UP, p); upLatched() }
                        else -> {}
                    }
                    if (e.pointerCount == 2) {
                        mode = Mode.TWO
                        startTwo(e)
                    } else mode = Mode.NONE
                }
                MotionEvent.ACTION_MOVE -> move(e)
                MotionEvent.ACTION_POINTER_UP -> {
                    if (mode == Mode.TWO) {
                        val quick = SystemClock.uptimeMillis() - twoDownTime < 300
                        if (!twoMoved && quick) normalized(twoLastCx, twoLastCy, false)?.let { p -> rightClick(p) }
                    }
                    mode = Mode.NONE
                }
                MotionEvent.ACTION_UP -> {
                    main.removeCallbacks(holdRunnable)
                    velocity.add(e.eventTime, e.x, e.y)
                    when (mode) {
                        Mode.PENDING -> normalized(e.x, e.y, false)?.let { p -> click(p) }
                        Mode.HELD -> normalized(e.x, e.y, false)?.let { p -> rightClick(p) }
                        Mode.SCROLL -> endScroll(coast = true)
                        Mode.DRAG -> normalized(e.x, e.y, true)?.let { p ->
                            pointer(PointerAction.MOVE, p); pointer(PointerAction.LEFT_UP, p); upLatched()
                        }
                        else -> {}
                    }
                    mode = Mode.NONE
                }
                MotionEvent.ACTION_CANCEL -> {
                    main.removeCallbacks(holdRunnable)
                    if (mode == Mode.SCROLL) endScroll(coast = false)
                    if (mode == Mode.DRAG) normalized(lastX, lastY, true)?.let { p -> pointer(PointerAction.LEFT_UP, p); upLatched() }
                    mode = Mode.NONE
                }
            }
            return true
        }

        private var scopedDx = 0.0
        private var scopedDy = 0.0
        private var relDx = 0.0
        private var relDy = 0.0

        private fun panMirrorPicture(e: MotionEvent): Boolean {
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> { lastX = e.x; lastY = e.y }
                MotionEvent.ACTION_MOVE -> if (e.pointerCount == 1) {
                    panPicture(e.x - lastX, e.y - lastY)
                    lastX = e.x; lastY = e.y
                }
            }
            return true
        }

        private fun isSecondaryButton(button: Int): Boolean = button and
            (MotionEvent.BUTTON_SECONDARY or MotionEvent.BUTTON_STYLUS_PRIMARY or MotionEvent.BUTTON_STYLUS_SECONDARY) != 0

        private fun moveMirrorPointer(p: Pair<Double, Double>) {
            precisePointer = true
            park(p)
            pointer(PointerAction.MOVE, p)
            if (mirrorPointerRelease != null) mirrorPointerPoint = p
        }

        private fun pressMirrorPointer(p: Pair<Double, Double>, secondary: Boolean) {
            if (mirrorPointerRelease != null) return
            moveMirrorPointer(p)
            mirrorPointerPoint = p
            mirrorPointerRelease = if (secondary) PointerAction.RIGHT_UP else PointerAction.LEFT_UP
            pointer(if (secondary) PointerAction.RIGHT_DOWN else PointerAction.LEFT_DOWN, p)
        }

        private fun releaseMirrorPointer(notify: Boolean) {
            val action = mirrorPointerRelease
            val point = mirrorPointerPoint
            mirrorPointerRelease = null
            mirrorPointerPoint = null
            if (notify && action != null && point != null) pointer(action, point)
        }

        private fun mirrorPointerTouch(e: MotionEvent): Boolean {
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> normalized(e.x, e.y, false)?.let {
                    stopInFlight(notify = true)
                    pressMirrorPointer(it, isSecondaryButton(e.buttonState))
                }
                MotionEvent.ACTION_MOVE, MotionEvent.ACTION_UP -> if (mirrorPointerRelease != null) {
                    normalized(e.x, e.y, true)?.let(::moveMirrorPointer)
                    if (e.actionMasked == MotionEvent.ACTION_UP) releaseMirrorPointer(notify = true)
                }
                MotionEvent.ACTION_CANCEL -> cancelGesture()
            }
            return true
        }

        override fun onHoverEvent(event: MotionEvent): Boolean {
            if (!viewerMirrorMode || !preciseTool(event) || !canSendMirrorInput()) return super.onHoverEvent(event)
            val point = normalized(event.x, event.y, false)
            if (point == null || event.actionMasked == MotionEvent.ACTION_HOVER_EXIT) {
                precisePointer = false
                this@StreamView.invalidate()
                return false
            }
            moveMirrorPointer(point)
            return true
        }

        override fun onGenericMotionEvent(event: MotionEvent): Boolean {
            if (!viewerMirrorMode || !preciseTool(event) || !canSendMirrorInput()) return super.onGenericMotionEvent(event)
            val action = event.actionMasked
            if (action == MotionEvent.ACTION_BUTTON_RELEASE) {
                val release = if (isSecondaryButton(event.actionButton)) PointerAction.RIGHT_UP else PointerAction.LEFT_UP
                if (release == mirrorPointerRelease) releaseMirrorPointer(notify = true)
                return true
            }
            val point = normalized(event.x, event.y, false) ?: return false
            when (action) {
                MotionEvent.ACTION_BUTTON_PRESS -> if (isSecondaryButton(event.actionButton) || event.actionButton == MotionEvent.BUTTON_PRIMARY) {
                    pressMirrorPointer(point, isSecondaryButton(event.actionButton))
                }
                MotionEvent.ACTION_SCROLL -> {
                    momentum.stop()
                    val rect = videoRect()
                    val step = dp(DesignTokens.MinTarget.ANDROID).toDouble()
                    val dx = event.getAxisValue(MotionEvent.AXIS_HSCROLL) * step / rect.width().coerceAtLeast(1f)
                    val dy = event.getAxisValue(MotionEvent.AXIS_VSCROLL) * step / rect.height().coerceAtLeast(1f)
                    if (dx != 0.0 || dy != 0.0) send(Input.scroll(point.first, point.second, dx, dy))
                }
                else -> return super.onGenericMotionEvent(event)
            }
            return true
        }

        /** Once claimed, the picture keeps the stroke even as the fingers lift one by one. */
        private fun navigatePicture(e: MotionEvent, viewOnly: Boolean = false): Boolean {
            val action = e.actionMasked
            if (!localNavigation) {
                if (action != MotionEvent.ACTION_POINTER_DOWN || swallowDivider || divider.suppressClick ||
                    (!viewOnly && !displayedPicture.canPan(displayedSlot))) return false
                val couldTap = mode == Mode.PENDING || mode == Mode.HELD
                stopInFlight(true)
                localNavigation = true
                localRightTap = !viewOnly && e.pointerCount == 2 && couldTap
                if (e.pointerCount == 2) startTwo(e)
            }
            when (action) {
                MotionEvent.ACTION_POINTER_DOWN -> {
                    for (i in 0 until e.pointerCount) {
                        stroke.down(e.getPointerId(i), e.getX(i).toDouble(), e.getY(i).toDouble())
                    }
                    if (e.pointerCount >= 3) stroke.pan()
                }
                MotionEvent.ACTION_MOVE -> if (e.pointerCount >= 2) {
                    trackPictureFingers(e)
                    when (stroke.classify(slop.toDouble(), panTogether = true)) {
                        PictureStroke.Owner.PAN -> {
                            val (dx, dy) = stroke.takeDelta()
                            panPicture(dx.toFloat(), dy.toFloat())
                        }
                        PictureStroke.Owner.PINCH -> pinchLocal(e)
                        else -> {}
                    }
                }
                MotionEvent.ACTION_POINTER_UP -> {
                    trackPictureFingers(e)
                    if (localRightTap && stroke.classify(slop.toDouble(), panTogether = true) == PictureStroke.Owner.OPEN &&
                        SystemClock.uptimeMillis() - twoDownTime < 300) {
                        if (viewerMirrorMode) normalized(twoLastCx, twoLastCy, false)?.let(::rightClick)
                        else scopedRightAt(twoLastCx, twoLastCy)
                    }
                    localRightTap = false
                    stroke.up(e.getPointerId(e.actionIndex))
                    if (e.pointerCount == 2) stroke.silence()
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> stopInFlight(true)
            }
            return true
        }

        private fun trackPictureFingers(e: MotionEvent) {
            for (i in 0 until e.pointerCount) {
                stroke.move(e.getPointerId(i), e.getX(i).toDouble(), e.getY(i).toDouble())
            }
        }

        private fun startTwo(e: MotionEvent) {
            twoStartSpan = span(e)
            twoStartZoom = zoom
            twoLastCx = (e.getX(0) + e.getX(1)) / 2
            twoLastCy = (e.getY(0) + e.getY(1)) / 2
            twoMoved = false
            twoDownTime = SystemClock.uptimeMillis()
        }

        /** A scoped hold that has passed the slop. Samples stay in the picture. Letterbox points are skipped. */
        private fun noteSelect(x: Float, y: Float) {
            if (selectClosed) return
            if (selectStroke == null && hypot(x - downX, y - downY) <= slop) return
            selectMoved = true
            val point = scopedPicturePoint(x, y) ?: return
            val recorder = selectStroke ?: run {
                val grant = ScopedSelectDrag.grant(hostList) ?: run { selectClosed = true; return }
                val anchor = scopedPicturePoint(downX, downY) ?: run { selectClosed = true; return }
                val rect = videoRect()
                val created = ScopedSelectDrag.Recorder(
                    grant,
                    rect.width().toDouble().coerceAtLeast(1.0),
                    rect.height().toDouble().coerceAtLeast(1.0),
                    downTime,
                )
                if (!created.sample(anchor.first, anchor.second)) {
                    selectClosed = true
                    return
                }
                selectStroke = created
                stroke.silence()
                created
            }
            if (recorder.grant != ScopedSelectDrag.grant(hostList)) {
                dropSelect()
                selectMoved = true
                selectClosed = true
                return
            }
            recorder.sample(point.first, point.second)
        }

        /** One finished stroke after lift. Nothing is sent when the path never made two picture points. */
        private fun finishSelect(x: Float, y: Float) {
            noteSelect(x, y)
            val body = selectStroke?.body(SystemClock.uptimeMillis())
            dropSelect()
            body?.let { send(it) }
            if (scrollOpen) endPictureScroll(coast = false)
            stroke.reset()
            mode = Mode.NONE
            scrollRejected = false
            pinchTook = false
            secondFinger = false
        }

        private fun dropSelect() {
            selectStroke = null
            selectMoved = false
            selectClosed = false
        }

        /** Picture gestures for one window. Continuous when the host asks, otherwise one vertical page. */
        private fun scopedDirect(e: MotionEvent): Boolean {
            if (PictureScroll.offered(hostList)) return continuousDirect(e)
            return legacyScopedDirect(e)
        }

        /**
         * One finger, or two fingers moving together, scrolls the Mac at the picture point where
         * the stroke began. A pinch zooms this phone only, and it cannot become a scroll.
         */
        private fun continuousDirect(e: MotionEvent): Boolean {
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    stopInFlight(true)
                    secondFinger = false
                    stroke.down(e.getPointerId(0), e.x.toDouble(), e.y.toDouble())
                    mode = Mode.PENDING
                    downX = e.x; downY = e.y; lastX = e.x; lastY = e.y
                    downTime = SystemClock.uptimeMillis()
                    velocity.clear()
                    main.postDelayed(holdRunnable, longPress)
                    armDivider(e.x, e.y)
                }
                MotionEvent.ACTION_POINTER_DOWN -> {
                    if (dividerExtra()) return true
                    if (selectMoved) {
                        main.removeCallbacks(holdRunnable)
                        dropSelect()
                        stroke.silence()
                        mode = Mode.NONE
                        return true
                    }
                    main.removeCallbacks(holdRunnable)
                    secondFinger = true
                    val index = e.actionIndex
                    val id = e.getPointerId(index)
                    for (i in 0 until e.pointerCount) {
                        val pointer = e.getPointerId(i)
                        if (pointer != id) stroke.move(pointer, e.getX(i).toDouble(), e.getY(i).toDouble())
                    }
                    val beforeJoin = if (stroke.owner == PictureStroke.Owner.SCROLL) stroke.tracked() else null
                    val third = stroke.down(id, e.getX(index).toDouble(), e.getY(index).toDouble())
                    if (beforeJoin != null && stroke.owner == PictureStroke.Owner.SCROLL) {
                        val after = stroke.tracked()
                        velocity.shift(
                            (after.first - beforeJoin.first).toFloat(),
                            (after.second - beforeJoin.second).toFloat(),
                        )
                    }
                    if (e.pointerCount == 2) startTwo(e)
                    if (third) {
                        stroke.silence()
                        if (scrollOpen) endPictureScroll(coast = false)
                        mode = Mode.NONE
                    }
                }
                MotionEvent.ACTION_MOVE -> {
                    if (followDivider(e.x, e.y)) {
                        dropSelect()
                        return true
                    }
                    if (mode == Mode.HELD && (selectMoved || hypot(e.x - downX, e.y - downY) > slop)) {
                        noteSelect(e.x, e.y)
                        return true
                    }
                    if (stroke.owner == PictureStroke.Owner.SILENT) return true
                    trackPictureFingers(e)
                    when (stroke.classify(slop.toDouble())) {
                        PictureStroke.Owner.SCROLL -> {
                            main.removeCallbacks(holdRunnable)
                            if (!scrollOpen && !scrollRejected) {
                                val raw = stroke.anchorPoint()
                                val anchor = scopedPicturePoint(raw.first.toFloat(), raw.second.toFloat())
                                if (anchor == null) scrollRejected = true else {
                                    openPictureScroll(anchor)
                                    if (scrollOpen) mode = Mode.SCROLL
                                }
                            }
                            if (scrollOpen) sendPictureStep(e.eventTime)
                        }
                        PictureStroke.Owner.PINCH -> {
                            main.removeCallbacks(holdRunnable)
                            if (!pinchTook) {
                                pinchTook = true
                                if (scrollOpen) endPictureScroll(coast = false)
                                momentum.stop(true)
                            }
                            mode = Mode.TWO
                            pinchLocal(e)
                        }
                        else -> {}
                    }
                }
                MotionEvent.ACTION_POINTER_UP -> {
                    if (selectMoved) {
                        dropSelect()
                        stroke.silence()
                        mode = Mode.NONE
                        return true
                    }
                    val before = stroke.tracked()
                    val lift = stroke.up(e.getPointerId(e.actionIndex))
                    if (!lift.last && lift.owner == PictureStroke.Owner.SCROLL) {
                        val after = stroke.tracked()
                        velocity.shift((after.first - before.first).toFloat(), (after.second - before.second).toFloat())
                    }
                    if (!lift.last && lift.owner == PictureStroke.Owner.OPEN &&
                        SystemClock.uptimeMillis() - twoDownTime < 300) {
                        scopedRightAt(twoLastCx, twoLastCy)
                        stroke.silence()
                        mode = Mode.NONE
                    }
                }
                MotionEvent.ACTION_UP -> {
                    if (finishDivider(e.x, e.y)) {
                        dropSelect()
                        return true
                    }
                    main.removeCallbacks(holdRunnable)
                    if (selectMoved) {
                        finishSelect(e.x, e.y)
                        return true
                    }
                    val index = e.actionIndex
                    if (stroke.owner == PictureStroke.Owner.SCROLL) {
                        stroke.move(e.getPointerId(index), e.getX(index).toDouble(), e.getY(index).toDouble())
                        val tracked = stroke.tracked()
                        velocity.add(e.eventTime, tracked.first.toFloat(), tracked.second.toFloat())
                    }
                    val lift = stroke.up(e.getPointerId(index))
                    finishContinuous(lift.owner, e.getX(index), e.getY(index))
                }
                MotionEvent.ACTION_CANCEL -> stopInFlight(true)
            }
            return true
        }

        private fun openPictureScroll(anchor: Pair<Double, Double>) {
            val point = ScopedPointer.inside(anchor.first, anchor.second) ?: return
            momentum.stop()
            scrollAnchor = point
            scrollOpen = true
            velocity.clear()
            PictureScroll.phase(ScrollPhase.BEGAN, point.first, point.second)?.let { send(it) }
        }

        private fun finishPadScroll() {
            if (PictureScroll.offered(hostList) && scrollOpen) {
                val (vx, vy) = velocity.velocity()
                endPictureScroll(true, vx, vy, padW, TrackpadMath.verticalSpan(padW, padH))
            } else if (relMoved) exactPage(cursorModel.position, relDx, relDy)
            else scopedRight(cursorModel.position)
        }

        /** Legacy hosts receive one vertical scroll command after the drag. */
        private fun exactPage(p: Pair<Double, Double>, dx: Double, dy: Double) {
            val page = ScopedPointer.page(dx, dy) ?: return
            ScopedPointer.verticalScroll(p.first, p.second, page * scrollGain)?.let { send(it) }
        }

        private fun sendPictureStep(time: Long) {
            val anchor = scrollAnchor ?: return
            val (dx, dy) = stroke.takeDelta()
            val visible = videoRect()
            val step = PictureScroll.step(dx * scrollGain, dy * scrollGain,
                visible.width().toDouble(), visible.height().toDouble()) ?: return
            PictureScroll.scroll(anchor.first, anchor.second, step.first, step.second)?.let { send(it) }
            val tracked = stroke.tracked()
            velocity.add(time, tracked.first.toFloat(), tracked.second.toFloat())
        }

        private fun finishContinuous(owner: PictureStroke.Owner, x: Float, y: Float) {
            when (owner) {
                PictureStroke.Owner.SCROLL -> {
                    val (vx, vy) = velocity.velocity()
                    val visible = videoRect()
                    endPictureScroll(true, vx, vy, visible.width().toDouble(), visible.height().toDouble())
                }
                PictureStroke.Owner.OPEN, PictureStroke.Owner.NONE -> if (!secondFinger) when (mode) {
                    Mode.PENDING -> scopedLeftAt(x, y)
                    Mode.HELD -> scopedRightAt(x, y)
                    else -> {}
                }
                else -> if (scrollOpen) endPictureScroll(coast = false)
            }
            mode = Mode.NONE
            scrollRejected = false
            pinchTook = false
            secondFinger = false
        }

        private fun endPictureScroll(coast: Boolean, vx: Float = 0f, vy: Float = 0f, spanW: Double = 0.0, spanH: Double = 0.0) {
            if (!scrollOpen) return
            val anchor = scrollAnchor
            scrollOpen = false
            scrollAnchor = null
            if (anchor != null) PictureScroll.phase(ScrollPhase.ENDED, anchor.first, anchor.second)?.let { send(it) }
            if (coast && anchor != null && spanW > 0.0 && spanH > 0.0) {
                momentum.start(vx, vy, anchor, scrollGain, spanW, spanH)
            }
        }

        private fun armDivider(x: Float, y: Float) {
            swallowDivider = false
            divider.down(x.toDouble(), y.toDouble(), videoBox(), hostList, slop.toDouble())
        }

        /**
         * Horizontal travel on the advertised seam. True when this sample belongs to that drag,
         * so the caller does not also scroll or pinch.
         */
        private fun followDivider(x: Float, y: Float): Boolean {
            if (swallowDivider) return true
            when (val step = divider.move(x.toDouble(), y.toDouble(), videoBox())) {
                DividerMotion.Waiting -> return true
                DividerMotion.Open -> return false
                is DividerMotion.Send -> {
                    main.removeCallbacks(holdRunnable)
                    if (scrollOpen) endPictureScroll(coast = false)
                    send(step.body)
                    stroke.silence()
                    if (step.body["phase"] == "cancel") {
                        swallowDivider = true
                        mode = Mode.NONE
                    } else mode = Mode.DRAG
                    return true
                }
            }
        }

        /** End a divider drag. A finger that never passed the slop can still tap. */
        private fun finishDivider(x: Float, y: Float): Boolean {
            if (swallowDivider) {
                swallowDivider = false
                divider.drop()
                stroke.reset()
                mode = Mode.NONE
                scrollRejected = false
                pinchTook = false
                secondFinger = false
                return true
            }
            val skip = divider.suppressClick
            val body = divider.up(x.toDouble(), y.toDouble(), videoBox())
            if (!skip) return false
            body?.let { send(it) }
            if (scrollOpen) endPictureScroll(coast = false)
            stroke.reset()
            mode = Mode.NONE
            scrollRejected = false
            pinchTook = false
            secondFinger = false
            return true
        }

        /** A second finger cancels a drag that already began. Before that, pinch and scroll stay free. */
        private fun dividerExtra(): Boolean {
            val body = divider.extraFinger() ?: return false
            main.removeCallbacks(holdRunnable)
            send(body)
            if (scrollOpen) endPictureScroll(coast = false)
            swallowDivider = true
            stroke.silence()
            mode = Mode.NONE
            return true
        }

        /** The divider grant changed. Do not write the old stroke onto the new window. */
        fun dropDivider() {
            val selecting = selectMoved || selectStroke != null
            dropSelect()
            val dragging = divider.suppressClick
            divider.drop()
            if (!dragging && !selecting) return
            swallowDivider = true
            stroke.silence()
            mode = Mode.NONE
        }

        /** The picture's frame changed under the finger. */
        fun refitPicture() {
            if (localNavigation) {
                cancelGesture()
                return
            }
            val selecting = selectMoved || selectStroke != null
            if (selecting) dropSelect()
            val body = divider.cancel() ?: run {
                if (selecting) {
                    stroke.silence()
                    mode = Mode.NONE
                }
                return
            }
            send(body)
            swallowDivider = true
            stroke.silence()
            mode = Mode.NONE
        }

        fun cancelGesture(notify: Boolean = true) {
            releaseMirrorPointer(notify)
            stopInFlight(notify)
            gestureAccepted = false
            precisePointer = false
        }

        fun pictureChangedUnderTap() {
            if (!gestureRelative && (mode == Mode.PENDING || mode == Mode.HELD)) cancelGesture()
        }

        fun scrollGrantChanged(previous: WindowList?, latest: WindowList) {
            if ((selectMoved || selectStroke != null) &&
                ScopedSelectDrag.grant(previous) != ScopedSelectDrag.grant(latest)) {
                cancelGesture(notify = false)
                return
            }
            val pendingTap = mode == Mode.PENDING || mode == Mode.HELD || rel == Rel.PENDING || rel == Rel.HELD
            if (PictureScroll.cancelsTouch(PictureScroll.grant(previous), latest, pendingTap)) {
                cancelGesture(notify = false)
            } else {
                momentum.stop(notify = false)
            }
        }

        /**
         * Closes a finger scroll and its coast. [notify] sends the closing phase. A grant change
         * passes false so nothing queued here is written onto the new window.
         */
        private fun stopInFlight(notify: Boolean) {
            main.removeCallbacks(holdRunnable)
            main.removeCallbacks(relHold)
            dropSelect()
            if (notify) divider.cancel()?.let { send(it) } else divider.drop()
            swallowDivider = false
            if (scrollOpen) {
                if (notify) endPictureScroll(coast = false) else {
                    scrollOpen = false
                    scrollAnchor = null
                }
            } else if (mode == Mode.SCROLL) {
                if (notify) endScroll(coast = false)
            }
            if (relScrolling) {
                if (notify) endRelScroll() else relScrolling = false
            }
            if (viewerMirrorMode && (mode == Mode.DRAG || rel == Rel.DRAG)) {
                if (notify) {
                    val point = if (rel == Rel.DRAG) cursorModel.position else normalized(lastX, lastY, true)
                    point?.let { pointer(PointerAction.LEFT_UP, it) }
                    upLatched()
                } else dragMods = emptyList()
            }
            momentum.stop(notify)
            mode = Mode.NONE
            rel = Rel.NONE
            stroke.reset()
            scrollRejected = false
            pinchTook = false
            secondFinger = false
            localNavigation = false
            localRightTap = false
        }

        /** Picture gestures for one window: a tap, a right-click, or one vertical page. Pinch stays local. */
        private fun legacyScopedDirect(e: MotionEvent): Boolean {
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    dropSelect()
                    momentum.stop()
                    mode = Mode.PENDING
                    downX = e.x; downY = e.y; lastX = e.x; lastY = e.y
                    scopedDx = 0.0; scopedDy = 0.0
                    main.postDelayed(holdRunnable, longPress)
                    armDivider(e.x, e.y)
                }
                MotionEvent.ACTION_POINTER_DOWN -> {
                    if (dividerExtra()) return true
                    if (selectMoved) {
                        main.removeCallbacks(holdRunnable)
                        dropSelect()
                        mode = Mode.NONE
                        return true
                    }
                    main.removeCallbacks(holdRunnable)
                    if (e.pointerCount == 2) {
                        mode = Mode.TWO
                        startTwo(e)
                    } else mode = Mode.NONE
                }
                MotionEvent.ACTION_MOVE -> if (followDivider(e.x, e.y)) {
                    dropSelect()
                    return true
                } else when (mode) {
                    Mode.PENDING -> if (hypot(e.x - downX, e.y - downY) > slop) {
                        main.removeCallbacks(holdRunnable)
                        mode = Mode.SCROLL
                        lastX = downX; lastY = downY
                        addScoped(e)
                    }
                    Mode.SCROLL, Mode.DRAG -> addScoped(e)
                    Mode.HELD -> if (selectMoved || hypot(e.x - downX, e.y - downY) > slop) noteSelect(e.x, e.y)
                    Mode.TWO -> pinchLocal(e)
                    else -> {}
                }
                MotionEvent.ACTION_POINTER_UP -> {
                    if (selectMoved) {
                        dropSelect()
                        mode = Mode.NONE
                        return true
                    }
                    if (mode == Mode.TWO && !twoMoved && SystemClock.uptimeMillis() - twoDownTime < 300) {
                        scopedRightAt(twoLastCx, twoLastCy)
                    }
                    mode = Mode.NONE
                }
                MotionEvent.ACTION_UP -> {
                    if (finishDivider(e.x, e.y)) {
                        dropSelect()
                        return true
                    }
                    main.removeCallbacks(holdRunnable)
                    when (mode) {
                        Mode.PENDING -> scopedLeftAt(e.x, e.y)
                        Mode.HELD -> if (selectMoved) finishSelect(e.x, e.y) else scopedRightAt(e.x, e.y)
                        Mode.SCROLL, Mode.DRAG -> scopedPicturePoint(downX, downY)?.let { exactPage(it, scopedDx, scopedDy) }
                        else -> {}
                    }
                    if (mode != Mode.NONE) mode = Mode.NONE
                }
                MotionEvent.ACTION_CANCEL -> {
                    main.removeCallbacks(holdRunnable)
                    dropSelect()
                    divider.cancel()?.let { send(it) }
                    swallowDivider = false
                    mode = Mode.NONE
                }
            }
            return true
        }

        private fun scopedRelative(e: MotionEvent): Boolean {
            if (e.pointerCount >= 3) {
                stopInFlight(true)
                return true
            }
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    momentum.stop()
                    if (scrollOpen) endPictureScroll(coast = false)
                    rel = Rel.PENDING
                    relMoved = false
                    relDx = 0.0; relDy = 0.0
                    relLastX = e.x; relLastY = e.y
                    rememberPad()
                    velocity.clear()
                    main.postDelayed(relHold, longPress)
                }
                MotionEvent.ACTION_POINTER_DOWN -> {
                    momentum.stop()
                    main.removeCallbacks(relHold)
                    rel = Rel.SCROLL
                    relMoved = false
                    relDx = 0.0; relDy = 0.0
                    if (e.pointerCount >= 2) {
                        relLastX = (e.getX(0) + e.getX(1)) / 2
                        relLastY = (e.getY(0) + e.getY(1)) / 2
                    }
                }
                MotionEvent.ACTION_MOVE -> when (rel) {
                    Rel.PENDING -> if (hypot(e.x - relLastX, e.y - relLastY) > slop) {
                        main.removeCallbacks(relHold)
                        rel = Rel.MOVE
                        stepCursor(e.x, e.y, wire = false)
                    }
                    Rel.MOVE, Rel.DRAG -> stepCursor(e.x, e.y, wire = false)
                    Rel.HELD -> if (hypot(e.x - relLastX, e.y - relLastY) > slop) {
                        rel = Rel.DRAG
                        stepCursor(e.x, e.y, wire = false)
                    }
                    Rel.SCROLL -> if (e.pointerCount >= 2) {
                        val cx = (e.getX(0) + e.getX(1)) / 2
                        val cy = (e.getY(0) + e.getY(1)) / 2
                        val (dx, dy) = TrackpadMath.scrollDelta((cx - relLastX).toDouble(), (cy - relLastY).toDouble(), padW, padH)
                        relLastX = cx; relLastY = cy
                        if (dx != 0.0 || dy != 0.0) {
                            relMoved = true
                            if (PictureScroll.offered(hostList)) {
                                if (!scrollOpen) openPictureScroll(cursorModel.position)
                                val anchor = scrollAnchor
                                if (anchor != null) {
                                    PictureScroll.scroll(anchor.first, anchor.second, dx * scrollGain, dy * scrollGain)?.let { send(it) }
                                    velocity.add(e.eventTime, cx, cy)
                                }
                            } else {
                                relDx += dx
                                relDy += dy
                            }
                        }
                    }
                    else -> {}
                }
                MotionEvent.ACTION_POINTER_UP -> {
                    if (rel == Rel.SCROLL) finishPadScroll()
                    rel = Rel.NONE
                }
                MotionEvent.ACTION_UP -> {
                    main.removeCallbacks(relHold)
                    when (rel) {
                        Rel.PENDING -> exactLeft(cursorModel.position)
                        Rel.HELD -> scopedRight(cursorModel.position)
                        Rel.SCROLL -> finishPadScroll()
                        else -> {}
                    }
                    rel = Rel.NONE
                }
                MotionEvent.ACTION_CANCEL -> stopInFlight(true)
            }
            return true
        }

        private fun addScoped(e: MotionEvent) {
            scopedDx += (e.x - lastX).toDouble()
            scopedDy += (e.y - lastY).toDouble()
            lastX = e.x
            lastY = e.y
        }

        private fun pinchLocal(e: MotionEvent) {
            if (e.pointerCount < 2) return
            val cx = (e.getX(0) + e.getX(1)) / 2
            val cy = (e.getY(0) + e.getY(1)) / 2
            val s = span(e)
            if (abs(s - twoStartSpan) > slop || hypot(cx - twoLastCx, cy - twoLastCy) > 2) twoMoved = true
            if (twoMoved) {
                zoomPicture(twoStartZoom * s / max(twoStartSpan, 1f), twoLastCx, twoLastCy, cx, cy)
            }
            twoLastCx = cx
            twoLastCy = cy
        }

        private fun scopedLeftAt(x: Float, y: Float) {
            val point = scopedPicturePoint(x, y) ?: return
            if (precisePointer || trackpadVisible()) park(point)
            exactLeft(point)
        }

        private fun scopedRightAt(x: Float, y: Float) {
            val point = scopedPicturePoint(x, y) ?: return
            if (precisePointer || trackpadVisible()) park(point)
            scopedRight(point)
        }

        private fun relativeTouch(e: MotionEvent): Boolean {
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    momentum.stop()
                    rel = Rel.PENDING
                    relMoved = false
                    relLastX = e.x; relLastY = e.y
                    rememberPad()
                    main.postDelayed(relHold, longPress)
                }
                MotionEvent.ACTION_POINTER_DOWN -> {
                    main.removeCallbacks(relHold)
                    if (rel == Rel.DRAG) {
                        pointer(PointerAction.LEFT_UP, cursorModel.position)
                        upLatched()
                    }
                    rel = Rel.SCROLL
                    relMoved = false
                    if (e.pointerCount >= 2) {
                        relLastX = (e.getX(0) + e.getX(1)) / 2
                        relLastY = (e.getY(0) + e.getY(1)) / 2
                    }
                    beginRelScroll()
                }
                MotionEvent.ACTION_MOVE -> moveRelative(e)
                MotionEvent.ACTION_POINTER_UP -> {
                    if (rel == Rel.SCROLL) {
                        endRelScroll()
                        if (!relMoved) rightClick(cursorModel.position)
                    }
                    rel = Rel.NONE
                }
                MotionEvent.ACTION_UP -> {
                    main.removeCallbacks(relHold)
                    when (rel) {
                        Rel.PENDING -> click(cursorModel.position)
                        Rel.HELD -> rightClick(cursorModel.position)
                        Rel.DRAG -> {
                            pointer(PointerAction.MOVE, cursorModel.position)
                            pointer(PointerAction.LEFT_UP, cursorModel.position)
                            upLatched()
                        }
                        Rel.SCROLL -> endRelScroll()
                        else -> {}
                    }
                    rel = Rel.NONE
                }
                MotionEvent.ACTION_CANCEL -> {
                    main.removeCallbacks(relHold)
                    if (rel == Rel.DRAG) {
                        pointer(PointerAction.LEFT_UP, cursorModel.position)
                        upLatched()
                    }
                    if (rel == Rel.SCROLL) endRelScroll()
                    rel = Rel.NONE
                }
            }
            return true
        }

        private fun moveRelative(e: MotionEvent) {
            when (rel) {
                Rel.PENDING -> if (hypot(e.x - relLastX, e.y - relLastY) > slop) {
                    main.removeCallbacks(relHold)
                    rel = Rel.MOVE
                    stepCursor(e.x, e.y)
                }
                Rel.MOVE -> stepCursor(e.x, e.y)
                Rel.HELD -> if (hypot(e.x - relLastX, e.y - relLastY) > slop) {
                    rel = Rel.DRAG
                    downLatched()
                    pointer(PointerAction.MOVE, cursorModel.position)
                    pointer(PointerAction.LEFT_DOWN, cursorModel.position)
                    stepCursor(e.x, e.y)
                }
                Rel.DRAG -> stepCursor(e.x, e.y)
                Rel.SCROLL -> if (e.pointerCount >= 2) {
                    val cx = (e.getX(0) + e.getX(1)) / 2
                    val cy = (e.getY(0) + e.getY(1)) / 2
                    val (dx, dy) = TrackpadMath.scrollDelta((cx - relLastX).toDouble(), (cy - relLastY).toDouble(), padW, padH)
                    relLastX = cx; relLastY = cy
                    if (dx != 0.0 || dy != 0.0) {
                        relMoved = true
                        val p = cursorModel.position
                        send(Input.scroll(p.first, p.second, dx * scrollGain, dy * scrollGain))
                    }
                }
                else -> {}
            }
        }

        private fun stepCursor(x: Float, y: Float, wire: Boolean = true) {
            val (dx, dy) = TrackpadMath.pointerDelta((x - relLastX).toDouble(), (y - relLastY).toDouble(), padW, padH)
            relLastX = x; relLastY = y
            if (dx == 0.0 && dy == 0.0) return
            relMoved = true
            cursorModel.move(dx, dy)
            if (wire) pointer(PointerAction.MOVE, cursorModel.position)
            this@StreamView.invalidate()
        }

        private fun rememberPad() {
            val band = displayedPad ?: return
            padW = band.width.toDouble().coerceAtLeast(1.0)
            padH = band.height.toDouble().coerceAtLeast(1.0)
        }

        private fun beginRelScroll() {
            if (relScrolling) return
            relScrolling = true
            val p = cursorModel.position
            send(Input.scrollGesture(ScrollPhase.BEGAN, p.first, p.second))
        }

        private fun endRelScroll() {
            if (!relScrolling) return
            relScrolling = false
            val p = cursorModel.position
            send(Input.scrollGesture(ScrollPhase.ENDED, p.first, p.second))
        }

        private fun move(e: MotionEvent) {
            when (mode) {
                Mode.PENDING -> {
                    velocity.add(e.eventTime, e.x, e.y)
                    if (hypot(e.x - downX, e.y - downY) > slop) {
                        main.removeCallbacks(holdRunnable)
                        mode = Mode.SCROLL
                        normalized(downX, downY, true)?.let { p -> send(Input.scrollGesture(ScrollPhase.BEGAN, p.first, p.second)) }
                        lastX = downX; lastY = downY
                        scrollTo(e.x, e.y)
                    }
                }
                Mode.SCROLL -> { velocity.add(e.eventTime, e.x, e.y); scrollTo(e.x, e.y) }
                Mode.HELD -> if (hypot(e.x - downX, e.y - downY) > slop) {
                    mode = Mode.DRAG
                    normalized(downX, downY, true)?.let { p ->
                        downLatched()
                        pointer(PointerAction.MOVE, p); pointer(PointerAction.LEFT_DOWN, p)
                    }
                    normalized(e.x, e.y, true)?.let { p -> pointer(PointerAction.MOVE, p) }
                    lastX = e.x; lastY = e.y
                }
                Mode.DRAG -> {
                    normalized(e.x, e.y, true)?.let { p -> pointer(PointerAction.MOVE, p) }
                    lastX = e.x; lastY = e.y
                }
                Mode.TWO -> pinchLocal(e)
                else -> {}
            }
        }

        private fun span(e: MotionEvent) = hypot(e.getX(0) - e.getX(1), e.getY(0) - e.getY(1))

        private fun click(p: Pair<Double, Double>) = withLatched {
            if (!viewerMirrorMode) expectInlineField(p, hostList)
            pointer(PointerAction.MOVE, p); pointer(PointerAction.LEFT_DOWN, p); pointer(PointerAction.LEFT_UP, p)
            showTapRipple(p)
        }

        private fun rightClick(p: Pair<Double, Double>) {
            performHapticFeedback(HapticFeedbackConstants.CONTEXT_CLICK)
            withLatched { pointer(PointerAction.MOVE, p); pointer(PointerAction.RIGHT_DOWN, p); pointer(PointerAction.RIGHT_UP, p) }
            showTapRipple(p)
        }

        private var dragMods: List<Long> = emptyList()
        private fun downLatched() {
            dragMods = latched.toList()
            modifiersDown(dragMods)
        }
        private fun upLatched() {
            modifiersUp(dragMods)
            dragMods = emptyList()
            clearLatches()
        }

        private fun scrollTo(x: Float, y: Float) {
            val v = videoRect()
            if (v.width() <= 0) return
            val dx = (x - lastX) / v.width(); val dy = (y - lastY) / v.height()
            lastX = x; lastY = y
            if (dx == 0f && dy == 0f) return
            normalized(x, y, true)?.let { p -> send(Input.scroll(p.first, p.second, dx * scrollGain, dy * scrollGain)) }
        }

        private fun endScroll(coast: Boolean) {
            val p = normalized(lastX, lastY, true) ?: (0.5 to 0.5)
            send(Input.scrollGesture(ScrollPhase.ENDED, p.first, p.second))
            if (!coast) return
            val (vx, vy) = velocity.velocity()
            momentum.start(vx, vy, p, scrollGain)
        }
    }

    private class VelocityTracker {
        private val t = LongArray(8); private val xs = FloatArray(8); private val ys = FloatArray(8)
        private var n = 0
        fun clear() { n = 0 }
        /** Moves earlier samples with a tracked point so a finger leaving does not look like a flick. */
        fun shift(dx: Float, dy: Float) {
            if (dx == 0f && dy == 0f) return
            for (i in 0 until n) { xs[i] += dx; ys[i] += dy }
        }
        fun add(time: Long, x: Float, y: Float) {
            if (n == 8) { System.arraycopy(t, 1, t, 0, 7); System.arraycopy(xs, 1, xs, 0, 7); System.arraycopy(ys, 1, ys, 0, 7); n = 7 }
            t[n] = time; xs[n] = x; ys[n] = y; n++
        }
        fun velocity(): Pair<Float, Float> {
            if (n < 2) return 0f to 0f
            var i = 0
            while (i < n - 2 && t[n - 1] - t[i] > 100) i++
            val dt = (t[n - 1] - t[i]) / 1000f
            if (dt <= 0f) return 0f to 0f
            return (xs[n - 1] - xs[i]) / dt to (ys[n - 1] - ys[i]) / dt
        }
    }

    private inner class Momentum {
        private var vx = 0.0; private var vy = 0.0
        private var at: Pair<Double, Double> = 0.5 to 0.5
        private var spanW = 0.0
        private var spanH = 0.0
        private var scrollGain = 1.0
        private var running = false
        private var last = 0L
        private val minimumSpeed = dp(150).toDouble()
        private val tick = object : Runnable {
            override fun run() {
                if (!running) return
                val now = SystemClock.uptimeMillis()
                val dt = min((now - last) / 1000.0, 0.1)
                last = now
                val decay = Math.pow(0.96, dt * 60)
                vx *= decay; vy *= decay
                val stepX = vx * dt; val stepY = vy * dt
                if (hypot(stepX, stepY) < dp(1) * 0.3) { stop(); return }
                step(stepX, stepY)
                main.postDelayed(this, 16)
            }
        }

        fun start(vx0: Float, vy0: Float, p: Pair<Double, Double>, gain: Double, spanW: Double = 0.0, spanH: Double = 0.0) {
            stop()
            if (hypot(vx0.toDouble(), vy0.toDouble()) < minimumSpeed) return
            vx = vx0.toDouble(); vy = vy0.toDouble(); at = p
            this.spanW = spanW
            this.spanH = spanH
            scrollGain = gain
            running = true
            send(Input.scrollGesture(ScrollPhase.MOMENTUM_BEGAN, p.first, p.second))
            step(vx / 60, vy / 60)
            last = SystemClock.uptimeMillis()
            main.postDelayed(tick, 16)
        }

        private fun step(dx: Double, dy: Double) {
            if (spanW > 0.0 && spanH > 0.0) {
                val step = PictureScroll.step(dx * scrollGain, dy * scrollGain, spanW, spanH) ?: return
                PictureScroll.scroll(at.first, at.second, step.first, step.second)?.let { send(it) }
                return
            }
            val v = videoRect()
            if (v.width() <= 0) return
            send(Input.scroll(at.first, at.second, dx / v.width() * scrollGain, dy / v.height() * scrollGain))
        }

        fun stop(notify: Boolean = true) {
            if (!running) return
            running = false
            main.removeCallbacks(tick)
            if (notify) send(Input.scrollGesture(ScrollPhase.MOMENTUM_ENDED, at.first, at.second))
        }
    }

    private fun keyButton(label: String, accessibleLabel: String, row: LinearLayout = keyRow,
                          gap: Int = DesignTokens.Space.SM_DP, flat: Boolean = false, action: () -> Unit): Button {
        val b = Button(context)
        b.text = label
        b.contentDescription = accessibleLabel
        styleKey(b, false, flat)
        b.isSingleLine = true
        val touchSize = dp(DesignTokens.MinTarget.ANDROID)
        b.minWidth = touchSize; b.minimumWidth = touchSize
        b.minHeight = touchSize; b.minimumHeight = touchSize
        val inset = dp(DesignTokens.Space.MD_DP)
        b.setPadding(inset, 0, inset, 0)
        b.isFocusable = false
        b.setOnClickListener { action() }
        val lp = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT)
        lp.marginEnd = dp(gap)
        row.addView(b, lp)
        return b
    }

    private fun latchButton(label: String, accessibleLabel: String, flag: Long) {
        val b = keyButton(label, accessibleLabel) {}
        b.setOnClickListener {
            if (latched.remove(flag)) styleKey(b, false) else { latched.add(flag); styleKey(b, true) }
        }
        latchButtons[flag] = b
    }

    /** A C16 key cap: bg.control, or bg.brandSubtle with text.brand when [on]. [flat] strips are dense (radius.xs). */
    private fun styleKey(b: Button, on: Boolean, flat: Boolean = false) {
        b.isSelected = on && (b in latchButtons.values || b === terminalControl)
        KeyCaps.style(b, if (on) KeyLatch.LATCHED else KeyLatch.OFF, dense = flat)
    }

    /** Choose window, Unlock, Show Mac Desktop and Control-C keep their pre-313 look; other lanes own them. */
    private fun styleEditorButton(b: Button, primary: Boolean) {
        val states = arrayOf(intArrayOf(-android.R.attr.state_enabled), intArrayOf())
        val color = if (primary) DesignTokens.Neutral.ACTION else DesignTokens.Neutral.CONTROL
        val ink = if (primary) DesignTokens.Neutral.ON_ACTION else DesignTokens.Neutral.TEXT
        val body = pill(color, dp(8).toFloat()).apply {
            setColor(ColorStateList(states, intArrayOf(DesignTokens.Neutral.SURFACE, color)))
        }
        b.setTextColor(ColorStateList(states, intArrayOf(DesignTokens.Neutral.SUPPORTING, ink)))
        val ripple = if (primary) DesignTokens.withAlpha(DesignTokens.Neutral.ON_ACTION, 0.2f)
            else DesignTokens.withAlpha(DesignTokens.Neutral.TEXT, 0.22f)
        b.background = RippleDrawable(ColorStateList.valueOf(ripple), body, null)
    }

    private fun pill(color: Int, radius: Float = dp(DesignTokens.Radius.LG_DP).toFloat()) = GradientDrawable().apply {
        setColor(color); cornerRadius = radius
    }

    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()

    private companion object {
        /** C17 privacy cover mark, dp. */
        const val COVER_MARK_DP = 64
        /** The iPhone's ClipboardPolicy.chipLifetime: the chip's run while it is on screen. */
        const val CLIPBOARD_CHIP_MS = 20_000L
    }

    private fun ordinaryWindowForKeyboardReflow() = !viewerMirrorMode && !waiting && !signInOpen &&
        !viewerModeLandingVisible && macTerminalPane == null && !canOpenTerminalKeyboard() &&
        activeWindow() != null && hostList?.virtualDesktop != 1

    private fun usesLiveWindowViewport() =
        fitWindowAboveKeyboard && imeVisible && keyboardCropsPicture() && ordinaryWindowForKeyboardReflow()

    /** The usable picture in dp, independent of local zoom. Terminal and opted-in windows can use the live slot. */
    fun fitPicture(): ScopedFit.Picture? {
        if (macTerminalPane != null) return null
        val density = resources.displayMetrics.density
        if (density <= 0f || width <= 0 || height <= 0) return null
        if (canOpenTerminalKeyboard()) {
            if (!laidOutTerminalPicture || isLayoutRequested) return null
            // The editor and keys can be retired before Android finishes hiding its IME. Keep
            // the last fitted size until the closed insets arrive, then publish the full slot.
            if (terminalImeShowing() && terminalInput?.hasFocus() != true) return null
            return ScopedFit.pictureDp(displayedSlot, density)
        }
        if (usesLiveWindowViewport()) return ScopedFit.pictureDp(displayedSlot, density)
        return ScopedFit.pictureDp(fitPicturePixels(), density)
    }

    private fun fitPicturePixels(): PixelRect {
        val picture = picturePane()
        val pad = ScopedFit.hostTrackpadTop(trackpadBand(keyboardClosed = true), null, picture)
        return ScopedFit.usablePixels(
            width, streamWindowHeight, picture,
            ScopedFit.Insets(safeLeft, safeTop, safeRight, systemBottom),
            hostChromeCut(picture), pad,
        )
    }

    /** The size the Mac takes as points. See [fitPicture]. */
    fun panelSizeDp(): Pair<Double, Double> {
        val picture = fitPicture() ?: return 1.0 to 1.0
        return picture.widthDp to picture.heightDp
    }

    fun addSurfaceCallback(cb: SurfaceHolder.Callback) = surface.holder.addCallback(cb)

    private class WindowTile(context: Context, var windowId: Long) : LinearLayout(context) {
        val image = ImageView(context)
        val caption = TextView(context)
        var bound: ByteArray? = null
        var decoded: Bitmap? = null

        init {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            isClickable = true
            isFocusable = true
            val density = resources.displayMetrics.density
            val inset = (8 * density).toInt()
            setPaddingRelative(inset, 0, inset, 0)
            minimumWidth = (SessionPill.TAB_DP * density).toInt()
            minimumHeight = (48 * density).toInt()
            image.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
            image.scaleType = ImageView.ScaleType.FIT_CENTER
            addView(image, LinearLayout.LayoutParams((48 * density).toInt(), (32 * density).toInt()))
            caption.isSingleLine = true
            caption.ellipsize = TextUtils.TruncateAt.END
            caption.textSize = 14f
            caption.maxWidth = (88 * density).toInt()
            caption.setTextColor(DesignTokens.Neutral.TEXT)
            caption.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
            addView(caption, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply {
                marginStart = inset
            })
        }
    }

}

/**
 * The picture while the software keyboard is open. Mirror uses its selected scale, a shared
 * window its FIT, and the remaining sources the full slot width. Zoom grows that base while the
 * caret is kept in the visible slot.
 */
internal object KeyboardPicture {
    /**
     * The scale the keyboard's slot draws with: Mirror's own Fill/Fit, the shared window's FIT, and
     * none (the full slot width) for the whole-host Desktop and the other sources.
     */
    fun scale(mirror: Boolean, mirrorScale: PictureScale, sharedWindow: Boolean): PictureScale? = when {
        mirror -> mirrorScale
        sharedWindow -> PictureFill.windowShareScale
        else -> null
    }

    fun frame(
        slot: PictureBox, videoW: Int, videoH: Int, keyboard: Boolean, caret: Float?, closed: PictureBox,
    ): PictureBox = if (keyboard) open(slot, videoW, videoH, caret) else closed

    fun open(
        slot: PictureBox, videoW: Int, videoH: Int, caret: Float?,
        scale: PictureScale? = null, zoom: Float = 1f,
    ): PictureBox {
        if (slot.width <= 0f || slot.height <= 0f || videoW <= 0 || videoH <= 0) {
            return PictureBox(slot.centerX, slot.centerY, slot.centerX, slot.centerY)
        }
        val baseWidth = scale?.let { PictureFill.base(slot, videoW, videoH, it).width } ?: slot.width
        val width = baseWidth * zoom
        val height = width * videoH.toFloat() / videoW.toFloat()
        val left = slot.centerX - width / 2f
        val top = if (height <= slot.height) {
            slot.centerY - height / 2f
        } else {
            val fraction = (caret ?: 1f).coerceIn(0f, 1f)
            val preferred = slot.centerY - fraction * height
            preferred.coerceIn(slot.bottom - height, slot.top)
        }
        return PictureBox(left, top, left + width, top + height)
    }

    fun visible(frame: PictureBox, slot: PictureBox): PictureBox = PictureBox(
        max(frame.left, slot.left), max(frame.top, slot.top),
        min(frame.right, slot.right), min(frame.bottom, slot.bottom),
    )

    fun hits(frame: PictureBox, slot: PictureBox, x: Float, y: Float): Boolean {
        val seen = visible(frame, slot)
        return x >= seen.left && x < seen.right && y >= seen.top && y < seen.bottom
    }
}

/**
 * A three- or four-finger stroke the Mac already accepts as kind 28. Two fingers never arm it.
 * Distances are in the same unit as the points (the view passes dp).
 */
internal class MacGesture(
    private val chordTravel: Float,
    private val swipeDistance: Float,
    private val flickDistance: Float,
    private val flickSpeed: Float = 500f,
    private val chordWindowMs: Long = 150,
    private val flickWindowMs: Long = 50,
    private val axisRatio: Float = 1.3f,
    private val swipeShare: Float = 0.5f,
    private val pinchRatio: Float = 0.25f,
) {
    data class Decision(val name: String, val fingers: Int)

    private class Finger(val landedAt: Long, val x0: Float, val y0: Float, var x: Float, var y: Float)

    private class Other(val startX: Float, val startY: Float, var x: Float, var y: Float)

    private val fingers = mutableMapOf<Int, Finger>()
    private val others = mutableMapOf<Int, Other>()
    private val track = ArrayList<Pair<Long, Pair<Float, Float>>>()
    private var travelled = false
    private var cancelledEarly = false
    private var done = false
    private var armedBy = emptyList<Int>()
    private val armedAt = HashMap<Int, Pair<Float, Float>>()

    fun active(): Boolean = fingers.isNotEmpty()

    fun clear() {
        fingers.clear()
        others.clear()
        track.clear()
        travelled = false
        cancelledEarly = false
        done = false
        armedBy = emptyList()
        armedAt.clear()
    }

    fun down(id: Int, x: Float, y: Float, time: Long) {
        if (fingers.isEmpty()) clear()
        if (fingers.containsKey(id)) {
            move(id, x, y, time)
            return
        }
        fingers[id] = Finger(time, x, y, x, y)
        if (fingers.size >= 5) done = true
        if (armedBy.isNotEmpty()) {
            others[id] = Other(x, y, x, y)
            return
        }
        if (fingers.size < 3 || travelled) return
        val ordered = fingers.entries.sortedWith(compareBy({ it.value.landedAt }, { it.key }))
        val three = ordered.takeLast(3)
        val first = three.first().value.landedAt
        if (!done && !cancelledEarly && time - first <= chordWindowMs) {
            armedBy = three.map { it.key }.sorted()
            for (armed in armedBy) {
                val finger = fingers.getValue(armed)
                armedAt[armed] = finger.x to finger.y
            }
            for ((otherId, finger) in fingers) {
                if (otherId !in armedAt) others[otherId] = Other(finger.x, finger.y, finger.x, finger.y)
            }
            track.clear()
            track.add(time to centroid(armedAt))
        }
    }

    fun move(id: Int, x: Float, y: Float, time: Long) {
        val finger = fingers[id] ?: return
        finger.x = x
        finger.y = y
        if (armedBy.isEmpty()) {
            if (hypot(x - finger.x0, y - finger.y0) >= chordTravel) travelled = true
            return
        }
        others[id]?.let { it.x = x; it.y = y }
        if (!done && id in armedBy) track.add(time to centroid(nowOfArmed()))
    }

    fun up(id: Int, x: Float, y: Float, time: Long): Decision? {
        move(id, x, y, time)
        val finger = fingers[id] ?: return null
        others[id]?.let { it.x = x; it.y = y }
        var decision: Decision? = null
        if (id in armedBy && !done) {
            done = true
            decision = decide(time)
        }
        fingers.remove(id)
        return if (finger.landedAt >= 0) decision else null
    }

    private fun nowOfArmed(): Map<Int, Pair<Float, Float>> {
        val now = HashMap<Int, Pair<Float, Float>>()
        for (id in armedBy) {
            val finger = fingers[id]
            now[id] = if (finger != null) finger.x to finger.y else armedAt.getValue(id)
        }
        return now
    }

    private fun decide(time: Long): Decision? {
        val now = nowOfArmed()
        val start = centroid(armedAt)
        val end = centroid(now)
        val dx = end.first - start.first
        val dy = end.second - start.second
        val travel = hypot(dx, dy)
        val movers = others.filter { hypot(it.value.x - it.value.startX, it.value.y - it.value.startY) >= chordTravel }
        val count = min(3 + movers.size, 4)
        val flicked = travel >= flickDistance && speed(end, time) >= flickSpeed
        if (travel >= swipeDistance || flicked) {
            val major = max(abs(dx), abs(dy))
            val minor = min(abs(dx), abs(dy))
            if (major >= axisRatio * minor) {
                val name = if (abs(dx) > abs(dy)) {
                    if (dx < 0f) "swipeLeft" else "swipeRight"
                } else {
                    if (dy < 0f) "swipeUp" else "swipeDown"
                }
                val axisX = if (name == "swipeLeft") -1f else if (name == "swipeRight") 1f else 0f
                val axisY = if (name == "swipeUp") -1f else if (name == "swipeDown") 1f else 0f
                val along = dx * axisX + dy * axisY
                fun share(fromX: Float, fromY: Float, toX: Float, toY: Float) =
                    (toX - fromX) * axisX + (toY - fromY) * axisY
                val together = armedBy.all { id ->
                    val from = armedAt.getValue(id)
                    val at = now.getValue(id)
                    share(from.first, from.second, at.first, at.second) >= swipeShare * along
                } && movers.values.all { share(it.startX, it.startY, it.x, it.y) > -swipeShare * along }
                if (together && along != 0f) return Decision(name, count)
            }
        }
        val before = HashMap<Int, Pair<Float, Float>>(armedAt)
        val after = HashMap(now)
        for ((id, other) in movers) {
            before[id] = other.startX to other.startY
            after[id] = other.x to other.y
        }
        val r0 = spread(before, centroid(before))
        val r1 = spread(after, centroid(after))
        if (r0 <= 0f) return null
        val change = r1 / r0
        if (change <= 1f - pinchRatio) return Decision("pinch", count)
        if (change >= 1f + pinchRatio) return Decision("spread", count)
        return null
    }

    private fun speed(end: Pair<Float, Float>, time: Long): Float {
        if (track.isEmpty()) return 0f
        var from = track.first()
        for (sample in track) if (sample.first <= time - flickWindowMs) from = sample
        val dt = (time - from.first) / 1000f
        if (dt <= 0f) return 0f
        return hypot(end.first - from.second.first, end.second - from.second.second) / dt
    }

    private fun centroid(points: Map<Int, Pair<Float, Float>>): Pair<Float, Float> {
        if (points.isEmpty()) return 0f to 0f
        var x = 0f
        var y = 0f
        for (id in points.keys.sorted()) {
            x += points.getValue(id).first
            y += points.getValue(id).second
        }
        val n = points.size.toFloat()
        return x / n to y / n
    }

    private fun spread(points: Map<Int, Pair<Float, Float>>, center: Pair<Float, Float>): Float {
        if (points.isEmpty()) return 0f
        var total = 0f
        for (id in points.keys.sorted()) {
            val point = points.getValue(id)
            total += hypot(point.first - center.first, point.second - center.second)
        }
        return total / points.size
    }

    companion object {
        const val GENERATION = 1

        fun accepts(gestures: Int?) = (gestures ?: 0) >= GENERATION
    }
}

/**
 * The host's picture bitrates (`SettingsChoices.bitrate` / `QualityPreset`), ascending.
 * Kind 17 carries one of these in the existing `bitrate` field. A value outside the list is refused.
 */
internal object PictureQuality {
    val choices = listOf(4_000_000, 8_000_000, 15_000_000, 25_000_000, 40_000_000, 80_000_000, 150_000_000)

    fun title(bitrate: Int): String {
        val name = when (bitrate) {
            4_000_000 -> "Low"
            8_000_000 -> "Efficient"
            15_000_000 -> "Balanced"
            25_000_000 -> "High"
            40_000_000 -> "Pro"
            80_000_000 -> "Ultra"
            150_000_000 -> "Extreme"
            else -> null
        }
        val rate = if (bitrate % 1_000_000 == 0) "${bitrate / 1_000_000}"
            else String.format(java.util.Locale.US, "%.1f", bitrate / 1_000_000.0)
        return if (name == null) "Custom — $rate Mbps" else "$name — $rate Mbps"
    }

    /** `settings.bitrate` from kind 16. Missing means the viewer has not been told, so it sends nothing. */
    fun hostBitrate(state: Map<String, Any?>): Int? {
        val settings = state["settings"] as? Map<*, *> ?: return null
        val value = when (val raw = settings["bitrate"]) {
            is Int -> raw.toLong()
            is Long -> raw
            is Double -> if (raw == Math.rint(raw)) raw.toLong() else return null
            else -> return null
        }
        if (value !in 1..Int.MAX_VALUE.toLong()) return null
        return value.toInt()
    }

    /** Kind 17 body: the existing HostSettingsChange fields for one picture preset. */
    fun change(token: Int, bitrate: Int): Map<String, Int>? {
        if (token <= 0 || bitrate !in choices) return null
        return linkedMapOf("token" to token, "bitrate" to bitrate)
    }
}
