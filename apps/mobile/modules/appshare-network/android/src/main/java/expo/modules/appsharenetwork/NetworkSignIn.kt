package expo.modules.appsharenetwork

import sill.protocol.OfficialLogin

/** The engine operations the native sign-in driver needs; implemented by [NetworkRuntime]. */
internal interface SignInEngine {
  fun signInStatus(): SignInStatus

  /** Explicit user Start: brings the embedded node up, restoring once when authorized. */
  fun signInStart(onChecked: () -> Unit): Boolean

  /** Stops the node and keeps the saved account (the Stop half of a reset). */
  fun signInStop(): Boolean

  /** Asks for the engine's one-shot login URL on the current login attempt. */
  fun signInLogin(): Long?
  fun loginCurrent(ticket: Long): Boolean
}

internal data class SignInStatus(
  val state: String,
  val account: String?,
  val accountSaved: Boolean?,
)

/**
 * Threading, foreground, clock and browser seams. The Android host lives in
 * NetworkRuntime.kt; tests use a manual host.
 */
internal interface SignInHost {
  fun now(): Long

  /** Whether the app can act for the person right now (activity resumed). */
  fun isForeground(): Boolean

  /** Observes leaving the foreground until the returned handle is closed. */
  fun watchForeground(onLeave: () -> Unit): AutoCloseable

  /** One-shot delayed task. */
  fun schedule(delayMs: Long, task: () -> Unit): AutoCloseable

  /** Serial execution for the driver's engine steps. */
  fun serial(task: () -> Unit)

  /** Opens the already-verified login URL; reports whether the browser launched. */
  fun openBrowser(url: String, commit: () -> Boolean, result: (Boolean) -> Unit)
}

/**
 * Native-owned interactive sign-in, the Android half of Apple's
 * `NetworkSignIn`.
 *
 * JavaScript names one opaque request id and gets only `{ok:true,phase}` or
 * `{ok:false,error}`. The login URL stays in this driver, is verified again
 * right before the single browser handoff, and is dropped when the attempt
 * settles: it never enters a reply, storage or a log.
 *
 * One attempt is live at a time. A cancel is remembered before admission, so
 * a synchronous cancel that wins the race against its asynchronous begin
 * refuses the later start. An absolute 30 s deadline covers queueing, start,
 * login and the handoff. Every delayed step is one-shot and re-checks that its
 * exact attempt is still live, so a late timer can never answer a successor.
 */
internal class NetworkSignIn(private val engine: SignInEngine) {
  private class Attempt(
    val id: String,
    val owner: Any,
    val host: SignInHost,
    val deadline: Long,
    val active: () -> Boolean,
    val reply: (Map<String, Any?>) -> Unit,
  ) {
    var handedOff = false
    var url: String? = null
    var watcher: AutoCloseable? = null
    var loginTicket: Long? = null
    var saved = false
  }

  private val lock = Any()
  private var live: Attempt? = null

  // Remember an early cancellation even if later presses overtake its async admission.
  private val retired = mutableSetOf<String>()
  private var resetting = false

  /**
   * Admits one attempt. [active] is the owning module's liveness, checked under
   * the same lock as admission so a module destroyed first can never be
   * followed by a late start; the owner's later [cancelAll] takes any attempt
   * that was admitted first.
   */
  fun begin(
    requestId: String,
    owner: Any,
    host: SignInHost,
    active: () -> Boolean,
    reply: (Map<String, Any?>) -> Unit,
  ) {
    if (!isValidRequestId(requestId)) return reply(failure(INVALID_REQUEST))
    val attempt = Attempt(requestId, owner, host, host.now() + DEADLINE_MS, active, reply)
    val refused = synchronized(lock) {
      when {
        !retired.add(requestId) -> phase(CANCELLED)
        resetting || live != null -> failure(BUSY)
        !active() -> phase(CANCELLED)
        else -> {
          live = attempt
          null
        }
      }
    }
    if (refused != null) return reply(refused)
    val watcher = try {
      host.watchForeground { leftForeground(attempt) }
    } catch (_: Exception) {
      null
    }
    // A cancel may have won while the watch was being installed; the attempt
    // owns the handle only if it is still live, otherwise close it here.
    val owned = synchronized(lock) {
      if (live === attempt) {
        attempt.watcher = watcher
        true
      } else {
        false
      }
    }
    if (!owned) {
      try {
        watcher?.close()
      } catch (_: Exception) {
      }
    }
    if (!owned) return
    host.schedule(DEADLINE_MS) { settle(attempt, phase(WAITING)) }
    host.serial { start(attempt) }
  }

  /** Synchronous cancel for exactly this request, before or after admission. */
  fun cancel(requestId: String) {
    if (!isValidRequestId(requestId)) return
    val old = synchronized(lock) {
      retired.add(requestId)
      val current = live ?: return
      if (current.id != requestId || current.handedOff) return
      takeLocked()
    }
    old?.let { retire(it, phase(CANCELLED)) }
  }

  /** Module loss: ends only the attempt owned by [owner]. */
  fun cancelAll(owner: Any) {
    val old = synchronized(lock) {
      val current = live ?: return
      if (current.owner !== owner) return
      takeLocked()
    }
    old?.let { retire(it, phase(CANCELLED)) }
  }

  /**
   * The engine's verified login URL for the live attempt. Stored only while
   * this attempt still owns the login and has not handed off; the observe
   * step performs the single handoff.
   */
  fun onLoginUrl(url: String, ticket: Long) {
    if (!OfficialLogin.allows(url)) return
    synchronized(lock) {
      val current = live ?: return
      if (current.handedOff || current.loginTicket != ticket || current.url != null) return
      current.url = url
    }
  }

  /**
   * Stop and Sign out join the engine only after retiring the live attempt.
   * Null while another reset owns the engine; the caller answers `busy`.
   */
  fun beginReset(): AutoCloseable? {
    val old = synchronized(lock) {
      if (resetting) return null
      resetting = true
      takeLocked()
    }
    old?.let { retire(it, phase(CANCELLED)) }
    return AutoCloseable { synchronized(lock) { resetting = false } }
  }

  private fun start(attempt: Attempt) {
    if (!current(attempt)) return
    if (!attempt.host.isForeground()) return settle(attempt, phase(BACKGROUNDED))
    val initial = try {
      engine.signInStatus()
    } catch (_: Exception) {
      return settle(attempt, failure(ENGINE_ERROR))
    }
    if (!current(attempt)) return
    when (initial.state) {
      RUNNING -> return settle(attempt, phase(CONNECTED))
      NEEDS_APPROVAL -> return settle(attempt, phase(WAITING))
      // A failed embedded node cannot start again until that node has stopped.
      ERROR -> {
        if (!synchronized(lock) { current(attempt) && engine.signInStop() }) return settle(attempt, failure(START_FAILED))
        if (!current(attempt)) return
      }
    }
    attempt.saved = initial.state != NEEDS_LOGIN && hasAccount(initial)
    // Only judge stopped/error after this queued start has actually run.
    val submitted = synchronized(lock) {
      current(attempt) && engine.signInStart { attempt.host.serial { observe(attempt) } }
    }
    if (!submitted) settle(attempt, failure(START_FAILED))
  }

  private fun observe(attempt: Attempt) {
    if (!current(attempt)) return
    if (!attempt.host.isForeground()) return settle(attempt, phase(BACKGROUNDED))
    val status = try {
      engine.signInStatus()
    } catch (_: Exception) {
      return settle(attempt, failure(ENGINE_ERROR))
    }
    if (!current(attempt)) return
    val known = attempt.saved || (status.state != NEEDS_LOGIN && hasAccount(status))
    val ticket = attempt.loginTicket
    when (status.state) {
      RUNNING -> return settle(attempt, phase(CONNECTED))
      NEEDS_APPROVAL -> return settle(attempt, phase(WAITING))
      STOPPED -> return settle(attempt, failure(if (ticket == null) START_FAILED else LOGIN_FAILED))
      STARTING, NEEDS_LOGIN -> {
        if (ticket != null) {
          if (!engine.loginCurrent(ticket)) {
            // An engine success also retires the ticket. Prefer its terminal state.
            val final = runCatching { engine.signInStatus() }.getOrNull()
            return settle(attempt, when (final?.state) {
              RUNNING -> phase(CONNECTED)
              NEEDS_APPROVAL -> phase(WAITING)
              else -> failure(LOGIN_FAILED)
            })
          }
          val url = synchronized(lock) { attempt.url }
          if (url != null) return handOff(attempt, url)
        } else if (status.state == NEEDS_LOGIN) {
          if (known) return settle(attempt, phase(WAITING))
          val submitted = synchronized(lock) {
            if (!current(attempt)) return
            attempt.loginTicket = engine.signInLogin()
            attempt.loginTicket != null
          }
          if (!submitted) return settle(attempt, failure(LOGIN_FAILED))
        }
      }
      else -> return settle(attempt, failure(ENGINE_ERROR))
    }
    if (current(attempt)) attempt.host.schedule(POLL_MS) { observe(attempt) }
  }

  private fun handOff(attempt: Attempt, url: String) {
    if (!OfficialLogin.allows(url)) return settle(attempt, failure(INVALID_LOGIN_URL))
    if (!attempt.host.isForeground()) return settle(attempt, phase(BACKGROUNDED))
    attempt.host.openBrowser(url, commit = {
      synchronized(lock) {
        if (!current(attempt) || !attempt.host.isForeground() ||
          attempt.loginTicket?.let(engine::loginCurrent) != true) false
        else {
          attempt.handedOff = true
          true
        }
      }
    }) { opened ->
      settle(attempt, if (opened) phase(OPENED) else failure(BROWSER_UNAVAILABLE))
    }
  }

  private fun leftForeground(attempt: Attempt) {
    val old = synchronized(lock) {
      if (live === attempt && !attempt.handedOff) takeLocked() else null
    }
    // The browser handoff deliberately backgrounds the app: only a pre-handoff
    // attempt is cancelled here.
    old?.let { retire(it, phase(BACKGROUNDED)) }
  }

  private fun settle(attempt: Attempt, reply: Map<String, Any?>) {
    val old = synchronized(lock) { if (live === attempt) takeLocked() else null }
    old?.let { retire(it, reply) }
  }

  private fun current(attempt: Attempt): Boolean = synchronized(lock) {
    live === attempt && attempt.active() && !attempt.handedOff && attempt.host.now() < attempt.deadline
  }

  private fun takeLocked(): Attempt? = live.also { live = null }

  /** Drops the URL, closes the foreground watch and answers exactly once. */
  private fun retire(attempt: Attempt, reply: Map<String, Any?>) {
    val watcher = attempt.watcher
    attempt.watcher = null
    attempt.url = null
    try {
      watcher?.close()
    } catch (_: Exception) {
    }
    attempt.reply(reply)
  }

  private fun hasAccount(status: SignInStatus): Boolean =
    status.accountSaved == true || !status.account.isNullOrEmpty()

  companion object {
    /** The one absolute bound for the whole attempt. */
    const val DEADLINE_MS = 30_000L
    private const val POLL_MS = 1_000L

    private const val RUNNING = "running"
    private const val STARTING = "starting"
    private const val STOPPED = "stopped"
    private const val NEEDS_LOGIN = "needsLogin"
    private const val NEEDS_APPROVAL = "needsApproval"
    private const val ERROR = "error"

    const val CONNECTED = "connected"
    const val OPENED = "opened"
    const val WAITING = "waiting"
    const val CANCELLED = "cancelled"
    const val BACKGROUNDED = "backgrounded"

    const val INVALID_REQUEST = "invalid-request"
    const val BUSY = "busy"
    const val ENGINE_ERROR = "engine-error"
    const val START_FAILED = "start-failed"
    const val LOGIN_FAILED = "login-failed"
    const val INVALID_LOGIN_URL = "invalid-login-url"
    const val BROWSER_UNAVAILABLE = "browser-unavailable"

    /** The Apple rule: 1...64 bytes of `[A-Za-z0-9_-]`; ASCII makes length equal bytes. */
    fun isValidRequestId(id: String): Boolean =
      id.isNotEmpty() && id.length <= 64 && id.all {
        it in '0'..'9' || it in 'A'..'Z' || it in 'a'..'z' || it == '-' || it == '_'
      }

    fun phase(value: String): Map<String, Any?> = linkedMapOf("ok" to true, "phase" to value)

    fun failure(code: String): Map<String, Any?> = linkedMapOf("ok" to false, "error" to code)
  }
}
