package expo.modules.appsharemirror

import android.content.Context
import android.os.Build
import java.net.Socket
import java.net.SocketTimeoutException
import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.launch

/** One native session and picture binding, shared by the module and its views. */
object MirrorSessionStore {
  private val registry = MirrorSessionRegistry()
  private val main = CoroutineScope(Dispatchers.Main)
  internal val lifetime = MirrorModuleLifetime(retireFocus = { focus ->
    main.launch { registry.existing()?.retireRouteFocus(focus) }
  }) { foreground, reason ->
    main.launch { registry.existing()?.disconnectForeground(foreground, reason) }
  }

  fun beginHomeComposition(): HomeClaim? = registry.beginHomeComposition()

  suspend fun awaitHomeSettled() = registry.awaitHomeSettled()

  /** The installed Home source, if native composition installed one. */
  internal fun homeSource(): MirrorHomeRouteSource? = registry.homeSource()

  internal fun get(context: Context): MirrorSession =
    registry.get { source -> MirrorHomeBinding.createSession(context, source) }

  internal fun existing(): MirrorSession? = registry.existing()

  class HomeClaim internal constructor(private val registry: MirrorSessionRegistry) {
    fun install(source: MirrorHomeRouteSource): Boolean = registry.settle(this, source)

    fun decline() {
      registry.settle(this, null)
    }
  }
}

internal class MirrorSessionRegistry {
  private var claim: MirrorSessionStore.HomeClaim? = null
  private val homeSettled = CompletableDeferred<Unit>()
  private var source: MirrorHomeRouteSource? = null
  private var sessionStarted = false
  private var session: MirrorSession? = null

  @Synchronized
  fun beginHomeComposition(): MirrorSessionStore.HomeClaim? {
    if (claim != null || sessionStarted) return null
    return MirrorSessionStore.HomeClaim(this).also { claim = it }
  }

  @Synchronized
  fun settle(owner: MirrorSessionStore.HomeClaim, source: MirrorHomeRouteSource?): Boolean {
    if (claim !== owner || homeSettled.isCompleted || sessionStarted) return false
    this.source = source
    homeSettled.complete(Unit)
    return true
  }

  suspend fun awaitHomeSettled() {
    if (synchronized(this) { claim != null }) homeSettled.await()
  }

  @Synchronized
  fun homeSource(): MirrorHomeRouteSource? = source

  @Synchronized
  fun get(createSession: (MirrorHomeRouteSource?) -> MirrorSession): MirrorSession {
    session?.let { return it }
    sessionStarted = true
    return try {
      createSession(source).also { session = it }
    } finally {
      homeSettled.complete(Unit)
    }
  }

  @Synchronized
  fun existing(): MirrorSession? = session
}

/** Installed by native composition using the runtime's shared, already loaded saved store. */
fun interface MirrorHomeRouteSource {
  /** Capture the published authorization synchronously. This must do no I/O. */
  fun captureTicket(macId: String, revision: String?, deadlineNanos: Long, isCurrent: () -> Boolean): Ticket
  fun captureTicket(macId: String, deadlineNanos: Long, isCurrent: () -> Boolean) =
    captureTicket(macId, null, deadlineNanos, isCurrent)
  /**
   * Best-effort admission fact for a retry after a transport loss: the exact
   * saved row and revision are still current. A stale true costs at most one
   * bounded attempt; the retry dials LAN first and the overlay fallback
   * decides for itself whether its engine runs.
   */
  fun canRetry(macId: String, revision: String?): Boolean = false
  val requiresRevision: Boolean get() = false

  interface Ticket {
    fun removed() {}
    fun observeRevocation(retire: () -> Unit): () -> Unit = {}
    /** Open on I/O and dispose partial resources on failure. */
    fun open(): Link

    /** Fence this ticket synchronously and dispatch any blocking disposal. */
    fun cancel()
  }

  interface Link : AutoCloseable {
    /** Borrow on I/O. The link retains ownership until close. */
    fun socketIfCurrent(): Socket?
  }

  enum class Reason { UNAVAILABLE, AMBIGUOUS, AUTHENTICATION_UNAVAILABLE, CANCELLED, TIMEOUT }
  class OpenError(val reason: Reason) : Exception()
}

internal object MirrorHomeBinding {
  @Suppress("DEPRECATION") // This overload is also available before API 33.
  fun createSession(context: Context, source: MirrorHomeRouteSource?): MirrorSession {
    if (source == null || Build.VERSION.SDK_INT < 34 || !MirrorLiveActivation.enabled(context)) {
      return MirrorSession()
    }
    val info = try {
      context.packageManager.getPackageInfo(context.packageName, 0)
    } catch (_: Exception) {
      return MirrorSession()
    }
    return createSession(true, info.versionName, info.longVersionCode, Build.MODEL, source) { MirrorHevcDecoder() }
      .also { it.audioDevice = AndroidMirrorAudio(context.applicationContext) }
  }

  internal fun <D> createSession(
    enabled: Boolean,
    version: String?,
    build: Long,
    device: String,
    source: MirrorHomeRouteSource?,
    openTimeoutMillis: Long = 8_000,
    makeDecoder: () -> D,
  ): MirrorSession where D : MirrorSink, D : MirrorFrameDecoder {
    if (!enabled || source == null || version.isNullOrBlank() || build <= 0) return MirrorSession()
    val decoder = makeDecoder()
    val session = MirrorSession(decoder)
    val binding = MirrorPictureBinding(session, decoder)
    val homeTransport = MirrorHomeTransport(
      source, MirrorNegotiatedHello(
        version, build.toString(), 1, device,
        // Only a revision-bound Home route can prove the selected Mac; a
        // revisionless source never advertises control.
        mirrorControlConsent = MirrorControlConsent.VERSION.takeIf { source.requiresRevision },
        // The version 2 window shape rides only the exact marked Hello.
        singleWindow = if (source.requiresRevision) 2 else 1,
      ), binding.pictureSink, openTimeoutMillis,
    )
    session.homeTransport = homeTransport
    session.canReconnect = homeTransport::canRetry
    return session
  }
}

internal class MirrorHomeTransport(
  private val source: MirrorHomeRouteSource,
  private val hello: MirrorNegotiatedHello,
  private val pictureSink: MirrorLivePictureSink,
  private val openTimeoutMillis: Long,
) {
  val requiresRevision get() = source.requiresRevision
  val singleWindowVersion get() = hello.singleWindow

  /** The route's own admission preflight; see [MirrorHomeRouteSource.canRetry]. */
  fun canRetry(macId: String, revision: String?): Boolean = source.canRetry(macId, revision)

  fun capture(macId: String, revision: String?, owner: Int, isCurrent: () -> Boolean): MirrorHomeOpen {
    val deadline = System.nanoTime() + openTimeoutMillis * 1_000_000
    val ticket = homeRouteCall { source.captureTicket(macId, revision, deadline, isCurrent) }
    return MirrorHomeOpen(macId, owner, ticket, deadline, isCurrent, hello, pictureSink)
  }
}

internal class MirrorHomeOpen(
  private val macId: String,
  private val owner: Int,
  val ticket: MirrorHomeRouteSource.Ticket,
  private val deadline: Long,
  private val isCurrent: () -> Boolean,
  hello: MirrorNegotiatedHello,
  pictureSink: MirrorLivePictureSink? = null,
  channel: MirrorLiveChannel = MirrorLiveChannel.MIRROR,
) {
  // Exactly one path takes the pending ticket: retirement or transfer into the borrowed socket.
  private val pending = AtomicReference<MirrorHomeRouteSource.Ticket?>(ticket)
  private val transport = MirrorLiveTransport(
    { _, originalDeadline -> borrow(originalDeadline) }, hello, pictureSink, channel = channel,
  )

  suspend fun open(
    onMessage: suspend (MirrorInbound) -> Unit, onClose: suspend (MirrorGoodbye) -> Unit,
  ): MirrorLink = try {
    transport.openBefore(macId, owner, deadline, ::cancel, onMessage, onClose)
  } catch (failure: Exception) {
    throw when (failure) {
      is TimeoutCancellationException, is SocketTimeoutException -> homeError(MirrorHomeRouteSource.Reason.TIMEOUT)
      is CancellationException, is MirrorModuleError -> failure
      else -> homeError(MirrorHomeRouteSource.Reason.UNAVAILABLE)
    }
  } finally {
    cancel()
  }

  fun cancel() {
    pending.getAndSet(null)?.cancel()
  }

  private fun borrow(originalDeadline: Long): MirrorAuthenticatedSocket {
    val ticket = pending.get() ?: throw homeError(MirrorHomeRouteSource.Reason.CANCELLED)
    checkDelivery(originalDeadline)
    val link = try {
      homeRouteCall { ticket.open() }
    } catch (failure: MirrorModuleError) {
      pending.compareAndSet(ticket, null)
      throw failure
    }
    var transferred = false
    try {
      checkDelivery(originalDeadline)
      val socket = homeRouteCall { link.socketIfCurrent() }
        ?: throw homeError(MirrorHomeRouteSource.Reason.UNAVAILABLE)
      checkDelivery(originalDeadline)
      if (!pending.compareAndSet(ticket, null)) throw homeError(MirrorHomeRouteSource.Reason.CANCELLED)
      transferred = true
      return MirrorAuthenticatedSocket(
        socket, checkOwner = ::checkOwner, checkBorrow = {
          checkOwner()
          if (homeRouteCall { link.socketIfCurrent() } !== socket) {
            throw homeError(MirrorHomeRouteSource.Reason.UNAVAILABLE)
          }
        },
        waitForAbort = false,
        abort = { close(link) },
      )
    } finally {
      if (!transferred) {
        pending.compareAndSet(ticket, null)
        CoroutineScope(Dispatchers.IO).launch { close(link) }
      }
    }
  }

  private fun checkOwner() {
    if (!isCurrent()) throw homeError(MirrorHomeRouteSource.Reason.CANCELLED)
  }

  private fun checkDelivery(deadline: Long) {
    checkOwner()
    if (deadline - System.nanoTime() <= 0) throw homeError(MirrorHomeRouteSource.Reason.TIMEOUT)
  }

  private fun close(link: MirrorHomeRouteSource.Link) {
    try {
      link.close()
    } catch (_: Exception) {
      // Keep the fixed reason from the operation that retired this link.
    }
  }
}

private inline fun <T> homeRouteCall(call: () -> T): T = try {
  call()
} catch (failure: MirrorHomeRouteSource.OpenError) {
  throw homeError(failure.reason)
} catch (_: Exception) {
  throw homeError(MirrorHomeRouteSource.Reason.UNAVAILABLE)
}

private fun homeError(reason: MirrorHomeRouteSource.Reason): MirrorModuleError = when (reason) {
  MirrorHomeRouteSource.Reason.UNAVAILABLE ->
    MirrorModuleError("homeRouteUnavailable", "This saved Mac isn’t available on your local network.")
  MirrorHomeRouteSource.Reason.AMBIGUOUS ->
    MirrorModuleError("homeRouteAmbiguous", "More than one local route was found for this Mac.")
  MirrorHomeRouteSource.Reason.AUTHENTICATION_UNAVAILABLE ->
    MirrorModuleError("homeRouteAuthenticationUnavailable", "This Mac’s Home connection could not be authenticated.")
  MirrorHomeRouteSource.Reason.CANCELLED -> MirrorModuleError("cancelled", "Cancelled.")
  MirrorHomeRouteSource.Reason.TIMEOUT -> MirrorModuleError("timeout", "The Mac did not answer in time.")
}
