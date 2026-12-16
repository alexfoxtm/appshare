package expo.modules.appsharemirror

import android.app.Activity
import android.app.AlertDialog
import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Color
import android.os.PowerManager
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import expo.modules.kotlin.AppContext
import expo.modules.kotlin.viewevent.EventDispatcher
import expo.modules.kotlin.views.ExpoView
import expo.modules.t3terminal.T3TerminalView
import expo.modules.t3terminal.TerminalNativeSink
import expo.modules.t3terminal.TerminalNativeStyle
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.roundToInt

/**
 * The dedicated full-screen Terminal for one saved local Mac.
 *
 * This is a thin transport owner: it contains the real T3 Code [T3TerminalView]
 * in its native-only mode, so the shipped renderer, grid, scrolling, selection
 * and theme code run unchanged. JavaScript supplies one atomic selection, one
 * atomic style and ordered fixed key actions; native owns the ticket, the wire,
 * the IME and the grid. Text never crosses to JavaScript.
 */
class HomeTerminalView(context: Context, appContext: AppContext) : ExpoView(context, appContext) {
  private enum class Modifier { NONE, CTRL, META }

  private data class Selection(val macId: String, val revision: String, val owner: String)

  /** Encoded paste waiting for the person's answer; never the clipboard text. */
  private class PendingPaste(
    val bytes: ByteArray,
    val bracketed: Boolean,
    val confirmed: Boolean = false,
  )

  private val onStatus by EventDispatcher()
  private val terminal = T3TerminalView(context, appContext)
  private val terminalFocusability = terminal.descendantFocusability

  private var pending: Selection? = null
  private var active: HomeTerminalSession? = null
  private var activeSelection: Selection? = null
  @Volatile private var activeClaim: HomeTerminalAdmission.Reservation? = null
  private var module: Any? = null
  private var grid: Pair<Int, Int>? = null
  private var lastSequence: Long? = null
  /// The cell height last published to JS; a resize that does not move it
  /// stays quiet.
  private var lastCellHeight: Float? = null
  private var attachedOnce = false
  private var everFocused = false
  @Volatile private var phase: String? = null
  private var modifier = Modifier.NONE
  private var recentsHold: RecentsProtection.Hold? = null

  // A short foreground loss suspends an opened owner; it never restarts it.
  private val suspension = HomeTerminalSuspension(HomeTerminalSuspension.BOUND_MILLIS)
  private val suspendExpiry = Runnable { expireSuspension() }
  // An owned confirmation (leave/end Alert) is an app window, not a leave.
  private val confirmation = HomeTerminalConfirmation()
  private var heldFocusLoss = false
  private var pendingPaste: PendingPaste? = null
  private var pasteDialog: AlertDialog? = null
  private var pasteToken: Long? = null
  private var pasteTokenSequence = 0L
  private val cover = View(context)
  private var watchingScreen = false
  private val screenOff = object : BroadcastReceiver() {
    override fun onReceive(receiverContext: Context?, intent: Intent?) {
      if (intent?.action == Intent.ACTION_SCREEN_OFF) terminate("closed")
    }
  }

  @Volatile private var attached = false
  @Volatile private var focused = false
  @Volatile private var visible = false
  @Volatile private var bound = false
  @Volatile private var activeOwner: String? = null
  private var shown = false

  fun setSelection(issuer: Any, value: Map<String, Any?>?) {
    if (module != null && module !== issuer) return
    module = issuer
    if (attached && !HomeTerminalRegistry.attach(this, issuer)) {
      terminate("closed")
      return
    }
    applySelection(value)
  }

  var terminalStyle: Map<String, Any?>? = null
    set(value) {
      field = value
      applyTerminalStyle(value)
    }

  /**
   * Whether a route currently shows this session. False gates input, IME and
   * accessibility only: the owner stays reserved, the view stays attached and
   * the session keeps running while another route covers it.
   */
  var viewerActive: Boolean = true
    set(value) {
      if (field == value) return
      field = value
      applyViewerActive()
    }

  private fun applyViewerActive() {
    if (viewerActive) {
      terminal.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_AUTO
      val readyNow = phase == "ready" && !suspension.isSuspended
      terminal.descendantFocusability =
        if (readyNow) terminalFocusability else ViewGroup.FOCUS_BLOCK_DESCENDANTS
      // A viewer return restores the editor but never raises the IME: a mask
      // hides it by gating the viewer, and that hide clears the mask, so
      // refocusing would reopen the keyboard and mask again forever. The
      // keyboard key is the explicit way back.
      terminal.setNativeInputEnabled(readyNow, showKeyboard = false)
      if (readyNow) {
        // A covering route retired the input episode; only this validated
        // return republishes it, with a fresh generation for the toolbar.
        resumeInput()
        publishModifier()
      }
    } else {
      // A covered viewer forgets a pending paste: it may never be delivered
      // into whatever shows next.
      forgetPendingPaste()
      // The editor is disabled below, but user bytes queued before the blur
      // still carry the old generation: retire it so they can never reach the
      // host through a later return. The attachment and its output stay.
      active?.suspendInput()
      terminal.setNativeInputEnabled(false)
      terminal.descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
      terminal.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
    }
  }

  /** Republishes user input only for the exact current presentation. */
  private fun resumeInput(): Boolean = active?.resumeInput() == true

  init {
    addView(terminal, LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
    terminal.enterNativeMode(object : TerminalNativeSink {
      override fun onInput(bytes: ByteArray) {
        val session = active ?: return
        // Toolbar keys arrive raw here too, so the pending modifier is applied
        // exactly once, whichever surface produced the input.
        val resolved = resolveInput(String(bytes, Charsets.UTF_8)) ?: return
        session.input(resolved.toByteArray(Charsets.UTF_8))
      }

      override fun onGestureInput(bytes: ByteArray) {
        // Scroll-derived keys and wheel reports are protocol-exact: they are
        // not key input, so the one-shot modifier never applies to them.
        active?.input(bytes, gesture = true)
      }

      override fun onResize(columns: Int, rows: Int) {
        grid = columns to rows
        val session = active
        if (session == null) {
          maybeStart()
        } else {
          session.resize(columns, rows)
        }
        // A font or display change moves the real cell; the row budget hears it.
        publishCellHeightIfChanged()
      }

      override fun onReply(bytes: ByteArray) {
        active?.reply(bytes)
      }

      override fun onPaste() {
        pasteFromClipboard()
      }

      override fun onUnavailable() {
        grid = null
        pending?.let { reportRendererUnavailable(it) }
        active?.close("unavailable")
      }
    })
    // The native responder exists from construction; the admission keeps its
    // whole subtree unfocusable until the attachment is ready.
    terminal.descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
    // Opaque host-side cover: a suspended Terminal never shows its cells, even
    // before JavaScript re-renders, and it swallows touches while suspended.
    cover.setBackgroundColor(Color.BLACK)
    cover.isClickable = true
    cover.visibility = View.GONE
    addView(cover, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
  }

  override fun onAttachedToWindow() {
    super.onAttachedToWindow()
    attached = true
    attachedOnce = true
    watchScreen()
    focused = hasWindowFocus()
    everFocused = everFocused || focused
    visible = isActuallyVisible()
    shown = visible
    val issuer = module ?: return
    if (!HomeTerminalRegistry.attach(this, issuer)) {
      terminate("closed")
      return
    }
    maybeStart()
  }

  override fun onDetachedFromWindow() {
    attached = false
    shown = false
    unwatchScreen()
    HomeTerminalRegistry.detach(this)
    terminate("closed")
    super.onDetachedFromWindow()
  }

  override fun onWindowVisibilityChanged(visibility: Int) {
    super.onWindowVisibilityChanged(visibility)
    if (!attached) return
    if (visibility != View.VISIBLE) {
      // An initially hidden view has not lost anything yet; only a view that
      // was really shown lost the foreground. An opened owner is suspended
      // (bounded), never restarted; a lock or an unopened one ends.
      val lost = shown
      visible = false
      shown = false
      if (lost) loseForeground()
      return
    }
    updateVisibility()
  }

  override fun onVisibilityChanged(changedView: View, visibility: Int) {
    super.onVisibilityChanged(changedView, visibility)
    if (!attached) return
    updateVisibility()
  }

  /**
   * Window visibility alone misses a hidden ancestor. A real loss after this
   * owner was shown follows the same bounded suspension as a window loss.
   */
  private fun updateVisibility() {
    val now = isActuallyVisible()
    val wasShown = shown
    visible = now
    if (shown && !now) loseForeground()
    shown = now
    // A view hidden at attach may already be focused and measured: its first
    // real visibility retries admission instead of waiting for another event.
    if (!wasShown && now) {
      maybeStart()
      if (suspension.isSuspended) gainForeground()
    }
  }

  private fun isActuallyVisible(): Boolean =
    attached && windowVisibility == View.VISIBLE && isShown

  override fun onWindowFocusChanged(hasWindowFocus: Boolean) {
    super.onWindowFocusChanged(hasWindowFocus)
    focused = hasWindowFocus
    if (hasWindowFocus) everFocused = true
    if (!attached) return
    // A real window blur (notification shade, app switcher) suspends an
    // opened owner; an initially unfocused attach is not a blur. A blur owned
    // by our own confirmation dialog is not a leave: the 120s bound must not
    // run out while the answer is still pending.
    if (!hasWindowFocus) {
      if (everFocused) loseForeground(ownedConfirmation = confirmation.held)
    } else {
      gainForeground()
    }
  }

  /**
   * Holds the bounded foreground loss while an owned confirmation owns window
   * focus. The exact token makes a late release from an older dialog harmless.
   */
  fun holdConfirmation(owner: String, token: Long, held: Boolean) {
    if (owner != activeOwner) return
    if (held) confirmation.hold(token) else confirmation.release(token)
  }

  /**
   * The activity left the foreground. An opened owner is suspended within the
   * bound; a locked display or an unopened owner ends exactly as before.
   */
  fun onHostPause() {
    loseForeground()
  }

  /** The activity returned: revalidate the kept owner before any input. */
  fun onHostResume() {
    gainForeground()
  }

  fun onHostDestroy() {
    terminate("closed")
  }

  fun cleanup() {
    unwatchScreen()
    HomeTerminalRegistry.detach(this)
    terminate("closed")
    terminal.cleanup()
  }

  /**
   * A short foreground loss. Only an opened (`ready`) attachment is kept: the
   * same claim, attachment and link stay, input is off and the cells are
   * covered. A lock, or anything not yet opened, is still a final exit.
   *
   * [ownedConfirmation] marks a window blur our own confirmation dialog caused:
   * the user has not left, so input retires for the dialog's focus but the
   * bounded suspension never starts under a pending answer.
   */
  private fun loseForeground(ownedConfirmation: Boolean = false) {
    if (deviceLocked()) return terminate("closed")
    if (suspension.isSuspended) return
    val session = active ?: return terminate("closed")
    if (!bound || phase != "ready") return terminate("closed")
    if (ownedConfirmation) {
      heldFocusLoss = true
      session.suspendInput()
      modifier = Modifier.NONE
      terminal.setNativeInputEnabled(false)
      terminal.descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
      publishModifier()
      return
    }
    heldFocusLoss = false
    // A real loss forgets a pending paste: it is one-shot, and the next
    // resume must never deliver it into a different moment.
    forgetPendingPaste()
    val now = SystemClock.elapsedRealtime()
    session.suspendInput()
    if (!suspension.suspend(now)) return
    modifier = Modifier.NONE
    cover.visibility = View.VISIBLE
    terminal.setNativeInputEnabled(false)
    terminal.descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
    publishModifier()
    removeCallbacks(suspendExpiry)
    postDelayed(suspendExpiry, suspension.remainingMillis(now))
  }

  /**
   * Revalidates the kept owner: the exact claim must still be held, the
   * attachment and link still the same, the display still unlocked and the
   * suspension still inside its bound. Nothing is re-dialed or re-requested.
   */
  private fun gainForeground() {
    if (!suspension.isSuspended) {
      maybeStart()
      if (heldFocusLoss) {
        // The owned dialog's blur is over. Restore only on a real focus
        // return; a host resume while the dialog still owns focus keeps
        // input retired.
        if (!focused) return
        heldFocusLoss = false
        terminal.descendantFocusability =
          if (viewerActive) terminalFocusability else ViewGroup.FOCUS_BLOCK_DESCENDANTS
        terminal.setNativeInputEnabled(viewerActive)
        // The confirmed paste belongs to the dialog's own focus return: it is
        // delivered once here, never on a later resume.
        if (viewerActive) {
          resumeInputAfterFocusGain()
          deliverConfirmedPaste()
        }
        return
      }
      // A viewer loss retires input without suspending the owner; a real
      // focus regain republishes it only while the viewer is showing.
      if (viewerActive) resumeInputAfterFocusGain()
      return
    }
    if (deviceLocked()) return terminate("closed")
    val now = SystemClock.elapsedRealtime()
    // Wait, still suspended and still bounded, until every condition is back.
    if (!attached || !visible || !focused || !HomeTerminalRegistry.foreground) return
    when (suspension.resume(now)) {
      HomeTerminalSuspension.Resume.EXPIRED -> return terminate("closed")
      HomeTerminalSuspension.Resume.RESUMED -> {
        removeCallbacks(suspendExpiry)
        val session = active ?: return terminate("closed")
        if (!bound || phase != "ready" || !HomeTerminalAdmission.isLive(activeClaim)) {
          return terminate("closed")
        }
        if (viewerActive) {
          if (!session.resumeInput()) return terminate("closed")
        } else {
          // Covered again while away: keep the episode retired until a
          // validated viewer return.
          session.suspendInput()
        }
        cover.visibility = View.GONE
        terminal.descendantFocusability =
          if (viewerActive) terminalFocusability else ViewGroup.FOCUS_BLOCK_DESCENDANTS
        terminal.setNativeInputEnabled(viewerActive)
        publishModifier()
      }
    }
  }

  /** Publishes the fresh generation after a focus regain retired it. */
  private fun resumeInputAfterFocusGain() {
    if (phase != "ready" || active?.inputState()?.active != false) return
    if (resumeInput()) publishModifier()
  }

  private fun expireSuspension() {
    if (suspension.expired(SystemClock.elapsedRealtime())) terminate("closed")
  }

  private fun deviceLocked(): Boolean {
    val power = context.getSystemService(PowerManager::class.java)
    val keyguard = context.getSystemService(KeyguardManager::class.java)
    return HomeTerminalSuspension.isLocked(
      interactive = power?.isInteractive ?: true,
      keyguardLocked = keyguard?.isKeyguardLocked ?: false,
    )
  }

  private fun watchScreen() {
    if (watchingScreen) return
    watchingScreen = true
    try {
      context.registerReceiver(screenOff, IntentFilter(Intent.ACTION_SCREEN_OFF))
    } catch (_: Exception) {
      watchingScreen = false
    }
  }

  private fun unwatchScreen() {
    if (!watchingScreen) return
    watchingScreen = false
    try {
      context.unregisterReceiver(screenOff)
    } catch (_: Exception) {
      // Already unregistered with the activity's context.
    }
  }

  /** The synchronous cancellation fence's native cleanup, on the main thread. */
  internal fun cancelOwner(claim: HomeTerminalAdmission.Reservation) {
    if (claim.module !== module) return
    val waiting = pending
    if (activeClaim === claim || (waiting != null && waiting.owner == claim.owner &&
        waiting.macId == claim.macId && waiting.revision == claim.revision)) terminate("closed")
  }

  fun onAdmissionChanged() {
    maybeStart()
  }

  /**
   * One ordered fixed key for the exact ready owner. Returns false for a stale
   * owner, a non-increasing sequence, an unknown key or a retired session.
   */
  fun sendKey(owner: String, sequence: Long, key: String, generation: Long?): Boolean {
    if (!viewerActive) return false
    val session = active ?: return false
    if (!bound || owner != activeOwner || phase != "ready") return false
    if (suspension.isSuspended) return false
    if (!HomeTerminalAdmission.isLive(activeClaim)) return false
    if (!session.allowsToolbar(generation)) return false
    if (key !in KEYS) return false
    val previous = lastSequence
    if (previous != null && sequence <= previous) return false
    val accepted = when (key) {
      "cmd" -> {
        modifier = if (modifier == Modifier.META) Modifier.NONE else Modifier.META
        publishModifier()
        true
      }
      "ctrl" -> {
        modifier = if (modifier == Modifier.CTRL) Modifier.NONE else Modifier.CTRL
        publishModifier()
        true
      }
      // These never reach the host, so they never consume a modifier.
      "keyboard" -> terminal.nativeToggleKeyboard()
      "clear" -> terminal.nativeClear()
      // The clipboard is read natively, on this press only; only encoded
      // bytes travel from here.
      "paste" -> {
        pasteFromClipboard()
        true
      }
      else -> {
        // Raw sequence: the sink's resolver applies any pending modifier once.
        val data = terminalData(key) ?: return false
        terminal.nativeSendText(data)
      }
    }
    if (accepted) lastSequence = sequence
    return accepted
  }

  private fun maybeStart() {
    if (!attached) return
    val next = pending ?: return
    if (!focused || !hasWindowFocus() || !visible || !HomeTerminalRegistry.acceptsStart(module)) return
    // One owner at a time: applySelection already retired a changed tuple.
    if (active != null || activeOwner != null) return
    val size = grid ?: terminal.nativePrepare()?.also { grid = it }
    if (size == null) {
      reportRendererUnavailable(next)
      return
    }
    // Mandatory one-use reservation before the view may render or dial.
    val claim = HomeTerminalAdmission.claim(next.owner, next.macId, next.revision, module, rootView) ?: return
    pending = null
    activeClaim = claim
    activeOwner = next.owner
    activeSelection = next
    bound = true
    lastSequence = null
    phase = null
    modifier = Modifier.NONE
    protect()
    val session = HomeTerminalSession(
      context = context,
      macId = next.macId,
      revision = next.revision,
      owner = next.owner,
      current = { isCurrent(claim) },
      interactive = { viewerActive && isInteractive(claim) },
      columns = size.first,
      rows = size.second,
      onStatus = { status ->
        if (activeClaim === claim) {
          phase = status
          terminal.descendantFocusability =
            if (status == "ready" && viewerActive) terminalFocusability
            else ViewGroup.FOCUS_BLOCK_DESCENDANTS
          terminal.setNativeInputEnabled(status == "ready" && viewerActive)
          if (status == "ready") {
            // The fence starts active: a covered viewer retires it, and a
            // viewer that returns during the handshake gets a fresh episode.
            if (viewerActive) resumeInput() else active?.suspendInput()
            publishModifier()
          } else {
            this@HomeTerminalView.onStatus(mapOf("owner" to next.owner, "phase" to status))
          }
          if (status in TERMINAL_PHASES) retire(next.owner)
        }
      },
      onOutput = { bytes -> if (isCurrent(claim)) terminal.nativeFeed(bytes) },
    )
    active = session
    session.start()
  }

  /** A renderer that failed to create never reports a grid; do not wait forever. */
  private fun reportRendererUnavailable(selection: Selection) {
    if (pending !== selection || !terminal.nativeRendererUnavailable) return
    pending = null
    grid = null
    if (!HomeTerminalAdmission.retirePending(selection.owner, selection.macId, selection.revision, module)) return
    this@HomeTerminalView.onStatus(
      mapOf("owner" to selection.owner, "phase" to "unavailable"),
    )
  }

  private fun retire(owner: String) {
    val claim = activeClaim
    if (claim != null && claim.owner == owner) HomeTerminalAdmission.retire(claim)
    else HomeTerminalAdmission.retire(owner, module)
    if (activeOwner != owner) return
    clearSuspension()
    clearPaste()
    confirmation.clear()
    heldFocusLoss = false
    modifier = Modifier.NONE
    active = null
    activeSelection = null
    activeClaim = null
    activeOwner = null
    bound = false
    lastSequence = null
    phase = null
    terminal.nativeWipe()
    terminal.descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
    // The renderer is gone; a later owner must measure a fresh grid.
    grid = null
    unprotect()
  }

  private fun clearSuspension() {
    suspension.clear()
    removeCallbacks(suspendExpiry)
    cover.visibility = View.GONE
  }

  private fun terminate(reason: String) {
    clearSuspension()
    clearPaste()
    confirmation.clear()
    heldFocusLoss = false
    active?.close(reason)
    pending?.let {
      HomeTerminalAdmission.retirePending(it.owner, it.macId, it.revision, module)
    }
    pending = null
    val claim = activeClaim
    if (claim != null) {
      HomeTerminalAdmission.retire(claim)
    } else {
      activeOwner?.let {
        HomeTerminalAdmission.retire(it, module)
      }
    }
    active = null
    activeSelection = null
    activeClaim = null
    activeOwner = null
    bound = false
    lastSequence = null
    phase = null
    modifier = Modifier.NONE
    terminal.nativeWipe()
    terminal.descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
    grid = null
    unprotect()
  }

  // The app switcher snapshot must never contain Terminal cells.
  private fun protect() {
    if (recentsHold != null) return
    recentsHold = RecentsProtection.acquire(appContext.currentActivity)
  }

  private fun unprotect() {
    recentsHold?.release()
    recentsHold = null
  }

  /**
   * An opened holder doesn't depend on the ordering of Android's activity,
   * focus and visibility callbacks. That keeps its output alive during the
   * transition; starting or sending user input still requires actual focus.
   */
  private fun isCurrent(claim: HomeTerminalAdmission.Reservation): Boolean =
    attached && bound && activeClaim === claim &&
      (if (phase == "ready") {
        HomeTerminalAdmission.isHeld(claim) &&
          (!suspension.isSuspended || !suspension.expired(SystemClock.elapsedRealtime()))
      } else isInteractive(claim))

  private fun isInteractive(claim: HomeTerminalAdmission.Reservation): Boolean =
    attached && bound && activeClaim === claim && focused && visible &&
      HomeTerminalRegistry.foreground && !suspension.isSuspended && HomeTerminalAdmission.isLive(claim)

  private fun applySelection(value: Map<String, Any?>?) {
    val next = parseSelection(value)
    val current = pending ?: activeSelection
    if (next == null) {
      // A withdrawal is an exit, not a prop to ignore.
      if (current != null) terminate("closed")
      return
    }
    if (current != null && current != next) terminate("closed")
    if (next.owner == activeOwner || !HomeTerminalAdmission.isLive(next.owner)) return
    if (!attached && attachedOnce) {
      // Props arriving after a detach are never a reason to bind again.
      return
    }
    pending = next
    maybeStart()
  }

  private fun parseSelection(value: Map<String, Any?>?): Selection? {
    if (value == null || value.size != 3) return null
    val macId = value["macId"] as? String ?: return null
    val revision = value["revision"] as? String ?: return null
    val owner = value["owner"] as? String ?: return null
    if (!macId.matches(MAC_ID)) return null
    if (!revision.matches(OPAQUE) || !owner.matches(OWNER)) return null
    return Selection(macId, revision, owner)
  }

  private fun applyTerminalStyle(value: Map<String, Any?>?) {
    val style = parseTerminalStyle(value) ?: return
    terminal.applyNativeStyle(style)
  }

  private fun parseTerminalStyle(value: Map<String, Any?>?): TerminalNativeStyle? {
    if (value == null) return null
    val scheme = value["appearanceScheme"] as? String ?: return null
    if (scheme != "light" && scheme != "dark") return null
    val background = color(value["backgroundColor"]) ?: return null
    val foreground = color(value["foregroundColor"]) ?: return null
    val muted = color(value["mutedForegroundColor"]) ?: return null
    val fontFamily = value["fontFamily"] as? String ?: return null
    if (fontFamily.isEmpty() || fontFamily.length > MAX_FONT_FAMILY) return null
    val themeConfig = value["themeConfig"] as? String ?: return null
    if (themeConfig.length > MAX_THEME_CONFIG) return null
    val rawSize = (value["fontSize"] as? Number)?.toFloat() ?: DEFAULT_FONT_SIZE
    if (!rawSize.isFinite()) return null
    // 6–14 in half steps; the renderer keeps its measured grid.
    val fontSize = (rawSize.coerceIn(MIN_FONT_SIZE, MAX_FONT_SIZE) * 2f).roundToInt() / 2f
    return TerminalNativeStyle(scheme, background, foreground, muted, fontFamily, fontSize, themeConfig)
  }

  private fun color(value: Any?): String? {
    val text = value as? String ?: return null
    return try {
      Color.parseColor(text)
      text
    } catch (_: IllegalArgumentException) {
      null
    }
  }

  private fun publishModifier() {
    val owner = activeOwner ?: return
    val input = active?.inputState() ?: return
    if (phase != "ready" || !HomeTerminalAdmission.isHeld(activeClaim)) return
    if (input.active && !HomeTerminalAdmission.isLive(activeClaim)) return
    lastCellHeight = terminal.nativeCellHeightDp()
    this@HomeTerminalView.onStatus(readyStatus(owner, input))
  }

  /** Publishes the renderer's new cell height once, so the mask budgets with the real cell. */
  private fun publishCellHeightIfChanged() {
    val height = terminal.nativeCellHeightDp()
    if (height == lastCellHeight) return
    lastCellHeight = height
    publishModifier()
  }

  fun inputPresentation(owner: String): Map<String, Any>? {
    if (!viewerActive || activeOwner != owner || phase != "ready" || !hasWindowFocus() ||
      !isActuallyVisible() || deviceLocked()
    ) return null
    val input = active?.currentInteractiveInput() ?: return null
    return readyStatus(owner, input)
  }

  private fun readyStatus(owner: String, input: HomeTerminalInputFence.State): Map<String, Any> {
    val status = mutableMapOf<String, Any>(
      "owner" to owner,
      "phase" to "ready",
      "input" to mapOf(
        "state" to if (input.active) "active" else "suspended",
        "generation" to input.generation,
      ),
      "modifier" to when (modifier) {
        Modifier.NONE -> "none"
        Modifier.CTRL -> "ctrl"
        Modifier.META -> "meta"
      },
    )
    terminal.nativeCellHeightDp()?.let { status["cellHeight"] = it }
    return status
  }

  /**
   * The one place a pending modifier is applied. Toolbar keys pass their raw
   * sequence here through the sink, IME text arrives raw, and native replies
   * never do. Returns null for the clipboard chord Home mode must swallow.
   */
  private fun resolveInput(text: String): String? {
    val pending = modifier
    if (pending == Modifier.NONE) return text
    modifier = Modifier.NONE
    publishModifier()
    // Cmd+V is the host paste chord: it pastes natively, never forwarding a
    // clipboard byte or the chord itself to the program.
    if (pending == Modifier.META && text.equals("v", ignoreCase = true)) {
      pasteFromClipboard()
      return null
    }
    return resolveModified(text, pending)
  }

  /** The original terminalInput.ts base sequences for the fixed toolbar keys. */
  private fun terminalData(key: String): String? = when (key) {
    "up" -> "\u001b[A"
    "down" -> "\u001b[B"
    "left" -> "\u001b[D"
    "right" -> "\u001b[C"
    "esc" -> "\u001b"
    "tab" -> "\t"
    "tilde" -> "~"
    "pipe" -> "|"
    "slash" -> "/"
    "dash" -> "-"
    else -> null
  }

  /** terminalInput.ts: arrows keep CSI and gain a modifier parameter; ctrl and meta differ. */
  private fun resolveModified(data: String, modifier: Modifier): String {
    if (modifier == Modifier.NONE) return data
    if (data.length == 3 && data.startsWith("\u001b[") && data[2] in "ABCD") {
      return "\u001b[1;${if (modifier == Modifier.CTRL) 5 else 3}${data[2]}"
    }
    return if (modifier == Modifier.CTRL) HomeTerminalKeymap.applyCtrl(data) else "\u001b$data"
  }

  /**
   * The one clipboard read: on a deliberate paste press only, for the exact
   * ready owner. The text is encoded by the renderer here and dropped; it is
   * never stored, logged or published to JavaScript. Android 12+ shows its own
   * clipboard notice for this read.
   */
  private fun pasteFromClipboard() {
    if (pendingPaste != null) return
    val session = active ?: return
    if (!HomeTerminalPaste.allowsInput(
        viewerActive = viewerActive,
        ready = phase == "ready",
        suspended = suspension.isSuspended,
        attached = attached,
        appActive = HomeTerminalRegistry.foreground,
        ownerCurrent = bound && HomeTerminalAdmission.isHeld(activeClaim),
      )
    ) return
    // A paste is not a key: an armed one-shot modifier is cleared, not applied.
    if (modifier != Modifier.NONE) {
      modifier = Modifier.NONE
      publishModifier()
    }
    val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
      ?: return
    // hasPrimaryClip first: an empty clipboard does no work and shows no notice.
    if (!clipboard.hasPrimaryClip()) return
    val clip = clipboard.primaryClip ?: return
    if (clip.itemCount == 0) return
    val text = clip.getItemAt(0).coerceToText(context)?.toString()
    if (text.isNullOrEmpty()) return
    // A CRLF pair is one line break: it runs and counts once.
    val encoded = terminal.nativeEncodePaste(HomeTerminalPaste.normalizedText(text)) ?: return
    val bracketed = HomeTerminalPaste.isBracketed(encoded)
    val commands = HomeTerminalPaste.commandsRun(encoded)
    // The length answer comes before the question: an oversized paste is
    // refused whole and never held on a property for a dialog.
    if (!HomeTerminalPaste.admits(encoded.size, session.pendingInputBytes)) {
      showPasteDialog(title = "The clipboard is too long to paste.", positive = "OK", negative = null)
      return
    }
    if (HomeTerminalPaste.needsConfirmation(bracketed, encoded)) {
      // Only the encoded bytes are kept while the person decides, never the text.
      pendingPaste = PendingPaste(encoded, bracketed)
      showPasteDialog(
        title = pasteTitle(commands),
        positive = "Paste",
        negative = "Cancel",
        message = "Each command runs in the Terminal.",
      ) { accepted ->
        val paste = pendingPaste
        if (!accepted || paste == null) {
          pendingPaste = null
          return@showPasteDialog
        }
        // The answer only arms it: the owned focus return delivers it once.
        pendingPaste = PendingPaste(paste.bytes, paste.bracketed, confirmed = true)
      }
      return
    }
    when (session.sendPaste(encoded, bracketed)) {
      HomeTerminalSession.PasteOutcome.TOO_LONG ->
        showPasteDialog(title = "The clipboard is too long to paste.", positive = "OK", negative = null)
      else -> Unit
    }
  }

  private fun pasteTitle(commands: Int): String =
    if (commands == 1) "Paste and run 1 command?" else "Paste and run $commands commands?"

  /**
   * Delivers a confirmed paste exactly once, on the owned dialog's own focus
   * return. Whatever happens next, it is forgotten here: a later resume never
   * delivers it into another moment.
   */
  private fun deliverConfirmedPaste() {
    val paste = pendingPaste ?: return
    if (!paste.confirmed) return
    pendingPaste = null
    if (!viewerActive || phase != "ready" || suspension.isSuspended) return
    val session = active ?: return
    if (!session.inputState().active) return
    if (session.sendPaste(paste.bytes, paste.bracketed) ==
      HomeTerminalSession.PasteOutcome.TOO_LONG
    ) {
      showPasteDialog(title = "The clipboard is too long to paste.", positive = "OK", negative = null)
    }
  }

  /**
   * One owned dialog that holds the foreground bound while it owns window
   * focus. It shows a count or a fixed message, never clipboard text.
   */
  private fun showPasteDialog(
    title: String,
    positive: String,
    negative: String?,
    message: String? = null,
    onAnswer: ((Boolean) -> Unit)? = null,
  ) {
    val activity = appContext.currentActivity
    if (activity == null) {
      onAnswer?.invoke(false)
      return
    }
    dismissPasteDialog()
    val token = ++pasteTokenSequence
    pasteToken = token
    confirmation.hold(token)
    val builder = AlertDialog.Builder(activity)
      .setTitle(title)
      .setPositiveButton(positive) { _, _ -> answerPaste(token, true, onAnswer) }
    if (message != null) builder.setMessage(message)
    if (negative != null) {
      builder.setNegativeButton(negative) { _, _ -> answerPaste(token, false, onAnswer) }
    }
    val dialog = builder.create()
    dialog.setOnCancelListener { answerPaste(token, false, onAnswer) }
    dialog.setOnDismissListener {
      if (pasteToken == token) answerPaste(token, false, onAnswer)
    }
    pasteDialog = dialog
    dialog.show()
  }

  private fun answerPaste(token: Long, accepted: Boolean, onAnswer: ((Boolean) -> Unit)?) {
    if (pasteToken != token) return
    pasteToken = null
    confirmation.release(token)
    val dialog = pasteDialog
    pasteDialog = null
    try {
      dialog?.dismiss()
    } catch (_: Exception) {
      // The activity window is already gone; the hold is released above.
    }
    onAnswer?.invoke(accepted)
  }

  private fun dismissPasteDialog() {
    val token = pasteToken
    pasteToken = null
    if (token != null) confirmation.release(token)
    val dialog = pasteDialog
    pasteDialog = null
    try {
      dialog?.dismiss()
    } catch (_: Exception) {
      // The activity window is already gone; the hold is released above.
    }
  }

  /** A session that retires drops any paste it was asking about. */
  private fun clearPaste() {
    dismissPasteDialog()
    pendingPaste = null
  }

  /**
   * A real foreground loss or a covered viewer forgets a pending paste, asked
   * or confirmed: one paste is one moment, never delivered into another.
   */
  private fun forgetPendingPaste() {
    dismissPasteDialog()
    pendingPaste = null
  }

  private companion object {
    val TERMINAL_PHASES = setOf("ended", "unavailable", "closed", "failed")
    val MAC_ID = Regex("[0-9A-HJKMNP-TV-Z]{16}")
    val OPAQUE = Regex("[A-Za-z0-9_-]{1,96}")
    val OWNER = Regex("[A-Za-z0-9_-]{1,128}")
    val KEYS = setOf(
      "up", "down", "left", "right", "esc", "cmd", "ctrl", "tab", "clear", "tilde", "pipe",
      "slash", "dash", "keyboard", "paste",
    )
    const val DEFAULT_FONT_SIZE = 10.5f
    const val MIN_FONT_SIZE = 6f
    const val MAX_FONT_SIZE = 14f
    const val MAX_FONT_FAMILY = 128
    const val MAX_THEME_CONFIG = 16 * 1024
  }
}

/**
 * Process-wide lifecycle for mounted Home Terminal views. The module drives it
 * from the activity's real foreground state; views register only while
 * attached. Nothing here creates a session, and nothing is revived.
 */
internal object HomeTerminalRegistry {
  private val lock = Any()
  private val views = ConcurrentHashMap<HomeTerminalView, Any>()
  // Process-wide: a recreated view after rotation must not bind an old owner again.
  private var module: Any? = null

  @Volatile var foreground = true
    private set

  fun acceptsStart(module: Any?): Boolean = synchronized(lock) {
    module != null && foreground && this.module === module
  }

  /**
   * Binds the attached views to one exact module instance. A replacement
   * returns the previous module's views so only those are cleaned up on main.
   */
  fun bindModule(owner: Any, resumed: Boolean): List<HomeTerminalView> {
    synchronized(lock) {
      foreground = resumed
      if (module === owner) return emptyList()
      module = owner
      val captured = views.keys.toList()
      views.clear()
      return captured
    }
  }

  fun attach(view: HomeTerminalView, issuer: Any): Boolean = synchronized(lock) {
    if (issuer !== module) return false
    views[view] = issuer
    true
  }

  fun detach(view: HomeTerminalView) {
    views.remove(view)
  }

  private fun viewsFor(token: Any): List<HomeTerminalView> = synchronized(lock) {
    views.filterValues { it === token }.keys.toList()
  }

  private fun currentViews(): List<HomeTerminalView> = synchronized(lock) {
    val token = module ?: return emptyList()
    views.filterValues { it === token }.keys.toList()
  }

  fun cancel(claim: HomeTerminalAdmission.Reservation) {
    val issuer = claim.module ?: return
    viewsFor(issuer).forEach { it.cancelOwner(claim) }
  }

  fun holdConfirmation(module: Any, owner: String, token: Long, held: Boolean) {
    for (view in viewsFor(module)) view.holdConfirmation(owner, token, held)
  }

  fun admissionChanged(module: Any) {
    viewsFor(module).forEach { it.onAdmissionChanged() }
  }

  fun sendKey(module: Any, owner: String, sequence: Long, key: String, generation: Long? = null): Boolean {
    for (view in viewsFor(module)) {
      if (view.sendKey(owner, sequence, key, generation)) return true
    }
    return false
  }

  fun inputPresentation(module: Any, owner: String): Map<String, Any>? {
    for (view in viewsFor(module)) {
      view.inputPresentation(owner)?.let { return it }
    }
    return null
  }

  fun onBackground() {
    foreground = false
    currentViews().forEach { it.onHostPause() }
  }

  fun onForeground() {
    foreground = true
    currentViews().forEach { it.onHostResume() }
  }

  /**
   * Captures and removes this exact module's views. A late call from a
   * replaced module gets none, so it can never clear the current one.
   */
  fun destroy(owner: Any): List<HomeTerminalView> {
    synchronized(lock) {
      if (module !== owner) return emptyList()
      module = null
      foreground = false
      val captured = views.keys.toList()
      views.clear()
      return captured
    }
  }
}
