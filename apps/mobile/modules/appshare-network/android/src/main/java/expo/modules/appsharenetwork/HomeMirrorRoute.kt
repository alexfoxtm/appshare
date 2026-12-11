package expo.modules.appsharenetwork

import android.net.ConnectivityManager
import android.net.nsd.NsdManager
import android.os.Build
import android.os.Handler
import sill.protocol.DeviceIdentity
import sill.protocol.PairedMac
import java.io.IOException
import java.net.Socket
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException

/** Native-only source for Mirror's paired Home route. */
class HomeMirrorRoute internal constructor(
  private val store: PairedMacs,
  private val supported: () -> Boolean,
  private val startBrowse: () -> Browse,
  private val schedule: DeadlineScheduler = homeDeadline,
  private val nowNanos: () -> Long = System::nanoTime,
) {
  /** The caller supplies the runtime's own store and an identity reader that never creates keys. */
  constructor(
    connectivity: ConnectivityManager,
    nsd: NsdManager,
    handler: Handler,
    store: PairedMacs,
    identityIfPresent: () -> DeviceIdentity?,
  ) : this(store, { AndroidLanBrowse.supportsAttribution(Build.VERSION.SDK_INT) }, {
    val browser = AndroidLanBrowse.Browser(connectivity, nsd, handler, store)
    browser.start()
    object : Browse {
      override fun snapshot(deliver: (List<Lease>) -> Unit) = browser.routeLeases { leases ->
        deliver(leases.map { lease ->
          Lease(lease.candidate.macID, lease.saved, lease::isCurrent) { isCurrent ->
            val attempt = AndroidLanSession.attempt(lease, isCurrent, identityIfPresent)
            object : Attempt {
              override fun open() = attempt.open()
              override fun close() = attempt.close()
            }
          }
        })
      }

      override fun close() = browser.close()
    }
  })

  class OpenError internal constructor(val reason: Reason) : IOException(reason.name) {
    enum class Reason { UNAVAILABLE, AMBIGUOUS, CANCELLED, TIMEOUT }
  }

  internal interface Browse : AutoCloseable {
    fun snapshot(deliver: (List<Lease>) -> Unit)
  }

  internal class Lease(
    val candidateMacId: String,
    val saved: PairedMac,
    val isCurrent: () -> Boolean,
    val attempt: (() -> Boolean) -> Attempt,
  )

  internal interface Attempt : AutoCloseable {
    fun open(): LanAuthenticatedSession
  }

  private val browseLock = Any()
  private var browser: Browse? = null
  private var browserUsers = 0

  private fun acquireBrowse(): Browse = synchronized(browseLock) {
    val active = browser ?: startBrowse().also { browser = it }
    browserUsers += 1
    active
  }

  private fun releaseBrowse() {
    synchronized(browseLock) {
      browserUsers -= 1
      if (browserUsers == 0) {
        val retired = browser
        browser = null
        retired?.close()
      }
    }
  }

  /**
   * Register cancellation on this ticket before dispatching [Ticket.open] to an I/O worker.
   * Use the transport's original monotonic deadline. The owner check must be fast and thread-safe.
   */
  fun ticket(macId: String, deadlineNanos: Long, isCurrent: () -> Boolean): Ticket =
    Ticket(macId, deadlineNanos, isCurrent)

  class Link internal constructor(
    private val session: LanAuthenticatedSession,
    private val ticket: Ticket,
  ) : AutoCloseable {
    fun socketIfCurrent(): Socket? = session.socketIfCurrent()
    override fun close() = ticket.close()
  }

  private enum class Phase { NEW, OPENING, READY, CLOSED }

  inner class Ticket internal constructor(
    private val macId: String,
    private val deadlineNanos: Long,
    private val callerIsCurrent: () -> Boolean,
  ) : AutoCloseable {
    private val lock = Any()
    private val stopped = CompletableFuture<OpenError.Reason>()
    private val disposed = CompletableFuture<Unit>()
    @Volatile private var phase = Phase.NEW
    private var browse: Browse? = null
    private var attempt: Attempt? = null
    private var session: LanAuthenticatedSession? = null

    /** May block in platform I/O. Close the ticket on cancellation, including before open starts. */
    fun open(): Link {
      synchronized(lock) {
        if (phase == Phase.CLOSED) throw OpenError(stopped.join())
        check(phase == Phase.NEW)
        phase = Phase.OPENING
      }
      try {
        checkOpening()
        if (!supported()) throw OpenError(OpenError.Reason.UNAVAILABLE)
        val remaining = deadlineNanos - nowNanos()
        if (remaining <= 0) throw OpenError(OpenError.Reason.TIMEOUT)
        val timer = schedule.schedule(TimeUnit.NANOSECONDS.toMillis(remaining - 1) + 1) {
          retire(OpenError.Reason.TIMEOUT, pendingOnly = true)?.let { deadlineAbort.execute(it) }
        }
        try {
          return dial()
        } finally {
          timer.close()
        }
      } catch (failure: Exception) {
        val reason = (failure as? OpenError)?.reason ?: OpenError.Reason.CANCELLED
        val dispose = retire(reason)
        if (dispose != null) {
          dispose()
          throw failure
        }
        disposed.join()
        throw OpenError(stopped.join())
      }
    }

    private fun dial(): Link {
      store.refreshAuthorizations()
      val saved = store.currentAuthorizations().filter { it.isCurrent && it.record.macID == macId }
      if (saved.size > 1) throw OpenError(OpenError.Reason.AMBIGUOUS)
      val owner = saved.singleOrNull() ?: throw OpenError(OpenError.Reason.UNAVAILABLE)
      val lease = selectLease(owner)
      checkOpening()
      val selected = lease.attempt {
        val current = phase
        (current == Phase.READY || (current == Phase.OPENING && deadlineNanos - nowNanos() > 0)) &&
          owner.isCurrent && callerIsCurrent()
      }
      val attached = synchronized(lock) {
        if (phase != Phase.OPENING) false else {
          attempt = selected
          true
        }
      }
      if (!attached) {
        selected.close()
        throw OpenError(stopped.join())
      }
      checkOpening()
      val authenticated = selected.open()
      var handedOff = false
      try {
        if (authenticated.socketIfCurrent() == null) throw OpenError(OpenError.Reason.UNAVAILABLE)
        checkOpening()
        synchronized(lock) {
          if (phase != Phase.OPENING) throw OpenError(stopped.join())
          if (deadlineNanos - nowNanos() <= 0) throw OpenError(OpenError.Reason.TIMEOUT)
          session = authenticated
          phase = Phase.READY
          handedOff = true
        }
        return Link(authenticated, this)
      } finally {
        if (!handedOff) authenticated.close()
      }
    }

    private fun selectLease(owner: PairedMacs.Authorization): Lease {
      checkOpening()
      val leasedBrowser = acquireBrowse()
      val attached = synchronized(lock) {
        if (phase != Phase.OPENING) false else {
          browse = leasedBrowser
          true
        }
      }
      if (!attached) {
        releaseBrowse()
        throw OpenError(stopped.join())
      }
      val start = nowNanos()
      val browseDeadline = start + minOf(deadlineNanos - start, BROWSE_WINDOW_NANOS)
      val record = owner.record
      while (true) {
        checkOpening()
        if (!owner.isCurrent) throw OpenError(OpenError.Reason.UNAVAILABLE)
        val remaining = browseDeadline - nowNanos()
        if (remaining <= 0) throw OpenError(OpenError.Reason.UNAVAILABLE)
        val snapshot = CompletableFuture<List<Lease>>()
        leasedBrowser.snapshot { snapshot.complete(it) }
        try {
          CompletableFuture.anyOf(snapshot, stopped).get(remaining, TimeUnit.NANOSECONDS)
        } catch (_: TimeoutException) {
          checkOpening()
          throw OpenError(OpenError.Reason.UNAVAILABLE)
        }
        checkOpening()
        val matches = snapshot.join().filter {
          it.candidateMacId == macId && it.saved.exactlyMatches(record) && it.isCurrent() && owner.isCurrent
        }
        if (matches.size > 1) throw OpenError(OpenError.Reason.AMBIGUOUS)
        matches.singleOrNull()?.let { return it }
        // The browser only exposes snapshots. A cold browse may resolve after its first snapshot.
        try {
          stopped.get(minOf(browseDeadline - nowNanos(), SNAPSHOT_INTERVAL_NANOS), TimeUnit.NANOSECONDS)
        } catch (_: TimeoutException) {}
      }
    }

    private fun checkOpening() {
      if (phase == Phase.CLOSED) throw OpenError(stopped.join())
      if (deadlineNanos - nowNanos() <= 0) throw OpenError(OpenError.Reason.TIMEOUT)
      if (!callerIsCurrent()) throw OpenError(OpenError.Reason.CANCELLED)
    }

    override fun close() {
      retire(OpenError.Reason.CANCELLED)?.invoke()
      disposed.join()
    }

    // Claim ownership under the lock. Abort may wait on the native socket provider.
    private fun retire(reason: OpenError.Reason, pendingOnly: Boolean = false): (() -> Unit)? {
      val (resource, hadBrowse) = synchronized(lock) {
        if (phase == Phase.CLOSED || (pendingOnly && phase != Phase.OPENING)) return null
        phase = Phase.CLOSED
        stopped.complete(reason)
        val owned = (session ?: attempt) to (browse != null)
        session = null
        attempt = null
        browse = null
        owned
      }
      return {
        try {
          resource?.close()
        } finally {
          try {
            if (hadBrowse) releaseBrowse()
          } finally {
            disposed.complete(Unit)
          }
        }
      }
    }
  }

  private companion object {
    val BROWSE_WINDOW_NANOS = TimeUnit.SECONDS.toNanos(5)
    val SNAPSHOT_INTERVAL_NANOS = TimeUnit.MILLISECONDS.toNanos(250)
    // The pinned opener has its own timer. Its abort must not delay the Mirror deadline.
    val timer = ScheduledThreadPoolExecutor(1) { task ->
      Thread(task, "appshare-home-route-deadline").apply { isDaemon = true }
    }.apply { removeOnCancelPolicy = true }
    val homeDeadline = DeadlineScheduler { millis, task ->
      val scheduled = timer.schedule(Runnable(task), millis, TimeUnit.MILLISECONDS)
      AutoCloseable { scheduled.cancel(false) }
    }
    val deadlineAbort = Executors.newCachedThreadPool { task ->
      Thread(task, "appshare-home-route-abort").apply { isDaemon = true }
    }
  }
}
