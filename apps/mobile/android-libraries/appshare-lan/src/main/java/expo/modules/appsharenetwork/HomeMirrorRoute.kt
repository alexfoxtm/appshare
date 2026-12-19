package expo.modules.appsharenetwork

import android.net.ConnectivityManager
import android.net.nsd.NsdManager
import android.os.Build
import android.os.Handler
import expo.modules.appsharenetwork.HomeMirrorRoute.OpenError.Reason
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import sill.protocol.DeviceIdentity
import java.io.IOException
import java.net.Socket
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import javax.net.ssl.SSLSocket

/** Native-only source for Mirror's paired Home route. */
internal class HomeMirrorRoute internal constructor(
  private val store: LanOwnerSource,
  private val supported: () -> Boolean,
  private val startBrowse: () -> Browse,
  private val schedule: DeadlineScheduler = homeDeadline,
  private val nowNanos: () -> Long = System::nanoTime,
  private val fallback: HomePairedFallback? = null,
  private val identityIfPresent: () -> DeviceIdentity? = { null },
) {
  /** The caller supplies the runtime's own store and an identity reader that never creates keys. */
  internal constructor(
    connectivity: ConnectivityManager,
    nsd: NsdManager,
    handler: Handler,
    store: LanOwnerSource,
    identityIfPresent: () -> DeviceIdentity?,
    fallback: HomePairedFallback? = null,
    hostRoute: () -> EmulatorHostRoute.Route? = { null },
  ) : this(store, { AndroidLanBrowse.supportsAttribution(Build.VERSION.SDK_INT) }, {
    val browser = AndroidLanBrowse.Browser(
      connectivity, nsd, handler, store, wifiOnly = store is WifiHomeOwners, hostRoute = hostRoute,
    )
    browser.start()
    object : Browse {
      override fun snapshot(deliver: (List<Lease>) -> Unit) = browser.routeLeases { leases ->
        deliver(leases.map { lease ->
          Lease(lease.candidate.macID, lease.saved, lease::isCurrent, identity = lease) { isCurrent ->
            val attempt = AndroidLanSession.attempt(lease, isCurrent, identityIfPresent, wifiOnly = store is WifiHomeOwners)
            object : Attempt {
              override fun open() = attempt.open()
              override fun close() = attempt.close()
              override val path get() = attempt.path
            }
          }
        })
      }

      // Read on the handler-ordered snapshot path: a terminal platform state
      // can never yield a lease until the browser is restarted.
      override fun exhausted(): Boolean = when (browser.state) {
        AndroidLanBrowse.State.NETWORK_UNAVAILABLE,
        AndroidLanBrowse.State.LOCAL_DENIED,
        AndroidLanBrowse.State.PLATFORM_UNAVAILABLE -> true
        else -> false
      }

      override fun close() = browser.close()
    }
  }, identityIfPresent = identityIfPresent, fallback = fallback)

  class OpenError internal constructor(val reason: Reason) : IOException(reason.name) {
    enum class Reason { UNAVAILABLE, AMBIGUOUS, AUTHENTICATION_UNAVAILABLE, CANCELLED, TIMEOUT }
  }

  internal interface Browse : AutoCloseable {
    fun snapshot(deliver: (List<Lease>) -> Unit)

    /** True when the platform browse is terminally unavailable and no lease can arrive. */
    fun exhausted(): Boolean = false
  }

  internal class Lease(
    val candidateMacId: String,
    val saved: LanOwner,
    val isCurrent: () -> Boolean,
    val identity: Any = Any(),
    val attempt: (() -> Boolean) -> Attempt,
  )

  internal interface Attempt : AutoCloseable {
    fun open(): LanAuthenticatedSession

    /** Observed path facts; overlay unless a LAN attempt overrides it. */
    val path: HomePathFacts get() = HomePathFacts.OVERLAY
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
   * Capture the published saved owner at connect initiation, before dispatching [Ticket.open].
   * This reads memory only. Native composition prepares the shared store before installing the route.
   * Pass the original monotonic deadline and a fast connection-owner check that outlives the dial.
   */
  val requiresRevision get() = store is WifiHomeOwners

  /**
   * Best-effort admission fact for a retry after a transport loss: the exact
   * saved row and revision are still current. Reads memory only; a stale true
   * costs at most one bounded attempt. The retry dials LAN first, and only the
   * overlay fallback decides whether its engine is running.
   */
  fun canRetry(macId: String, revision: String?): Boolean {
    if (!supported()) return false
    val owner = store.currentOwners().singleOrNull { it.isCurrent && it.macID == macId } ?: return false
    val owners = store
    return if (owners is WifiHomeOwners) {
      val captured = revision ?: return false
      owners.lookup(macId, captured) === owner
    } else {
      revision == null
    }
  }

  fun captureTicket(macId: String, deadlineNanos: Long, revision: String? = null, isCurrent: () -> Boolean): Ticket {
    if (deadlineNanos - nowNanos() <= 0) throw OpenError(Reason.TIMEOUT)
    if (!checkOwner(isCurrent)) throw OpenError(Reason.CANCELLED)
    if (!supported()) throw OpenError(Reason.UNAVAILABLE)
    val saved = store.currentOwners().filter { it.isCurrent && it.macID == macId }
    if (saved.size > 1) throw OpenError(Reason.AMBIGUOUS)
    val owner = saved.singleOrNull() ?: throw OpenError(Reason.UNAVAILABLE)
    if (store is WifiHomeOwners) {
      if (revision == null || store.lookup(macId, revision) !== owner) throw OpenError(Reason.UNAVAILABLE)
    } else if (revision != null) throw OpenError(Reason.UNAVAILABLE)
    return Ticket(owner, deadlineNanos, isCurrent, revision)
  }

  class Link internal constructor(
    private val session: LanAuthenticatedSession,
    private val ticket: Ticket,
    private val pathToken: Long,
  ) : AutoCloseable {
    fun socketIfCurrent(): Socket? = session.socketIfCurrent()
    override fun close() {
      // Drop this exact path record before disposal can block: Mirror retires the
      // link without waiting for the abort, so a late clear would leave the
      // retired interface and addresses projected as current.
      HomePathStatus.clear(pathToken)
      ticket.close()
    }
  }

  private enum class Phase { NEW, OPENING, READY, CLOSED }

  inner class Ticket internal constructor(
    private val owner: LanOwner,
    private val deadlineNanos: Long,
    private val callerIsCurrent: () -> Boolean,
    private val revision: String?,
  ) : AutoCloseable {
    fun observeRevocation(retire: () -> Unit): () -> Unit =
      owner.observeRevocation(retire) ?: run { retire(); {} }

    fun removed() {
      (store as? WifiHomeOwners)?.removed(owner)
    }

    private val lock = Any()
    private val fallbackGeneration = fallback?.generation
    private val stopped = CompletableFuture<Reason>()
    private val disposed = CompletableFuture<Boolean>()
    @Volatile private var phase = Phase.NEW
    private var browse: Browse? = null
    private var attempt: Attempt? = null
    private var session: LanAuthenticatedSession? = null

    /** Run on I/O. Register [cancel] before dispatch and bound caller completion independently. */
    fun open(): Link {
      synchronized(lock) {
        if (phase == Phase.CLOSED) throw OpenError(stopped.join())
        check(phase == Phase.NEW)
        phase = Phase.OPENING
      }
      try {
        checkOpening()
        val remaining = deadlineNanos - nowNanos()
        if (remaining <= 0) throw OpenError(Reason.TIMEOUT)
        val timer = schedule.schedule(TimeUnit.NANOSECONDS.toMillis(remaining - 1) + 1) {
          retire(Reason.TIMEOUT, pendingOnly = true)?.let { abortExecutor.execute(it) }
        }
        try {
          return dial()
        } finally {
          timer.close()
        }
      } catch (failure: Exception) {
        retire(failureReason(failure))?.invoke()
        disposed.join()
        throw OpenError(stopped.join())
      }
    }

    private fun dial(): Link {
      val leasedBrowser = attachBrowse()
      val lease = try {
        selectLease(leasedBrowser)
      } catch (noLocalRoute: OpenError) {
        // The away fallback may start only when the browser saw nothing
        // usable. Ambiguity, revocation, cancellation and the deadline keep
        // their own reasons.
        if (noLocalRoute.reason != Reason.UNAVAILABLE) throw noLocalRoute
        null
      }
      if (lease == null) {
        // The fallback never browses: give the LAN browser back before dialing.
        releaseAttachedBrowse()
        return dialFallback()
      }
      checkOpening()
      val selected = lease.attempt {
        val current = phase
        (current == Phase.READY || (current == Phase.OPENING && deadlineNanos - nowNanos() > 0)) &&
          owner.isCurrent && checkOwner(callerIsCurrent)
      }
      return finish(claim(selected)) { authenticated ->
        val current = soleLease(leasedBrowser, deadlineNanos)
        if (current?.identity !== lease.identity || !lease.isCurrent() || authenticated.socketIfCurrent() == null) {
          throw OpenError(Reason.UNAVAILABLE)
        }
      }
    }

    private fun dialFallback(): Link {
      checkOpening()
      val paired = fallback ?: throw OpenError(Reason.UNAVAILABLE)
      val identity = identityIfPresent() ?: throw OpenError(Reason.AUTHENTICATION_UNAVAILABLE)
      val provider = try {
        paired.begin(owner, owner.fingerprint, owner.nodeID, identity, deadlineNanos, ::fallbackIsCurrent)
      } catch (_: Exception) {
        throw OpenError(Reason.UNAVAILABLE)
      }
      return finish(claim(FallbackAttempt(provider))) { authenticated ->
        if (!fallbackIsCurrent() || authenticated.socketIfCurrent() == null) {
          throw OpenError(Reason.UNAVAILABLE)
        }
      }
    }

    private fun claim(selected: Attempt): Attempt {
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
      return selected
    }

    private fun finish(selected: Attempt, verify: (LanAuthenticatedSession) -> Unit): Link {
      checkOpening()
      val openStarted = nowNanos()
      val authenticated = selected.open()
      // The session open is the measured round trip to the Mac: TCP connect
      // plus the pinned TLS handshake. It is not a ping and is not resampled.
      val openedMs = ((nowNanos() - openStarted) / 1_000_000).coerceAtLeast(0)
      val sessionAttached = synchronized(lock) {
        if (phase != Phase.OPENING) false else {
          session = authenticated
          attempt = null
          true
        }
      }
      if (!sessionAttached) {
        authenticated.close()
        throw OpenError(stopped.join())
      }
      verify(authenticated)
      checkOpening()
      synchronized(lock) {
        if (phase != Phase.OPENING) throw OpenError(stopped.join())
        if (deadlineNanos - nowNanos() <= 0) throw OpenError(Reason.TIMEOUT)
        if (!owner.isCurrent) throw OpenError(Reason.UNAVAILABLE)
        phase = Phase.READY
      }
      // The decision is final: publish exactly this path until its owner closes.
      val pathToken = HomePathStatus.begin(selected.path, fallback?.generation ?: 0L)
      // Only the local path dials the Mac itself over TLS/TCP; the overlay
      // socket is loopback to the engine, so its open time is not a Mac round trip.
      if (selected.path.kind == "local") {
        HomePathStatus.noteSample(pathToken, openedMs, "tcp", nowNanos())
      }
      return Link(authenticated, this, pathToken)
    }

    private fun fallbackIsCurrent(): Boolean = try {
      val state = phase
      (state == Phase.READY || (state == Phase.OPENING && deadlineNanos - nowNanos() > 0)) &&
        fallbackGeneration == fallback?.generation && owner.isCurrent && savedRevisionIsCurrent() &&
        checkOwner(callerIsCurrent)
    } catch (_: OpenError) {
      false
    }

    private fun savedRevisionIsCurrent(): Boolean {
      val owners = store
      if (owners !is WifiHomeOwners) return revision == null
      val captured = revision ?: return false
      return owners.lookup(owner.macID, captured) === owner
    }

    private inner class FallbackAttempt(
      private val provider: HomePairedFallback.Attempt,
    ) : Attempt {
      override fun open(): LanAuthenticatedSession {
        val paired = provider.open() ?: throw OpenError(Reason.UNAVAILABLE)
        return try {
          val socket = paired.socketIfCurrent() as? SSLSocket ?: throw OpenError(Reason.UNAVAILABLE)
          LanAuthenticatedSession(socket, {
            paired.socketIfCurrent() === socket && fallbackIsCurrent()
          }, paired::close)
        } catch (failure: Exception) {
          paired.close()
          throw failure
        }
      }

      override fun close() = provider.close()
    }

    private fun attachBrowse(): Browse {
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
      return leasedBrowser
    }

    private fun releaseAttachedBrowse() {
      val attached = synchronized(lock) {
        if (browse == null) false else {
          browse = null
          true
        }
      }
      if (attached) releaseBrowse()
    }

    private fun selectLease(leasedBrowser: Browse): Lease {
      val start = nowNanos()
      val window = if (fallback?.running == true) NETWORK_BROWSE_NANOS else BROWSE_WINDOW_NANOS
      val browseDeadline = start + minOf(deadlineNanos - start, window)
      while (true) {
        soleLease(leasedBrowser, browseDeadline)?.let { return it }
        // A terminal platform state can never produce a lease: leave at once
        // so the away fallback keeps the rest of Mirror's deadline.
        if (leasedBrowser.exhausted()) throw OpenError(Reason.UNAVAILABLE)
        // The browser only exposes snapshots. A cold browse may resolve after its first snapshot.
        try {
          stopped.get(minOf(browseDeadline - nowNanos(), SNAPSHOT_INTERVAL_NANOS), TimeUnit.NANOSECONDS)
        } catch (_: TimeoutException) {}
      }
    }

    // The browser exposes accepted rows on its attributed default network, not a complete discovery batch.
    private fun soleLease(leasedBrowser: Browse, snapshotDeadline: Long): Lease? {
      checkOpening()
      if (snapshotDeadline - nowNanos() <= 0) throw OpenError(Reason.UNAVAILABLE)
      val snapshot = CompletableFuture<List<Lease>>()
      leasedBrowser.snapshot { snapshot.complete(it) }
      try {
        CompletableFuture.anyOf(snapshot, stopped).get(snapshotDeadline - nowNanos(), TimeUnit.NANOSECONDS)
      } catch (_: TimeoutException) {
        checkOpening()
        throw OpenError(Reason.UNAVAILABLE)
      }
      checkOpening()
      if (snapshotDeadline - nowNanos() <= 0) throw OpenError(Reason.UNAVAILABLE)
      val matches = snapshot.join().filter {
        it.candidateMacId == owner.macID && it.saved === owner && it.isCurrent()
      }
      if (matches.size > 1) throw OpenError(Reason.AMBIGUOUS)
      return matches.singleOrNull()
    }

    private fun checkOpening() {
      if (phase == Phase.CLOSED) throw OpenError(stopped.join())
      if (deadlineNanos - nowNanos() <= 0) throw OpenError(Reason.TIMEOUT)
      if (!checkOwner(callerIsCurrent)) throw OpenError(Reason.CANCELLED)
      if (!owner.isCurrent) throw OpenError(Reason.UNAVAILABLE)
    }

    private fun failureReason(failure: Exception): Reason {
      if (phase == Phase.CLOSED) return stopped.join()
      if (deadlineNanos - nowNanos() <= 0) return Reason.TIMEOUT
      if (failure is OpenError) return failure.reason
      return try {
        if (!checkOwner(callerIsCurrent)) return Reason.CANCELLED
        when ((failure as? LanSessionOpenError)?.reason) {
          LanSessionOpenError.Reason.TIMEOUT -> Reason.TIMEOUT
          LanSessionOpenError.Reason.IDENTITY_UNAVAILABLE, LanSessionOpenError.Reason.PIN,
          LanSessionOpenError.Reason.ALPN -> Reason.AUTHENTICATION_UNAVAILABLE
          else -> Reason.UNAVAILABLE
        }
      } catch (error: OpenError) {
        error.reason
      }
    }

    /** Fence delivery immediately and dispatch disposal independently of the caller and open worker. */
    fun cancel() {
      retire(Reason.CANCELLED)?.let { abortExecutor.execute(it) }
    }

    /** Join disposal of attached resources. An uncooperative open may still unwind later. */
    override fun close() {
      retire(Reason.CANCELLED)?.invoke()
      if (!disposed.join()) throw OpenError(Reason.UNAVAILABLE)
    }

    // Claim ownership under the lock. Abort may wait on the native socket provider.
    private fun retire(reason: Reason, pendingOnly: Boolean = false): (() -> Unit)? {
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
        val released = try {
          try {
            resource?.close()
          } finally {
            if (hadBrowse) releaseBrowse()
          }
          true
        } catch (_: Exception) {
          false
        }
        disposed.complete(released)
      }
    }
  }

  companion object {
    internal suspend fun prepare(sdk: Int, create: () -> HomeMirrorRoute?): HomeMirrorRoute? {
      if (!AndroidLanBrowse.supportsAttribution(sdk)) return null
      return withContext(Dispatchers.IO) {
        create()?.also { it.store.refreshOwners() }
      }
    }

    private fun checkOwner(isCurrent: () -> Boolean): Boolean = try {
      isCurrent()
    } catch (_: Exception) {
      throw OpenError(Reason.UNAVAILABLE)
    }

    private val BROWSE_WINDOW_NANOS = TimeUnit.SECONDS.toNanos(5)
    private val NETWORK_BROWSE_NANOS = TimeUnit.SECONDS.toNanos(3)
    private val SNAPSHOT_INTERVAL_NANOS = TimeUnit.MILLISECONDS.toNanos(250)
    // The pinned opener has its own timer. Its abort must not delay the Mirror deadline.
    private val timer = ScheduledThreadPoolExecutor(1) { task ->
      Thread(task, "appshare-home-route-deadline").apply { isDaemon = true }
    }.apply { removeOnCancelPolicy = true }
    private val homeDeadline = DeadlineScheduler { millis, task ->
      val scheduled = timer.schedule(Runnable(task), millis, TimeUnit.MILLISECONDS)
      AutoCloseable { scheduled.cancel(false) }
    }
    private val abortExecutor = Executors.newCachedThreadPool { task ->
      Thread(task, "appshare-home-route-abort").apply { isDaemon = true }
    }
  }
}
