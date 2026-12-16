package expo.modules.appsharemirror

/**
 * The one-use native admission for a dedicated Home Terminal owner.
 *
 * JavaScript reserves an exact `owner`/`macId`/`revision` tuple before it
 * renders the named view; the view can start only after taking that same
 * reservation, once, while it is attached, focused, visible and has a real
 * measured renderer. A synchronous cancel fences start, open, input and
 * render immediately, before the posted native cleanup runs.
 *
 * The reservation belongs to one exact live module instance and to the
 * activity's foreground lifetime. Losing the activity before take retires
 * admission synchronously, even when no view was attached. An opened view can
 * suspend its exact claim; a replaced module can never revive it. Cancelling is final: the same
 * claiming owner never revives, even across intervening reservations, so a
 * delayed JavaScript cleanup cannot re-arm an exited Terminal.
 */
internal object HomeTerminalAdmission {
  /**
   * The exact one-use reservation. A taken reservation is the view's claim:
   * later keys, ownership checks and retirement compare this identity, never
   * just the owner string.
   */
  internal class Reservation(
    val owner: String,
    val macId: String,
    val revision: String,
    val module: Any?,
  ) {
    var taken = false
    var cancelled = false
    var retired = false
  }

  private val lock = Any()
  private var reservation: Reservation? = null
  private var module: Any? = null
  private var foreground = true
  private var windowFocused = true
  private var observedWindow: Any? = null
  private var windowObserver: Any? = null
  // Opaque press IDs are one-use even across Expo module replacement.
  private val spentOwners = HashSet<String>()
  // The one Home route shared by Mirror, Terminal and Files. A Files owner is
  // exclusive; Mirror and Terminal keep exactly their old behaviour when no
  // Files owner holds it.
  private var filesOwner: String? = null
  private val mirrorOwners = HashSet<String>()

  private val MAC_ID = Regex("[0-9A-HJKMNP-TV-Z]{16}")
  private val OPAQUE = Regex("[A-Za-z0-9_-]{1,96}")
  private val OWNER = Regex("[A-Za-z0-9_-]{1,128}")

  /** Binds admission to the exact live module instance and its real foreground state. */
  fun bindModule(owner: Any, resumed: Boolean) {
    synchronized(lock) {
      if (module !== owner) {
        // A replacement module retires whatever the previous one held,
        // attached or not: no old reservation stays able to take or dial.
        retireLocked()
        reservation = null
        module = owner
        windowFocused = false
        observedWindow = null
        windowObserver = null
      }
      foreground = resumed
      if (!resumed) retireLocked()
    }
  }

  /**
   * The activity's foreground state for this exact module. A taken claim is
   * kept across a short foreground loss (it is held, never live for start or
   * input), so the opened attachment can resume. Nothing new can reserve,
   * take or start while backgrounded, and a retired claim never revives.
   */
  fun setForeground(owner: Any, value: Boolean) {
    synchronized(lock) {
      if (module !== owner) return
      foreground = value
      if (!value && reservation?.taken == false) retireLocked()
    }
  }

  /** Only the registered, physical decor observer can admit a new reservation. */
  fun observeWindow(owner: Any, window: Any, observer: Any, focused: Boolean) {
    synchronized(lock) {
      if (module !== owner) return
      if (windowObserver !== observer && reservation?.taken == false) retireLocked()
      observedWindow = window
      windowObserver = observer
      windowFocused = focused
      if (!focused && reservation?.taken == false) retireLocked()
    }
  }

  fun setWindowFocused(owner: Any, observer: Any, focused: Boolean) {
    synchronized(lock) {
      if (module !== owner || windowObserver !== observer) return
      windowFocused = focused
      if (!focused && reservation?.taken == false) retireLocked()
    }
  }

  fun forgetWindow(owner: Any, observer: Any) {
    synchronized(lock) {
      if (module !== owner || windowObserver !== observer) return
      windowFocused = false
      observedWindow = null
      windowObserver = null
      if (reservation?.taken == false) retireLocked()
    }
  }

  /** A late destroy from a replaced module never clears the current one. */
  fun releaseModule(owner: Any) {
    synchronized(lock) {
      if (module !== owner) return
      retireLocked()
      reservation = null
      module = null
      observedWindow = null
      windowObserver = null
    }
  }

  /**
   * Reserves for the current live Home-installed module. Busy, invalid,
   * backgrounded or already-spent owners refuse. The unbound form exists only
   * for offline unit vectors that never bind a module.
   */
  fun reserve(
    owner: String, macId: String, revision: String, installed: Boolean,
    module: Any? = null, window: Any? = null,
  ): Boolean {
    if (!installed) return false
    if (!owner.matches(OWNER) || !macId.matches(MAC_ID) || !revision.matches(OPAQUE)) return false
    synchronized(lock) {
      if (filesOwner != null) return false
      if (module != null) {
        if (module !== this.module || !canClaimWindow(window)) return false
      } else if (this.module != null) {
        // A live module always names itself; never admit through an unbound call.
        return false
      }
      // Cancel is final for this owner, whatever reserved since.
      if (spentOwners.contains(owner)) return false
      val current = reservation
      if (current == null) {
        reservation = Reservation(owner, macId, revision, module)
        return true
      }
      if (current.module !== module) return false
      if (current.retired) {
        // A final owner never reserves again; a new owner replaces it.
        if (current.owner == owner) return false
        reservation = Reservation(owner, macId, revision, module)
        return true
      }
      if (current.owner == owner) return false
      if (!current.taken && current.cancelled) {
        reservation = Reservation(owner, macId, revision, module)
        return true
      }
      return false
    }
  }

  /**
   * Takes the exact reservation once and returns it as the caller's claim.
   * The claim is bound to the issuing module; a replaced module gets nothing.
   */
  fun claim(owner: String, macId: String, revision: String, module: Any?, window: Any? = null): Reservation? =
    synchronized(lock) { takeLocked(owner, macId, revision, module, window) }

  /** The unbound/legacy form used by offline vectors. */
  fun take(owner: String, macId: String, revision: String): Boolean =
    synchronized(lock) { takeLocked(owner, macId, revision, null, null) != null }

  private fun canClaimWindow(window: Any?): Boolean =
    foreground && windowFocused && (module == null || (window != null && window === observedWindow))

  private fun takeLocked(
    owner: String, macId: String, revision: String, module: Any?, window: Any?,
  ): Reservation? {
    if (!canClaimWindow(window)) return null
    val current = reservation ?: return null
    if (current.module !== module || this.module !== module) return null
    if (current.owner != owner || current.macId != macId || current.revision != revision) return null
    if (current.taken || current.cancelled || current.retired) return null
    current.taken = true
    return current
  }

  /**
   * The synchronous exit fence. Returns true when a started owner may still
   * hold native resources that the posted cleanup must close. Only the exact
   * issuing module may cancel its reservation.
   */
  fun cancel(owner: String, module: Any? = null): Boolean =
    cancelClaim(owner, module)?.taken == true

  fun cancelClaim(owner: String, module: Any?): Reservation? = synchronized(lock) {
    val current = reservation ?: return null
    if (current.owner != owner || current.module !== module || this.module !== module) return null
    current.cancelled = true
    spendLocked(owner)
    current
  }

  /** A native final state: this owner can never start again. */
  fun retire(owner: String, module: Any? = null) {
    synchronized(lock) {
      val current = reservation ?: return
      if (current.owner != owner || current.module !== module || this.module !== module) return
      current.retired = true
      spendLocked(owner)
    }
  }

  /** Retires exactly the claim this view holds, never a replacement. */
  fun retire(claim: Reservation) {
    synchronized(lock) {
      if (claim !== reservation) return
      claim.retired = true
      spendLocked(claim.owner)
    }
  }

  /**
   * Retires a reservation that was never taken, and only for the exact tuple
   * and module. A late view cleanup cannot reach a later reservation.
   */
  fun retirePending(owner: String, macId: String, revision: String, module: Any?): Boolean =
    synchronized(lock) {
      val current = reservation ?: return false
      if (current.taken) return false
      if (current.module !== module || this.module !== module) return false
      if (current.owner != owner || current.macId != macId || current.revision != revision) return false
      current.cancelled = true
      current.retired = true
      spendLocked(owner)
      true
    }

  /**
   * Whether this exact claim still owns the reservation, regardless of the
   * activity's foreground state. Output and attachment ownership use this;
   * start, input and key delivery use [isLive].
   */
  fun isHeld(claim: Reservation?): Boolean = synchronized(lock) { isHeldLocked(claim) }

  /** [isHeld] and the activity is foregrounded: the only state that may start or type. */
  fun isLive(claim: Reservation?): Boolean = synchronized(lock) {
    foreground && isHeldLocked(claim)
  }

  private fun isHeldLocked(claim: Reservation?): Boolean =
    claim != null && claim === reservation && claim.module === module &&
      !claim.cancelled && !claim.retired

  fun isLive(owner: String): Boolean = synchronized(lock) {
    if (!foreground || !windowFocused) return false
    val current = reservation ?: return false
    if (current.module !== module) return false
    current.owner == owner && !current.cancelled && !current.retired
  }

  /** Full reset for offline vectors and module invalidation. */
  fun invalidate() {
    synchronized(lock) {
      reservation = null
      module = null
      observedWindow = null
      windowObserver = null
      foreground = true
      windowFocused = true
      spentOwners.clear()
      filesOwner = null
      mirrorOwners.clear()
    }
  }

  // MARK: - The one Home route shared with Files

  /** A Mirror route is open: refused only while a Files owner holds the route. */
  fun noteMirror(id: String): Boolean = synchronized(lock) {
    if (filesOwner != null) return false
    mirrorOwners.add(id)
    true
  }

  fun forgetMirror(id: String) {
    synchronized(lock) { mirrorOwners.remove(id) }
  }

  /**
   * The exact Files owner. Null refuses; [filesBlocker] names who holds it.
   * Repeated calls from the same owner are the same admission.
   */
  fun reserveFiles(owner: String): Boolean = synchronized(lock) {
    if (filesOwner == owner) return true
    if (filesOwner != null || mirrorOwners.isNotEmpty()) return false
    val current = reservation
    if (current != null && !current.cancelled && !current.retired) return false
    filesOwner = owner
    true
  }

  /** Releases only the exact owner that holds it. */
  fun releaseFiles(owner: String) {
    synchronized(lock) { if (filesOwner == owner) filesOwner = null }
  }

  /** "mirror", "terminal" or null when nothing else holds the route. */
  fun filesBlocker(): String? = synchronized(lock) {
    when {
      mirrorOwners.isNotEmpty() -> "mirror"
      reservation?.let { !it.cancelled && !it.retired } == true -> "terminal"
      filesOwner != null -> "files"
      else -> null
    }
  }

  private fun retireLocked() {
    val current = reservation ?: return
    current.cancelled = true
    current.retired = true
    spendLocked(current.owner)
  }

  private fun spendLocked(owner: String) {
    spentOwners.add(owner)
  }
}
