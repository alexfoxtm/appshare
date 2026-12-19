package expo.modules.appsharemirror

import android.util.Log
import expo.modules.kotlin.exception.CodedException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.util.UUID
import kotlin.coroutines.coroutineContext
import kotlin.time.Duration
import kotlin.time.Duration.Companion.nanoseconds

class MirrorSession internal constructor(
  val decoder: MirrorFrameDecoder,
  private val nanoTime: () -> Long,
  /** The legacy editor-identity fixture stays closed. Desktop taps use scoped kind 207. */
  private val hostFocusTransport: MirrorHostFocusTransport = MirrorHostFocusTransport.Closed,
) {
  @JvmOverloads
  constructor(decoder: MirrorFrameDecoder = UnavailableFrameDecoder()) : this(decoder, System::nanoTime)

  sealed interface Connection {
    data object Idle : Connection
    sealed interface Live : Connection {
      val macId: String
    }
    data class Connecting(override val macId: String) : Live
    data class Connected(override val macId: String, val macName: String) : Live
    data class Reconnecting(override val macId: String, val attempt: Int) : Live
    data class Closed(
      val macId: String,
      val reason: String,
      val message: String?,
    ) : Connection
  }

  sealed interface Share {
    data object None : Share
    data class Starting(val target: String) : Share
    data class SharingScreen(val displayId: String?, val picture: MirrorGeometry.Size) : Share
    data class SharingWindow(val app: String, val title: String, val picture: MirrorGeometry.Size) : Share
    data class Ended(val reason: String, val endedOwner: String) : Share
  }

  enum class ShareTarget { SCREEN, WINDOW }

  data class Sources(
    val screenOffered: Boolean = false,
    val displayId: String? = null,
    val displays: List<MirrorMirrorGrant.Display> = emptyList(),
    val canControl: Boolean = false,
    val inputPaused: Boolean = false,
    val windowOffered: Boolean = false,
    val devicePicker: Boolean = false,
    /** The version 2 pending window choices, only while the Mac's offer is available. */
    val windowOffer: MirrorWindowOffer? = null,
    /** "available", "pending" or "active"; null when the Mac offers no control. */
    val controlState: String? = null,
    /** Local presentation revision for the current control cycle; never a wire identity. */
    val controlRevision: String? = null,
    /** Why a live picture has no control offer: "taken" or "stopped". */
    val controlHold: String? = null,
    /** True only with active control and the live keyboard responder. */
    val controlKeyboard: Boolean = false,
    val onlyDisplay: Boolean? = null,
    val mirrorAudio: MirrorAudioStatus? = null,
    /** The Mac's Spaces offer, only under a live whole-display control grant. */
    val spaces: MirrorSpacesOffer? = null,
    /** A valid offer, an ownership identity and a live whole-display lease. */
    val canSelectSpaces: Boolean = false,
    /** Opaque identity of one attachment (session, display, grant); never the grant. */
    val spacesOwnership: String? = null,
    /** The desktop our running switch is leaving for, once the Mac showed it. */
    val switchingSpace: String? = null,
    /** The Mac's advertised CFBundleShortVersionString; null when it sends none. */
    val hostVersion: String? = null,
    val deniedPermission: String? = null,
    /**
     * The Mac's own lock state from its window list: its screen is locked
     * ("macLocked") or another user is on its console ("otherUserOnScreen").
     * Null when the list says neither. Never a guess from a missing list.
     */
    val unavailable: String? = null,
  )

  private var connectionState: Connection = Connection.Idle
  var connection: Connection
    get() = connectionState
    private set(value) {
      if (value != connectionState) {
        connectionState = value
        onConnection?.invoke(value)
      }
    }
  var share: Share = Share.None
    private set(value) {
      if (value != field) {
        field = value
        onShare?.invoke(value)
      }
    }
  var sources: Sources = Sources()
    set(value) {
      // iOS publishes a Sources only when it differs from the held one
      // (`didSet` equality); Android republished an equal catalog on every
      // window list, which crossed the bridge and re-rendered the whole
      // stage for nothing. Same rule here: content is the change.
      if (value == field) return
      field = value
      onSources?.invoke(value)
    }

  var onConnection: ((Connection) -> Unit)? = null
  var onShare: ((Share) -> Unit)? = null
  var onSources: ((Sources) -> Unit)? = null
  var onHostSettings: ((MirrorHostSettings) -> Unit)? = null
  /** One accepted window icon crossed to JavaScript; never a file, never logged. */
  var onWindowArtwork: ((MirrorWindowArtwork) -> Unit)? = null
  /**
   * The Mac's text focus changed. The payload carries only
   * editability and the caret's frame, never field text or content.
   */
  var onTextInputFocus: ((MirrorTextInputFocus) -> Unit)? = null

  /**
   * The slow-link verdict changed. Fed by the live link's own ping round
   * trips; only a change is published, never a periodic repeat.
   */
  var onSlowLink: ((Boolean) -> Unit)? = null

  private val slowLink = MirrorSlowLinkRule()
  @Volatile private var slowLinkValue = false

  /** The last published verdict; the module's getter serves a late screen. */
  internal val isSlowLink: Boolean get() = slowLinkValue

  /** One change's outcome: what was asked, whether the Mac took it, and the state it answered with. */
  data class MirrorQualityAnswer(
    val field: MirrorQualityField,
    /** The exact value asked, or null for Auto. */
    val requested: Double?,
    val applied: Boolean,
    val settings: MirrorHostSettings,
  )

  /** First frame of the current share, with the share's target (§4.4). */
  var onFirstFrame: ((Int, MirrorGeometry.Size, ShareTarget) -> Unit)? = null

  /** A later frame of the same share changed size (§5.5, no readiness). */
  var onPictureSizeChanged: ((Int, MirrorGeometry.Size) -> Unit)? = null
  var onShareEnded: (() -> Unit)? = null

  var onCapturePointerRelease: (() -> ByteArray?)? = null
  var lastFrame: Triple<Int, MirrorGeometry.Size, ShareTarget>? = null
    private set
  var transport: MirrorTransport? = null
  internal var homeTransport: MirrorHomeTransport? = null
  internal var audioDevice: MirrorAudioDevice? = null
  private var audioSession: MirrorAudioSession? = null
  /**
   * The app icons of the one live choices list. Cleared on choose, close,
   * lock, background, a new list or leaving; kept in memory only.
   */
  private var artwork = MirrorWindowArtworkStore()
  /** Deterministic test seam for the bounded picture decode. */
  internal var artworkDecoder: (ByteArray) -> Boolean = MirrorWindowArtworkStore::decodeArtwork

  data class PictureGrant(
    val owner: Int, val generation: Int, val scope: String,
    val window: MirrorSingleWindow.Granted? = null,
    /** The display this picture belongs to; a changed display retires old readiness. */
    val display: String = "",
  )

  internal data class PictureAccess(
    val ingress: PictureGrant?,
    val display: PictureGrant?,
    val ingressGeneration: Long = 0,
    val displayGeneration: Long = 0,
    val ingressDeadline: Long? = null,
  )

  @Volatile private var windowFocus: MirrorModuleLifetime.RouteFocus? = null
  @Volatile private var publishedAccess = PictureAccess(null, null)
  internal val pictureAccess: PictureAccess
    get() {
      val access = publishedAccess
      val focus = windowFocus
      val windowRevoked = access.ingress?.window != null &&
        (focus == null || !focus.foreground.ownsFocus(focus) ||
          access.ingressDeadline?.let { !beforeDeadline(it) } == true)
      if (revokedEpoch == connectEpoch || windowRevoked) return access.copy(ingress = null, display = null)
      return access
    }
  internal var pictureBinding: MirrorPictureBinding? = null
    private set

  /**
   * Nanoseconds left in the opening whose picture has not been drawn yet, or
   * null when none is in flight. A surface holding the last frame never
   * invents a bound of its own: it lets go at this same deadline.
   */
  internal fun pictureOpeningRemainingNanos(access: PictureAccess): Long? =
    access.ingressDeadline?.let { (it - nanoTime()).coerceAtLeast(0) }

  internal fun installPictureBinding(binding: MirrorPictureBinding) {
    check(pictureBinding == null)
    pictureBinding = binding
  }

  private data class RouteShare(val owner: String, val focus: MirrorModuleLifetime.RouteFocus)

  private class PendingShare(
    val id: UUID,
    val generation: Int,
    val request: MirrorViewerModeRequest,
    val deadline: Long,
    val deferred: CompletableDeferred<Unit>,
    val timeout: Job,
    val admitted: MirrorModuleLifetime.Foreground?,
    val route: RouteShare?,
    var sent: Boolean = false,
    var grant: PictureGrant? = null,
    var initialStream: MirrorStreamPreferences? = null,
    var sentUpdate: MirrorStreamPreferences? = null,
    /** The version 2 window choice this operation committed, if any. */
    var choiceSent: String? = null,
    /** The choice caller waiting for the Mac's handoff of the exact window. */
    var choiceWaiter: CompletableDeferred<Unit>? = null,
  ) {
    fun needsUpdate(stream: MirrorStreamPreferences): Boolean {
      val last = sentUpdate ?: initialStream ?: return false
      return !stream.sameChoice(last)
    }

    val focus get() = route?.focus
    val singleWindowVersion: Int get() = request.singleWindow ?: 1
  }

  private class PendingRegrant(
    val id: UUID,
    val request: MirrorViewerModeRequest,
    val picture: PictureGrant,
    val deadline: Long,
    val deferred: CompletableDeferred<Unit>,
    val timeout: Job,
    val focus: MirrorModuleLifetime.RouteFocus?,
    var sent: Boolean = false,
  )

  /** One sent ask, from its 216 until the grant is acknowledged or withdrawn. */
  private class ControlAsk(
    val id: UUID,
    val request: String,
    val display: String,
    val picture: PictureGrant,
    /** The visible mount this ask was made on; a rehost retires it. */
    val presentation: MirrorPresentation?,
    val deadline: Long,
    val timeout: Job,
    val focus: MirrorModuleLifetime.RouteFocus?,
    /** Readiness at ask admission; a loss retires the ask. */
    val readiness: Long,
    var sent: Boolean = false,
    var pending: String? = null,
  )

  /** The Mac's approval of this connection's ask, before and after the frame ack. */
  private class ControlGrant(
    val scope: String,
    val request: String,
    val generation: String,
    val display: String,
    val picture: PictureGrant,
    val presentation: MirrorPresentation?,
    val focus: MirrorModuleLifetime.RouteFocus?,
    val revision: Long,
    /** Advances only on a fresh render after a clean parameter-set change. */
    var readiness: Long,
    /** A clean resize replaces the lease, but keeps this grant's selection. */
    var selectedInputMode: String = MirrorInputMode.DIRECT_TOUCH,
  )

  /**
   * A stop that is on the wire but not yet confirmed by a fresh view-only
   * catalog. It keeps the exact link and generation bounded: no new ask starts
   * and the link closes if confirmation does not arrive before [deadline].
   */
  private class ControlWithdrawal(
    val id: UUID,
    val request: String,
    val scope: String?,
    val generation: String,
    val display: String,
    val pictureScope: String?,
    val owner: Int,
    val deadline: Long,
    val timeout: Job,
    /** Every host generation this control cycle already consumed. */
    val consumed: Set<String>,
  )

  /**
   * A selection refused only because a Stop was still unconfirmed. It is
   * resumed after a fresh retirement proves the stop, and only while the exact
   * catalog generation and display are still the requested ones.
   */
  private class QueuedSelection(
    val id: UUID,
    val request: MirrorViewerModeRequest,
    val picture: PictureGrant?,
    val deferred: CompletableDeferred<Unit>,
    val admitted: MirrorModuleLifetime.Foreground?,
    val route: RouteShare?,
    val window: Boolean,
    val epoch: Int,
  )

  private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
  private val shareMutex = Mutex()
  private val pictureIngressLock = Any()
  @Volatile private var connectEpoch = 0
  private data class RouteReservation(
    val token: String, val macId: String, val revision: String?, val foreground: MirrorModuleLifetime.Foreground,
  )
  private var routeSequence = 0L
  private var pendingRoute: RouteReservation? = null
  private var routeOwner: String? = null
  private var foreground: MirrorModuleLifetime.Foreground? = null
  private var closing = false
  private var link: MirrorLink? = null
  private var transportTurn: Deferred<Result<Map<String, String>>>? = null
  private var pendingHome: MirrorHomeOpen? = null
  private var wireTurn: Job? = null
  /** The one kind-44 floor shared by decoder recovery and the pinch lift. */
  private val keyframeThrottle = MirrorKeyframeThrottle()
  private var keyframeFlush: Job? = null
  private var keyframeFlushAt: Long? = null
  private var keyframeFlushPresentation: MirrorPresentation? = null
  private var shareGeneration = 0
  private var frameId = 0
  private var pendingShare: PendingShare? = null
  private var pendingRegrant: PendingRegrant? = null
  private var runningPicture: PictureGrant? = null
  private var readyPresentation: MirrorPresentation? = null
  /** Readiness of the accepted render behind [readyPresentation]; a loss retires it. */
  private var readyReadiness = 0L
  /**
   * Identity of the accepted render above. A deferred cleanup captures it and
   * retires nothing when a newer render replaced what it displaced.
   */
  @Volatile private var readyEpoch = 0L
  private var pictureSequence: Long? = null
  private var windowList: MirrorWindowList? = null
  private var offerDeadline: Long? = null
  private var offerAlarm: Job? = null
  private var unwatchOwner: (() -> Unit)? = null
  @Volatile private var revokedEpoch: Int? = null
  private var reservedGeneration: String? = null
  internal val streamEpoch get() = connectEpoch
  private var streamPreferences: MirrorStreamPreferences? = null
  private var measuredPane: MirrorGeometry.Size? = null
  /**
   * The resting picture slot JS laid out, with the connection it came from.
   * It sizes a fresh Match display only; the live pane still sizes input.
   */
  @Volatile private var matchRequestSize: Pair<MirrorGeometry.Size, Int>? = null
  private var localCursor = true
  private var committedViewport: MirrorViewportMessage? = null

  // MARK: - Host settings (kind 16/17: quality)

  /**
   * The Mac's settings for this connection as kind 16 last reported them;
   * null before the first one (an older Mac, or not connected yet). The one
   * quality state: the UI reads it, never a copy of its own.
   */
  var hostSettings: MirrorHostSettings? = null
    private set
  /**
   * This device's last acknowledged change per field: the value it set, the
   * value right before it (what Auto restores), and the Home/away domain it
   * set it in. Only a real, answered change records one; a host update that
   * moves that field or the domain retires it, so Auto never reverts a choice
   * this device did not make.
   */
  private class QualityPin(val value: Double, val restore: Double?, val away: Boolean)
  private val qualityPins = mutableMapOf<MirrorQualityField, QualityPin>()
  /** The bitrate this device last set and the Mac confirmed; null while Auto. */
  val qualityPinnedBitrate: Int? get() = qualityPins[MirrorQualityField.BITRATE]?.value?.toInt()
  /** The frame rate limit this device last set and the Mac confirmed; null while Auto. */
  val qualityPinnedMaxFPS: Int? get() = qualityPins[MirrorQualityField.MAX_FPS]?.value?.toInt()
  /** The capture scale this device last set and the Mac confirmed; null while Auto. */
  val qualityPinnedCaptureScale: Double?
    get() = qualityPins[MirrorQualityField.CAPTURE_SCALE]?.value
  /** The bitrate of the change waiting for its readback; null when none waits. */
  val qualityPendingBitrate: Int?
    get() = settingsWaiter?.takeIf { it.field == MirrorQualityField.BITRATE }?.target?.toInt()
  /** The frame rate limit of the change waiting for its readback; null when none waits. */
  val qualityPendingMaxFPS: Int?
    get() = settingsWaiter?.takeIf { it.field == MirrorQualityField.MAX_FPS }?.target?.toInt()
  /** The capture scale of the change waiting for its readback; null when none waits. */
  val qualityPendingCaptureScale: Double?
    get() = settingsWaiter?.takeIf { it.field == MirrorQualityField.CAPTURE_SCALE }?.target
  /** Strictly increasing for this process, never reset (the Mac's token rule). */
  private var settingsToken = 0
  private class SettingsWaiter(
    val token: Int,
    val field: MirrorQualityField,
    val target: Double,
    val automatic: Boolean,
    /** The field's value just before the change; null once a host update makes it unreliable. */
    var restore: Double?,
    /** The domain the change was sent in; a different answer domain invalidates [restore]. */
    val away: Boolean,
    val deferred: CompletableDeferred<MirrorQualityAnswer>,
    val timeout: Job,
  )
  private var settingsWaiter: SettingsWaiter? = null

  /**
   * The installed catalog the Mac sent for one exact offer, keyed by that
   * offer: a catalog from another offer is never read as this one's. In
   * memory only, and dropped with the connection.
   */
  private var installedCatalog: Pair<String, MirrorInstalledCatalog>? = null

  /** The one catalog ask waiting for its answer; a second is refused, not queued. */
  private class InstalledCatalogWaiter(
    val offer: String,
    val deferred: CompletableDeferred<MirrorInstalledCatalog?>,
    var timeout: Job? = null,
  )
  private var installedCatalogWaiter: InstalledCatalogWaiter? = null

  /** The one open ask waiting for its answer, correlated by its exact two ids. */
  private class InstalledOpenWaiter(
    val offer: String,
    val id: String,
    val deferred: CompletableDeferred<MirrorInstalledOpenReply?>,
    var timeout: Job? = null,
  )
  private var installedOpenWaiter: InstalledOpenWaiter? = null

  // Reconnect owner: one retry window per drop until a stable link resets it.
  private var retryAttempt = 0
  private var retryBudget = 0
  private var retryJob: Job? = null
  private var retryTurn: Deferred<Result<Map<String, String>>>? = null
  private var retryClose: Job? = null
  private var stableJob: Job? = null
  /** When the live link opened; a drop is stable only after the policy's window. */
  private var linkOpenedAt: Long? = null
  /** The retry's target, kept so a path change or a return to the app can re-arm it. */
  private var retryMacId: String? = null
  private var retryMacName: String? = null
  /** This wait already fired a fast retry; one per armed wait. */
  private var retryFastFired = false
  /** A retry timer is armed and has not fired yet. */
  private var retryWaiting = false
  /** The last fast retry on [nanoTime]; the floor is measured from it. */
  private var lastFastRetryAt: Long? = null
  private var stopRequested = false
  private var routeRevision: String? = null
  /** This retry window was started by a transport loss, so the route must still admit it. */
  private var retryNeedsRoute = false
  /** The Mac's own goodbye reason for this retry window, so its final close can still say why. */
  private var retryHostReason: String? = null

  /** One terminal fact JS may read back by the exact attempt, fenced by its epoch. */
  private data class AttemptFailure(
    val epoch: Int, val macId: String, val attempt: String, val code: String,
  )
  private var homeFailure: AttemptFailure? = null
  private var startOutcome: AttemptFailure? = null
  /**
   * Best-effort admission preflight for a retry after a transport loss: the
   * saved Home row and its overlay path are still usable. The Home binding
   * installs the route's answer; a plain LAN session never retries.
   */
  internal var canReconnect: (String, String?) -> Boolean = { _, _ -> false }
  /** Fences late callbacks from an attempt retired inside the same retry window. */
  private var openGeneration = 0
  var reconnect: MirrorReconnectPolicy = MirrorReconnectPolicy()

  // MARK: - Control (mirrorControlConsent, Home only)

  private var controlAsk: ControlAsk? = null
  private var controlGrant: ControlGrant? = null
  /** One unconfirmed stop for the exact link; blocks new asks until confirmed or closed. */
  private var controlWithdrawal: ControlWithdrawal? = null
  /**
   * Local presentation revision (control-revision.md): a random lowercase
   * UUID naming one visible eligible offer and one ask/decision cycle. It is
   * never a wire value, credential or permission, and JS actions naming
   * another one are stale.
   */
  @Volatile private var controlPresentationRevision: String? = null
  /** The registration a decision cycle was started from; a replacement is stale. */
  private var controlRevisionFocus: MirrorModuleLifetime.RouteFocus? = null
  /** The offer generation and surface the published revision was minted for. */
  private var controlRevisionGeneration: String? = null
  private var controlRevisionOwner: Int = -1
  private var controlRevisionPresentation: MirrorPresentation? = null
  private var controlRevisionDisplay: String? = null
  private var controlRevisionPicture: PictureGrant? = null
  /** Monotonic input revision, read by the decoder at codec admission. */
  @Volatile private var controlRevision = 0L
  /** The revision a rendered frame must carry before the grant arms input. */
  private var controlAckRevision = Long.MAX_VALUE
  /** Host identities this connection already consumed; a replay can never re-ask them. */
  private val consumedControl = mutableSetOf<String>()
  private var currentCatalog: String? = null
  /** The exact selection waiting for a stop to confirm, if any. */
  private var queuedSelection: QueuedSelection? = null
  @Volatile private var publishedLease: MirrorControlLease? = null
  @Volatile private var controlKeyboardVisible = false
  /** True while the IME holds a live editor for this control presentation. */
  @Volatile private var controlKeyboardResponder = false
  /** The exact editor that claimed the responder; only it may clear the claim. */
  private var controlKeyboardResponderOwner: Any? = null
  /** The lease that editor claimed under: a replacement grant never inherits it. */
  private var controlKeyboardResponderLease: MirrorControlLease? = null
  /**
   * The focus reducer for this control lifetime, reachable only through the
   * subscription of the exact connection epoch and mounted lease scope. It
   * exists only with an armed lease and stays inert until the host negotiates
   * focus metadata.
   */
  private val hostFocus = MirrorHostFocusGate { connectEpoch }
  /**
   * Drives the mounted view's IME. The second argument is true only for the
   * person's own route press, the one path allowed to speak a refusal. True as
   * the answer means the requested state was taken (or, for a show the IME is
   * still deciding, asked); false is a refusal the caller reports instead of
   * assuming success.
   */
  var onControlKeyboard: ((Boolean, Boolean) -> Boolean)? = null
  /** One HID key tap admitted for the live grant; the view resolves its lease. */
  internal var controlKeyLease: (() -> MirrorControlLease?)? = null
  /**
   * The effective input mode changed (selection, grant loss, window swap).
   * The view applies it on the main thread and cancels any stroke it owns.
   */
  var onControlInputMode: ((String) -> Unit)? = null
  /**
   * The Mac's current cursor image (kind 14), or null before one arrives and
   * after a close. The view draws it under a hardware pointer; the host sends
   * one only when the shape changes.
   */
  var cursorShape: MirrorCursorShape? = null
    private set
  /** One call per change of [cursorShape]; the view rebuilds its pointer icon. */
  var onCursorShape: ((MirrorCursorShape?) -> Unit)? = null
  /**
   * Direct Touch unless a Touchpad was selected while an armed full-display
   * grant allowed it. Authority loss resets it, so a stale selection never
   * outlives its grant.
   */
  @Volatile private var inputMode: String = MirrorInputMode.DIRECT_TOUCH
  /** Mirror Spaces: the Mac's offer, the attachment's opaque ownership and the one switch. */
  private val spaces = MirrorSpacesState()

  /**
   * Our own desktop switch is running: input is off while the lease and its
   * attachment stay, so the Mac's pending and renewal read as one suspended
   * consent, never a withdrawal.
   */
  private var controlSuspendedForSwitch = false

  /** Bounds the wait for the Mac's renewal; cancelled by every end. */
  private var switchTimeout: Job? = null
  private class PendingControlMove(
    val lease: MirrorControlLease,
    var pointer: MirrorControlEvent.Pointer,
    var payload: ByteArray,
  )
  private var pendingControlMove: PendingControlMove? = null
  private var controlWrites = 0
  /**
   * Committed text waiting for the wire, paced: each unit is one text run or
   * one key tap, handed over whole, and only a few units are in flight at
   * once. Later text waits here instead of taking the queue's last places; a
   * press, Stop, lease change, background, lock or keyboard close drops what
   * is left.
   */
  private val textPacer = MirrorTextPacer()
  private var pendingTextLease: MirrorControlLease? = null
  private var pendingTextCurrent: () -> Boolean = { true }
  @Volatile internal var lastControlStopReason: ControlStopReason? = null
    private set
  /** Latched on Main while one lease retirement is being published. */
  private var controlRetiring = false
  /**
   * A short window-focus loss suspends input without retiring control: the
   * grant, the lease and its revision stay. Only balancing releases may still
   * reach the wire. Cleared by focus regain or any real retirement.
   */
  private var controlFocusSuspended = false
  /** The mode-change fence over the async input queue; reset per connection. */
  private val inputFence = MirrorInputFence<PointerPress>()
  /** The last pointer fraction that reached the wire, for the fence's balancing up. */
  private var lastPointerPoint: MirrorGeometry.Point? = null

  /** One held pointer button: the lease that pressed it and the up that balances it. */
  private data class PointerPress(val lease: MirrorControlLease, val upAction: String)

  /** The revision the decoder stamps on a unit when it is admitted to the codec. */
  internal val controlRenderRevision: Long get() = controlRevision

  /**
   * True only after the grant and a post-grant rendered frame; the view's
   * touch switch. A suspended switch or a renewed lease still waiting for its
   * frame is not armed: the Mac already released everything when C died.
   */
  internal val controlInputArmed: Boolean
    get() = controlLease != null && !controlSuspendedForSwitch && publishedLease?.awaitingFrame != true
  internal val controlLease: MirrorControlLease? get() = publishedLease?.takeIf { it.readiness == currentReadiness() }
  internal val controlKeyboardWanted: Boolean get() = controlKeyboardVisible
  internal val controlInputMode: String get() = inputMode

  /** Exact decoder/attachment readiness; it moves synchronously on loss or reconfiguration. */
  private fun currentReadiness(): Long = pictureBinding?.readiness ?: 0

  /**
   * True only for the exact presentation the session accepted a render on,
   * confirmed shown by its own view in a drawable pane, with the window
   * focused and the decoder still ready. A cached picture from another mount
   * can never satisfy it.
   */
  private fun presentationDisplayedLocked(
    presentation: MirrorPresentation?, allowUnfocusedRelease: Boolean = false,
  ): Boolean {
    if (presentation == null || presentation !== readyPresentation) return false
    if (!presentation.visible || (!presentation.focused && !allowUnfocusedRelease)) return false
    if (presentation.displayedFrameId != lastFrame?.first) return false
    // The confirmed display carries the readiness it was shown under, so a
    // recovery render always needs a new confirmation.
    if (presentation.displayedReadiness != readyReadiness) return false
    return readyReadiness == currentReadiness()
  }

  /** Records the accepted render; a no-op repeat keeps a pending cleanup valid. */
  private fun markReadyLocked(presentation: MirrorPresentation?, readiness: Long) {
    if (readyPresentation === presentation && readyReadiness == readiness) return
    readyPresentation = presentation
    readyReadiness = readiness
    readyEpoch += 1
  }

  private fun clearReadyLocked() {
    if (readyPresentation == null && readyReadiness == 0L) return
    readyPresentation = null
    readyReadiness = 0
    readyEpoch += 1
  }

  internal val ownerToken: String?
    get() = if (closing || revokedEpoch == connectEpoch || foreground?.isCurrent == false || connection !is Connection.Live) {
      null
    } else {
      routeOwner ?: "legacy-$connectEpoch"
    }

  suspend fun connect(macId: String, macName: String): Map<String, String> = connect(macId, macName, null)

  internal suspend fun connect(
    macId: String, macName: String, admitted: MirrorModuleLifetime.Foreground?,
  ): Map<String, String> = connect(macId, macName, admitted, null)

  internal suspend fun prepareRoute(macId: String, admitted: MirrorModuleLifetime.Foreground, revision: String? = null): String =
    shareMutex.withLock {
      coroutineContext.ensureActive()
      if (homeTransport == null || (homeTransport?.requiresRevision == true && revision == null)) throw error("notConnected")
      if (!admitted.isCurrent || routeSequence == Long.MAX_VALUE) throw error("cancelled")
      val token = "route-${++routeSequence}"
      pendingRoute = RouteReservation(token, macId, revision, admitted)
      token
    }

  internal suspend fun connectRoute(
    macId: String, attempt: String, admitted: MirrorModuleLifetime.Foreground, macName: String? = null,
  ): Map<String, String> =
    connect(macId, macName?.trim()?.takeIf { it.isNotEmpty() } ?: macId, admitted, attempt)

  private suspend fun connect(
    macId: String, macName: String, admitted: MirrorModuleLifetime.Foreground?, routeAttempt: String?,
  ): Map<String, String> {
    val home = homeTransport
    val transport = transport
    if (home == null && (transport == null || routeAttempt != null)) throw error("notConnected")
    val (owner, turn) = shareMutex.withLock {
      coroutineContext.ensureActive()
      if (admitted?.isCurrent == false) throw error("cancelled")
      val revision = if (routeAttempt != null) pendingRoute?.revision else null
      if (home?.requiresRevision == true && revision == null) throw error("notConnected")
      val connectionForeground = if (routeAttempt == null) admitted else {
        val reservation = pendingRoute
        if (reservation == null || reservation.token != routeAttempt ||
          reservation.macId != macId || reservation.foreground !== admitted
        ) {
          throw error("cancelled")
        }
        pendingRoute = null
        if (foreground?.isCurrent == false) closeConnectionLocked(null, "userDisconnected")
        if (!closing && connection is Connection.Live) throw error("superseded")
        reservation.foreground
      }
      advanceConnectEpoch()
      closing = false
      stopRequested = false
      cancelRetryLocked()
      retryAttempt = 0
      retryBudget = 0
      routeRevision = revision
      val owner = connectEpoch
      retireConnectionLocked(error("cancelled"))
      foreground = connectionForeground
      routeOwner = routeAttempt
      val opening = Connection.Connecting(macId)
      if (connection == opening) onConnection?.invoke(opening) else connection = opening
      val previous = transportTurn
      val isCurrent = connectionOwner(owner, connectionForeground)
      val prepared = try {
        home?.capture(macId, revision, owner, isCurrent)?.also { open ->
          unwatchOwner = open.ticket.observeRevocation {
            synchronized(pictureIngressLock) {
              if (connectEpoch == owner) revokedEpoch = owner
            }
            scope.launch(Dispatchers.Main) {
              shareMutex.withLock { closeConnectionLocked(owner, "refused") }
            }
          }
        }
      } catch (failure: MirrorModuleError) {
        failOpenLocked(macId, failure)
        throw failure
      }
      pendingHome = prepared
      owner to scope.async(Dispatchers.Main) {
        if (prepared == null) previous?.join()
        open(transport, prepared, owner, macId, macName, isCurrent)
      }.also { transportTurn = it }
    }
    if (home == null) return withContext(NonCancellable) { turn.await() }.getOrThrow()
    return try {
      turn.await().getOrThrow()
    } catch (failure: CancellationException) {
      withContext(NonCancellable) {
        shareMutex.withLock { closeConnectionLocked(owner, "userDisconnected") }
      }
      coroutineContext.ensureActive()
      throw error("cancelled")
    }
  }

  private fun connectionOwner(owner: Int, admitted: MirrorModuleLifetime.Foreground?): () -> Boolean =
    { connectEpoch == owner && revokedEpoch != owner && admitted?.isCurrent != false }

  /**
   * One measured round trip from the live link, on the main queue. Round trip
   * only: a still desktop sends no frames but answers pings on time, so the
   * picture's age is never the input. The decoder's own recovery and the
   * absence of a live share suppress the verdict instead of blaming the link.
   */
  private fun judgeSlowLink(at: Long, rttMillis: Long) {
    val sharing = share is Share.SharingScreen || share is Share.SharingWindow
    val recovering = pictureBinding?.recovering == true
    publishSlowLink(slowLink.sample(at, rttMillis, recovering, sharing))
  }

  /** One event per change, never a repeat of the same verdict. */
  private fun publishSlowLink(value: Boolean) {
    if (value == slowLinkValue) return
    slowLinkValue = value
    onSlowLink?.invoke(value)
  }

  private suspend fun open(
    transport: MirrorTransport?, home: MirrorHomeOpen?, owner: Int, macId: String, macName: String,
    isCurrent: () -> Boolean, retrying: Boolean = false,
  ): Result<Map<String, String>> {
    val generation = ++openGeneration
    val opened = try {
      if (!isCurrent()) throw error("cancelled")
      val onMessage: suspend (MirrorInbound) -> Unit = { inbound ->
        if (inbound.owner == owner && generation == openGeneration && isCurrent()) {
          withContext(Dispatchers.Main.immediate) { receive(inbound, home != null) }
        }
      }
      val onClose: suspend (MirrorGoodbye) -> Unit = { goodbye ->
        withContext(Dispatchers.Main.immediate) {
          shareMutex.withLock {
            if (generation == openGeneration && isCurrent()) {
              if (goodbye.removed) home?.ticket?.removed()
              // A host goodbye carries its own permission; a path that died
              // before the host spoke may retry only while the Home route
              // still admits one.
              val mayRetry = !goodbye.windowClosed && !goodbye.removed && !stopRequested && if (goodbye.transportLost) {
                canReconnectTo(macId)
              } else {
                goodbye.mayReconnect
              }
              val closeReason = goodbye.closeReason
              if (goodbye.windowClosed && !stopRequested && ownerToken != null &&
                (pendingShare?.grant ?: runningPicture)?.window != null) {
                closeConnectionLocked(owner, "windowClosed")
              } else if (mayRetry) {
                closeForRetryLocked(owner, macId, macName, routeRequired = goodbye.transportLost,
                  hostReason = closeReason)
              } else if (closeReason != null) {
                closeConnectionLocked(owner, closeReason, if (home == null) goodbye.message else null)
              } else {
                closeConnectionLocked(owner, "networkLost", if (home == null) goodbye.message else null)
              }
            }
          }
        }
      }
      if (home != null) home.open(onMessage, onClose)
      else checkNotNull(transport).open(macId, owner, onMessage, onClose)
    } catch (failure: Exception) {
      return withContext(NonCancellable) {
        shareMutex.withLock {
          if (connectEpoch != owner) {
            Result.failure(error("superseded"))
          } else {
            val reason = failure as? MirrorModuleError ?: error("timeout", failure)
            if (retrying) retireConnectionLocked(reason, keepOwner = true) else failOpenLocked(macId, reason)
            Result.failure(reason)
          }
        }
      }
    }
    return withContext(NonCancellable) {
      val failure = shareMutex.withLock {
        if (connectEpoch != owner || revokedEpoch == owner) return@withLock error("superseded")
        val connected = Connection.Connected(macId, macName)
        val publish = {
          pendingHome = null
          link = opened
          (opened as? MirrorRoundTripLink)?.onRoundTrip = { at, rtt ->
            scope.launch(Dispatchers.Main.immediate) {
              if (link === opened) judgeSlowLink(at, rtt)
            }
          }
          connectionState = connected
          true
        }
        val current = foreground?.submitIfCurrent(submit = publish) ?: publish()
        if (!current) {
          if (routeOwner == null) return@withLock error("superseded")
          val revoked = error("cancelled")
          failOpenLocked(macId, revoked)
          return@withLock revoked
        }
        // Observers may acquire the module lifetime lock, so notify after releasing the foreground lock.
        if (home != null && windowList == null) armFirstOfferLocked(owner)
        onConnection?.invoke(connected)
        linkOpenedAt = nanoTime()
        if (retrying) armStableLocked()
        // A selected Home route withholds its pre-open catalog, so admission is
        // the one publication: screen and window eligibility decided together.
        if (routeOwner != null) {
          if (windowList != null) publishSourcesLocked()
        } else if (windowList?.singleWindow is MirrorSingleWindow.Offered) {
          publishSourcesLocked()
        }
        null
      }
      if (failure != null) {
        closeLink(opened)
        Result.failure(failure)
      } else {
        Result.success(mapOf("macId" to macId, "macName" to macName))
      }
    }
  }

  /**
   * One terminal fact JS may read back by the exact attempt: the code only
   * while that attempt is still the live epoch. The epoch advances on every
   * connect, close and foreground retirement, so it is the fence; the iOS
   * readers pin the same facts to their admission instead.
   */
  internal fun currentHomeRouteFailure(macId: String, attempt: String): String? =
    homeFailure?.takeIf {
      it.epoch == connectEpoch && it.macId == macId && it.attempt == attempt
    }?.code

  internal fun currentMirrorStartOutcome(macId: String, attempt: String): String? =
    startOutcome?.takeIf {
      it.epoch == connectEpoch && it.macId == macId && it.attempt == attempt
    }?.code

  private fun failOpenLocked(macId: String, failure: MirrorModuleError) {
    pendingHome?.cancel()
    pendingHome = null
    // The epoch advance clears the route owner; the diagnosis is pinned to it.
    val attempt = routeOwner
    advanceConnectEpoch()
    when (failure.code) {
      "homeIdentityUnavailable", "homePinMismatch", "homeRouteAmbiguous" ->
        if (attempt != null) homeFailure = AttemptFailure(connectEpoch, macId, attempt, failure.code)
      "homeRouteUnavailable", "homeProtocolMismatch" ->
        if (attempt != null) startOutcome = AttemptFailure(connectEpoch, macId, attempt, failure.code)
    }
    retireConnectionLocked(failure)
    val reason = when (failure.code) {
      "homeRouteUnavailable", "homeRouteAmbiguous", "homeRouteAuthenticationUnavailable" -> "refused"
      "cancelled" -> "userDisconnected"
      else -> "timeout"
    }
    connection = Connection.Closed(macId, reason, failure.message.takeUnless { reason == "timeout" })
  }

  internal suspend fun disconnectForeground(retired: MirrorModuleLifetime.Foreground, reason: String) {
    shareMutex.withLock {
      if (pendingRoute?.foreground === retired) pendingRoute = null
      if (foreground === retired) closeConnectionLocked(null, reason)
    }
  }

  internal suspend fun releaseRoute(attempt: String) = withContext(NonCancellable) {
    val close = shareMutex.withLock {
      if (pendingRoute?.token == attempt) pendingRoute = null
      // An exact release forgets the diagnosis pinned to that attempt.
      if (homeFailure?.attempt == attempt) homeFailure = null
      if (startOutcome?.attempt == attempt) startOutcome = null
      if (routeOwner == attempt) closeConnectionLocked(connectEpoch, "userDisconnected") else null
    }
    close?.join()
    Unit
  }

  internal suspend fun disconnectRoute(owner: String) = withContext(NonCancellable) {
    val close = shareMutex.withLock {
      if (ownerToken == owner) closeConnectionLocked(connectEpoch, "userDisconnected") else null
    }
    close?.join()
    Unit
  }

  internal suspend fun stopSharingRoute(owner: String) = stopSharing(null, owner)

  suspend fun disconnect(expectedEpoch: Int? = null) = withContext(NonCancellable) {
    val close = shareMutex.withLock { closeConnectionLocked(expectedEpoch, "userDisconnected") }
    close?.join()
    Unit
  }

  suspend fun stopSharing(expectedEpoch: Int? = null) = stopSharing(expectedEpoch, null)

  private suspend fun stopSharing(expectedEpoch: Int?, expectedOwner: String?) = withContext(NonCancellable) {
    val close = shareMutex.withLock {
      if (expectedOwner != null && ownerToken != expectedOwner) return@withLock null
      // A Stop during a retry window still owns the same route: without it a
      // userDisconnected Stop would silently no-op while the retry redials.
      if (pendingShare == null && runningPicture == null && connection !is Connection.Reconnecting) {
        return@withLock null
      }
      closeConnectionLocked(expectedEpoch, "userDisconnected")
    }
    close?.join()
    Unit
  }

  private fun closeConnectionLocked(
    expectedEpoch: Int?,
    reason: String,
    message: String? = null,
    failure: MirrorModuleError = error("cancelled"),
    startOutcomeCode: String? = null,
  ): Job? {
    // A Stop that lands while a close or retry decision is in flight must
    // still be seen by that decision, even when this call cannot act on it.
    if (reason == "userDisconnected" && (expectedEpoch == null || expectedEpoch == connectEpoch)) {
      stopRequested = true
    }
    if (closing || (expectedEpoch != null && connectEpoch != expectedEpoch)) return null
    val macId = (connection as? Connection.Live)?.macId ?: return null
    val ended = if (reason == "windowClosed") ownerToken?.let { Share.Ended(reason, it) } else null
    // The epoch advance clears the route owner; the outcome is pinned to it.
    val attempt = routeOwner
    cancelRetryLocked()
    advanceConnectEpoch()
    closing = true
    val owner = connectEpoch
    if (startOutcomeCode != null && attempt != null) {
      startOutcome = AttemptFailure(owner, macId, attempt, startOutcomeCode)
    }
    val close = retireConnectionLocked(failure, ended = ended)
    return scope.launch(Dispatchers.Main) {
      close?.join()
      shareMutex.withLock {
        if (connectEpoch == owner) {
          closing = false
          connection = Connection.Closed(macId, reason, message)
        }
      }
    }
  }

  /** Invalidate writes and claim their exact link before any suspension. */
  private fun retireConnectionLocked(
    failure: MirrorModuleError, keepOwner: Boolean = false, ended: Share.Ended? = null,
  ): Job? {
    // The stable window belongs to the link that was up: once it retires, a
    // late reset must never rewind the attempt sequence of the next one.
    stableJob?.cancel()
    stableJob = null
    clearFirstOfferLocked()
    unwatchOwner?.invoke()
    unwatchOwner = null
    pendingHome?.let {
      it.cancel()
      transportTurn?.cancel()
      pendingHome = null
    }
    audioSession?.close(tellMac = false)
    audioSession = null
    if (!keepOwner) foreground = null
    val owned = link
    link = null
    // A retired link takes its slow-link episode with it: the next sample
    // starts over, and a note on screen never outlives the connection.
    slowLink.reset()
    publishSlowLink(false)
    wireTurn = null
    cancelKeyframeFlushLocked()
    keyframeThrottle.retire()
    windowList = null
    artwork.clear()
    reservedGeneration = null
    val hadPicture = lastFrame != null
    runningPicture = null
    windowFocus = null
    withdrawControlLocked()
    clearWithdrawalLocked()
    currentCatalog = null
    consumedControl.clear()
    queuedSelection?.deferred?.completeExceptionally(failure)
    queuedSelection = null
    settingsWaiter?.let {
      settingsWaiter = null
      it.timeout.cancel()
      it.deferred.completeExceptionally(failure)
    }
    installedCatalog = null
    installedCatalogWaiter?.let {
      installedCatalogWaiter = null
      it.timeout?.cancel()
      it.deferred.complete(null)
    }
    installedOpenWaiter?.let {
      installedOpenWaiter = null
      it.timeout?.cancel()
      it.deferred.complete(null)
    }
    hostSettings = null
    if (cursorShape != null) {
      cursorShape = null
      onCursorShape?.invoke(null)
    }
    qualityPins.clear()
    clearReadyLocked()
    publishPictureLocked()
    lastFrame = null
    pictureSequence = null
    committedViewport = null
    share = ended ?: Share.None
    sources = Sources()
    settleShareLocked(failure)
    settleRegrantLocked(failure)
    onCapturePointerRelease?.invoke()
    if (hadPicture) onShareEnded?.invoke()
    return owned?.let { scope.launch(Dispatchers.Main) { closeLink(it) } }
  }

  private suspend fun closeLink(owned: MirrorLink) = withContext(NonCancellable) {
    try {
      owned.close()
    } catch (_: Exception) {
      // The link is retired locally even if its close reports an error.
    }
  }

  /**
   * A retryable drop: keep the route owner and admission, show
   * Reconnecting(n), and let the retry owner dial once the old link closed.
   * [hostReason] is the Mac's own reason, kept so the final close still says
   * why if the retry window ends without a link.
   */
  private fun closeForRetryLocked(
    owner: Int, macId: String, macName: String, routeRequired: Boolean, hostReason: String? = null,
  ) {
    if (closing || connectEpoch != owner) return
    if (!reconnect.allowsOverlayRetry(reconnect.overlayCost())) {
      closeConnectionLocked(owner, "refused", METERED_RETRY_MESSAGE)
      return
    }
    if (retryBudget >= reconnect.maxAttempts) {
      closeConnectionLocked(owner, hostReason ?: "networkLost")
      return
    }
    val route = routeOwner
    advanceConnectEpoch()
    // The route token survives the retry: the gate stays held and Stop still targets it.
    routeOwner = route
    val epoch = connectEpoch
    retryNeedsRoute = routeRequired
    retryHostReason = hostReason
    retryAttempt = ++retryBudget
    // A link up for the whole stable window retries its first drop at once;
    // the Mac's own reason never does.
    val stable = linkOpenedAt?.let { nanoTime() - it >= reconnect.stableAfter.inWholeNanoseconds } == true
    val wait = reconnect.waitBefore(retryAttempt, stable && hostReason == null)
    retryMacId = macId
    retryMacName = macName
    val close = retireConnectionLocked(error("cancelled"), keepOwner = true)
    connection = Connection.Reconnecting(macId, retryAttempt)
    retryClose = close
    armRetryLocked(epoch, macId, macName, wait)
  }

  private fun armRetryLocked(epoch: Int, macId: String, macName: String, wait: Duration) {
    retryJob?.cancel()
    retryFastFired = false
    retryWaiting = true
    retryJob = launchRetry(epoch, macId, macName, wait)
  }

  private fun launchRetry(epoch: Int, macId: String, macName: String, wait: Duration): Job =
    scope.launch(Dispatchers.Main) {
      delay(wait.inWholeMilliseconds)
      retryWaiting = false
      retryClose?.join()
      val blocked = if (connectEpoch == epoch) retryBlockedReason(macId) else null
      if (connectEpoch != epoch || blocked != null) {
        finishRetryLocked(epoch, null, blocked)
        return@launch
      }
      val result = startRetryOpenLocked(epoch, macId, macName).await()
      retryTurn = null
      if (connectEpoch != epoch) return@launch
      val failure = result.exceptionOrNull()?.let { it as? MirrorModuleError ?: error("timeout", it) }
      if (failure == null) {
        armStableLocked()
      } else {
        val blockedAfter = retryBlockedReason(macId)
        if (blockedAfter != null) {
          finishRetryLocked(epoch, failure, blockedAfter)
        } else if (retryable(failure) && retryAttempt < reconnect.maxAttempts) {
          retryAttempt = ++retryBudget
          connection = Connection.Reconnecting(macId, retryAttempt)
          armRetryLocked(epoch, macId, macName, reconnect.delay(retryAttempt))
        } else {
          finishRetryLocked(epoch, failure)
        }
      }
    }

  /**
   * A network path change or a return to the app while a retry waits: dial at
   * once. A path change is held to the policy's floor and fires once per
   * change; a return has no floor because the OS coalesces it.
   */
  internal fun onNetworkPathChanged() = fastRetry(floorApplies = true)

  internal fun onAppReturnedToForeground() = fastRetry(floorApplies = false)

  private fun fastRetry(floorApplies: Boolean) {
    scope.launch(Dispatchers.Main) {
      shareMutex.withLock {
        val macId = retryMacId ?: return@withLock
        val macName = retryMacName ?: return@withLock
        if (retryFastFired || !retryWaiting) return@withLock
        // The Mac's own answer is never hurried; it stays the same retry.
        if (retryHostReason != null) return@withLock
        if (floorApplies) {
          val now = nanoTime()
          if (!reconnect.fastRetryAllowed(now, lastFastRetryAt)) return@withLock
          lastFastRetryAt = now
        }
        armRetryLocked(connectEpoch, macId, macName, Duration.ZERO)
        retryFastFired = true
      }
    }
  }

  /** Capture a fresh route ticket and open one attempt, keeping Reconnecting public. */
  private fun startRetryOpenLocked(epoch: Int, macId: String, macName: String): Deferred<Result<Map<String, String>>> {
    val home = homeTransport
    val isCurrent = connectionOwner(epoch, foreground)
    val prepared = try {
      home?.capture(macId, routeRevision, epoch, isCurrent)?.also { open ->
        unwatchOwner = open.ticket.observeRevocation {
          synchronized(pictureIngressLock) {
            if (connectEpoch == epoch) revokedEpoch = epoch
          }
          scope.launch(Dispatchers.Main) {
            shareMutex.withLock { closeConnectionLocked(epoch, "refused") }
          }
        }
      }
    } catch (failure: MirrorModuleError) {
      return scope.async(Dispatchers.Main) { Result.failure(failure) }
    }
    pendingHome = prepared
    return scope.async(Dispatchers.Main) {
      open(transport, prepared, epoch, macId, macName, isCurrent, retrying = true)
    }.also { retryTurn = it }
  }

  /** Why a retry may not proceed, as the terminal reason it maps to. */
  private fun retryBlockedReason(macId: String): String? = when {
    stopRequested || closing || revokedEpoch == connectEpoch || foreground?.isCurrent == false -> "userDisconnected"
    retryNeedsRoute && !canReconnectTo(macId) -> "refused"
    !reconnect.allowsOverlayRetry(reconnect.overlayCost()) -> "refused"
    else -> null
  }

  private fun canReconnectTo(macId: String): Boolean =
    try {
      canReconnect(macId, routeRevision)
    } catch (_: Exception) {
      false
    }

  /** A retry is only worth another attempt for a transient failure. */
  private fun retryable(failure: MirrorModuleError): Boolean = failure.code !in setOf(
    "cancelled", "superseded", "notOffered", "notOfferedNote", "notConnected",
    "homeRouteAmbiguous", "homeRouteAuthenticationUnavailable",
  )

  private fun armStableLocked() {
    stableJob?.cancel()
    retryHostReason = null
    stableJob = scope.launch(Dispatchers.Main) {
      delay(reconnect.stableAfter.inWholeMilliseconds)
      retryAttempt = 0
      retryBudget = 0
    }
  }

  /** End the retry window: no timer survives, and Closed is the last event. */
  private fun finishRetryLocked(epoch: Int, failure: MirrorModuleError?, blocked: String? = null) {
    if (connectEpoch != epoch) return
    val reason = when {
      stopRequested -> "userDisconnected"
      blocked != null -> blocked
      failure == null -> "networkLost"
      failure.code == "cancelled" || failure.code == "superseded" -> "userDisconnected"
      // A Mac that said it sleeps or restarts is expected to have no route.
      failure.code == "homeRouteUnavailable" -> retryHostReason ?: "refused"
      failure.code in setOf("homeRouteAmbiguous", "homeRouteAuthenticationUnavailable") -> "refused"
      // A retry that began with the Mac's own reason ends still saying it,
      // when the failure itself is only a lost path.
      else -> retryHostReason ?: "networkLost"
    }
    closeConnectionLocked(
      epoch, reason, failure?.message?.takeIf { reason == "networkLost" },
      failure ?: error("cancelled"),
    )
  }

  private fun cancelRetryLocked() {
    retryJob?.cancel()
    retryJob = null
    retryTurn?.cancel()
    retryTurn = null
    retryClose = null
    retryNeedsRoute = false
    retryHostReason = null
    retryMacId = null
    retryMacName = null
    retryFastFired = false
    retryWaiting = false
    linkOpenedAt = null
    stableJob?.cancel()
    stableJob = null
  }

  private fun clearFirstOfferLocked() {
    offerAlarm?.cancel()
    offerAlarm = null
    offerDeadline = null
  }

  private fun armFirstOfferLocked(owner: Int) {
    val deadline = nanoTime() + 3_000_000_000L
    offerDeadline = deadline
    offerAlarm = scope.launch(Dispatchers.Main) {
      while (true) {
        val remaining = deadline - nanoTime()
        if (remaining > 0) delay(remaining.nanoseconds)
        shareMutex.withLock {
          if (owner != connectEpoch || offerDeadline != deadline || closing ||
            foreground?.isCurrent == false || connection !is Connection.Live) return@launch
          if (!beforeDeadline(deadline)) {
            closeConnectionLocked(owner, "refused", failure = error("notOffered"), startOutcomeCode = "offerTimeout")
            return@launch
          }
        }
      }
    }
  }

  /**
   * Kind 14: the Mac's cursor image. The blob is bounded and its PNG header
   * checked before any bitmap; a malformed or oversized one keeps the last
   * shape and writes one line.
   */
  private fun receiveCursorShape(inbound: MirrorInbound) {
    val shape = MirrorCursorShape.parse(inbound.payload)
    if (shape == null) {
      Log.i("AppShareMirror", "cursorShape kept: ${inbound.payload.size} byte blob")
      return
    }
    cursorShape = shape
    onCursorShape?.invoke(shape)
  }

  private suspend fun receive(inbound: MirrorInbound, home: Boolean) {
    if (inbound.kind == MirrorWireKind.CURSOR_SHAPE) {
      receiveCursorShape(inbound)
      return
    }
    if (home && (inbound.kind == MirrorWireKind.AUDIO || inbound.kind == MirrorWireKind.HOST_SETTINGS)) {
      shareMutex.withLock {
        val audio = audioSession?.takeIf { inbound.owner == connectEpoch && audioCurrentLocked(it) }
          ?: return@withLock
        if (inbound.kind == MirrorWireKind.AUDIO) audio.sound(inbound.payload) else audio.settings(inbound.payload)
        if (audio.status != sources.mirrorAudio) publishSourcesLocked()
      }
      // Settings go on to the Quality state below: one message carries both.
      if (inbound.kind == MirrorWireKind.AUDIO) return
    }
    if (inbound.kind == MirrorWireKind.TEXT_INPUT_FOCUS) {
      // The kind names the message, so the host's own decoder leaves `type`
      // optional here; a malformed payload changes nothing.
      MirrorTextInputFocusDecoder.decode(inbound.payload, namedByKind = true)?.let { focus ->
        onTextInputFocus?.invoke(focus)
      }
      return
    }
    if (inbound.kind == MirrorWireKind.SCOPED_FIELD_FOCUS) {
      // An unnamed kind routed by its payload shape and the older field hint
      // share this lane; each payload names which it is.
      MirrorTextInputFocusDecoder.decode(inbound.payload)?.let { focus ->
        onTextInputFocus?.invoke(focus)
        return
      }
      if (!home) return
      val hint = MirrorFieldFocus.parse(inbound.payload) ?: return
      shareMutex.withLock {
        val lease = publishedLease ?: return
        if (lease.owner != inbound.owner || lease.picture.window != null || lease.scope != hint.scope ||
          hint.seq <= lease.fieldFocusSeq || !leaseCurrentLocked(lease) || controlDesktopLocked()?.fieldTap != true
        ) return
        lease.fieldFocusSeq = hint.seq
        // A temporary "none" can precede the Mac's retry while accessibility settles.
        if (hint.state == "text") {
          val tap = lease.pendingFieldTap ?: return
          if (!tap.committed || hint.tap != tap.token || !beforeDeadline(tap.deadline)) return
        }
        if (hint.state != "none") lease.pendingFieldTap = null
        hostFocus.bridge?.receiveFieldHint(hint)
      }
      return
    }
    if (inbound.kind == MirrorWireKind.HOST_SETTINGS) {
      receiveHostSettings(inbound)
      return
    }
    if (inbound.kind == MirrorWireKind.WINDOW_ARTWORK) {
      receiveWindowArtwork(inbound)
      return
    }
    if (inbound.kind == MirrorWireKind.WINDOW_PICKER) {
      receiveWindowPicker(inbound)
      return
    }
    if (inbound.kind != MirrorWireKind.WINDOW_LIST) return
    val list = parseMirrorWindowList(inbound.payload)
    val eligibility = list?.let(::mirrorEligibility) ?: MirrorEligibility()
    val modes = list?.viewerModes
    shareMutex.withLock {
      if (connectEpoch != inbound.owner || foreground?.isCurrent == false) return
      if (revokedEpoch == inbound.owner) return
      if (modes?.mirror?.fieldTap != true) publishedLease?.pendingFieldTap = null
      if (home && modes?.mirror?.controlScope != null && (pendingShare != null || runningPicture != null) &&
        !controlScopeAdmittedLocked(modes)
      ) {
        closeConnectionLocked(inbound.owner, "refused", failure = error("notOffered"))
        return
      }
      if (home && offerDeadline?.let { !beforeDeadline(it) } == true) {
        closeConnectionLocked(inbound.owner, "refused", failure = error("notOffered"))
        return
      }
      if (home && routeOwner != null && list != null && (list.locked == true || list.offConsole == true)) {
        // Report only the current pinned Home link's catalog, after retiring the picture and input.
        val reason = if (list.offConsole == true) "macSessionUnavailable" else "macLocked"
        closeConnectionLocked(inbound.owner, reason, failure = error("notOffered"))
        return
      }
      if (home && routeOwner != null && modes != null && currentCatalog != modes.generation) {
        // Also retire unused offers. Any earlier catalog is stale, even if
        // its display and picture happen to match this withdrawal.
        if (modes.generation in consumedControl || consumedControl.size >= 16_384) {
          retireControlLinkLocked(inbound.owner)
          return
        }
        currentCatalog?.let { consumedControl += it }
        currentCatalog = modes.generation
      }
      val single = list?.singleWindow
      if (windowFocus != null || single is MirrorSingleWindow.Pending || single is MirrorSingleWindow.Granted) {
        if (controlWithdrawal != null) {
          // A single window cannot attest to the previous display.
          retireControlLinkLocked(inbound.owner)
          return
        }
        // A version 2 window grant owns its scoped input. Only a desktop ask or
        // grant (or a lease from an earlier picture) must retire on this list.
        if (controlAsk != null || controlGrant != null || publishedLease?.picture?.window == null) {
          withdrawControlLocked(rotateRevision = controlWithdrawal == null)
        }
        if (list == null || !acceptWindowStateLocked(list, inbound.owner)) {
          closeConnectionLocked(inbound.owner, "refused", failure = error("notOffered"))
          return
        }
        windowList = list
        pendingShare?.let { pending ->
          list.installedApps?.let {
            acceptInstalledCatalogLocked(pending.request.generation, it, inbound.owner)
          }
        }
        refreshWindowShareLocked()
        if (modes?.deniedPermission == "screenRecording") {
          publishSourcesLocked()
          share = Share.None
          artwork.clear()
          settleShareLocked(error("notOffered"))
          return
        }
        maybeAskWindowArtworkLocked(list, inbound.owner)
        publishPictureLocked()
        publishControlSourcesLocked()
        return
      }
      val windowOffer = home && routeOwner != null && single is MirrorSingleWindow.Offered
      if (modes == null || (!windowOffer && eligibility.share != MirrorEligibility.Share.VIEWER_MODE)) {
        if (home) {
          if (windowList == null && pendingShare == null && runningPicture == null &&
            list?.isPreOfferWaitingList == true) return
          if (windowList == null && pendingShare == null && runningPicture == null && list != null &&
            (list.viewerModes == null || !list.viewerModes.offersMirror)) {
            closeConnectionLocked(
              inbound.owner, "refused", failure = error("notOffered"), startOutcomeCode = "emptyOffer")
            return
          }
          closeConnectionLocked(inbound.owner, "refused", failure = error("notOffered"))
          return
        }
        windowList = null
        artwork.clear()
        reservedGeneration = null
        withdrawControlLocked()
        if (pendingShare != null || runningPicture != null) {
          closeConnectionLocked(inbound.owner, "refused", failure = error("notOffered"))
        } else {
          // A waiting viewer keeps the link and publishes why it waits, so the
          // stage can name the Mac's lock instead of a generic offer.
          sources = Sources(
            unavailable = when {
              list?.offConsole == true -> "otherUserOnScreen"
              list?.locked == true -> "macLocked"
              else -> null
            },
          )
        }
        return
      }
      // Before open returns, a selected Home route keeps the first catalog but
      // publishes nothing: Sources must carry the final approval state once.
      if (home && routeOwner != null && link == null) {
        val next = list ?: return
        val held = windowList
        if (held == null) {
          windowList = next
        } else if (!sameHomeOffer(held, next)) {
          closeConnectionLocked(inbound.owner, "refused", failure = error("notOffered"))
        }
        return
      }
      if (home) clearFirstOfferLocked()
      windowList = list
      if (modes.generation != reservedGeneration) reservedGeneration = null
      applyHostStateLocked(modes, inbound.owner)
      if (!applyControlStateLocked(modes, inbound.owner)) return
      publishPictureLocked()
      if (connectEpoch != inbound.owner) return
      publishSourcesLocked(eligibility)
    }
  }

  /**
   * Kind 16: the Mac's settings, or its answer to this device's change
   * (`answering` carries the change's token). Nothing here touches the share,
   * the display or the link: a quality pick restarts the Mac's encoder, not
   * this connection.
   */
  private suspend fun receiveHostSettings(inbound: MirrorInbound) {
    val settings = parseMirrorHostSettings(inbound.payload) ?: return
    shareMutex.withLock {
      // The same admission as the window list: the Mac sends settings right
      // after it, possibly while open() is still completing.
      if (connectEpoch != inbound.owner || foreground?.isCurrent == false || revokedEpoch == inbound.owner) return
      hostSettings = settings
      val away = settings.away?.thisConnectionAway == true
      val waiter = settingsWaiter
      if (waiter != null && settings.answering == waiter.token) {
        settingsWaiter = null
        waiter.timeout.cancel()
        val current = waiter.field.read(settings)
        val applied = current == waiter.target
        when {
          applied && waiter.automatic -> qualityPins.remove(waiter.field)
          applied -> qualityPins[waiter.field] = QualityPin(
            waiter.target, waiter.restore?.takeIf { waiter.away == away }, away,
          )
          // A refusal keeps the Mac's own value: a pin survives only while it
          // still names what the Mac runs, in the same domain.
          else -> qualityPins[waiter.field]?.let {
            if (it.value != current || it.away != away) qualityPins.remove(waiter.field)
          }
        }
        waiter.deferred.complete(MirrorQualityAnswer(waiter.field, waiter.target, applied, settings))
      } else {
        // A plain host update, or an answer to a request that is no longer
        // waiting: either can move a value or the domain under a pin.
        for (field in MirrorQualityField.entries) {
          val pin = qualityPins[field] ?: continue
          if (pin.value != field.read(settings) || pin.away != away) qualityPins.remove(field)
        }
        if (waiter != null && (waiter.restore != waiter.field.read(settings) || waiter.away != away)) {
          waiter.restore = null
        }
      }
      onHostSettings?.invoke(settings)
    }
  }

  // MARK: - Window artwork (the kind 202 asks, kind 215 icons and stills)

  /** The pictures kept for the one live choices list, for a screen that mounts late. */
  internal suspend fun windowArtworkSnapshot(): List<MirrorWindowArtwork> =
    shareMutex.withLock { artwork.accepted.toList() }

  /**
   * One ask per published choices list, on the exact-window link only:
   * after the list arrived, in the foreground, before choose.
   */
  private fun maybeAskWindowArtworkLocked(list: MirrorWindowList, owner: Int) {
    val pending = pendingShare ?: return
    if (!pending.sent || pending.grant != null || pending.choiceSent != null) return
    if (pending.singleWindowVersion != 2 || connectEpoch != owner) return
    val listed = list.singleWindow as? MirrorSingleWindow.Pending ?: return
    if (listed.version != 2 || listed.request != pending.request.generation) return
    val generation = list.viewerModes?.generation ?: return
    val choices = listed.choices ?: return
    val focus = pending.focus ?: return
    val route = pending.route ?: return
    if (!focus.isCurrent || windowFocus !== focus || !beforeDeadline(pending.deadline)) return
    val ids = choices.map { it.id }
    artwork.begin(pending.request.generation, generation, ids)
    val payload = artwork.ask() ?: return
    enqueueWriteLocked(
      MirrorWireKind.WINDOW_PICKER, payload, route = route,
      authorize = {
        val live = pendingShare
        live != null && live.sent && live.grant == null && live.choiceSent == null &&
          live.request.generation == artwork.offer && beforeDeadline(live.deadline) &&
          artwork.choices == ids &&
          (windowList?.singleWindow as? MirrorSingleWindow.Pending)?.let {
            it.version == 2 && it.request == artwork.offer
          } == true
      },
    )
  }

  /**
   * One drawn row's still ask, kind 202 with kind "still": only while the
   * exact live list is on screen, before choose. A doubt anywhere returns
   * without sending; a repeat for the same row is ignored.
   */
  suspend fun requestWindowStill(offerId: String, choiceId: String) {
    shareMutex.withLock {
      val pending = pendingShare ?: return
      if (!pending.sent || pending.grant != null || pending.choiceSent != null) return
      if (pending.singleWindowVersion != 2 || offerId != pending.request.generation) return
      if (!artworkLiveLocked(connectEpoch) || choiceId !in artwork.choices) return
      val route = pending.route ?: return
      val payload = artwork.askStill(choiceId) ?: return
      enqueueWriteLocked(
        MirrorWireKind.WINDOW_PICKER, payload, route = route,
        authorize = {
          val live = pendingShare
          // The same live request and the same frozen row again at handoff:
          // a choose, a new list or a retired route sends nothing.
          live != null && live.sent && live.grant == null && live.choiceSent == null &&
            live.request.generation == offerId && beforeDeadline(live.deadline) &&
            artwork.offer == offerId && choiceId in artwork.choices &&
            (windowList?.singleWindow as? MirrorSingleWindow.Pending)?.let {
              it.version == 2 && it.request == offerId
            } == true
        },
      )
    }
  }

  // MARK: - Installed apps (kind 202 `request` and `open`, its catalog and answer)

  /**
   * The installed rows this session holds for one exact offer. A catalog is
   * read only under the offer it arrived for, and one that names another
   * offer is never this one's.
   */
  private fun installedRowsLocked(offerId: String): List<MirrorInstalledApp> {
    val (offer, catalog) = installedCatalog ?: return emptyList()
    if (offer != offerId) return emptyList()
    if (catalog.offer != null && catalog.offer != offerId) return emptyList()
    return catalog.apps
  }

  /**
   * The live exact offer this session may ask about: the one sent pending
   * window request with its frozen version 2 list, live focus and deadline,
   * and no committed choice.
   */
  private fun installedOfferLiveLocked(offerId: String, owner: Int): Boolean {
    if (connectEpoch != owner || revokedEpoch == owner) return false
    if (foreground?.isCurrent == false) return false
    val pending = pendingShare ?: return false
    if (!pending.sent || pending.grant != null || pending.choiceSent != null) return false
    if (pending.singleWindowVersion != 2 || pending.request.generation != offerId) return false
    if (!beforeDeadline(pending.deadline)) return false
    val focus = pending.focus ?: return false
    if (!focus.isCurrent || windowFocus !== focus) return false
    val listed = windowList?.singleWindow as? MirrorSingleWindow.Pending ?: return false
    return listed.version == 2 && listed.request == offerId
  }

  /** The live offer id, for a catalog reply that carries none of its own. */
  private fun liveInstalledOfferLocked(): String? {
    val pending = pendingShare ?: return null
    val offer = pending.request.generation
    return offer.takeIf { installedOfferLiveLocked(it, connectEpoch) }
  }

  /**
   * Keeps one catalog for its exact offer and settles the catalog ask waiting
   * on it. A catalog for another offer, or outside the live offer, is dropped.
   */
  private fun acceptInstalledCatalogLocked(
    offerId: String, catalog: MirrorInstalledCatalog, owner: Int,
  ) {
    if (!installedOfferLiveLocked(offerId, owner)) return
    if (catalog.offer != null && catalog.offer != offerId) return
    installedCatalog = offerId to catalog
    val waiter = installedCatalogWaiter ?: return
    if (waiter.offer != offerId) return
    installedCatalogWaiter = null
    waiter.timeout?.cancel()
    waiter.deferred.complete(catalog)
  }

  /**
   * Asks the Mac for the live exact offer's installed catalog, kind 202 with
   * exactly `action` and `allApps`, and returns the rows it answers for that
   * same offer. A stale or other offer sends nothing and returns nothing; a
   * doubt at send time is the same silence. It never starts a stream, takes
   * input or switches a desktop.
   */
  suspend fun requestInstalledApps(offerId: String): List<MirrorInstalledApp> {
    val waiter = shareMutex.withLock {
      if (!installedOfferLiveLocked(offerId, connectEpoch)) return emptyList()
      if (installedCatalogWaiter != null) return emptyList()
      val route = pendingShare?.route ?: return emptyList()
      val deadline = nanoTime() + DEADLINE_NANOS
      val next = InstalledCatalogWaiter(offerId, CompletableDeferred())
      next.timeout = scope.launch(Dispatchers.Main) {
        delay((deadline - nanoTime()).coerceAtLeast(0).nanoseconds)
        shareMutex.withLock {
          if (installedCatalogWaiter === next) {
            installedCatalogWaiter = null
            next.deferred.complete(null)
          }
        }
      }
      installedCatalogWaiter = next
      val queued = enqueueWriteLocked(
        MirrorWireKind.WINDOW_PICKER, mirrorInstalledCatalogAsk(), route = route,
        authorize = {
          installedCatalogWaiter === next && beforeDeadline(deadline) &&
            installedOfferLiveLocked(offerId, connectEpoch)
        },
        onFailure = { settleInstalledCatalogWaiter(next) },
        onSkipped = { settleInstalledCatalogWaiter(next) },
      )
      if (!queued) {
        settleInstalledCatalogWaiter(next)
        return emptyList()
      }
      // A catalog already held for this offer answers now; the ask still goes
      // out so the next press sees a fresher one.
      installedCatalog
        ?.takeIf { it.first == offerId && (it.second.offer == null || it.second.offer == offerId) }
        ?.second
        ?.let {
          next.timeout?.cancel()
          next.deferred.complete(it)
        }
      next
    }
    val catalog = try {
      waiter.deferred.await()
    } finally {
      withContext(NonCancellable) {
        shareMutex.withLock {
          waiter.timeout?.cancel()
          if (installedCatalogWaiter === waiter) installedCatalogWaiter = null
        }
      }
    }
    val answered = catalog ?: return emptyList()
    if (answered.offer != null && answered.offer != offerId) return emptyList()
    return answered.apps
  }

  /**
   * Opens one installed row of the live exact offer, kind 202 with exactly
   * `action`, `offer` and `id`. Both ids must be canonical nonzero lowercase
   * UUIDs and differ, and the row must be in this offer's catalog; otherwise
   * nothing is sent and the answer is couldNotOpen. It never shares a window,
   * chooses one or starts a stream, and never switches a desktop.
   */
  suspend fun openInstalledApp(offerId: String, choiceId: String): MirrorInstalledOpenReply {
    val payload = mirrorInstalledOpenAsk(offerId, choiceId)
      ?: return couldNotOpen(offerId, choiceId)
    val waiter = shareMutex.withLock {
      if (!installedOfferLiveLocked(offerId, connectEpoch)) return couldNotOpen(offerId, choiceId)
      if (installedRowsLocked(offerId).none { it.id == choiceId }) return couldNotOpen(offerId, choiceId)
      if (installedOpenWaiter != null) return couldNotOpen(offerId, choiceId)
      val route = pendingShare?.route ?: return couldNotOpen(offerId, choiceId)
      val deadline = nanoTime() + DEADLINE_NANOS
      val next = InstalledOpenWaiter(offerId, choiceId, CompletableDeferred())
      next.timeout = scope.launch(Dispatchers.Main) {
        delay((deadline - nanoTime()).coerceAtLeast(0).nanoseconds)
        shareMutex.withLock {
          if (installedOpenWaiter === next) {
            installedOpenWaiter = null
            next.deferred.complete(null)
          }
        }
      }
      installedOpenWaiter = next
      val queued = enqueueWriteLocked(
        MirrorWireKind.WINDOW_PICKER, payload, route = route,
        authorize = {
          installedOpenWaiter === next && beforeDeadline(deadline) &&
            installedOfferLiveLocked(offerId, connectEpoch) &&
            installedRowsLocked(offerId).any { it.id == choiceId }
        },
        onFailure = { settleInstalledOpenWaiter(next) },
        onSkipped = { settleInstalledOpenWaiter(next) },
      )
      if (!queued) {
        settleInstalledOpenWaiter(next)
        return couldNotOpen(offerId, choiceId)
      }
      next
    }
    val reply = try {
      waiter.deferred.await()
    } finally {
      withContext(NonCancellable) {
        shareMutex.withLock {
          waiter.timeout?.cancel()
          if (installedOpenWaiter === waiter) installedOpenWaiter = null
        }
      }
    }
    return reply ?: couldNotOpen(offerId, choiceId)
  }

  private fun couldNotOpen(offerId: String, choiceId: String) =
    MirrorInstalledOpenReply(offerId, choiceId, "couldNotOpen")

  /** A write that never left settles its ask as unanswered; the answer is couldNotOpen. */
  private fun settleInstalledCatalogWaiter(waiter: InstalledCatalogWaiter) {
    if (installedCatalogWaiter !== waiter) return
    installedCatalogWaiter = null
    waiter.timeout?.cancel()
    waiter.deferred.complete(null)
  }

  private fun settleInstalledOpenWaiter(waiter: InstalledOpenWaiter) {
    if (installedOpenWaiter !== waiter) return
    installedOpenWaiter = null
    waiter.timeout?.cancel()
    waiter.deferred.complete(null)
  }

  /**
   * Kind 202, in: the installed catalog or one open answer. A catalog is kept
   * only for the live exact offer; an answer settles only the ask with its own
   * offer and row id. A malformed answer settles that ask as couldNotOpen.
   */
  private suspend fun receiveWindowPicker(inbound: MirrorInbound) {
    val message = parseInstalledInbound(inbound.payload) ?: return
    shareMutex.withLock {
      if (connectEpoch != inbound.owner || revokedEpoch == inbound.owner) return
      when (message) {
        is MirrorInstalledInbound.Catalog -> {
          val offer = message.catalog.offer ?: liveInstalledOfferLocked() ?: return
          acceptInstalledCatalogLocked(offer, message.catalog, inbound.owner)
        }
        is MirrorInstalledInbound.Open -> {
          val waiter = installedOpenWaiter ?: return
          val reply = message.reply
          if (reply != null && (reply.offer != waiter.offer || reply.id != waiter.id)) return
          installedOpenWaiter = null
          waiter.timeout?.cancel()
          waiter.deferred.complete(reply)
        }
      }
    }
  }

  /**
   * Kind 215 on the window link: bounded, validated, decoded off the main
   * thread and dropped on any doubt. It never closes the link and is never an
   * error; a late picture after choose, Stop or a new list is dropped quietly.
   */
  private suspend fun receiveWindowArtwork(inbound: MirrorInbound) {
    val image = shareMutex.withLock {
      if (!artworkLiveLocked(inbound.owner)) return
      artwork.reserve(inbound.payload) ?: return
    }
    val epoch = inbound.owner
    scope.launch(Dispatchers.Default) {
      val decodes = artworkDecoder(image.image)
      withContext(Dispatchers.Main.immediate) {
        shareMutex.withLock {
          if (!decodes) {
            artwork.release(image)
            return@withLock
          }
          // The list may have moved while the decode ran: no picture crosses
          // then, and the pictures of a newer list stay.
          if (!artworkLiveLocked(epoch)) return@withLock
          artwork.commit(image)?.let { onWindowArtwork?.invoke(it) }
        }
      }
    }
  }

  /**
   * The exact live list this icon belongs to: the sent pending request, the
   * frozen choices, the foreground focus and the request's own deadline.
   */
  private fun artworkLiveLocked(owner: Int): Boolean {
    val pending = pendingShare ?: return false
    if (!pending.sent || pending.grant != null || pending.choiceSent != null) return false
    if (pending.singleWindowVersion != 2 || connectEpoch != owner || revokedEpoch == owner) return false
    if (foreground?.isCurrent == false) return false
    val focus = pending.focus ?: return false
    if (!focus.isCurrent || windowFocus !== focus || !beforeDeadline(pending.deadline)) return false
    val offer = artwork.offer ?: return false
    if (offer != pending.request.generation) return false
    val listed = windowList?.singleWindow as? MirrorSingleWindow.Pending ?: return false
    return listed.version == 2 && listed.request == offer
  }

  /** One launch, offer generation, target set and window state: a repeat, never a substitute. */
  private fun sameHomeOffer(held: MirrorWindowList, next: MirrorWindowList): Boolean {
    if (held.launchID != next.launchID) return false
    val heldModes = held.viewerModes ?: return false
    val nextModes = next.viewerModes ?: return false
    return heldModes.generation == nextModes.generation &&
      heldModes.offered.toSet() == nextModes.offered.toSet() &&
      held.singleWindow == next.singleWindow
  }

  private fun canRequestWindowLocked(list: MirrorWindowList): Boolean =
    (list.singleWindow as? MirrorSingleWindow.Offered)?.version == (homeTransport?.singleWindowVersion ?: 1) &&
      routeOwner != null && ownerToken != null &&
      link != null && connection is Connection.Connected && pictureBinding != null &&
      pendingShare == null && runningPicture == null && pendingRegrant == null &&
      reservedGeneration != list.viewerModes?.generation

  /**
   * The version 2 pending choices exactly while they are available: the one
   * sent window request, live focus and deadline, no committed choice, and the
   * frozen list the Mac published for that request.
   */
  private fun windowOfferLocked(): MirrorWindowOffer? {
    val pending = pendingShare ?: return null
    if (!pending.sent || !beforeDeadline(pending.deadline) || pending.singleWindowVersion != 2 ||
      pending.choiceSent != null || pending.choiceWaiter != null
    ) return null
    val focus = pending.focus ?: return null
    if (!focus.isCurrent || windowFocus !== focus || ownerToken == null) return null
    val listed = windowList?.singleWindow as? MirrorSingleWindow.Pending ?: return null
    if (listed.version != 2 || listed.request != pending.request.generation) return null
    val choices = listed.choices ?: return null
    return MirrorWindowOffer(listed.request, choices)
  }

  private fun publishSourcesLocked(current: MirrorEligibility? = null) {
    val list = windowList ?: return
    val eligibility = if (windowFocus != null) MirrorEligibility() else current ?: mirrorEligibility(list)
    refreshControlRevisionLocked()
    val offer = windowOfferLocked()
    syncSpacesLocked()
    sources = Sources(
      screenOffered = eligibility.share == MirrorEligibility.Share.VIEWER_MODE,
      displayId = eligibility.displayId, displays = eligibility.displays,
      canControl = homeTransport == null && eligibility.canControl, inputPaused = eligibility.inputPaused,
      devicePicker = canRequestWindowLocked(list) && offer == null,
      windowOffer = offer.takeIf { list.viewerModes?.deniedPermission == null },
      controlState = controlStateLocked(),
      controlRevision = controlPresentationRevision.takeIf { controlStateLocked() != null },
      controlHold = controlHoldLocked(),
      controlKeyboard = controlKeyboardLocked(),
      onlyDisplay = publishedLease?.let(::onlyDisplayLocked),
      mirrorAudio = syncAudioLocked(),
      spaces = spaces.offer,
      canSelectSpaces = spaces.canSelect,
      spacesOwnership = spaces.ownership,
      switchingSpace = spaces.switchingSpace,
      hostVersion = list.hostVersion,
      deniedPermission = list.viewerModes?.deniedPermission.takeUnless { reservedGeneration == list.viewerModes?.generation },
    )
  }

  /**
   * Bind the Spaces state to one attachment and the Mac's current offer. Only
   * a live whole-display control grant attaches: view-only sees nothing, and
   * a dedicated window picture has no desktop authority.
   */
  private fun syncSpacesLocked() {
    // A switch keeps its attachment from the write until the new desktop is
    // drawn, so the row and its mark never blink out in between.
    val lease = publishedLease?.takeIf {
      it.owner == connectEpoch && !closing &&
        (controlSuspendedForSwitch || spaces.switchMark != null || leaseCurrentLocked(it))
    }
    val attachment = lease?.takeIf { it.picture.window == null }?.let {
      MirrorSpacesAttachment(session = connectEpoch.toString(), display = it.display, grant = it.scope)
    }
    spaces.attach(attachment)
    spaces.publish(if (attachment == null) null else windowList?.viewerModes?.mirror?.spaces)
  }

  private fun acceptWindowStateLocked(list: MirrorWindowList, owner: Int): Boolean {
    val focus = windowFocus ?: return false
    if (!focus.isCurrent || ownerToken == null || list.launchID != windowList?.launchID) return false
    if (windowList?.viewerModes?.deniedPermission != null) return windowList == list
    val next = list.singleWindow
    val pending = pendingShare
    val bound = pending?.grant ?: runningPicture
    if (pending != null && (!pending.sent || !beforeDeadline(pending.deadline))) return false
    if (bound != null) return next is MirrorSingleWindow.Granted && bound.window == next
    if (pending == null || pending.focus !== focus) return false
    val request = pending.request.generation
    val version = pending.singleWindowVersion
    return when (next) {
      is MirrorSingleWindow.Pending -> {
        if (next.request != request || next.version != version) {
          false
        } else {
          // The choices freeze once published: a later list repeats them, never replaces them.
          val previous = windowList?.singleWindow as? MirrorSingleWindow.Pending
          val published = previous?.takeIf { it.request == request }?.choices
          published == null || next.choices == published
        }
      }
      is MirrorSingleWindow.Granted -> {
        if (next.request != request || next.version != version ||
          (windowList?.singleWindow as? MirrorSingleWindow.Pending)?.request != request
        ) {
          false
        } else if (version == 2 && (pending.choiceSent == null || next.pictureScope != pending.choiceSent)) {
          // The Mac selects only the exact choice this client sent, and the
          // fresh picture scope is that selection's id.
          false
        } else {
          pending.grant = PictureGrant(
            owner, pending.generation, next.pictureScope, next,
            display = windowList?.viewerModes?.mirror?.display ?: "",
          )
          // The choice caller resolves on the handoff, before the first frame.
          pending.choiceWaiter?.complete(Unit)
          true
        }
      }
      else -> false
    }
  }

  private fun applyHostStateLocked(modes: MirrorViewerModeState, owner: Int) {
    val mirror = modes.mirror.takeIf { modes.active == "mirror" }
    val pending = pendingShare
    if (pending != null && pending.sent &&
      beforeDeadline(pending.deadline) && modes.generation != pending.request.generation
    ) {
      if (mirror != null && matches(mirror, pending.request)) {
        val grant = pending.grant
        if (grant != null && (mirror.pictureScope != grant.scope || mirror.display != grant.display)) {
          closeConnectionLocked(owner, "refused", failure = error("notOffered"))
          return
        }
        pending.grant = mirror.pictureScope?.let { PictureGrant(owner, pending.generation, it, display = mirror.display) }
        if (grant == null && pending.grant != null) enqueueViewportLocked(replay = true)
      } else if (modes.note != null) {
        val noteFailure = modes.spokenNote?.let { MirrorModuleError("notOfferedNote", it) }
          ?: error("notOffered")
        val picture = runningPicture
        if (mirror != null && (picture == null || mirror.pictureScope != picture.scope ||
            mirror.display != picture.display)
        ) {
          closeConnectionLocked(owner, "refused", failure = noteFailure)
          return
        }
        settleShareLocked(noteFailure)
        if (runningPicture == null) {
          share = Share.None
        } else {
          enqueueViewportLocked(replay = true)
        }
      } else if (pending.grant != null) {
        closeConnectionLocked(owner, "refused", failure = error("notOffered"))
        return
      }
    }
    val regrant = pendingRegrant
    if (regrant != null && regrant.sent && regrant.picture == runningPicture &&
      beforeDeadline(regrant.deadline) && modes.generation != regrant.request.generation
    ) {
      if (mirror != null && mirror.pictureScope == regrant.picture.scope && matches(mirror, regrant.request)) {
        settleRegrantLocked(null)
      } else if (modes.note != null) {
        settleRegrantLocked(
          modes.spokenNote?.let { MirrorModuleError("notOfferedNote", it) } ?: error("notOffered"),
        )
      }
    }
    val picture = runningPicture
    if (picture != null && pendingShare == null &&
      (mirror?.pictureScope != picture.scope || mirror?.display != picture.display)
    ) {
      closeConnectionLocked(owner, "refused", failure = error("notOffered"))
    }
  }

  private fun matches(mirror: MirrorMirrorGrant, request: MirrorViewerModeRequest): Boolean =
    (request.display == null || request.display == mirror.display) &&
      request.control == (mirror.controlScope != null)

  // MARK: - Control (mirrorControlConsent)

  /** The strict full-desktop catalog of this connection, or null for anything less. */
  private fun controlDesktopLocked(): MirrorMirrorGrant? {
    if (homeTransport?.requiresRevision != true || routeOwner == null) return null
    val list = windowList ?: return null
    return mirrorControlDesktop(list)
  }

  /**
   * The exact version 2 window grant that carries scoped input for this
   * authorized route, or null. The window is its own scope: no full-desktop
   * offer, chooser or wildcard is involved.
   */
  private fun windowControlLocked(): MirrorSingleWindow.Granted? {
    if (homeTransport?.requiresRevision != true || routeOwner == null) return null
    if (closing || revokedEpoch == connectEpoch || foreground?.isCurrent == false) return null
    if (link == null || connection !is Connection.Connected) return null
    val granted = windowList?.singleWindow as? MirrorSingleWindow.Granted ?: return null
    if (granted.version != 2 || !granted.control) return null
    return granted
  }

  /**
   * Arms the scoped window lease on one accepted, currently shown frame of the
   * exact granted window. The lease names the picture scope, so every input
   * event carries `scopedWindowSwitch` equal to it; a repeat frame under the
   * same grant keeps the lease stable.
   */
  private fun armWindowLeaseLocked(
    grant: PictureGrant, presentation: MirrorPresentation?, readiness: Long,
  ) {
    val window = windowControlLocked() ?: return
    if (grant.window != window) return
    if (presentation == null || presentation !== pictureBinding?.presentation) return
    if (readiness != currentReadiness()) return
    val focus = windowFocus ?: return
    if (!focus.isCurrent || foreground?.ownsFocus(focus) != true) return
    val existing = publishedLease
    if (existing != null && existing.picture.window == window && existing.scope == window.pictureScope &&
      existing.picture == grant && existing.presentation === presentation &&
      existing.readiness == readiness && existing.focus === focus
    ) return
    controlRevision += 1
    val armed = MirrorControlLease(
      owner = grant.owner,
      scope = window.pictureScope,
      revision = controlRevision,
      request = window.request,
      generation = window.request,
      display = windowList?.viewerModes?.mirror?.display ?: "",
      picture = grant,
      focus = focus,
      presentation = presentation,
      readiness = readiness,
    )
    publishedLease = armed
    mountFocusKeyboard(armed)
  }

  /**
   * Applies one catalog's control consent to this connection's own ask or
   * grant. Returns false when the exact link was retired.
   */
  private fun applyControlStateLocked(modes: MirrorViewerModeState, owner: Int): Boolean {
    // Legacy and non-Home routes never negotiated control: stay view-only.
    if (homeTransport == null) {
      if (controlAsk != null || controlGrant != null) withdrawControlLocked()
      return true
    }
    val withdrawal = controlWithdrawal
    if (withdrawal != null) {
      if (withdrawal.owner != owner || !beforeDeadline(withdrawal.deadline)) {
        return retireControlLinkLocked(owner)
      }
      if (withdrawalConfirmedLocked(withdrawal)) {
        clearWithdrawalLocked()
        resumeQueuedSelectionLocked(windowList)
      } else if (!matchesStopLocked(withdrawal)) {
        return retireControlLinkLocked(owner)
      }
      return true
    }
    // Our own desktop switch: the Mac suspends the grant, then renews it with
    // a fresh scope. Only a switch this phone sent is read that way; anything
    // else falls through to today's decisions.
    val switchMirror = modes.mirror
    val switchFacts = spaceConsentFacts(switchMirror, switchMirror?.controlConsent, modes.generation)
    val switchAnswer = spaces.observeSwitch(switchFacts, nanoTime())
    when (switchAnswer) {
      MirrorSpaceSwitchAnswer.SWITCHING -> {
        suspendControlForSwitchLocked()
        return true
      }
      is MirrorSpaceSwitchAnswer.RENEWED -> {
        if (renewControlForSwitchLocked(switchAnswer.scope, switchAnswer.generation, switchAnswer.pending)) {
          return true
        }
      }
      else -> {}
    }
    // A paused host refuses input while it may keep its scope: never arm on it.
    if (modes.mirror?.inputPaused == true) {
      if (controlGrant != null || controlAsk != null) {
        // A sent ask is unresolved consent: it gets a bounded stop, never a
        // silent local forget, and the link closes when no stop can be placed.
        if (!stopControlLocked(null, ControlStopReason.CATALOG_PAUSE) && controlWithdrawal == null) {
          return retireControlLinkLocked(owner)
        }
      }
      return true
    }
    val desktop = controlDesktopLocked()
    val mirror = modes.mirror.takeIf { modes.active == "mirror" && desktop != null }
    val consent = mirror?.controlConsent
    val prior = controlGrant?.generation ?: controlAsk?.pending
    if (prior != null && (consent == null || consent is MirrorControlConsent.Offered)) {
      // Reusing the pending or granted generation cannot confirm withdrawal.
      val boundDisplay = controlGrant?.display ?: controlAsk?.display
      val boundPicture = controlGrant?.picture ?: controlAsk?.picture
      if (mirror == null || mirror.controlScope != null ||
        mirror.display != boundDisplay || mirror.pictureScope != boundPicture?.scope ||
        modes.generation == prior || modes.generation in consumedControl
      ) return retireControlLinkLocked(owner)
      withdrawControlLocked()
      return true
    }
    val ask = controlAsk
    if (ask != null) {
      if (!ask.sent && consent is MirrorControlConsent.Offered && modes.generation == ask.request &&
        mirror?.display == ask.display && mirror.pictureScope == ask.picture.scope
      ) return true
      if (!ask.sent || !beforeDeadline(ask.deadline) || ask.focus?.isCurrent == false ||
        (ask.readiness != currentReadiness() && !canKeepDesktopAskLocked(ask)) ||
        mirror == null || mirror.display != ask.display ||
        mirror.pictureScope != ask.picture.scope || mirror.canControl != true ||
        mirror.inputPaused == true || mirror.automaticControl == true ||
        ask.presentation == null || ask.presentation !== pictureBinding?.presentation
      ) {
        return retireControlLinkLocked(owner)
      }
      when (consent) {
        is MirrorControlConsent.Pending -> {
          // After an approval a pending receipt is a regression, never a repeat.
          if (controlGrant != null) return retireControlLinkLocked(owner)
          if (consent.request != ask.request) return retireControlLinkLocked(owner)
          val pending = ask.pending
          if (pending == null) {
            // The ask consumed R once. N is the host's new offer generation,
            // and it must be a distinct identity, never R, D, P or an old one.
            if (modes.generation == ask.request || modes.generation == ask.display ||
              modes.generation == ask.picture.scope || modes.generation in consumedControl
            ) {
              return retireControlLinkLocked(owner)
            }
            ask.pending = modes.generation
            consumedControl += modes.generation
          } else if (pending != modes.generation) {
            return retireControlLinkLocked(owner)
          }
        }
        is MirrorControlConsent.Granted -> {
          val scope = mirror.controlScope
          val pending = ask.pending
          // Own committed R, then N, then a distinct A with a fresh sibling C.
          if (pending == null || scope == null || consent.request != ask.request ||
            modes.generation == ask.request || modes.generation == pending ||
            scope == ask.request || scope == pending || scope == mirror.display ||
            scope == mirror.pictureScope || modes.generation == mirror.display ||
            modes.generation == mirror.pictureScope
          ) {
            return retireControlLinkLocked(owner)
          }
          val armed = controlGrant
          val repeat = armed != null && armed.scope == scope && armed.generation == modes.generation
          if (!repeat && (modes.generation in consumedControl || scope in consumedControl)) {
            // A consumed generation or grant scope replayed as a new decision.
            return retireControlLinkLocked(owner)
          }
          if (armed == null) {
            consumedControl += modes.generation
            consumedControl += scope
            armControlLocked(ask, scope, modes.generation)
          } else if (armed.scope != scope || armed.generation != modes.generation ||
            armed.request != consent.request || armed.picture != ask.picture
          ) {
            // Any change after arming is a replacement, never a silent repeat.
            return retireControlLinkLocked(owner)
          }
        }
        is MirrorControlConsent.Offered -> {
          // A pending receipt followed by an offer is a denial or an expiry;
          // a moved offer invalidates an ask made against the old one.
          if (ask.pending != null || modes.generation != ask.request) withdrawControlLocked()
        }
        null -> withdrawControlLocked()
      }
      return true
    }
    val grant = controlGrant
    if (grant != null) {
      val presentation = pictureBinding?.presentation
      val live = consent is MirrorControlConsent.Granted && consent.request == grant.request &&
        mirror?.controlScope == grant.scope && mirror?.display == grant.display &&
        modes.generation == grant.generation && mirror?.inputPaused != true &&
        modes.active == "mirror" && desktop != null && grant.presentation != null &&
        grant.presentation === presentation && grant.picture.scope == mirror.pictureScope &&
        (grant.readiness == currentReadiness() || canResumeDesktopLocked(grant))
      if (!live) {
        if (consent is MirrorControlConsent.Pending || consent is MirrorControlConsent.Granted ||
          grant.presentation !== presentation
        ) {
          return retireControlLinkLocked(owner)
        }
        if (modes.mirror?.controlScope != null) {
          // The host still holds the scope: withdraw it on the wire, bounded.
          val reason = if (grant.readiness != currentReadiness()) {
            displacementReason(grant.readiness, publishedLease)
          } else ControlStopReason.CATALOG_PAUSE
          if (!stopControlLocked(null, reason) && controlWithdrawal == null) {
            return retireControlLinkLocked(owner)
          }
        } else {
          // The host already retired the scope: clear locally, no stop owed.
          withdrawControlLocked()
        }
      }
    } else if (consent is MirrorControlConsent.Pending || consent is MirrorControlConsent.Granted) {
      // No ask on this connection: a replayed or unsolicited decision. A
      // paused host keeps its scope without using it: stay view-only.
      if (mirror?.inputPaused != true) return retireControlLinkLocked(owner)
    }
    return true
  }

  /** The consent fields a desktop switch reads, from the catalog. */
  private fun spaceConsentFacts(
    mirror: MirrorMirrorGrant?,
    consent: MirrorControlConsent?,
    generation: String,
  ): MirrorSpaceConsentFacts {
    val phase = when (consent) {
      is MirrorControlConsent.Pending -> MirrorSpaceConsentFacts.Phase.PENDING
      is MirrorControlConsent.Granted -> MirrorSpaceConsentFacts.Phase.GRANTED
      else -> MirrorSpaceConsentFacts.Phase.OFFERED
    }
    val request = when (consent) {
      is MirrorControlConsent.Pending -> consent.request
      is MirrorControlConsent.Granted -> consent.request
      else -> null
    }
    return MirrorSpaceConsentFacts(
      phase = phase, request = request, scope = mirror?.controlScope,
      generation = generation, display = mirror?.display ?: "",
      picture = mirror?.pictureScope ?: "",
    )
  }

  /**
   * The Mac started our switch: input goes off now, while the lease, its
   * attachment and the offer stay. The keyboard is retired once, not once per
   * pending repeat.
   */
  private fun suspendControlForSwitchLocked() {
    if (controlSuspendedForSwitch) return
    controlSuspendedForSwitch = true
    retireFocusKeyboard()
    hideControlKeyboardLocked()
    fenceInputLocked()
    publishControlSourcesLocked()
  }

  /**
   * The Mac renewed our switch: the same request, display and picture under a
   * fresh scope and generation. The renewed lease waits for the frame that
   * shows the new desktop before it is current again, so no tap lands early.
   */
  private fun renewControlForSwitchLocked(
    scope: String,
    generation: String,
    pending: String,
  ): Boolean {
    val lease = publishedLease ?: return false
    val grant = controlGrant ?: return false
    val mirror = controlDesktopLocked() ?: return false
    val presentation = pictureBinding?.presentation
    if (lease.picture.window != null) return false
    // A short focus loss (shade, dialog) suspends input but keeps the surface:
    // the renewal is recorded awaiting its frame, and input still waits for
    // focus, so the switch survives instead of closing the link.
    if (presentation == null || presentation !== lease.presentation ||
      !presentationDisplayedLocked(presentation, allowUnfocusedRelease = controlFocusSuspended)
    ) return false
    if (lease.focus?.isCurrent == false) return false
    if (mirror.display != lease.display || mirror.pictureScope != lease.picture.scope ||
      mirror.canControl != true || mirror.inputPaused == true
    ) return false
    val consent = mirror.controlConsent
    if (consent !is MirrorControlConsent.Granted || consent.request != lease.request) return false
    if (!MirrorSpacesRules.isNonzeroUUID(scope) || !MirrorSpacesRules.isNonzeroUUID(generation)) {
      return false
    }
    if (scope == lease.scope || scope == lease.request || scope == lease.display ||
      scope == lease.picture.scope || scope == generation || scope == pending
    ) return false
    if (generation == lease.request || generation == lease.display ||
      generation == lease.picture.scope || generation == lease.generation ||
      generation == pending
    ) return false
    if (scope in consumedControl || generation in consumedControl) return false
    consumedControl += scope
    consumedControl += generation
    // The switch wait is over, but its row mark lasts until the new frame.
    switchTimeout?.cancel()
    switchTimeout = null
    controlSuspendedForSwitch = false
    controlRevision += 1
    controlGrant = ControlGrant(
      scope, grant.request, generation, grant.display, grant.picture, grant.presentation,
      grant.focus, controlRevision, currentReadiness(), grant.selectedInputMode,
    )
    controlAckRevision = Long.MAX_VALUE
    val renewed = MirrorControlLease(
      lease.owner, scope, controlRevision, lease.request, generation, lease.display,
      lease.picture, lease.focus, lease.presentation, currentReadiness(),
    )
    renewed.awaitingFrame = true
    publishedLease = renewed
    publishControlSourcesLocked()
    return true
  }

  /** Forget our switch wait and its bound. The lease is untouched. */
  private fun endControlSwitchLocked() {
    switchTimeout?.cancel()
    switchTimeout = null
    controlSuspendedForSwitch = false
    spaces.endSwitch()
  }

  /** Bound the renewal wait from the write that sent the switch. */
  private fun beginSwitchTimeoutLocked() {
    switchTimeout?.cancel()
    switchTimeout = scope.launch(Dispatchers.Main) {
      delay(MirrorSpaceSwitch.WAIT_NANOS / 1_000_000)
      shareMutex.withLock {
        if (spaces.switchWait == null) return@withLock
        // A silent refusal leaves the same grant in the list: keeping it
        // costs nothing, while retiring it would drop control the Mac
        // still shows.
        val lease = publishedLease
        val modes = windowList?.viewerModes
        val consent = modes?.mirror?.controlConsent
        val stillGranted = lease != null && consent is MirrorControlConsent.Granted &&
          modes.mirror?.controlScope == lease.scope && modes.generation == lease.generation
        when (spaces.expireSwitch(stillGranted)) {
          MirrorSpaceTimeout.FORGET -> {
            switchTimeout = null
            controlSuspendedForSwitch = false
            publishControlSourcesLocked()
          }
          MirrorSpaceTimeout.RETIRE -> {
            endControlSwitchLocked()
            retireControlLinkLocked(connectEpoch)
          }
          MirrorSpaceTimeout.NONE -> Unit
        }
      }
    }
  }

  /**
   * True when a fresh, unambiguous view-only catalog proves the stop: the same
   * link, display and picture, no control scope, no pending or granted consent,
   * and a host generation this cycle never consumed. A replay of an old
   * catalog can never satisfy it.
   */
  private fun withdrawalConfirmedLocked(stop: ControlWithdrawal): Boolean {
    val generation = windowList?.viewerModes?.generation ?: return false
    val mirror = controlDesktopLocked() ?: return false
    return generation !in stop.consumed && generation !in consumedControl &&
      generation != stop.generation && generation != stop.request &&
      mirror.display == stop.display && mirror.pictureScope == stop.pictureScope &&
      mirror.controlScope == null &&
      (mirror.controlConsent == null || mirror.controlConsent is MirrorControlConsent.Offered)
  }

  private fun matchesStopLocked(stop: ControlWithdrawal): Boolean {
    val modes = windowList?.viewerModes ?: return false
    val mirror = controlDesktopLocked() ?: return false
    if (modes.generation != stop.generation || mirror.display != stop.display ||
      mirror.pictureScope != stop.pictureScope || mirror.controlScope != stop.scope
    ) return false
    return when (val consent = mirror.controlConsent) {
      is MirrorControlConsent.Granted -> stop.scope != null && consent.request == stop.request
      is MirrorControlConsent.Pending -> stop.scope == null && consent.request == stop.request
      else -> false
    }
  }

  /** True when a Mirror control scope may be present: ours, correlated, or a repeat. */
  private fun controlScopeAdmittedLocked(modes: MirrorViewerModeState?): Boolean {
    val mirror = modes?.mirror ?: return true
    val scope = mirror.controlScope ?: return true
    val consent = mirror.controlConsent
    // Our own desktop switch renews under a fresh scope: the pending list
    // promised it, and the full identity proof runs when it is answered.
    val switch = spaces.switchWait
    if (switch != null && consent is MirrorControlConsent.Granted &&
      consent.request == switch.request && mirror.display == switch.display &&
      mirror.pictureScope == switch.picture && mirror.inputPaused != true
    ) return true
    val stop = controlWithdrawal
    if (stop != null) {
      return mirror.inputPaused != true && modes.generation == stop.generation &&
        mirror.display == stop.display && mirror.pictureScope == stop.pictureScope && scope == stop.scope &&
        consent is MirrorControlConsent.Granted && consent.request == stop.request
    }
    if (mirror.inputPaused == true) return true
    val grant = controlGrant
    if (grant != null && grant.scope == scope && grant.picture.scope == mirror.pictureScope &&
      grant.display == mirror.display && consent is MirrorControlConsent.Granted &&
      consent.request == grant.request
    ) return true
    val ask = controlAsk
    return ask != null && ask.sent && ask.pending != null && consent is MirrorControlConsent.Granted &&
      consent.request == ask.request && ask.picture.scope == mirror.pictureScope &&
      ask.display == mirror.display
  }

  /** The Mac's live full-desktop offer plus this session's own settled picture: may the UI ask? */
  private fun controlAvailableLocked(): Boolean {
    if (windowList?.viewerModes?.generation in consumedControl) return false
    if (homeTransport == null) return false
    if (closing || revokedEpoch == connectEpoch || foreground?.isCurrent == false) return false
    if (connection !is Connection.Connected || link == null) return false
    if (controlAsk != null || controlGrant != null || controlWithdrawal != null) return false
    if (pendingShare != null || pendingRegrant != null) return false
    if (routeOwner == null) return false
    val mirror = controlDesktopLocked() ?: return false
    if (mirror.controlScope != null || mirror.controlConsent !is MirrorControlConsent.Offered) return false
    if (mirror.canControl != true || mirror.pictureScope == null) return false
    val picture = runningPicture ?: return false
    if (picture.scope != mirror.pictureScope || picture.window != null || picture.display != mirror.display) return false
    val focus = foreground?.currentFocus() ?: return false
    if (focus.macId != (connection as? Connection.Connected)?.macId) return false
    val presentation = pictureBinding?.presentation ?: return false
    if (!presentationDisplayedLocked(presentation)) return false
    if (windowFocus != null) return false
    return lastFrame != null
  }

  private fun controlStateLocked(): String? = when {
    // A pending withdrawal suppresses controls until positive retirement.
    controlWithdrawal != null -> null
    publishedLease?.let(::leaseCurrentLocked) == true -> "active"
    controlAsk != null || controlGrant != null -> "pending"
    controlAvailableLocked() -> "available"
    else -> null
  }

  /** The Mac's hold, once no ask, grant or stop of this connection is unresolved. */
  private fun controlHoldLocked(): String? {
    if (controlAsk != null || controlGrant != null || controlWithdrawal != null) return null
    return MirrorControlHold.of(controlDesktopLocked())
  }

  /** The keyboard claim: only an active, still-current lease and a live responder. */
  private fun controlKeyboardLocked(): Boolean {
    val lease = publishedLease ?: return false
    return controlKeyboardVisible && controlKeyboardResponder &&
      controlKeyboardResponderLease === lease && leaseCurrentLocked(lease)
  }

  /**
   * Mints, keeps or drops the public presentation revision. It is stable
   * across duplicates and through available → pending → active, including the
   * matching stop, and new only for a new offer or after a cycle retired.
   */
  private fun refreshControlRevisionLocked() {
    val state = controlStateLocked()
    if (state == null) {
      if (controlAsk == null && controlGrant == null && controlWithdrawal == null) {
        controlPresentationRevision = null
        controlRevisionGeneration = null
        controlRevisionPresentation = null
        controlRevisionFocus = null
      }
      return
    }
    val generation = windowList?.viewerModes?.generation
    val presentation = pictureBinding?.presentation
    val display = windowList?.viewerModes?.mirror?.display
    val picture = runningPicture
    val focus = foreground?.currentFocus() ?: return
    val same = controlPresentationRevision != null && controlRevisionFocus === focus &&
      controlRevisionGeneration == generation && controlRevisionOwner == connectEpoch &&
      controlRevisionPresentation === presentation && controlRevisionDisplay == display &&
      controlRevisionPicture == picture
    if (same) return
    // Never mint a fresh offer while an unresolved ask or stop exists.
    if (controlAsk != null || controlGrant != null || controlWithdrawal != null) return
    controlPresentationRevision = UUID.randomUUID().toString()
    controlRevisionGeneration = generation
    controlRevisionOwner = connectEpoch
    controlRevisionPresentation = presentation
    controlRevisionDisplay = display
    controlRevisionPicture = picture
    controlRevisionFocus = focus
  }

  /** Republish only a changed control or window-offer projection, so a first frame does not echo the whole list. */
  private fun publishControlSourcesLocked() {
    refreshInputModeLocked()
    if (windowList == null) return
    refreshControlRevisionLocked()
    val state = controlStateLocked()
    val keyboard = controlKeyboardLocked()
    val offer = windowOfferLocked()
    syncSpacesLocked()
    if (sources.controlState == state && sources.controlRevision == controlPresentationRevision.takeIf { state != null } &&
      sources.controlKeyboard == keyboard && sources.windowOffer == offer &&
      sources.controlHold == controlHoldLocked() &&
      sources.onlyDisplay == publishedLease?.let(::onlyDisplayLocked) && sources.mirrorAudio == syncAudioLocked() &&
      sources.spaces == spaces.offer && sources.canSelectSpaces == spaces.canSelect &&
      sources.spacesOwnership == spaces.ownership && sources.switchingSpace == spaces.switchingSpace
    ) return
    publishSourcesLocked()
  }

  /**
   * The mode never outlives the authority that allowed it. One choke point:
   * every grant, revoke, pause, replacement or mount change publishes here.
   */
  private fun refreshInputModeLocked() {
    val lease = controlLease
    val next = MirrorInputMode.effective(controlGrant?.selectedInputMode, lease != null, lease?.picture?.window != null)
    if (next == inputMode) return
    inputMode = next
    onControlInputMode?.invoke(next)
  }

  // The decoder can advance before either the pending receipt or the grant. Keep the
  // sent ask at its original readiness so a later loss still fences the entire wait.
  private fun canKeepDesktopAskLocked(ask: ControlAsk): Boolean {
    controlGrant?.let { return canResumeDesktopLocked(it) }
    val binding = pictureBinding ?: return false
    val mirror = controlDesktopLocked() ?: return false
    return ask.sent && beforeDeadline(ask.deadline) && !closing && !controlRetiring &&
      controlWithdrawal == null && publishedLease == null && ask.focus?.isCurrent == true &&
      ask.readiness < binding.readiness && ask.readiness >= binding.uninterruptedSince &&
      ask.presentation === binding.presentation && ask.presentation?.focused == true &&
      ask.picture.window == null && ask.picture == pictureGrantLocked(ask.picture.owner) &&
      mirror.canControl && mirror.display == ask.display && mirror.pictureScope == ask.picture.scope
  }

  // A clean parameter change can precede the first frame ack. Keep the original ask and deadline.
  // A held input needs its original release or a wire Stop, never a replacement lease.
  private fun canResumeDesktopLocked(grant: ControlGrant): Boolean {
    val binding = pictureBinding ?: return false
    val mirror = controlDesktopLocked() ?: return false
    val ask = controlAsk
    if (ask != null && (controlAckRevision != grant.revision || !beforeDeadline(ask.deadline))) return false
    return controlWithdrawal == null && !controlRetiring &&
      publishedLease?.owesRelease != true &&
      grant.readiness >= binding.uninterruptedSince && grant.readiness < binding.readiness &&
      grant.presentation === binding.presentation &&
      grant.focus?.isCurrent == true && grant.picture == pictureGrantLocked(grant.picture.owner) &&
      grant.generation == windowList?.viewerModes?.generation && grant.display == mirror.display &&
      grant.scope == mirror.controlScope &&
      grant.request == (mirror.controlConsent as? MirrorControlConsent.Granted)?.request
  }

  private fun publishDesktopLeaseLocked(grant: ControlGrant) {
    val lease = MirrorControlLease(
      grant.picture.owner, grant.scope, grant.revision, grant.request, grant.generation,
      grant.display, grant.picture, grant.focus, grant.presentation, grant.readiness,
    )
    publishedLease = lease
    mountFocusKeyboard(lease)
  }

  private fun armControlLocked(ask: ControlAsk, scope: String, generation: String) {
    controlRevision += 1
    val revision = controlRevision
    controlAckRevision = revision
    controlGrant = ControlGrant(
      scope, ask.request, generation, ask.display, ask.picture, ask.presentation, ask.focus, revision,
      ask.readiness,
    )
  }

  /**
   * Drops every local control fact. Input is view-only before this returns;
   * the caller decides whether a wire stop is still owed. A withdrawal
   * record, if any, is separate and stays until confirmed or expired. The
   * public revision rotates unless a stop is being started for it.
   */
  private fun withdrawControlLocked(rotateRevision: Boolean = true) {
    controlAsk?.timeout?.cancel()
    controlAsk = null
    controlGrant = null
    controlAckRevision = Long.MAX_VALUE
    controlRevision += 1
    controlFocusSuspended = false
    pendingControlMove = null
    publishedLease = null
    endControlSwitchLocked()
    spaces.clear()
    retireFocusKeyboard()
    hideControlKeyboardLocked()
    if (rotateRevision) {
      controlPresentationRevision = null
      controlRevisionGeneration = null
      controlRevisionPresentation = null
      controlRevisionFocus = null
    }
  }

  private fun hideControlKeyboardLocked() {
    if (!controlKeyboardVisible) return
    controlKeyboardVisible = false
    onControlKeyboard?.invoke(false, false)
  }

  private fun clearWithdrawalLocked() {
    controlWithdrawal?.timeout?.cancel()
    controlWithdrawal = null
    // The stop is retired: the next decision needs its own revision.
    controlPresentationRevision = null
    controlRevisionGeneration = null
    controlRevisionPresentation = null
    controlRevisionFocus = null
  }

  /** Stop rotates the generation. Resolve the intended display again against the fresh list. */
  private fun resumeQueuedSelectionLocked(catalog: MirrorWindowList?) {
    val queued = queuedSelection ?: return
    queuedSelection = null
    if (reservedGeneration == queued.request.generation) reservedGeneration = null
    if (!queued.deferred.isActive) return
    try {
      val route = queued.route ?: throw error("superseded")
      requireRouteShareLocked(route)
      if (closing || link == null || connectEpoch != queued.epoch || catalog == null ||
        queued.admitted !== foreground || queued.request.mode != "mirror" ||
        queued.request.control != false || pendingShare != null || pendingRegrant != null ||
        queued.picture != runningPicture
      ) throw error("superseded")
      val next = mirrorViewerModeRequest(catalog, queued.request.display, false) ?: throw error("notOffered")
      if (next.generation == queued.request.generation || next.generation in consumedControl ||
        next.display != queued.request.display || next.generation == reservedGeneration
      ) throw error("notOffered")
      reservedGeneration = next.generation
      if (queued.window) {
        if (streamPreferences == null) throw error("notOffered")
        beginShareLocked(queued.id, next, queued.deferred, queued.admitted, route)
      } else {
        beginRegrantLocked(queued.id, next, requireNotNull(queued.picture), queued.deferred, queued.admitted, route)
      }
    } catch (failure: Exception) {
      if (reservedGeneration == catalog?.viewerModes?.generation) reservedGeneration = null
      queued.deferred.completeExceptionally(failure as? MirrorModuleError ?: error("notOffered", failure))
    }
  }

  private fun retireControlLinkLocked(owner: Int): Boolean {
    dropPendingText()
    withdrawControlLocked()
    clearWithdrawalLocked()
    closeConnectionLocked(owner, "refused", failure = error("notOffered"))
    return false
  }

  // A delayed callback can belong to a newer run. Compare the retired decision's own readiness.
  private fun displacementReason(readiness: Long, lease: MirrorControlLease?): ControlStopReason {
    val binding = pictureBinding ?: return ControlStopReason.SURFACE_LOSS
    return when {
      readiness < binding.uninterruptedSince -> ControlStopReason.DECODER_LOSS
      lease?.owesRelease == true -> ControlStopReason.OWED_RELEASE
      else -> ControlStopReason.PARAMETER_SWITCH
    }
  }

  /**
   * Clears control, then withdraws it on the wire with the exact pending or
   * approved generation. The withdrawal stays recorded until a fresh
   * view-only catalog confirms it; the link closes if the write is skipped,
   * fails or is unconfirmed. False when no correlated generation exists: the
   * caller must close the exact link instead.
   */
  private fun stopControlLocked(
    route: RouteShare?, reason: ControlStopReason, admitted: MirrorModuleLifetime.Foreground? = null,
  ): Boolean {
    dropPendingText()
    val ask = controlAsk
    val grant = controlGrant
    if (grant == null && ask != null && !ask.sent) {
      // Nothing reached the Mac: cancellation is certain and no stop is owed.
      withdrawControlLocked()
      return true
    }
    // Our own switch is a suspended consent: the Mac published only the
    // pending generation, with no scope, so Stop cancels it like a pending ask.
    val switchPending = if (controlSuspendedForSwitch) spaces.switchPending else null
    val generation = switchPending ?: grant?.generation ?: ask?.pending
    val display = grant?.display ?: ask?.display
    val request = grant?.request ?: ask?.request
    val inputScope = if (switchPending == null) grant?.scope else null
    val pictureScope = grant?.picture?.scope ?: ask?.picture?.scope
    val consumed = consumedControl.toSet() + setOfNotNull(generation, request, ask?.pending, grant?.scope)
    val epoch = connectEpoch
    withdrawControlLocked(rotateRevision = false)
    if (generation == null || display == null || request == null) return false
    if (controlWithdrawal != null) return true
    val payload = try {
      MirrorControlStop(generation, display).payload()
    } catch (_: IllegalArgumentException) {
      return false
    }
    val id = UUID.randomUUID()
    val deadline = nanoTime() + CONTROL_DEADLINE_NANOS
    val timeout = scope.launch(Dispatchers.Main) {
      delay((deadline - nanoTime()).nanoseconds)
      shareMutex.withLock {
        if (controlWithdrawal?.id == id) closeConnectionLocked(epoch, "refused", failure = error("notOffered"))
      }
    }
    controlWithdrawal = ControlWithdrawal(
      id, request, inputScope, generation, display, pictureScope, epoch, deadline, timeout, consumed,
    )
    // This marks the decision. The queued write can still be skipped or fail.
    lastControlStopReason = reason
    reason.log()
    val queued = enqueueWriteLocked(
      MirrorWireKind.VIEWER_MODE_REQUEST, payload, admitted, route,
      authorize = { _ ->
        val current = controlWithdrawal
        if (current?.id != id || current.owner != connectEpoch || !beforeDeadline(current.deadline)) {
          false
        } else {
          matchesStopLocked(current)
        }
      },
      onFailure = {
        if (controlWithdrawal?.id == id) closeConnectionLocked(epoch, "refused", failure = error("notOffered"))
      },
      onSkipped = {
        // A catalog may have confirmed the stop before this write was
        // admitted; only an unconfirmed withdrawal fails closed.
        if (controlWithdrawal?.id == id) closeConnectionLocked(epoch, "refused", failure = error("notOffered"))
      },
    )
    if (!queued) {
      clearWithdrawalLocked()
      return false
    }
    return true
  }

  /**
   * The input lease is exact: same connection, route, scope, grant, mount and
   * picture. A delayed event is checked against it, never against a newer grant.
   * A short focus loss admits only balancing releases: the host must never keep
   * a key or a button, but nothing new may start.
   */
  private fun leaseCurrentLocked(lease: MirrorControlLease, releasing: Boolean = false): Boolean {
    if (revokedEpoch == lease.owner || connectEpoch != lease.owner || closing) return false
    if (foreground?.isCurrent == false) return false
    if (controlWithdrawal != null) return false
    if (publishedLease !== lease) return false
    // A renewed switch waits for the frame that shows the new desktop.
    if (lease.awaitingFrame) return false
    if (lease.focus?.isCurrent == false) return false
    if (lease.readiness != currentReadiness()) return false
    if (controlFocusSuspended && !releasing) return false
    if (lease.picture.window != null) {
      // One version 2 window: its grant is the authority, its picture scope is
      // the input scope, and only the exact shown frame under it may admit input.
      val window = windowControlLocked() ?: return false
      if (windowFocus !== lease.focus || window != lease.picture.window ||
        lease.scope != window.pictureScope
      ) return false
      if (!presentationDisplayedLocked(lease.presentation, allowUnfocusedRelease = releasing)) return false
      return pictureGrantLocked(lease.picture.owner) == lease.picture
    }
    val grant = controlGrant ?: return false
    if (grant.scope != lease.scope || grant.revision != lease.revision || grant.request != lease.request ||
      grant.generation != lease.generation || grant.display != lease.display || grant.picture != lease.picture
    ) return false
    val mirror = controlDesktopLocked() ?: return false
    if (mirror.display != lease.display || mirror.pictureScope != lease.picture.scope ||
      mirror.inputPaused == true || mirror.controlScope != lease.scope
    ) return false
    val consent = mirror.controlConsent
    if (consent !is MirrorControlConsent.Granted || consent.request != lease.request) return false
    if (!presentationDisplayedLocked(lease.presentation, allowUnfocusedRelease = releasing)) return false
    return pictureGrantLocked(lease.picture.owner) == lease.picture
  }

  private fun requireSelectedHomeLocked() {
    if (homeTransport?.requiresRevision != true || routeOwner == null) throw error("notOffered")
  }

  /**
   * The latest JS action must name the current local presentation revision;
   * a stale one can never stop or drive a different ask or grant.
   */
  private fun requireControlRevisionLocked(revision: String) {
    if (!MirrorMirrorGrant.isDisplayID(revision)) throw error("superseded")
    val current = controlPresentationRevision
    if (current == null || current != revision) throw error("superseded")
  }

  /** One decision cycle belongs to the registration that started it. */
  private fun requireControlFocusLocked(focus: MirrorModuleLifetime.RouteFocus) {
    if (controlRevisionFocus !== focus) throw error("superseded")
  }

  internal suspend fun requestControlRoute(
    owner: String, focus: MirrorModuleLifetime.RouteFocus, revision: String,
  ) {
    val id = UUID.randomUUID()
    shareMutex.withLock {
      coroutineContext.ensureActive()
      requireRouteShareLocked(RouteShare(owner, focus))
      requireSelectedHomeLocked()
      requireControlRevisionLocked(revision)
      requireControlFocusLocked(focus)
      if (controlAsk != null || controlGrant != null || controlWithdrawal != null ||
        !controlAvailableLocked()
      ) throw error("notOffered")
      val modes = windowList?.viewerModes ?: throw error("notOffered")
      // A generation already consumed by this connection is a replay.
      if (modes.generation in consumedControl) throw error("notOffered")
      val mirror = controlDesktopLocked() ?: throw error("notOffered")
      val picture = runningPicture ?: throw error("notOffered")
      val presentation = pictureBinding?.presentation ?: throw error("notOffered")
      // Use the generation that supplied the visible frame. The decoder can
      // be replaced independently while this session mutex is held.
      val readiness = readyReadiness
      if (readiness != currentReadiness()) throw error("notOffered")
      val deadline = nanoTime() + CONTROL_DEADLINE_NANOS
      val epoch = connectEpoch
      val timeout = scope.launch(Dispatchers.Main) {
        delay((deadline - nanoTime()).nanoseconds)
        shareMutex.withLock {
          if (controlAsk?.id == id) closeConnectionLocked(epoch, "timeout", failure = error("timeout"))
        }
      }
      val ask = ControlAsk(
        id, modes.generation, mirror.display, picture, presentation, deadline, timeout, focus,
        readiness,
      )
      controlAsk = ask
      controlRevisionFocus = focus
      enqueueWriteLocked(
        MirrorWireKind.VIEWER_MODE_REQUEST, MirrorControlAsk(ask.request, ask.display).payload(),
        route = RouteShare(owner, focus),
        authorize = { committing ->
          val current = controlAsk
          if (current?.id != id || current.sent || !beforeDeadline(current.deadline) ||
            current.readiness != currentReadiness() ||
            windowList?.viewerModes?.generation != current.request ||
            !presentationDisplayedLocked(current.presentation) ||
            controlDesktopLocked() == null || pictureBinding?.presentation !== current.presentation
          ) {
            false
          } else {
            if (committing) {
              consumedControl += current.request
              current.sent = true
            }
            true
          }
        },
        onFailure = {
          if (controlAsk?.id == id) closeConnectionLocked(epoch, "timeout", failure = error("timeout"))
        },
        onSkipped = {
          if (controlAsk?.id == id) closeConnectionLocked(epoch, "refused", failure = error("notOffered"))
        },
      )
      publishSourcesLocked()
    }
  }

  /**
   * The person used this device while another one has control. One-shot: it
   * leaves no ask behind, so the Mac may move the picture before it offers,
   * and the ordinary ask follows that offer. One list is answered once.
   */
  internal suspend fun takeControlRoute(owner: String, focus: MirrorModuleLifetime.RouteFocus) {
    shareMutex.withLock {
      coroutineContext.ensureActive()
      requireRouteShareLocked(RouteShare(owner, focus))
      requireSelectedHomeLocked()
      if (pendingShare != null || pendingRegrant != null) throw error("notOffered")
      val generation = windowList?.viewerModes?.generation ?: throw error("notOffered")
      val display = controlDesktopLocked()?.display ?: throw error("notOffered")
      fun admitted() = windowList?.viewerModes?.generation == generation &&
        generation !in consumedControl && controlHoldLocked() == MirrorControlHold.TAKEN
      if (!admitted()) throw error("notOffered")
      enqueueWriteLocked(
        MirrorWireKind.VIEWER_MODE_REQUEST, MirrorControlAsk(generation, display).payload(),
        route = RouteShare(owner, focus),
        authorize = { committing ->
          admitted().also { if (it && committing) consumedControl += generation }
        },
      )
    }
  }

  internal suspend fun stopControlRoute(
    owner: String, focus: MirrorModuleLifetime.RouteFocus, revision: String,
  ) {
    shareMutex.withLock {
      requireRouteShareLocked(RouteShare(owner, focus))
      requireSelectedHomeLocked()
      requireControlRevisionLocked(revision)
      requireControlFocusLocked(focus)
      if (controlAsk == null && controlGrant == null) {
        // A version 2 window has no separate control scope to withdraw: Stop
        // ends its dedicated link, and no automatic regrant follows.
        val lease = publishedLease
        if (lease != null && lease.picture.window != null && leaseCurrentLocked(lease)) {
          publishedLease = null
          retireFocusKeyboard()
          hideControlKeyboardLocked()
          closeConnectionLocked(connectEpoch, "userDisconnected")
        }
        publishControlSourcesLocked()
        return@withLock
      }
      if (!stopControlLocked(RouteShare(owner, focus), ControlStopReason.USER_ACTION)) {
        closeConnectionLocked(connectEpoch, "refused", failure = error("notOffered"))
      }
      publishControlSourcesLocked()
    }
  }

  private fun audioCurrentLocked(audio: MirrorAudioSession): Boolean {
    val list = windowList ?: return false
    return audioSession === audio && audio.focus.isCurrent && !closing && pendingShare == null &&
      queuedSelection == null && audio.picture == pictureGrantLocked(connectEpoch) &&
      audio.picture.scope == list.mirrorAudio?.scope && list.active == MirrorActiveSource.Desktop &&
      audio.presentation === pictureBinding?.presentation && audio.readiness == currentReadiness() &&
      presentationDisplayedLocked(audio.presentation)
  }

  private fun syncAudioLocked(): MirrorAudioStatus? {
    audioSession?.let { previous ->
      if (!audioCurrentLocked(previous)) {
        audioSession = null
        previous.close(tellMac = true)
      }
    }
    val device = audioDevice ?: return null
    val list = windowList ?: return null
    val offer = list.mirrorAudio ?: return null
    val picture = runningPicture ?: return null
    val focus = foreground?.currentFocus() ?: return null
    val presentation = pictureBinding?.presentation ?: return null
    val token = ownerToken ?: return null
    if (homeTransport?.requiresRevision != true || routeOwner == null || pendingShare != null || queuedSelection != null ||
      focus.macId != (connection as? Connection.Connected)?.macId || picture.window != null || windowFocus != null ||
      picture != pictureGrantLocked(connectEpoch) || picture.scope != offer.scope ||
      list.active != MirrorActiveSource.Desktop || !presentationDisplayedLocked(presentation)
    ) return null
    val readiness = currentReadiness()
    if (audioSession == null) {
      lateinit var audio: MirrorAudioSession
      audio = MirrorAudioSession(
        picture, focus, presentation, readiness, device, scope,
        live = {
          focus.foreground.ownsFocus(focus) && pictureAccess.display == picture && presentation.visible &&
            presentation.focused && presentation.displayedReadiness == readiness && currentReadiness() == readiness
        },
        dispatch = { action ->
          scope.launch(Dispatchers.Main) {
            shareMutex.withLock {
              if (audioSession === audio) {
                action()
                if (sources.mirrorAudio != audio.status) publishSourcesLocked()
              }
            }
          }
        },
        write = { message -> sendAudioLocked(audio, RouteShare(token, focus), message) },
      )
      audioSession = audio
    }
    val audio = requireNotNull(audioSession)
    audio.update(offer)
    return audio.status
  }

  private fun sendAudioLocked(audio: MirrorAudioSession, route: RouteShare, message: MirrorAudioWrite) {
    fun failed() {
      message.failed()
      if (audioSession === audio && sources.mirrorAudio != audio.status) publishSourcesLocked()
    }
    val queued = enqueueWriteLocked(
      message.kind, message.bytes, route = route.takeUnless { message.stop },
      authorize = { committing ->
        val allowed = message.stop || (audioCurrentLocked(audio) && message.allowed())
        if (allowed && committing) message.commit()
        allowed
      },
      onFailure = ::failed, onSkipped = ::failed, onFinished = message.finished, sampleTime = message.sampleTime,
    )
    if (!queued) {
      failed()
      message.finished()
    }
  }

  internal suspend fun setMirrorAudio(
    owner: String, focus: MirrorModuleLifetime.RouteFocus, revision: String, feature: String, enabled: Boolean,
    requestPermission: suspend () -> Unit,
  ) {
    fun current(): MirrorAudioSession {
      requireRouteShareLocked(RouteShare(owner, focus))
      requireSelectedHomeLocked()
      val audio = audioSession ?: throw error("notOffered")
      if (audio.focus !== focus || audio.revision != revision) throw error("superseded")
      if (!audioCurrentLocked(audio) || !audio.accepts(feature, enabled)) throw error("notOffered")
      return audio
    }
    val ticket = Any()
    val requesting = shareMutex.withLock {
      coroutineContext.ensureActive()
      val audio = current()
      if (!enabled || !audio.needsPermission(feature) || audioDevice?.permitted() == true) {
        audio.set(feature, enabled)
        publishSourcesLocked()
        return
      }
      audio.awaitPermission(ticket)
      publishSourcesLocked()
      audio
    }
    try {
      requestPermission()
      shareMutex.withLock {
        coroutineContext.ensureActive()
        val denied = audioDevice?.permitted() != true
        if (!requesting.finishPermission(ticket, denied)) throw error("superseded")
        if (denied) {
          publishSourcesLocked()
          throw MirrorModuleError("denied", "Microphone permission denied.")
        }
        current().set(feature, enabled)
        publishSourcesLocked()
      }
    } finally {
      withContext(NonCancellable) {
        shareMutex.withLock {
          if (requesting.finishPermission(ticket, refused = false)) publishSourcesLocked()
        }
      }
    }
  }

  private fun onlyDisplayLocked(lease: MirrorControlLease): Boolean? {
    if (lease.display != VIRTUAL_DISPLAY_ID || lease.picture.window != null ||
      windowList?.viewerModes?.generation != lease.generation || !leaseCurrentLocked(lease)
    ) return null
    return controlDesktopLocked()?.onlyDisplay
  }

  internal suspend fun setOnlyDisplay(
    owner: String, focus: MirrorModuleLifetime.RouteFocus, revision: String, enabled: Boolean,
  ) {
    val caller = coroutineContext[Job]
    val sent = CompletableDeferred<Unit>()
    shareMutex.withLock {
      coroutineContext.ensureActive()
      val route = RouteShare(owner, focus)
      requireRouteShareLocked(route)
      requireSelectedHomeLocked()
      requireControlRevisionLocked(revision)
      requireControlFocusLocked(focus)
      val lease = publishedLease ?: throw error("notOffered")
      val observed = onlyDisplayLocked(lease) ?: throw error("notOffered")
      if (lease.focus !== focus || controlWrites >= MAX_CONTROL_WRITES) throw error("notOffered")
      val payload = JSONObject().put("generation", lease.generation).put("mode", "mirror")
        .put("display", lease.display).put("scope", lease.scope).put("onlyDisplay", enabled)
        .toString().toByteArray(Charsets.UTF_8)
      lease.pendingFieldTap = null
      pendingControlMove = null
      val queued = enqueueWriteLocked(
        MirrorWireKind.VIEWER_MODE_REQUEST, payload, route = route,
        authorize = {
          caller?.isActive != false && controlPresentationRevision == revision &&
            controlRevisionFocus === focus && onlyDisplayLocked(lease) == observed
        },
        onSkipped = { sent.completeExceptionally(error("superseded")) },
        onFailure = { sent.completeExceptionally(error("notOffered")) },
        onFinished = {
          controlWrites -= 1
          sent.complete(Unit)
        },
      )
      if (!queued) throw error("notOffered")
      controlWrites += 1
    }
    sent.await()
  }

  /**
   * Select one desktop of the shown display. The row already froze what it
   * displayed; this rechecks ownership, revision, current desktop, the live
   * whole-display lease and one-at-a-time before it writes the Mac's own kind
   * 28. The answer is sent, stale or unavailable: sent is dispatch only, and a
   * switch is only a later host offer. No queue, no retry.
   */
  internal suspend fun selectSpace(
    owner: String,
    focus: MirrorModuleLifetime.RouteFocus,
    ownership: String,
    revision: String,
    spaceId: String,
  ): MirrorSpaceAdmission = shareMutex.withLock {
    coroutineContext.ensureActive()
    val route = RouteShare(owner, focus)
    requireRouteShareLocked(route)
    requireSelectedHomeLocked()
    val lease = publishedLease ?: return@withLock MirrorSpaceAdmission.UNAVAILABLE
    val request = MirrorSpaceRequest(ownership, revision, spaceId)
    val admission = spaces.begin(
      request,
      attached = leaseCurrentLocked(lease),
      wholeDisplay = lease.picture.window == null,
    )
    if (admission != MirrorSpaceAdmission.SENT) return@withLock admission
    val payload = mirrorSpaceGesture(spaceId, revision, lease.scope)
    val queued = enqueueWriteLocked(
      MirrorWireKind.TRACKPAD_GESTURE, payload, route = route,
      // The route write already proves the owner, focus and foreground, and
      // this lease check proves the grant; the caller's own lifetime says
      // nothing more and ends as soon as the tap is admitted.
      authorize = { committing ->
        if (publishedLease !== lease || !leaseCurrentLocked(lease)) {
          false
        } else {
          if (committing) {
            spaces.settle(request)
            spaces.expect(
              MirrorSpaceSwitch(
                request = lease.request, display = lease.display, picture = lease.picture.scope,
                scope = lease.scope, generation = lease.generation, space = spaceId,
                deadline = nanoTime() + MirrorSpaceSwitch.WAIT_NANOS,
              ),
            )
            beginSwitchTimeoutLocked()
          }
          true
        }
      },
      onSkipped = { spaces.settle(request) },
      onFailure = { spaces.settle(request) },
      onFinished = { spaces.settle(request) },
    )
    if (!queued) spaces.settle(request)
    if (queued) MirrorSpaceAdmission.SENT else MirrorSpaceAdmission.UNAVAILABLE
  }

  internal suspend fun setControlKeyboardRoute(
    owner: String, focus: MirrorModuleLifetime.RouteFocus, visible: Boolean, revision: String,
  ) {
    if (!visible) return dismissLocalKeyboard(owner)
    shareMutex.withLock {
      requireRouteShareLocked(RouteShare(owner, focus))
      requireSelectedHomeLocked()
      requireControlRevisionLocked(revision)
      requireControlFocusLocked(focus)
      val lease = publishedLease ?: throw error("notOffered")
      if (!leaseCurrentLocked(lease)) throw error("notOffered")
      val grant = controlGrant
      if (grant != null) {
        if (grant.focus !== focus) throw error("notOffered")
      } else if (lease.picture.window == null) {
        throw error("notOffered")
      }
      if (controlKeyboardVisible && controlKeyboardResponder) return@withLock
      controlKeyboardVisible = true
      // The view answers whether the IME took the request. A refusal clears
      // the wanted state and rejects, so the person sees why instead of a
      // button that silently does nothing.
      if (onControlKeyboard?.invoke(true, true) != true) {
        controlKeyboardVisible = false
        throw MirrorModuleError("keyboardUnavailable", "The keyboard did not open.")
      }
      // Explicit Show clears a manual Hide. It cannot open on its own here:
      // the native path above already owns the keyboard action.
      hostFocus.bridge?.recordExplicitShow()
      publishControlSourcesLocked()
    }
  }

  /**
   * Hide the phone's IME on request. Local: it needs no control lease, sends
   * no input to the Mac, and is safe to repeat.
   */
  internal suspend fun dismissLocalKeyboard(owner: String?) = shareMutex.withLock {
    // A Stop can close the link and leave no owner; only a newer one refuses.
    if (ownerToken != null && ownerToken != owner) throw error("superseded")
    dismissControlKeyboardLocked()
    publishControlSourcesLocked()
  }

  /**
   * Retire the wanted keyboard and drive the view's own IME dismissal. Runs
   * under [shareMutex]; the view balances held keys under their leases.
   */
  private fun dismissControlKeyboardLocked() {
    publishedLease?.pendingFieldTap = null
    if (publishedLease != null) {
      // Bind the manual Hide before the view drops the keyboard lifetime, so
      // it names the editor that was focused when the person hid it.
      hostFocus.bridge?.recordManualHide()
    }
    controlKeyboardVisible = false
    onControlKeyboard?.invoke(false, false)
  }

  /**
   * The focus reducer's permission is the one the keyboard claim enforces: an
   * armed, still-current lease. Read live for every event, never cached.
   */
  private fun focusKeyboardPermits(): Boolean = publishedLease?.let(::leaseCurrentLocked) == true

  /**
   * Execute a reducer decision through the same keyboard path JavaScript
   * uses. The reducer never touches the IME itself. Runs under [shareMutex].
   */
  private fun performFocusDecision(decision: MirrorFocusDecision) {
    when (decision) {
      MirrorFocusDecision.SHOW_KEYBOARD -> {
        if (!controlKeyboardVisible && onControlKeyboard != null) {
          controlKeyboardVisible = true
          // The Mac's focus asked, not the person: a refusal stays silent.
          if (onControlKeyboard?.invoke(true, false) == false) controlKeyboardVisible = false
        }
        if (!controlKeyboardVisible) {
          // The view refused: the policy must not believe the keyboard is up,
          // or it would suppress the next real attempt.
          hostFocus.bridge?.recordBlur()
        }
        publishControlSourcesLocked()
      }
      MirrorFocusDecision.HIDE_KEYBOARD -> {
        hideControlKeyboardLocked()
        publishControlSourcesLocked()
      }
      MirrorFocusDecision.NONE -> Unit
    }
  }

  /**
   * Mount the reducer for the lease that just armed. The scope includes the
   * lease, so a lease replacement is an unmount followed by a mount, never an
   * in-place adopt.
   */
  private fun mountFocusKeyboard(lease: MirrorControlLease) {
    val owner = ownerToken ?: return
    val bridge = MirrorFocusKeyboard(
      permits = { focusKeyboardPermits() },
      perform = { decision -> performFocusDecision(decision) },
    )
    bridge.mount(MirrorFocusScope(session = owner, lease = "${lease.scope}:${lease.generation}"))
    // A mount replaces the previous bridge; a call queued for it keeps its old
    // subscription and is refused from here on.
    hostFocus.mount(bridge)
  }

  private fun retireFocusKeyboard() {
    // The gate drops its reference before unmounting: executing the hide
    // decision must not reenter a reducer that is already unmounting.
    hostFocus.retire()
  }

  /**
   * The exact subscription of the mounted focus bridge under a still-current
   * lease, or null. The future network lane mints it when the host advertises
   * focus metadata and carries it back with every report; a reconnect mints a
   * new one because its epoch advanced. The closed transport mints none.
   */
  internal suspend fun hostFocusSubscription(): MirrorHostFocusSubscription? = shareMutex.withLock {
    if (!hostFocusTransport.accepts()) return@withLock null
    if (publishedLease?.let(::leaseCurrentLocked) != true) return@withLock null
    hostFocus.subscription
  }

  /**
   * One host focus report. The host capability is negotiated by the network
   * lane that owns the wire format; until it calls [engageHostFocus], this is
   * inert, and the closed transport refuses it outright. The message is
   * `{scope, seq, generation, state}` and carries no field text. A report from
   * a replaced connection is dropped by its subscription, never delivered to
   * the replacement.
   */
  internal fun receiveHostFocus(subscription: MirrorHostFocusSubscription, message: Map<String, Any?>) {
    if (!hostFocusTransport.accepts()) return
    scope.launch(Dispatchers.Main) {
      shareMutex.withLock { hostFocus.receive(subscription, message) }
    }
  }

  /**
   * The host advertised focus metadata for the control lifetime named by
   * [subscription]. The call may be queued, so it revalidates the exact lease
   * and connection inside the mutex: a prior lease's engage can never reach a
   * replacement bridge. The closed transport engages nothing.
   */
  internal fun engageHostFocus(subscription: MirrorHostFocusSubscription) {
    if (!hostFocusTransport.accepts()) return
    scope.launch(Dispatchers.Main) {
      shareMutex.withLock {
        if (publishedLease?.let(::leaseCurrentLocked) != true) return@withLock
        hostFocus.engage(subscription)
      }
    }
  }

  /**
   * Send one HID key tap for this exact owner, focus and revision, carrying
   * the sticky modifier bits. The guards are the keyboard's, and the view
   * resolves the current lease again before writing the pair. This never asks
   * the Mac for control.
   */
  internal suspend fun sendControlKeyRoute(
    owner: String, focus: MirrorModuleLifetime.RouteFocus, usage: Int, modifiers: Long, revision: String,
    repeating: (() -> Boolean)? = null,
  ) {
    if (!MirrorHid.admitsModifiers(modifiers)) throw error("notOffered")
    val sent = repeating?.let { CompletableDeferred<Boolean>() }
    shareMutex.withLock {
      requireRouteShareLocked(RouteShare(owner, focus))
      requireSelectedHomeLocked()
      requireControlRevisionLocked(revision)
      requireControlFocusLocked(focus)
      val lease = publishedLease ?: throw error("notOffered")
      if (!leaseCurrentLocked(lease)) throw error("notOffered")
      if (!MirrorHid.admitsKey(usage, modifiers)) throw error("notOffered")
      if (controlKeyLease?.invoke() !== lease) throw error("notOffered")
      sendControlKeyTaps(listOf(usage), lease, repeating ?: { true }, modifiers, sent)
    }
    if (sent?.await() == false) throw error("notOffered")
  }

  /**
   * Send one committed string (a clipboard paste) for this exact owner, focus
   * and revision. The guards are the key row's, and the text is paced by
   * [MirrorTextPacer] like the keyboard's committed text, so a long paste can
   * never take the whole control queue. This never asks the Mac for control.
   */
  internal suspend fun sendControlTextRoute(
    owner: String, focus: MirrorModuleLifetime.RouteFocus, text: String, revision: String,
  ) {
    val events = MirrorCommittedText.events(text)
    if (events.isEmpty()) return
    val lease = shareMutex.withLock {
      requireRouteShareLocked(RouteShare(owner, focus))
      requireSelectedHomeLocked()
      requireControlRevisionLocked(revision)
      requireControlFocusLocked(focus)
      val lease = publishedLease ?: throw error("notOffered")
      if (!leaseCurrentLocked(lease)) throw error("notOffered")
      if (controlKeyLease?.invoke() !== lease) throw error("notOffered")
      lease
    }
    sendCommittedText(events, lease)
  }

  /**
   * Select the input mode for this exact owner, focus and revision. The same
   * guards as the keyboard apply, and a mode change never touches the lease or
   * asks the Mac for anything. Touchpad resolves to Direct Touch unless an
   * armed full-display grant allows it; the view applies the effective mode
   * after the lock, and the returned snapshot is that truth, not the ask.
   */
  internal suspend fun setInputModeRoute(
    owner: String, focus: MirrorModuleLifetime.RouteFocus, mode: String, revision: String,
  ): Map<String, Any> {
    var applied: String? = null
    var notify: ((String) -> Unit)? = null
    try {
      return shareMutex.withLock {
        requireRouteShareLocked(RouteShare(owner, focus))
        requireSelectedHomeLocked()
        requireControlRevisionLocked(revision)
        requireControlFocusLocked(focus)
        val lease = controlLease
        val armed = lease != null
        val singleWindow = lease?.picture?.window != null
        val requested = MirrorInputMode.parse(mode)
        val next = MirrorInputMode.effective(requested, armed, singleWindow)
        if (armed && !singleWindow) controlGrant?.selectedInputMode = next
        if (next != inputMode) {
          inputMode = next
          applied = next
          notify = onControlInputMode
          fenceInputLocked()
        }
        MirrorInputMode.snapshot(requested, armed, singleWindow)
      }
    } finally {
      applied?.let { next -> notify?.invoke(next) }
    }
  }

  /**
   * A mode change is a fence for the input queue: edges still queued from the
   * old mode are dropped at their commit check, and a button that already
   * reached the wire is released exactly once under the lease that pressed it.
   */
  private fun fenceInputLocked() {
    pendingControlMove = null
    dropPendingText()
    publishedLease?.pendingFieldTap = null
    val owed = inputFence.modeChanged()
    if (owed.isEmpty()) return
    // A suspended switch: the Mac released every held key and button when C
    // died, and a release under the suspended lease would be refused and
    // close the picture. Forget them without writing.
    if (controlSuspendedForSwitch || publishedLease?.awaitingFrame == true) return
    val at = lastPointerPoint
    for ((key, press) in owed) {
      val lease = press.lease
      if (at == null || controlWrites >= MAX_CONTROL_WRITES) {
        closeConnectionLocked(lease.owner, "refused", failure = error("notOffered"))
        return
      }
      val payload = try {
        MirrorControlEvent.Pointer(press.upAction, at.x, at.y).payload(lease.scope)
      } catch (_: IllegalArgumentException) {
        closeConnectionLocked(lease.owner, "refused", failure = error("notOffered"))
        return
      }
      val ticket = inputFence.releaseTicket(key, press)
      var fenceRefused = false
      controlWrites += 1
      val queued = enqueueWriteLocked(
        MirrorWireKind.INPUT, payload,
        authorize = { committing ->
          if (!inputFence.admits(ticket)) {
            fenceRefused = true
            false
          } else if (!leaseCurrentLocked(lease, releasing = true)) {
            false
          } else {
            if (committing) {
              inputFence.delivered(ticket)
              lease.heldEdges -= 1
            }
            true
          }
        },
        onFailure = { closeConnectionLocked(lease.owner, "refused", failure = error("notOffered")) },
        onSkipped = {
          if (!fenceRefused && publishedLease === lease) {
            closeConnectionLocked(lease.owner, "refused", failure = error("notOffered"))
          }
        },
        onFinished = { controlWrites -= 1 },
      )
      if (!queued) {
        controlWrites -= 1
        if (publishedLease === lease) {
          closeConnectionLocked(lease.owner, "refused", failure = error("notOffered"))
        }
      }
    }
  }

  /**
   * The IME hid itself (back or a lost window): the sources event reports it.
   * A wanted keyboard that went away on its own is a responder resignation;
   * manual and policy hides clear the wanted state first, so they are not.
   */
  internal fun controlKeyboardHidden() {
    val resigned = controlKeyboardVisible
    if (resigned) publishedLease?.pendingFieldTap = null
    controlKeyboardVisible = false
    dropPendingText()
    scope.launch(Dispatchers.Main) {
      shareMutex.withLock {
        if (resigned) hostFocus.bridge?.recordBlur()
        publishControlSourcesLocked()
      }
    }
  }

  /**
   * The IME responder came or went. Only the exact editor that claimed it,
   * under its own lease, may clear it: a stale callback cannot change a newer
   * presentation's claim. Returns true when this owner's claim changed.
   */
  internal fun controlKeyboardResponder(active: Boolean, owner: Any, lease: MirrorControlLease): Boolean {
    if (active) {
      controlKeyboardResponderOwner = owner
      controlKeyboardResponderLease = lease
      controlKeyboardResponder = true
    } else if (controlKeyboardResponderOwner === owner) {
      controlKeyboardResponderOwner = null
      controlKeyboardResponderLease = null
      controlKeyboardResponder = false
    } else {
      return false
    }
    scope.launch(Dispatchers.Main) {
      shareMutex.withLock { publishControlSourcesLocked() }
    }
    return true
  }

  /**
   * The visible mount or presentation changed. Control is bound to the exact
   * surface it was approved on, so a rehost withdraws it; a stop that cannot
   * be placed closes the link instead. Late teardown from another mount is
   * ignored: only the presentation the session currently holds can retire it.
   * Main thread.
   */
  internal fun surfacePresentationChanged(presentation: MirrorPresentation?) {
    scope.launch(Dispatchers.Main) {
      shareMutex.withLock {
        // A rehost is a new surface for the floor: its waiting ask does not survive it.
        if (keyframeFlushPresentation !== presentation) {
          cancelKeyframeFlushLocked()
          keyframeThrottle.retire()
        }
        if (presentation !== readyPresentation) clearReadyLocked()
        val lease = publishedLease
        if (lease != null && lease.picture.window != null && lease.presentation !== presentation) {
          // A window lease is bound to one shown mount; a rehost retires it.
          publishedLease = null
          retireFocusKeyboard()
          hideControlKeyboardLocked()
        }
        val bound = controlGrant?.presentation ?: controlAsk?.presentation
        if (bound != null && bound !== pictureBinding?.presentation) {
          if (controlWithdrawal == null &&
            !stopControlLocked(null, ControlStopReason.SURFACE_LOSS) && controlWithdrawal == null
          ) {
            retireControlLinkLocked(connectEpoch)
          }
        } else if (controlAsk == null && controlGrant == null && controlWithdrawal == null) {
          controlPresentationRevision = null
          controlRevisionGeneration = null
          controlRevisionPresentation = null
        }
        publishControlSourcesLocked()
      }
    }
  }

  /**
   * The view lost window focus but still shows its picture: a shade, a system
   * dialog, split screen or a call banner is not a control loss. New input is
   * disarmed at once, the queue of the moment is fenced (a delivered press is
   * balanced exactly once) and the keyboard lifetime is retired, while the
   * grant, the lease and its revision stay. A real pause, hide or surface loss
   * still retires control through its own path. Main thread.
   */
  internal fun focusLost(presentation: MirrorPresentation) {
    scope.launch(Dispatchers.Main) {
      shareMutex.withLock {
        if (presentation !== pictureBinding?.presentation) return@withLock
        if (controlFocusSuspended) return@withLock
        controlFocusSuspended = true
        presentation.focused = false
        hideControlKeyboardLocked()
        fenceInputLocked()
        publishControlSourcesLocked()
      }
    }
  }

  /**
   * Focus came back to the same presentation: the kept grant arms input again.
   * A picture that lost its confirmed frame meanwhile asks for one fresh report
   * before it may be used, exactly like any other restored presentation.
   * Main thread.
   */
  internal fun focusRegained(presentation: MirrorPresentation) {
    scope.launch(Dispatchers.Main) {
      shareMutex.withLock {
        if (presentation !== pictureBinding?.presentation) return@withLock
        presentation.focused = true
        controlFocusSuspended = false
        if (!presentationDisplayedLocked(presentation)) {
          if (readyPresentation === presentation) clearReadyLocked()
          pictureBinding?.requestRenderReport()
        }
        publishControlSourcesLocked()
      }
    }
  }

  /**
   * The view lost the visible picture; the lease over that surface must
   * retire. The deferred cleanup clears the accepted render only if no newer
   * one replaced it: hiding the preceding display during settlement is not
   * losing the frame that settlement just accepted. Main thread.
   */
  internal fun withdrawControlForSurface(
    presentation: MirrorPresentation, cause: ControlStopReason = ControlStopReason.SURFACE_LOSS,
  ) {
    val displacedEpoch = readyEpoch
    scope.launch(Dispatchers.Main) {
      shareMutex.withLock {
        val readyDisplaced = readyEpoch == displacedEpoch && readyPresentation === presentation
        // A render accepted after this withdrawal was posted re-arms control
        // for the same surface: the hide that preceded it is not a loss.
        val superseded = readyEpoch != displacedEpoch && readyPresentation === presentation
        if (readyDisplaced) clearReadyLocked()
        val lease = publishedLease
        if (readyDisplaced && lease != null && lease.picture.window != null && lease.presentation === presentation) {
          publishedLease = null
          retireFocusKeyboard()
          hideControlKeyboardLocked()
        }
        val bound = controlGrant?.presentation ?: controlAsk?.presentation
        if (!superseded && bound === presentation && (controlAsk != null || controlGrant != null)) {
          if (controlWithdrawal == null && !stopControlLocked(null, cause) && controlWithdrawal == null) {
            retireControlLinkLocked(connectEpoch)
          }
        } else if (readyDisplaced && controlAsk == null && controlGrant == null &&
          controlWithdrawal == null
        ) {
          // An available-only decision over a displaced picture retires too:
          // the next offer needs a fresh, reportable confirmation.
          controlPresentationRevision = null
          controlRevisionGeneration = null
          controlRevisionPresentation = null
        }
        publishControlSourcesLocked()
      }
    }
  }

  /**
   * Every displacement retires input. Only a clean format change can keep
   * a sent ask or host approval for a fresh render. A delayed notification
   * must not retire a newer decision or render.
   */
  internal fun readinessDisplaced(presentation: MirrorPresentation, displaced: Long) {
    scope.launch(Dispatchers.Main) {
      shareMutex.withLock {
        val readyDisplaced = readyPresentation === presentation && readyReadiness == displaced
        if (readyDisplaced) clearReadyLocked()
        val lease = publishedLease
        if (lease != null && lease.picture.window != null && lease.presentation === presentation &&
          lease.readiness == displaced
        ) {
          publishedLease = null
          retireFocusKeyboard()
          hideControlKeyboardLocked()
        }
        val ask = controlAsk?.takeIf { it.presentation === presentation && it.readiness <= displaced }
        val grant = controlGrant?.takeIf { it.presentation === presentation && it.readiness <= displaced }
        if (grant != null && canResumeDesktopLocked(grant)) {
          publishedLease = null
          retireFocusKeyboard()
          hideControlKeyboardLocked()
        } else if (grant != null || (ask != null && !canKeepDesktopAskLocked(ask))) {
          val reason = displacementReason(grant?.readiness ?: ask?.readiness ?: displaced, lease)
          if (controlWithdrawal == null && !stopControlLocked(null, reason) && controlWithdrawal == null) {
            retireControlLinkLocked(connectEpoch)
          }
        } else if (readyDisplaced && controlAsk == null && controlGrant == null &&
          controlWithdrawal == null
        ) {
          controlPresentationRevision = null
          controlRevisionGeneration = null
          controlRevisionPresentation = null
        }
        publishControlSourcesLocked()
      }
    }
  }

  /**
   * The owning view confirmed it shows [frameId] for [presentation]. Control
   * may be offered or used only from here, never from the asynchronous
   * delivery that preceded it.
   */
  internal fun pictureDisplayed(presentation: MirrorPresentation, frameId: Int) {
    scope.launch(Dispatchers.Main) {
      shareMutex.withLock {
        if (pictureBinding?.presentation !== presentation || presentation !== readyPresentation) return@withLock
        if (lastFrame?.first != frameId || presentation.displayedFrameId != frameId || !presentation.visible) {
          return@withLock
        }
        if (presentation.displayedReadiness != readyReadiness) return@withLock
        publishControlSourcesLocked()
      }
    }
  }

  /**
   * The owning view changed visibility or focus. A restored presentation
   * without a confirmed frame asks for one fresh report before it may be
   * offered again; the hidden state only republishes what it still holds.
   */
  internal fun presentationStateChanged(presentation: MirrorPresentation?) {
    scope.launch(Dispatchers.Main) {
      shareMutex.withLock {
        if (presentation != null && pictureBinding?.presentation !== presentation) return@withLock
        if (presentation != null && !presentationDisplayedLocked(presentation)) {
          // A hidden view may have missed the original notice. On restoration
          // force delivery on the next render even when the dimensions match.
          if (readyPresentation === presentation) clearReadyLocked()
          pictureBinding?.requestRenderReport()
        }
        publishControlSourcesLocked()
      }
    }
  }

  // MARK: - Authorized input (kind 8, stamped with the live control scope)

  /** Main thread only. Only adjacent moves waiting for their wire turn coalesce. */
  internal fun sendControlPointer(
    action: String, fraction: MirrorGeometry.Point, lease: MirrorControlLease, tap: Boolean = false,
    hover: Boolean = false,
  ) {
    val pending = if (tap && action == "leftUp" && lease.picture.window == null && publishedLease === lease &&
      windowList?.viewerModes?.mirror?.fieldTap == true
    ) {
      MirrorControlLease.FieldTap(UUID.randomUUID().toString(), nanoTime() + FIELD_TAP_NANOS)
    } else null
    if (!hover) lease.pendingFieldTap = pending
    submitControlEvent(
      MirrorControlEvent.Pointer(action, fraction.x, fraction.y, pending?.token), lease,
      release = action == "leftUp" || action == "rightUp",
    )
  }

  internal fun sendControlScroll(x: Double, y: Double, dx: Double, dy: Double, lease: MirrorControlLease) {
    // Scrolling away retires the tap: its late answer must not open the keyboard.
    lease.pendingFieldTap = null
    submitControlEvent(MirrorControlEvent.Scroll(x, y, dx, dy), lease)
  }

  internal fun sendControlText(
    value: String, lease: MirrorControlLease, current: () -> Boolean = { true },
  ) {
    submitControlEvent(MirrorControlEvent.Text(value), lease, current = current)
  }

  /**
   * One committed string as ordered events, queued and paced onto the wire by
   * [MirrorTextPacer]: a few units in flight, the queue's reserve never
   * taken, so keys and releases still fit. Later text waits behind it; a
   * press, Stop, lease change, background, lock or keyboard close drops what
   * is left.
   */
  internal fun sendCommittedText(
    events: List<MirrorControlEvent>, lease: MirrorControlLease, current: () -> Boolean = { true },
  ) {
    if (events.isEmpty()) return
    if (pendingTextLease !== lease) dropPendingText()
    pendingTextLease = lease
    pendingTextCurrent = current
    textPacer.enqueue(events)
    pumpText()
  }

  /**
   * Hands the next units of a committed string over while a few are in
   * flight and the queue keeps its reserve. Runs on Main only; the volatile
   * lease is a hint, and each write checks the lease again under the lock.
   */
  private fun pumpText() {
    val lease = pendingTextLease ?: return
    textPacer.pump(
      freeWrites = { MAX_CONTROL_WRITES - controlWrites },
      isCurrent = { !controlRetiring && publishedLease === lease && link != null && pendingTextCurrent() },
      hand = { event, settle ->
        submitControlEvent(
          event, lease, current = pendingTextCurrent, paced = true,
          release = event is MirrorControlEvent.Key && !event.down, onSettled = settle,
        )
      },
    )
    if (textPacer.isEmpty && textPacer.inFlightUnits == 0) pendingTextLease = null
  }

  /** Drops what is left of a committed string; units already on the wire keep their releases. */
  private fun dropPendingText() {
    textPacer.drop()
    pendingTextLease = null
  }

  internal fun sendControlKey(
    hidUsage: Int, down: Boolean, modifiers: Long, lease: MirrorControlLease,
    current: () -> Boolean = { true },
  ) {
    submitControlEvent(
      MirrorControlEvent.Key(hidUsage, down, modifiers), lease, release = !down, current = current,
    )
  }

  /** One key tap admitted as a complete down/up pair with the event's modifier bits. */
  internal fun sendControlKeyTap(
    hidUsage: Int, lease: MirrorControlLease, current: () -> Boolean = { true },
    modifiers: Long = 0L,
  ) {
    sendControlKeyTaps(hidUsage, 1, lease, current, modifiers)
  }

  /**
   * A bounded run of taps as one admission unit: capacity is reserved once for
   * the whole action, so a full queue retires control once instead of revoking
   * per edge, and every admitted tap still sends its complete pair.
   */
  internal fun sendControlKeyTaps(
    hidUsage: Int, count: Int, lease: MirrorControlLease, current: () -> Boolean = { true },
    modifiers: Long = 0L,
  ) {
    if (count <= 0) return
    sendControlKeyTaps(List(count) { hidUsage }, lease, current, modifiers)
  }

  /**
   * A mixed deletion is one action: both directions reserve together, so the
   * combined run is admitted or retired once, in backspace-then-forward order.
   */
  internal fun sendControlDeleteTaps(
    backspace: Int, forward: Int, lease: MirrorControlLease, current: () -> Boolean = { true },
  ) {
    val before = backspace.coerceAtLeast(0)
    val after = forward.coerceAtLeast(0)
    val usages = ArrayList<Int>(before + after)
    repeat(before) { usages += MirrorHid.BACKSPACE }
    repeat(after) { usages += MirrorHid.DELETE_FORWARD }
    sendControlKeyTaps(usages, lease, current)
  }

  private fun sendControlKeyTaps(
    usages: List<Int>, lease: MirrorControlLease, current: () -> Boolean, modifiers: Long = 0L,
    sent: CompletableDeferred<Boolean>? = null,
  ) {
    val count = usages.size
    if (count == 0 || controlRetiring || !current()) {
      sent?.complete(false)
      return
    }
    // A committed string waiting for this lease owns the order: a tap joins
    // its queue rather than landing between its pieces. A repeat needs its
    // down on the wire now, so it is refused instead of split by the queue.
    if (pendingTextLease === lease) {
      if (sent != null) {
        sent.complete(false)
        return
      }
      val events = ArrayList<MirrorControlEvent>(count * 2)
      for (usage in usages) {
        events += MirrorControlEvent.Key(usage, true, modifiers)
        events += MirrorControlEvent.Key(usage, false, modifiers)
      }
      textPacer.enqueue(events)
      pumpText()
      return
    }
    val downs = ArrayList<ByteArray>(count)
    val ups = ArrayList<ByteArray>(count)
    try {
      for (usage in usages) {
        downs += MirrorControlEvent.Key(usage, true, modifiers).payload(lease.scope)
        ups += MirrorControlEvent.Key(usage, false, modifiers).payload(lease.scope)
      }
    } catch (_: IllegalArgumentException) {
      sent?.complete(false)
      revokeControl(lease, ControlStopReason.INVALID_INPUT)
      return
    }
    if (controlWrites + count > MAX_CONTROL_WRITES) {
      sent?.complete(false)
      // Bound admission per action, never per edge: one retirement.
      revokeControl(lease, ControlStopReason.QUEUE_SATURATION)
      return
    }
    pendingControlMove = null
    controlWrites += count
    scope.launch(Dispatchers.Main) {
      shareMutex.withLock {
        if (!current() || !leaseCurrentLocked(lease) || link == null) {
          sent?.complete(false)
          controlWrites -= count
          return@withLock
        }
        var remaining = count * 2
        fun finishOne() {
          remaining -= 1
          if (remaining == 0) controlWrites -= count
        }
        var committed = 0
        for (index in 0 until count) {
          val pairIndex = index
          val downQueued = enqueueWriteLocked(
            MirrorWireKind.INPUT, downs[index],
            authorize = { committing ->
              // The editor token is checked again at enqueue and at commit:
              // a dismissed editor never lands a down.
              if (!current() || !leaseCurrentLocked(lease)) {
                false
              } else {
                if (committing) {
                  committed += 1
                  lease.heldEdges += 1
                }
                true
              }
            },
            onFailure = { closeConnectionLocked(lease.owner, "refused", failure = error("notOffered")) },
            onFinished = { finishOne() },
          )
          if (!downQueued) finishOne()
          val upQueued = enqueueWriteLocked(
            MirrorWireKind.INPUT, ups[index],
            // The up follows only a committed down, under the lease that
            // pressed it: an editor retirement never strands a held key.
            authorize = { committing ->
              val allowed = leaseCurrentLocked(lease, releasing = true) && committed > pairIndex
              if (allowed && committing) lease.heldEdges -= 1
              allowed
            },
            onSkipped = {
              sent?.complete(false)
              if (committed > pairIndex && publishedLease === lease) {
                closeConnectionLocked(lease.owner, "refused", failure = error("notOffered"))
              }
            },
            onFailure = {
              sent?.complete(false)
              closeConnectionLocked(lease.owner, "refused", failure = error("notOffered"))
            },
            onFinished = {
              finishOne()
              sent?.complete(true)
            },
          )
          if (!upQueued) {
            sent?.complete(false)
            finishOne()
          }
        }
      }
    }
  }

  private fun submitControlEvent(
    event: MirrorControlEvent, lease: MirrorControlLease, release: Boolean = false,
    current: () -> Boolean = { true }, paced: Boolean = false,
    onSettled: ((Boolean) -> Unit)? = null,
  ) {
    // A committed string in flight owns the order: a later text or key press
    // joins its queue, a press takes the wire and drops the rest, a release
    // still goes so a key already on the wire is never stranded. A string
    // from another lease is not this event's queue: it is dropped first.
    if (!paced) {
      if (pendingTextLease != null && pendingTextLease !== lease) dropPendingText()
      if (pendingTextLease != null) {
        when (event) {
          is MirrorControlEvent.Text -> {
            textPacer.enqueue(listOf(event))
            pumpText()
            return
          }
          is MirrorControlEvent.Key -> {
            if (event.down) {
              textPacer.enqueue(listOf(event))
              pumpText()
              return
            }
            // Its down may still wait behind the string: the up joins that same
            // unit, never goes out first, and a drop removes both or neither.
            if (textPacer.pairRelease(event)) {
              pumpText()
              return
            }
          }
          is MirrorControlEvent.Pointer ->
            if (event.action == "leftDown" || event.action == "rightDown") dropPendingText()
          is MirrorControlEvent.Scroll -> {}
        }
      }
    }
    // A release always balances, so it is never gated on the editor that
    // produced it; the other edges are dropped once that editor retires.
    val gated = !release
    // A paced tap's up may only balance a down that reached the wire. A down
    // the editor retirement skipped has nothing to release, and that quiet
    // skip must not retire a healthy link.
    val pacedRelease = paced && release
    var quietSkip = false
    if (controlRetiring || (gated && !current())) {
      onSettled?.invoke(false)
      return
    }
    // Validate before scheduling: a bad payload must never throw inside the
    // Main coroutine. An uncertain release revokes the exact link instead.
    val payload = try {
      event.payload(lease.scope)
    } catch (_: IllegalArgumentException) {
      if (release) revokeControl(lease, ControlStopReason.INVALID_INPUT)
      onSettled?.invoke(false)
      return
    }
    val pointer = event as? MirrorControlEvent.Pointer
    val move = if (pointer?.action == "move") {
      if (publishedLease !== lease) {
        onSettled?.invoke(false)
        return
      }
      val pending = pendingControlMove
      if (pending != null && pending.lease === lease) {
        pending.pointer = pointer
        pending.payload = payload
        onSettled?.invoke(false)
        return
      }
      PendingControlMove(lease, pointer, payload)
    } else null
    if (controlWrites >= MAX_CONTROL_WRITES) {
      // Never queue without bound: revoke rather than lose a key pair or text.
      revokeControl(lease, ControlStopReason.QUEUE_SATURATION)
      onSettled?.invoke(false)
      return
    }
    // A press, release, scroll or key seals the preceding position in wire order.
    pendingControlMove = move
    val press = when (pointer?.action) {
      "leftDown" -> PointerPress(lease, "leftUp")
      "rightDown" -> PointerPress(lease, "rightUp")
      "leftUp", "rightUp" -> PointerPress(lease, pointer.action)
      else -> null
    }
    val fenceKind = when (pointer?.action) {
      "leftDown", "rightDown" -> MirrorInputFence.Kind.DOWN
      "leftUp", "rightUp" -> MirrorInputFence.Kind.UP
      else -> MirrorInputFence.Kind.OTHER
    }
    // Only pointer and scroll edges depend on the input mode; a key or text
    // edge is the same event in both modes and must survive a mode switch.
    val modeDependent = event is MirrorControlEvent.Pointer || event is MirrorControlEvent.Scroll
    val fenceTicket = inputFence.submit(fenceKind, press?.upAction ?: "", press, modeDependent)
    var fenceRefused = false
    var committed = false
    fun finishWrite() {
      controlWrites -= 1
      if (move != null && pendingControlMove === move) pendingControlMove = null
      onSettled?.invoke(committed)
      pumpText()
    }
    fun releaseSkipped() {
      if (!release || publishedLease !== lease) return
      // A paced up whose down never reached the wire balances nothing: its
      // skip is quiet, not a picture loss.
      if (pacedRelease && event is MirrorControlEvent.Key && event.hidUsage !in lease.heldKeys) return
      // The Mac already released everything when it suspended C for our
      // switch, and a renewed lease waits for its frame: a refused release
      // there is not a picture loss.
      if (controlSuspendedForSwitch || lease.awaitingFrame) return
      // A clean resize can fence both edges before the down commits.
      // Resumption already requires that no key or button is held.
      if (controlGrant?.let(::canResumeDesktopLocked) == true) return
      closeConnectionLocked(lease.owner, "refused", failure = error("notOffered"))
    }
    controlWrites += 1
    scope.launch(Dispatchers.Main) {
      shareMutex.withLock {
        if (!leaseCurrentLocked(lease, releasing = release) || link == null) {
          finishWrite()
          releaseSkipped()
          return@withLock
        }
        if (gated && !current()) {
          // The editor is gone: drop its queued edge without retiring the link.
          finishWrite()
          return@withLock
        }
        val queued = enqueueWriteLocked(
          MirrorWireKind.INPUT, payload,
          authorize = { committing ->
            if (!inputFence.admits(fenceTicket)) {
              fenceRefused = true
              false
            } else if (pacedRelease && event is MirrorControlEvent.Key && event.hidUsage !in lease.heldKeys) {
              quietSkip = true
              false
            } else if (!leaseCurrentLocked(lease, releasing = release) || (gated && !current())) {
              false
            } else {
              if (committing) {
                inputFence.delivered(fenceTicket)
                if (pointer?.fieldTap != null) {
                  lease.pendingFieldTap?.takeIf { it.token == pointer.fieldTap }?.committed = true
                }
                if (event is MirrorControlEvent.Key) {
                  if (event.down) lease.heldKeys.add(event.hidUsage) else lease.heldKeys.remove(event.hidUsage)
                }
                if (press != null) lease.heldEdges += if (release) -1 else 1
                (move?.pointer ?: pointer)?.let { lastPointerPoint = MirrorGeometry.Point(it.x, it.y) }
                committed = true
              }
              true
            }
          },
          onFailure = { closeConnectionLocked(lease.owner, "refused", failure = error("notOffered")) },
          onSkipped = { if (!fenceRefused && !quietSkip) releaseSkipped() },
          onFinished = ::finishWrite,
          move = move,
        )
        if (!queued) {
          finishWrite()
          releaseSkipped()
        }
      }
    }
  }

  /**
   * Fail closed for input that cannot be queued or released safely: stop
   * control, and close the exact link when the stop cannot be placed. One
   * latch per lease, so many refused edges publish one retirement.
   */
  private fun revokeControl(lease: MirrorControlLease, reason: ControlStopReason) {
    if (controlRetiring) return
    dropPendingText()
    controlRetiring = true
    scope.launch(Dispatchers.Main) {
      shareMutex.withLock {
        try {
          if (connectEpoch != lease.owner || publishedLease !== lease) return@withLock
          if (!stopControlLocked(null, reason) && controlWithdrawal == null) {
            retireControlLinkLocked(lease.owner)
          }
          // Publish the retirement now, not on the next catalog.
          publishControlSourcesLocked()
        } finally {
          controlRetiring = false
        }
        // Even a bounded stop suppresses the UI until it is confirmed.
        publishControlSourcesLocked()
      }
    }
  }

  internal suspend fun shareScreen(
    displayId: String?, control: Boolean? = null, preferences: MirrorStreamPreferences? = null,
  ) = shareScreen(displayId, control, null, preferences, connectEpoch)

  internal suspend fun shareScreenRoute(
    owner: String, focus: MirrorModuleLifetime.RouteFocus, displayId: String?,
    preferences: MirrorStreamPreferences?, epoch: Int = connectEpoch,
  ) = shareScreen(displayId, null, RouteShare(owner, focus), preferences, epoch)

  internal suspend fun shareMacWindowRoute(owner: String, focus: MirrorModuleLifetime.RouteFocus) =
    performShareOperation { id, deferred ->
      val route = RouteShare(owner, focus)
      requireRouteShareLocked(route)
      val list = windowList?.takeIf(::canRequestWindowLocked) ?: throw error("notOffered")
      val generation = list.viewerModes?.generation ?: throw error("notOffered")
      val version = (list.singleWindow as MirrorSingleWindow.Offered).version
      val request = MirrorViewerModeRequest(generation, "windows", null, null, singleWindow = version)
      reservedGeneration = generation
      windowFocus = focus
      beginShareLocked(id, request, deferred, focus.foreground, route)
    }

  internal suspend fun rejectWindowShareRoute(owner: String, focus: MirrorModuleLifetime.RouteFocus): Unit =
    shareMutex.withLock {
      requireRouteShareLocked(RouteShare(owner, focus))
      throw error("notOffered")
    }

  /**
   * Chooses one of the version 2 pending window offer's exact ids for this
   * owner and focus while the original window operation is still pending.
   * The Mac hands off the exact window; this call resolves on that handoff,
   * not on the first frame. Only the dedicated transport carries the choice,
   * once, and only a fresh matching request with live focus.
   */
  internal suspend fun shareWindowChoiceRoute(
    owner: String, focus: MirrorModuleLifetime.RouteFocus, offerId: String, choiceId: String,
  ) {
    val waiter = CompletableDeferred<Unit>()
    val caller = coroutineContext[Job]
    shareMutex.withLock {
      coroutineContext.ensureActive()
      val route = RouteShare(owner, focus)
      requireRouteShareLocked(route)
      val pending = pendingShare ?: throw error("notOffered")
      if (!pending.sent || !beforeDeadline(pending.deadline) || pending.request.mode != "windows" ||
        pending.focus !== focus || pending.request.generation != offerId ||
        pending.singleWindowVersion != 2 || pending.choiceSent != null || pending.choiceWaiter != null
      ) {
        throw error("notOffered")
      }
      val listed = windowList?.singleWindow as? MirrorSingleWindow.Pending ?: throw error("notOffered")
      if (listed.version != 2 || listed.request != offerId) throw error("notOffered")
      val choices = listed.choices ?: throw error("notOffered")
      if (choices.none { it.id == choiceId }) throw error("offerExpired")
      pending.choiceWaiter = waiter
      val id = pending.id
      val payload = JSONObject()
        .put("action", "choose")
        .put("offer", offerId)
        .put("id", choiceId)
        .toString()
        .toByteArray(Charsets.UTF_8)
      var committed = false
      val queued = enqueueWriteLocked(
        MirrorWireKind.WINDOW_PICKER, payload, route = route,
        authorize = { committing ->
          val current = pendingShare
          if (caller?.isActive == false || current?.id != id || current.choiceWaiter !== waiter || current.choiceSent != null ||
            !beforeDeadline(current.deadline) ||
            (windowList?.singleWindow as? MirrorSingleWindow.Pending)?.request != offerId
          ) {
            false
          } else {
            if (committing) {
              current.choiceSent = choiceId
              artwork.clear()
              committed = true
            }
            true
          }
        },
        onFailure = { windowChoiceEnded(id, waiter, committed) },
        onSkipped = { windowChoiceEnded(id, waiter, committed = false) },
      )
      if (!queued) {
        pending.choiceWaiter = null
        throw error("notOffered")
      }
      publishControlSourcesLocked()
    }
    try {
      waiter.await()
    } catch (cancelled: CancellationException) {
      withContext(NonCancellable) {
        shareMutex.withLock {
          val pending = pendingShare
          if (pending != null && pending.choiceWaiter === waiter) {
            windowChoiceEnded(pending.id, waiter, committed = pending.choiceSent != null)
          }
        }
      }
      throw cancelled
    }
  }

  /**
   * The choice write ended without a handoff. A committed write leaves the
   * Mac's state uncertain, so the exact link closes; an uncommitted one fails
   * only this call and leaves the offer retryable.
   */
  private fun windowChoiceEnded(id: UUID, waiter: CompletableDeferred<Unit>, committed: Boolean) {
    val pending = pendingShare
    if (pending?.id != id || pending.choiceWaiter !== waiter) return
    pending.choiceWaiter = null
    if (pending.grant != null) {
      waiter.complete(Unit)
      return
    }
    waiter.completeExceptionally(error("notOffered"))
    if (committed) {
      closeConnectionLocked(connectEpoch, "refused", failure = error("notOffered"))
    } else {
      publishControlSourcesLocked()
    }
  }

  private fun requireRouteShareLocked(route: RouteShare) {
    if (!route.focus.isCurrent) throw error("cancelled")
    if (ownerToken != route.owner || foreground !== route.focus.foreground ||
      (connection as? Connection.Connected)?.macId != route.focus.macId
    ) throw error("superseded")
  }

  private suspend fun shareScreen(
    displayId: String?, control: Boolean?, route: RouteShare?, preferences: MirrorStreamPreferences?, epoch: Int,
  ) =
    performShareOperation { id, deferred ->
      if (connectEpoch != epoch) throw error("superseded")
      if (windowFocus != null) throw error("notOffered")
      route?.let {
        requireRouteShareLocked(it)
        settleRevokedRouteFocusLocked(pendingShare?.focus)
        settleRevokedRouteFocusLocked(pendingRegrant?.focus)
      }
      if (link == null) throw error("notConnected")
      val list = windowList?.takeIf { mirrorEligibility(it).share == MirrorEligibility.Share.VIEWER_MODE }
        ?: throw error("notOffered")
      val selectedHome = homeTransport?.requiresRevision == true
      if (selectedHome && (route == null || (runningPicture == null && displayId != null))) throw error("notOffered")
      val selection = mirrorViewerModeRequest(list, displayId, homeTransport == null && control == true)
        ?: throw error("notOffered")
      val request = if (selectedHome && runningPicture == null) selection.copy(display = null) else selection
      if (reservedGeneration == request.generation) throw error("notOffered")
      val admitted = foreground?.takeIf { request.control == false }
      val modes = list.viewerModes
      val mirror = modes?.mirror
      val picture = runningPicture
      if (picture != null && modes?.active == "mirror" && mirror?.pictureScope == picture.scope &&
        picture.display == mirror.display && request.display == mirror.display
      ) {
        if (pendingShare != null || pendingRegrant != null) throw error("notOffered")
        reservedGeneration = request.generation
        beginRegrantLocked(id, request, picture, deferred, admitted, route)
      } else {
        if (queuedSelection != null) throw error("notOffered")
        if (request.control != true) streamPreferences = preferences ?: throw error("notOffered")
        reservedGeneration = request.generation
        beginShareLocked(id, request, deferred, admitted, route)
      }
    }

  suspend fun shareWindow(offerId: String, choiceId: String) {
    throw error("notOffered")
  }

  suspend fun shareWindowId(windowId: Int) {
    throw error("notOffered")
  }

  private suspend fun performShareOperation(admit: (UUID, CompletableDeferred<Unit>) -> Unit) {
    val id = UUID.randomUUID()
    val deferred = CompletableDeferred<Unit>()
    try {
      shareMutex.withLock {
        coroutineContext.ensureActive()
        admit(id, deferred)
      }
      deferred.await()
    } catch (cancelled: CancellationException) {
      withContext(NonCancellable) {
        shareMutex.withLock {
          if (pendingShare?.id == id) {
            closeConnectionLocked(connectEpoch, "userDisconnected")
          } else if (pendingRegrant?.id == id) {
            settleRegrantLocked(error("cancelled"))
          } else if (queuedSelection?.id == id) {
            if (reservedGeneration == queuedSelection?.request?.generation) reservedGeneration = null
            queuedSelection = null
            deferred.completeExceptionally(error("cancelled"))
          }
        }
      }
      throw cancelled
    }
  }

  internal fun routeFocusChanged() {
    scope.launch(Dispatchers.Main) {
      shareMutex.withLock { publishControlSourcesLocked() }
    }
  }

  internal suspend fun retireRouteFocus(focus: MirrorModuleLifetime.RouteFocus) {
    shareMutex.withLock { retireRouteFocusLocked(focus) }
  }

  private fun retireRouteFocusLocked(focus: MirrorModuleLifetime.RouteFocus) {
    if (audioSession?.focus === focus) publishControlSourcesLocked()
    if (windowFocus === focus) {
      closeConnectionLocked(connectEpoch, "userDisconnected")
      return
    }
    if (controlAsk?.focus === focus || controlGrant?.focus === focus) {
      if (!stopControlLocked(null, ControlStopReason.AUTHORITY_LOSS, focus.foreground) &&
        controlWithdrawal == null
      ) {
        closeConnectionLocked(connectEpoch, "refused", failure = error("notOffered"))
      }
      publishControlSourcesLocked()
      return
    }
    // An available offer is bound to the exact registration that produced it:
    // a replacement focus must get a fresh revision, never submit the old one.
    if (controlAsk == null && controlGrant == null && controlWithdrawal == null &&
      controlRevisionFocus === focus && controlPresentationRevision != null
    ) {
      controlPresentationRevision = null
      controlRevisionGeneration = null
      controlRevisionPresentation = null
      publishControlSourcesLocked()
    }
    val pending = pendingShare
    if (pending != null && pending.focus === focus && !pending.sent) {
      if (reservedGeneration == pending.request.generation) reservedGeneration = null
      settleShareLocked(error("cancelled"))
      publishPictureLocked()
      if (runningPicture == null) share = Share.None else enqueueViewportLocked(replay = true)
      if (windowList?.singleWindow is MirrorSingleWindow.Offered) publishSourcesLocked()
    }
    val regrant = pendingRegrant
    if (regrant != null && regrant.focus === focus && !regrant.sent) settleRegrantLocked(error("cancelled"))
  }

  // Blur can precede its Main cleanup, including when a writer rejects admission or a timer wakes.
  private fun settleRevokedRouteFocusLocked(focus: MirrorModuleLifetime.RouteFocus?) {
    if (focus != null && focus.foreground.isCurrent && !focus.isCurrent) retireRouteFocusLocked(focus)
  }

  private fun beginShareLocked(
    id: UUID, request: MirrorViewerModeRequest, deferred: CompletableDeferred<Unit>,
    admitted: MirrorModuleLifetime.Foreground?, route: RouteShare?,
  ) {
    if (controlAsk != null || controlGrant != null) {
      if (!stopControlLocked(route, ControlStopReason.USER_ACTION, admitted)) {
        closeConnectionLocked(connectEpoch, "refused", failure = error("notOffered"))
        throw error("notOffered")
      }
      publishControlSourcesLocked()
    }
    // The stop is on the wire but unconfirmed: hold this exact selection. A
    // fresh view-only catalog resumes it; anything else fails it explicitly.
    if (controlWithdrawal != null) {
      if (queuedSelection != null) throw error("notOffered")
      queuedSelection = QueuedSelection(id, request, runningPicture, deferred, admitted, route, true, connectEpoch)
      if (audioSession != null) publishControlSourcesLocked()
      return
    }
    settleRegrantLocked(error("superseded"))
    settleShareLocked(error("superseded"))
    shareGeneration += 1
    val owner = connectEpoch
    val window = request.mode == "windows"
    val deadline = nanoTime() + (if (window) WINDOW_DEADLINE_NANOS else DEADLINE_NANOS)
    val timeout = scope.launch(Dispatchers.Main) {
      delay((deadline - nanoTime()).nanoseconds)
      withContext(NonCancellable) {
        shareMutex.withLock {
          settleRevokedRouteFocusLocked(route?.focus)
          if (pendingShare?.id == id) {
            closeConnectionLocked(owner, "timeout", failure = error("timeout"))
          }
        }
      }
    }
    val pending = PendingShare(id, shareGeneration, request, deadline, deferred, timeout, admitted, route)
    pendingShare = pending
    if (audioSession != null) publishControlSourcesLocked()
    publishPictureLocked()
    if (runningPicture == null) share = Share.Starting(if (window) "window" else "screen")
    if (window) sources = Sources()
    else if (sources.devicePicker || sources.deniedPermission != null) {
      sources = sources.copy(devicePicker = false, deniedPermission = null)
    }
    enqueueStartLocked(pending)
  }

  private fun enqueueStartLocked(pending: PendingShare) {
    val route = pending.route
    val owner = connectEpoch
    val request = pending.request
    val stream = if (request.mode == "mirror" && request.control != true) {
      streamPreferences ?: return
    } else null
    val payload = request.payload(stream, measuredPane, matchRequestSizeForRequest())
    enqueueWriteLocked(MirrorWireKind.VIEWER_MODE_REQUEST, payload, pending.admitted, route, authorize = { committing ->
      if (pendingShare !== pending || pending.sent || !beforeDeadline(pending.deadline) ||
        pending.request.generation != windowList?.viewerModes?.generation ||
        (stream != null && streamPreferences != stream)
      ) return@enqueueWriteLocked false
      if (committing) {
        pending.sent = true
        pending.initialStream = stream
      }
      true
    }, onFailure = {
      settleRevokedRouteFocusLocked(route?.focus)
      if (pendingShare === pending && (stream == null || streamPreferences == stream)) {
        closeConnectionLocked(owner, "timeout", failure = error("timeout"))
      }
    })
  }

  private fun beginRegrantLocked(
    id: UUID, request: MirrorViewerModeRequest, picture: PictureGrant, deferred: CompletableDeferred<Unit>,
    admitted: MirrorModuleLifetime.Foreground?, route: RouteShare?,
  ) {
    if (controlAsk != null || controlGrant != null) {
      if (!stopControlLocked(route, ControlStopReason.REGRANT, admitted)) {
        closeConnectionLocked(connectEpoch, "refused", failure = error("notOffered"))
        throw error("notOffered")
      }
      publishControlSourcesLocked()
    }
    // The stop is on the wire but unconfirmed: hold this exact selection.
    if (controlWithdrawal != null) {
      if (queuedSelection != null) throw error("notOffered")
      queuedSelection = QueuedSelection(id, request, picture, deferred, admitted, route, false, connectEpoch)
      return
    }
    val deadline = nanoTime() + DEADLINE_NANOS
    val timeout = scope.launch(Dispatchers.Main) {
      delay((deadline - nanoTime()).nanoseconds)
      shareMutex.withLock {
        settleRevokedRouteFocusLocked(route?.focus)
        if (pendingRegrant?.id == id) settleRegrantLocked(error("timeout"))
      }
    }
    pendingRegrant = PendingRegrant(id, request, picture, deadline, deferred, timeout, route?.focus)
    enqueueWriteLocked(MirrorWireKind.VIEWER_MODE_REQUEST, request.payload(), admitted, route, authorize = { committing ->
      val pending = pendingRegrant
      if (pending?.id != id || pending.sent || pending.picture != runningPicture || !beforeDeadline(pending.deadline) ||
        pending.request.generation != windowList?.viewerModes?.generation
      ) return@enqueueWriteLocked false
      if (committing) pending.sent = true
      true
    }, onFailure = { settleRevokedRouteFocusLocked(route?.focus) })
  }

  private fun settleShareLocked(failure: MirrorModuleError?) {
    val pending = pendingShare ?: return
    pendingShare = null
    pending.timeout.cancel()
    val waiter = pending.choiceWaiter
    pending.choiceWaiter = null
    if (failure == null) {
      pending.deferred.complete(Unit)
      waiter?.complete(Unit)
    } else {
      pending.deferred.completeExceptionally(failure)
      waiter?.completeExceptionally(failure)
    }
  }

  private fun settleRegrantLocked(failure: MirrorModuleError?) {
    val pending = pendingRegrant ?: return
    pendingRegrant = null
    if (!pending.sent && reservedGeneration == pending.request.generation) reservedGeneration = null
    pending.timeout.cancel()
    if (failure == null) pending.deferred.complete(Unit) else pending.deferred.completeExceptionally(failure)
  }

  private fun enqueueWriteLocked(
    kind: MirrorWireKind,
    payload: ByteArray?,
    admitted: MirrorModuleLifetime.Foreground? = null,
    route: RouteShare? = null,
    authorize: (committing: Boolean) -> Boolean,
    onFailure: (() -> Unit)? = null,
    onFinished: (() -> Unit)? = null,
    onSkipped: (() -> Unit)? = null,
    sampleTime: Double? = null,
    move: PendingControlMove? = null,
  ): Boolean {
    val owned = link ?: return false
    val owner = connectEpoch
    val previous = wireTurn
    fun authorizeWrite(committing: Boolean): Boolean {
      if (connectEpoch != owner || link !== owned) return false
      if (route != null) {
        if (ownerToken != route.owner || foreground !== route.focus.foreground) return false
        return route.focus.foreground.submitIfCurrent(route.focus) { authorize(committing) }
      }
      if (admitted == null) return authorize(committing)
      return foreground === admitted && admitted.submitIfCurrent { authorize(committing) }
    }
    wireTurn = scope.launch(Dispatchers.Main) {
      try {
        previous?.join()
        val ready = shareMutex.withLock {
          // After handoff this write and its balancing point must stay immutable,
          // even if the transport suspends before committing it.
          if (move != null && pendingControlMove === move) pendingControlMove = null
          val allowed = authorizeWrite(false)
          if (!allowed) {
            settleRevokedRouteFocusLocked(route?.focus)
            onSkipped?.invoke()
          }
          allowed
        }
        if (!ready) return@launch
        try {
          val commit: suspend () -> Boolean = {
            shareMutex.withLock {
              // Commit against exact focus and foreground revocation here. The writer performs
              // blocking socket I/O after this callback releases both locks.
              authorizeWrite(true).also { if (!it) settleRevokedRouteFocusLocked(route?.focus) }
            }
          }
          if (kind == MirrorWireKind.MICROPHONE) {
            owned.sendMic(requireNotNull(payload), sampleTime ?: (System.currentTimeMillis() / 1000.0), commit)
          } else owned.send(kind, move?.payload ?: payload, commit)
        } catch (failure: Exception) {
          shareMutex.withLock {
            // This exception precedes the socket write. A retired editor's
            // unsent input can be skipped without dropping the picture.
            if (kind == MirrorWireKind.INPUT && failure is MirrorWriteRevoked) onSkipped?.invoke()
            else onFailure?.invoke()
          }
          if (failure is CancellationException) throw failure
        }
      } finally {
        onFinished?.invoke()
      }
    }
    return true
  }

  /** The surface acknowledges the exact owner and grant of a decoded pixel. */
  suspend fun pictureGrant(owner: Int): PictureGrant? = shareMutex.withLock { pictureGrantLocked(owner) }

  internal suspend fun capturePictureIngress(owner: Int): MirrorPictureIngress? = shareMutex.withLock {
    val grant = pictureGrantLocked(owner) ?: return@withLock null
    val generation = pictureAccess.ingressGeneration
    // The input revision is read under the same lock as the grant snapshot:
    // an approval after this capture cannot relabel this packet.
    val revision = controlRevision
    val admitted = foreground
    val focus = windowFocus
    MirrorPictureIngress(grant, generation, revision) { submit ->
      // Connection and picture publication share this fence. The captured foreground fences
      // lifecycle revocation independently of Main and of the session teardown coroutine.
      synchronized(pictureIngressLock) {
        val access = pictureAccess
        if (revokedEpoch == owner || connectEpoch != owner || access.ingress != grant || access.ingressGeneration != generation) {
          false
        } else {
          val submitBeforeDeadline = {
            val deadline = access.ingressDeadline
            (deadline == null || beforeDeadline(deadline)) && submit()
          }
          admitted?.submitIfCurrent(focus, submitBeforeDeadline) ?: submitBeforeDeadline()
        }
      }
    }
  }

  private fun advanceConnectEpoch() {
    streamPreferences = null
    pendingControlMove = null
    controlFocusSuspended = false
    inputFence.reset()
    lastPointerPoint = null
    routeOwner = null
    // A new owner is a new presentation: no revision, focus or consumed identity survives it.
    controlPresentationRevision = null
    controlRevisionGeneration = null
    controlRevisionPresentation = null
    controlRevisionFocus = null
    consumedControl.clear()
    synchronized(pictureIngressLock) { connectEpoch += 1 }
  }

  private fun pictureGrantLocked(owner: Int, checkDeadline: Boolean = true): PictureGrant? {
    if (revokedEpoch == owner || connectEpoch != owner || link == null || foreground?.isCurrent == false) return null
    val modes = windowList?.viewerModes ?: return null
    val focus = windowFocus
    if (focus != null) {
      if (!focus.isCurrent) return null
      val approved = windowList?.singleWindow as? MirrorSingleWindow.Granted ?: return null
      val pending = pendingShare
      if (pending != null && checkDeadline && !beforeDeadline(pending.deadline)) return null
      return (pending?.grant ?: runningPicture)?.takeIf { it.window == approved }
    }
    if (modes.active != "mirror") return null
    val scope = modes.mirror?.pictureScope ?: return null
    val display = modes.mirror?.display
    val pending = pendingShare ?: return runningPicture?.takeIf { it.scope == scope && it.display == display }
    return pending.grant?.takeIf {
      it.scope == scope && it.display == display && (!checkDeadline || beforeDeadline(pending.deadline))
    }
  }

  /**
   * The Mac's list is the live identity of the one granted window. Its app or
   * title can change while the grant and picture stay the same, so refresh
   * the published presentation in place: no re-grant, no picture reset, no
   * new frame id.
   */
  private fun refreshWindowShareLocked() {
    val current = share as? Share.SharingWindow ?: return
    val windowId = runningPicture?.window?.windowId ?: return
    val window = windowList?.windows?.singleOrNull()?.takeIf { it.id == windowId } ?: return
    val next = current.copy(app = window.appName, title = window.title)
    if (next != current) share = next
  }

  private fun publishPictureLocked(settlingFrameOnMain: Boolean = false) {
    val ingress = pictureGrantLocked(connectEpoch, checkDeadline = false)
    // Settlement removes the deadline without retiring admissions for the same grant.
    val ingressDeadline = if (ingress != null) pendingShare?.deadline else null
    val modes = windowList?.viewerModes
    // An ungranted switch pauses ingress while the host still owns the old
    // picture. A changed scope, display or accepted new grant revokes those pixels.
    val display = runningPicture?.takeIf {
      if (it.window != null) ingress == it
      else link != null && modes?.active == "mirror" && modes.mirror?.pictureScope == it.scope &&
        modes.mirror?.display == it.display && (ingress == null || ingress == it)
    }
    val previous = publishedAccess
    val ingressChanged = previous.ingress != ingress
    val displayChanged = previous.display != display
    if (!ingressChanged && !displayChanged && previous.ingressDeadline == ingressDeadline) return
    if (ingressChanged || displayChanged) {
      // A new decision needs a fresh render on the exact pair, and the view's
      // cached shown-frame state may not vouch for the new one.
      clearReadyLocked()
      pictureBinding?.presentation?.let {
        it.visible = false
        it.displayedFrameId = null
        it.displayedReadiness = 0
      }
    }
    // Publish the fences under the session lock before any main-thread reconciliation.
    synchronized(pictureIngressLock) {
      publishedAccess = PictureAccess(
        ingress, display,
        previous.ingressGeneration + if (ingressChanged) 1 else 0,
        previous.displayGeneration + if (displayChanged) 1 else 0,
        ingressDeadline,
      )
    }
    val binding = pictureBinding ?: return
    if (!settlingFrameOnMain && Dispatchers.Main.immediate.isDispatchNeeded(scope.coroutineContext)) {
      scope.launch { binding.reconcile() }
    } else {
      binding.reconcile()
    }
  }

  internal fun acceptRendered(
    grant: PictureGrant, presentation: MirrorPresentation, sequence: Long, render: MirrorRendered,
  ) {
    scope.launch(Dispatchers.Main) {
      surfaceAccepted(
        grant, sequence, render.size, presentation, render.controlRevision, render.readinessGeneration,
      ) {
        render.ingressGeneration == pictureAccess.ingressGeneration &&
          render.readinessGeneration == currentReadiness() && render.isCurrent()
      }
    }
  }

  /**
   * One kind-44 ask through the shared floor. Recovery and lift arrive with
   * their own throttles already spent, so this writer decides for the current
   * picture grant: one write a second, a lift never taken over a recovery, and
   * a recovery that waits for the next opening instead of being lost.
   */
  internal fun requestPictureKeyframe(
    grant: PictureGrant,
    presentation: MirrorPresentation,
    reason: MirrorKeyframeReason,
  ) {
    scope.launch(Dispatchers.Main) {
      shareMutex.withLock {
        if (pictureGrantLocked(grant.owner) != grant || pictureBinding?.presentation !== presentation) return@withLock
        when (val decision = keyframeThrottle.offer(grant, reason, nanoTime())) {
          MirrorKeyframeThrottle.Decision.Write -> {
            cancelKeyframeFlushLocked()
            writePictureKeyframeLocked(grant, presentation, reason)
          }
          is MirrorKeyframeThrottle.Decision.Wait ->
            armKeyframeFlushLocked(grant, presentation, decision.at)
          MirrorKeyframeThrottle.Decision.Drop -> Unit
        }
      }
    }
  }

  /** The one kind-44 write; the grant check at send time retires a moved picture. */
  private fun writePictureKeyframeLocked(
    grant: PictureGrant, presentation: MirrorPresentation, reason: MirrorKeyframeReason,
  ) {
    enqueueWriteLocked(MirrorWireKind.KEYFRAME_REQUEST, null, authorize = { committing ->
      if (pictureGrantLocked(grant.owner) != grant || pictureBinding?.presentation !== presentation) {
        false
      } else if (!committing || keyframeThrottle.commit(nanoTime())) {
        true
      } else {
        // The wire opened late: keep a recovery pending for the next opening; a lift is dropped.
        if (reason == MirrorKeyframeReason.RECOVERY) {
          keyframeThrottle.nextOpening()?.let {
            keyframeThrottle.reserve(it)
            armKeyframeFlushLocked(grant, presentation, it)
          }
        }
        false
      }
    })
  }

  /**
   * The recovery ask the floor deferred, delivered at its next opening. One
   * flush per opening: a lift that arrives meanwhile neither replaces it nor
   * posts a second one.
   */
  private fun armKeyframeFlushLocked(grant: PictureGrant, presentation: MirrorPresentation, at: Long) {
    if (keyframeFlushAt == at && keyframeFlush?.isActive == true) return
    cancelKeyframeFlushLocked()
    keyframeFlushAt = at
    keyframeFlushPresentation = presentation
    keyframeFlush = scope.launch(Dispatchers.Main) {
      delay((at - nanoTime()).coerceAtLeast(0L).nanoseconds)
      shareMutex.withLock {
        keyframeFlush = null
        keyframeFlushAt = null
        keyframeFlushPresentation = null
        if (pictureGrantLocked(grant.owner) != grant || pictureBinding?.presentation !== presentation) {
          keyframeThrottle.retire()
          return@withLock
        }
        // The delay clock and [nanoTime] are separate monotonic sources: a
        // wake that is early by either one keeps waiting instead of skipping.
        when (val decision = keyframeThrottle.offer(grant, MirrorKeyframeReason.RECOVERY, nanoTime())) {
          MirrorKeyframeThrottle.Decision.Write ->
            writePictureKeyframeLocked(grant, presentation, MirrorKeyframeReason.RECOVERY)
          is MirrorKeyframeThrottle.Decision.Wait ->
            armKeyframeFlushLocked(grant, presentation, decision.at)
          MirrorKeyframeThrottle.Decision.Drop -> Unit
        }
      }
    }
  }

  private fun cancelKeyframeFlushLocked() {
    keyframeFlush?.cancel()
    keyframeFlush = null
    keyframeFlushAt = null
    keyframeFlushPresentation = null
  }

  internal fun failPicture(grant: PictureGrant, presentation: MirrorPresentation) {
    scope.launch(Dispatchers.Main) {
      shareMutex.withLock {
        if (pictureGrantLocked(grant.owner) == grant && pictureBinding?.presentation === presentation) {
          val message = "The picture decoder stopped."
          closeConnectionLocked(grant.owner, "refused", message, MirrorModuleError("noPicture", message))
        }
      }
    }
  }

  suspend fun surfaceAccepted(grant: PictureGrant, sequence: Long, size: MirrorGeometry.Size) =
    surfaceAccepted(grant, sequence, size, null, 0, currentReadiness()) { true }

  /**
   * The presentation [grant]'s picture has at [size], carrying the Mac's
   * current app and title for the one approved window. Null keeps the
   * previous presentation when the list does not name that window.
   */
  private fun confirmedShareLocked(grant: PictureGrant, size: MirrorGeometry.Size): Share? {
    val windowId = grant.window?.windowId
      ?: return Share.SharingScreen((share as? Share.SharingScreen)?.displayId, size)
    val window = windowList?.windows?.singleOrNull()?.takeIf { it.id == windowId } ?: return null
    return Share.SharingWindow(window.appName, window.title, size)
  }

  private suspend fun surfaceAccepted(
    grant: PictureGrant,
    sequence: Long,
    size: MirrorGeometry.Size,
    presentation: MirrorPresentation?,
    renderedRevision: Long,
    renderedReadiness: Long,
    isRenderCurrent: () -> Boolean,
  ) {
    shareMutex.withLock {
      val binding = pictureBinding
      if ((binding != null && presentation == null) || binding?.presentation !== presentation ||
        sequence < 0 || !size.width.isFinite() || !size.height.isFinite() || size.width <= 0 || size.height <= 0 ||
        !isRenderCurrent() || pictureGrantLocked(grant.owner) != grant
      ) return
      // A fresh frame advances this share's sequence; a cached or replayed
      // pixel on the same presentation does not.
      val freshSequence = if (pendingShare != null) {
        true
      } else {
        val previous = pictureSequence ?: return
        lastFrame != null && sequence > previous
      }
      // Before any same-size early return: only a frame admitted after the
      // grant may arm input, and it must carry the exact frozen revision, on
      // the ask's own mount, display and still-valid deadline.
      val ack = controlAckRevision
      val armed = controlGrant
      val ask = controlAsk
      if (ack != Long.MAX_VALUE && armed != null && ask != null && armed.picture == grant &&
        ask.picture == grant && renderedRevision == ack && freshSequence &&
        ask.readiness == armed.readiness && renderedReadiness == currentReadiness() &&
        (armed.readiness == renderedReadiness || canResumeDesktopLocked(armed)) &&
        beforeDeadline(ask.deadline) && ask.focus?.isCurrent != false &&
        presentation != null && presentation === binding?.presentation &&
        armed.presentation === presentation && controlDesktopLocked() != null
      ) {
        controlAckRevision = Long.MAX_VALUE
        ask.timeout.cancel()
        controlAsk = null
        armed.readiness = renderedReadiness
        publishDesktopLeaseLocked(armed)
        publishControlSourcesLocked()
      }
      // A renewed switch lease becomes current only on the fresh frame that
      // shows the new desktop; the Mac already holds the new scope. The frame
      // must carry the renewed revision too, not one admitted before it.
      val renewed = publishedLease
      if (renewed != null && renewed.awaitingFrame && freshSequence && renewed.picture == grant &&
        renderedRevision == renewed.revision &&
        presentation != null && presentation === binding?.presentation &&
        renewed.presentation === presentation && renewed.focus?.isCurrent != false
      ) {
        renewed.awaitingFrame = false
        // The renewed desktop is drawn: the row's switch mark is done.
        spaces.frameDrawn()
        mountFocusKeyboard(renewed)
        publishControlSourcesLocked()
      }
      if (pendingShare != null) {
        val window = grant.window?.let { approved ->
          windowList?.windows?.singleOrNull()?.takeIf { it.id == approved.windowId } ?: return
        }
        val target = if (window == null) ShareTarget.SCREEN else ShareTarget.WINDOW
        val id = frameId++
        runningPicture = grant
        pictureSequence = sequence
        lastFrame = Triple(id, size, target)
        // The accepted display is what the admitted request named, else what
        // the Mac granted; a later resize keeps the live one. Without it, two
        // equal-sized displays share one Share value and a display switch
        // never publishes.
        share = if (window == null) Share.SharingScreen(
          pendingShare?.request?.display ?: grant.display.takeIf(String::isNotEmpty)
            ?: (share as? Share.SharingScreen)?.displayId, size,
        )
        else Share.SharingWindow(window.appName, window.title, size)
        settleShareLocked(null)
        // acceptRendered runs on Main. Hide the preceding picture before
        // marking this one ready, even on dispatchers that always enqueue.
        publishPictureLocked(settlingFrameOnMain = presentation != null)
        markReadyLocked(presentation, renderedReadiness)
        armWindowLeaseLocked(grant, presentation, renderedReadiness)
        enqueueViewportLocked(replay = true)
        deliverPictureLocked(grant, presentation, id, MirrorPictureNotice.Kind.FIRST, size, target, renderedReadiness)
        // Control becomes available only with a settled picture on this surface.
        publishControlSourcesLocked()
      } else {
        val last = lastFrame ?: return
        val previous = pictureSequence ?: return
        if (sequence <= previous) return
        pictureSequence = sequence
        // A readiness change is a rehost too: the view holds no confirmation
        // for the recovered picture even when the size did not move.
        val rehost = presentation !== readyPresentation || renderedReadiness != readyReadiness
        if (rehost) markReadyLocked(presentation, renderedReadiness)
        val previousLease = publishedLease
        if (ask == null && armed != null && armed.picture == grant && armed.presentation === presentation &&
          armed.readiness < renderedReadiness && renderedReadiness == currentReadiness() &&
          armed.revision == renderedRevision && canResumeDesktopLocked(armed)
        ) {
          armed.readiness = renderedReadiness
          publishDesktopLeaseLocked(armed)
        }
        armWindowLeaseLocked(grant, presentation, renderedReadiness)
        val confirmed = confirmedShareLocked(grant, size)
        if (last.second != size) {
          lastFrame = Triple(last.first, size, last.third)
          share = confirmed
            ?: (share as? Share.SharingWindow)?.copy(picture = size)
            ?: Share.SharingScreen((share as? Share.SharingScreen)?.displayId, size)
        } else {
          // The granted window can change its app or title without a resize:
          // refresh the presentation in place, never the grant or the picture.
          if (confirmed != null && confirmed != share) share = confirmed
          if (!rehost) {
            if (publishedLease !== previousLease) publishControlSourcesLocked()
            return
          }
        }
        val kind = if (rehost) MirrorPictureNotice.Kind.REHOST else MirrorPictureNotice.Kind.RESIZE
        deliverPictureLocked(grant, presentation, last.first, kind, size, last.third, renderedReadiness)
        publishControlSourcesLocked()
      }
    }
  }

  private fun deliverPictureLocked(
    grant: PictureGrant, presentation: MirrorPresentation?, id: Int, kind: MirrorPictureNotice.Kind,
    size: MirrorGeometry.Size, target: ShareTarget, renderedReadiness: Long,
  ) {
    val displayGeneration = pictureAccess.displayGeneration
    if (presentation != null) {
      val notice = MirrorPictureNotice(
        grant, presentation, id, kind, size, target, displayGeneration, renderedReadiness,
      )
      scope.launch(Dispatchers.Main) {
        if (pictureBinding?.isCurrent(notice) == true) presentation.mount.deliver(notice)
      }
    } else {
      val first = onFirstFrame
      val resize = onPictureSizeChanged
      scope.launch(Dispatchers.Main) {
        if (pictureBinding != null || lastFrame?.first != id || pictureAccess.display != grant ||
          pictureAccess.displayGeneration != displayGeneration
        ) return@launch
        if (kind == MirrorPictureNotice.Kind.FIRST && onFirstFrame === first) {
          first?.invoke(id, size, target)
        } else if (kind == MirrorPictureNotice.Kind.RESIZE && onPictureSizeChanged === resize) {
          resize?.invoke(id, size)
        }
      }
    }
  }

  /** The resting picture slot from JS, kept for this connection only. */
  internal fun matchRequestSizeDidChange(size: MirrorGeometry.Size?) {
    val owner = connectEpoch
    matchRequestSize = size?.let { it to owner }
  }

  private fun matchRequestSizeForRequest(): MirrorGeometry.Size? =
    matchRequestSize?.takeIf { it.second == connectEpoch }?.first

  internal fun paneDidChange(
    pane: MirrorGeometry.Size, preferences: MirrorStreamPreferences?, localCursor: Boolean,
  ) {
    val owner = connectEpoch
    scope.launch {
      shareMutex.withLock {
        if (connectEpoch != owner) return@withLock
        val changed = streamPreferences != preferences
        if (!changed && measuredPane == pane && this@MirrorSession.localCursor == localCursor) return@withLock
        streamPreferences = preferences
        if (pane.width.isFinite() && pane.height.isFinite()) {
          measuredPane = pane.takeIf { it.width > 0 && it.height > 0 }
          this@MirrorSession.localCursor = localCursor
        }
        val pending = pendingShare
        if (pending != null && !pending.sent && pending.request.mode == "mirror" &&
          pending.request.control != true
        ) {
          if (changed && preferences != null) enqueueStartLocked(pending)
          return@withLock
        }
        enqueueViewportLocked()
      }
    }
  }

  /**
   * Sets one stream field ([field]) to [value], one of the Mac's choices for
   * it, or returns that field to Auto with null.
   *
   * Only the named field is sent, on this connection's own link: the picture's
   * size, the display, the share and the session stay as they are. The Mac
   * answers every decodable change with a kind 16 carrying the token, so a
   * resolved answer proves the value it reports; `applied` is false when the
   * Mac kept another one (an older Mac refusing a newer value), and the
   * previous working value stays pinned.
   *
   * Auto means the Mac's choice. It undoes this device's last acknowledged
   * change of that field, and only while the Mac still runs that value in the
   * same Home or away domain: a value the Mac's user or another device changed
   * since is left alone. A selection that changed nothing records nothing to
   * undo.
   *
   * Ownership is checked again at the writer gate, just before the bytes:
   * Auto is cancelled without a write if the exact pin, the Mac's value or
   * the domain moved since it was queued, so it follows the Mac instead of
   * overwriting it. That is a pre-send check only: the legacy protocol has no
   * compare-and-set, and once a change is on the wire a concurrent host-side
   * write can still race it. The Mac's kind 16 answer is then the only truth.
   */
  internal suspend fun changeQualityField(
    field: MirrorQualityField,
    value: Double?,
  ): MirrorQualityAnswer {
    var waiter: SettingsWaiter? = null
    var settled: MirrorQualityAnswer? = null
    shareMutex.withLock {
      if (connection !is Connection.Connected || link == null || ownerToken == null) throw error("notConnected")
      val state = hostSettings ?: throw error("notConnected")
      if (settingsWaiter != null) throw error("busy")
      val away = state.away?.thisConnectionAway == true
      val choices = field.choicesOf(state)
      val exact = value?.let { field.exact(it) ?: throw error("notOffered") }
      // Never send a value the Mac does not offer: its choices are the gate,
      // not just the UI's.
      if (exact != null && exact !in choices) throw error("notOffered")
      val pin = qualityPins[field]
      val current = field.read(state)
      val target = when {
        exact == null -> {
          when {
            pin == null -> null
            // The Mac's value or domain moved on, or there is nothing safe to
            // restore: drop the pin and leave the Mac's own choice alone.
            current != pin.value || away != pin.away -> {
              qualityPins.remove(field)
              null
            }
            pin.restore == null || pin.restore == pin.value || pin.restore !in choices -> {
              qualityPins.remove(field)
              null
            }
            else -> pin.restore
          }
        }
        // A no-op is not ownership: selecting the running value records
        // nothing, so Auto has nothing of its own to undo.
        current == exact -> {
          if (pin != null && (pin.value != exact || pin.away != away)) qualityPins.remove(field)
          null
        }
        else -> exact
      }
      if (target == null) {
        settled = MirrorQualityAnswer(field, exact, true, state)
      } else {
        val token = ++settingsToken
        val deferred = CompletableDeferred<MirrorQualityAnswer>()
        val deadline = nanoTime() + SETTINGS_DEADLINE_NANOS
        val timeout = scope.launch(Dispatchers.Main) {
          delay((deadline - nanoTime()).nanoseconds)
          shareMutex.withLock {
            val currentWaiter = settingsWaiter
            if (currentWaiter != null && currentWaiter.token == token) {
              settingsWaiter = null
              currentWaiter.deferred.completeExceptionally(error("timeout"))
              hostSettings?.let { onHostSettings?.invoke(it) }
            }
          }
        }
        val next = SettingsWaiter(
          token,
          field,
          target,
          automatic = exact == null,
          restore = if (exact == null) null else current,
          away = away,
          deferred = deferred,
          timeout = timeout,
        )
        settingsWaiter = next
        val sent = enqueueWriteLocked(
          MirrorWireKind.CHANGE_SETTINGS,
          mirrorSettingsChange(token, field.changeTo(target)),
          authorize = { _ ->
            if (settingsWaiter !== next || !beforeDeadline(deadline) || link == null) {
              return@enqueueWriteLocked false
            }
            // Auto writes only while the exact pin, host value and domain it
            // was queued under still hold: a kind 16 that moved any of them
            // retired the pin first, and the old restore would overwrite the
            // Mac's newer choice. This runs again at commit, just before the
            // bytes; after that there is no compare-and-set to rely on.
            val now = hostSettings
            val nowAway = now?.away?.thisConnectionAway == true
            if (exact == null &&
              (qualityPins[field] !== pin || now == null ||
                field.read(now) != current || nowAway != away)
            ) {
              settingsWaiter = null
              next.timeout.cancel()
              next.deferred.completeExceptionally(error("cancelled"))
              return@enqueueWriteLocked false
            }
            true
          },
          onFailure = {
            if (settingsWaiter === next) {
              settingsWaiter = null
              next.timeout.cancel()
              next.deferred.completeExceptionally(error("notConnected"))
            }
          },
        )
        if (!sent) {
          settingsWaiter = null
          timeout.cancel()
          throw error("notConnected")
        }
        waiter = next
        // Shows the pending value; the answer's own kind 16 replaces it.
        onHostSettings?.invoke(state)
      }
    }
    val started = waiter ?: return settled ?: throw error("notConnected")
    try {
      return started.deferred.await()
    } finally {
      withContext(NonCancellable) {
        shareMutex.withLock {
          if (settingsWaiter === started) {
            settingsWaiter = null
            started.timeout.cancel()
          }
        }
      }
    }
  }

  /** The bitrate row's change; see [changeQualityField]. */
  internal suspend fun changeQuality(bitrate: Int?): MirrorQualityAnswer =
    changeQualityField(MirrorQualityField.BITRATE, bitrate?.toDouble())

  private fun enqueueViewportLocked(replay: Boolean = false) {
    if (replay) committedViewport = null
    val pending = pendingShare
    val picture = pictureGrantLocked(connectEpoch) ?: return
    if (picture.window != null || pending?.focus?.isCurrent == false) return
    val stream = streamPreferences ?: return
    val pane = measuredPane ?: return
    // A pane change alone waits for the first frame. A second pick may undo the first update.
    if (pending != null && !pending.needsUpdate(stream)) return
    val message = mirrorViewportMessage(
      pane, localCursor, stream.fps, stream.maxStreamLongEdge, stream.autoFPS,
    ) ?: return
    if (committedViewport == message) return
    val payload = JSONObject()
      .put("width", message.width)
      .put("height", message.height)
      .put("localCursor", message.localCursor)
      .put("fps", message.fps)
      .put("maxStreamLongEdge", message.maxStreamLongEdge)
      .put("mirrorPictureScope", picture.scope)
    if (message.autoFPS) payload.put("autoFPS", true)
    enqueueWriteLocked(MirrorWireKind.VIEWPORT, payload.toString().toByteArray(), authorize = { committing ->
      if (pendingShare !== pending || pending?.focus?.isCurrent == false ||
        pictureGrantLocked(picture.owner) != picture || streamPreferences != stream ||
        measuredPane != pane || localCursor != message.localCursor || committedViewport == message ||
        (pending != null && !pending.needsUpdate(stream))
      ) return@enqueueWriteLocked false
      if (committing) {
        committedViewport = message
        pending?.sentUpdate = stream
      }
      true
    })
  }

  // Input remains disabled until the authenticated control and surface scopes are wired.
  fun sendInput(payload: ByteArray?) {}

  private fun beforeDeadline(deadline: Long): Boolean = deadline - nanoTime() > 0

  private companion object {
    const val DEADLINE_NANOS = 10_000_000_000L
    const val WINDOW_DEADLINE_NANOS = 65_000_000_000L
    const val FIELD_TAP_NANOS = 1_000_000_000L
    const val CONTROL_DEADLINE_NANOS = 65_000_000_000L
    const val SETTINGS_DEADLINE_NANOS = 15_000_000_000L
    const val MAX_CONTROL_WRITES = 16

    fun error(code: String, cause: Throwable? = null): MirrorModuleError = MirrorModuleError(
      code,
      when (code) {
        "notConnected" -> "Not connected to this Mac."
        "notOffered" -> "This Mac is not offering that."
        "superseded" -> "A newer request took its place."
        "cancelled" -> "Cancelled."
        else -> "The Mac did not answer in time."
      },
      cause,
    )
  }
}

// Explicit labels keep the diagnostic vocabulary stable under R8.
internal enum class ControlStopReason(private val label: String) {
  DECODER_LOSS("DECODER_LOSS"),
  PARAMETER_SWITCH("PARAMETER_SWITCH"),
  OWED_RELEASE("OWED_RELEASE"),
  SURFACE_LOSS("SURFACE_LOSS"),
  // Kept in the diagnostic vocabulary: a short focus loss no longer retires
  // control, but an older build's log may still carry this label.
  WINDOW_FOCUS_LOSS("WINDOW_FOCUS_LOSS"),
  VIEW_HIDDEN("VIEW_HIDDEN"),
  PANE_COLLAPSED("PANE_COLLAPSED"),
  REGRANT("REGRANT"),
  CATALOG_PAUSE("CATALOG_PAUSE"),
  USER_ACTION("USER_ACTION"),
  QUEUE_SATURATION("QUEUE_SATURATION"),
  INVALID_INPUT("INVALID_INPUT"),
  AUTHORITY_LOSS("AUTHORITY_LOSS");

  fun log() {
    try {
      Log.i("AppShareMirror", "control withdrawal $label")
    } catch (_: RuntimeException) {
      // Local JVM tests have no Android log service.
    }
  }
}

/**
 * One gesture's or key action's control identity, captured before its first
 * packet. It names the exact connection, route, scope and picture it was
 * issued under; a delayed event is checked against it, never a newer grant.
 */
internal class MirrorControlLease(
  val owner: Int,
  val scope: String,
  val revision: Long,
  val request: String,
  val generation: String,
  val display: String,
  val picture: MirrorSession.PictureGrant,
  val focus: MirrorModuleLifetime.RouteFocus?,
  /** The exact visible mount this lease was armed on; a rehost retires it. */
  val presentation: MirrorPresentation?,
  /** Decoder readiness at arming; a loss makes every delayed event stale. */
  val readiness: Long,
) {
  class FieldTap(val token: String, val deadline: Long) {
    var committed = false
  }
  @Volatile var pendingFieldTap: FieldTap? = null
  var fieldFocusSeq = 0L
  val heldKeys = mutableSetOf<Int>()
  var heldEdges = 0
  val owesRelease get() = heldEdges != 0 || heldKeys.isNotEmpty()

  /**
   * A switch renewed the grant but the frame that shows the new desktop has
   * not been accepted yet: input stays off until it is.
   */
  var awaitingFrame = false
}

/** Rejected promises carry a code and a line safe to show. */
class MirrorModuleError(code: String, message: String, cause: Throwable? = null) :
  CodedException(code, message, cause)

/** Shown when a retry is denied because the only path would be metered. */
internal const val METERED_RETRY_MESSAGE = "Reconnecting would use a metered network."
