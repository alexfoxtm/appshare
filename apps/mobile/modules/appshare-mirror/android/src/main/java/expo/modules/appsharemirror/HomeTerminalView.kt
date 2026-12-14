package expo.modules.appsharemirror

import android.content.Context
import android.graphics.Color
import android.view.View
import android.view.ViewGroup
import android.view.Window
import android.view.WindowManager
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
  private var attachedOnce = false
  private var everFocused = false
  private var phase: String? = null
  private var modifier = Modifier.NONE
  private var protectedWindow: Window? = null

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
   * accessibility only: the view stays attached and visible, and the session
   * keeps running while another route covers it.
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
      val readyNow = phase == "ready"
      terminal.descendantFocusability =
        if (readyNow) terminalFocusability else ViewGroup.FOCUS_BLOCK_DESCENDANTS
      terminal.setNativeInputEnabled(readyNow)
    } else {
      terminal.setNativeInputEnabled(false)
      terminal.descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
      terminal.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
    }
  }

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

      override fun onResize(columns: Int, rows: Int) {
        grid = columns to rows
        val session = active
        if (session == null) {
          maybeStart()
        } else {
          session.resize(columns, rows)
        }
      }

      override fun onReply(bytes: ByteArray) {
        active?.input(bytes)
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
  }

  override fun onAttachedToWindow() {
    super.onAttachedToWindow()
    attached = true
    attachedOnce = true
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
    HomeTerminalRegistry.detach(this)
    terminate("closed")
    super.onDetachedFromWindow()
  }

  override fun onWindowVisibilityChanged(visibility: Int) {
    super.onWindowVisibilityChanged(visibility)
    if (!attached) return
    if (visibility != View.VISIBLE) {
      // An initially hidden view has not lost anything yet; only a view that
      // was really shown treats this as the irreversible exit.
      val lost = shown
      visible = false
      shown = false
      if (lost) terminate("closed")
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
   * owner was shown is an exit, exactly like a window going away.
   */
  private fun updateVisibility() {
    val now = isActuallyVisible()
    val wasShown = shown
    visible = now
    if (shown && !now) terminate("closed")
    shown = now
    // A view hidden at attach may already be focused and measured: its first
    // real visibility retries admission instead of waiting for another event.
    if (!wasShown && now) maybeStart()
  }

  private fun isActuallyVisible(): Boolean =
    attached && windowVisibility == View.VISIBLE && isShown

  override fun onWindowFocusChanged(hasWindowFocus: Boolean) {
    super.onWindowFocusChanged(hasWindowFocus)
    focused = hasWindowFocus
    if (hasWindowFocus) everFocused = true
    if (!attached) return
    // Real window blur is an irreversible exit for this owner, never a pause.
    // An initially unfocused attach is not a blur: admission simply waits.
    if (!hasWindowFocus) {
      if (everFocused) terminate("closed")
    } else {
      maybeStart()
    }
  }

  /** The module's activity left the foreground: the owner is invalidated for good. */
  fun onHostPause() {
    terminate("closed")
  }

  fun onHostDestroy() {
    terminate("closed")
  }

  fun cleanup() {
    HomeTerminalRegistry.detach(this)
    terminate("closed")
    terminal.cleanup()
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
  fun sendKey(owner: String, sequence: Long, key: String): Boolean {
    if (!viewerActive) return false
    if (!bound || owner != activeOwner || phase != "ready" || active == null) return false
    if (!HomeTerminalAdmission.isLive(activeClaim)) return false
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
    if (!focused || !visible || !HomeTerminalRegistry.acceptsStart(module)) return
    // One owner at a time: applySelection already retired a changed tuple.
    if (active != null || activeOwner != null) return
    val size = grid ?: terminal.nativePrepare()?.also { grid = it }
    if (size == null) {
      reportRendererUnavailable(next)
      return
    }
    // Mandatory one-use reservation before the view may render or dial.
    val claim = HomeTerminalAdmission.claim(next.owner, next.macId, next.revision, module) ?: return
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

  private fun terminate(reason: String) {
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
    if (protectedWindow != null) return
    val window = appContext.currentActivity?.window ?: return
    if ((window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0) return
    window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
    protectedWindow = window
  }

  private fun unprotect() {
    protectedWindow?.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
    protectedWindow = null
  }

  private fun isCurrent(claim: HomeTerminalAdmission.Reservation): Boolean =
    attached && bound && activeClaim === claim && focused && visible &&
      HomeTerminalRegistry.foreground && HomeTerminalAdmission.isLive(claim)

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
    if (phase != "ready" || !HomeTerminalAdmission.isLive(activeClaim)) return
    this@HomeTerminalView.onStatus(
      mapOf(
        "owner" to owner,
        "phase" to "ready",
        "modifier" to when (modifier) {
          Modifier.NONE -> "none"
          Modifier.CTRL -> "ctrl"
          Modifier.META -> "meta"
        },
      ),
    )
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
    // Cmd+V is the host paste chord: never read or forward the clipboard here.
    if (pending == Modifier.META && text.equals("v", ignoreCase = true)) return null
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
    return if (modifier == Modifier.CTRL) applyCtrl(data) else "\u001b$data"
  }

  private fun applyCtrl(input: String): String {
    val first = input.firstOrNull() ?: return input
    val lower = first.lowercaseChar()
    if (lower in 'a'..'z') return (lower.code - 96).toChar().toString()
    return when (first) {
      '@', ' ' -> "\u0000"
      '[' -> "\u001b"
      '\\' -> "\u001c"
      ']' -> "\u001d"
      '^' -> "\u001e"
      '_' -> "\u001f"
      '?' -> "\u007f"
      else -> input
    }
  }

  private companion object {
    val TERMINAL_PHASES = setOf("ended", "unavailable", "closed", "failed")
    val MAC_ID = Regex("[0-9A-HJKMNP-TV-Z]{16}")
    val OPAQUE = Regex("[A-Za-z0-9_-]{1,96}")
    val OWNER = Regex("[A-Za-z0-9_-]{1,128}")
    val KEYS = setOf(
      "up", "down", "left", "right", "esc", "cmd", "ctrl", "tab", "clear", "tilde", "pipe",
      "slash", "dash", "keyboard",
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

  fun admissionChanged(module: Any) {
    viewsFor(module).forEach { it.onAdmissionChanged() }
  }

  fun sendKey(module: Any, owner: String, sequence: Long, key: String): Boolean {
    for (view in viewsFor(module)) {
      if (view.sendKey(owner, sequence, key)) return true
    }
    return false
  }

  fun onBackground() {
    foreground = false
    currentViews().forEach { it.onHostPause() }
  }

  fun onForeground() {
    foreground = true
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
