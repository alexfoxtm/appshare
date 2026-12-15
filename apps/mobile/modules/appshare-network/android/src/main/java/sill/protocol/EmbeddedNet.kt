package sill.protocol

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeoutOrNull
import java.io.File
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermission
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionStage
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

/** Bound for waiting on one logout's terminal evidence; past it the outcome is unknown. */
private const val LOGOUT_WAIT_MS = 10_000L
internal const val ACCOUNT_SAVED = "saved"
internal const val ACCOUNT_REMOVED = "removed"

class NetError(val code: String) : Exception(code)

data class NetPeer(val id: String, val name: String, val online: Boolean)

data class NetStatus(
    val state: String,
    val name: String?,
    val account: String?,
    val tailnet: String?,
    val peers: List<NetPeer>,
    val authURL: String?,
    val remoteRevoked: Boolean,
) {
    override fun toString() = "state=$state"
}

/** A loopback bridge. [proof] is the raw 32 bytes, wiped after the preamble is written. */
class NetBridge(val port: Int, val handle: String, val proof: ByteArray) {
    override fun toString() = "bridge"
    fun wipe() { proof.fill(0) }
}

data class AccountSnapshot(
    val state: String,
    val name: String?,
    val account: String?,
    val tailnet: String?,
    val peers: List<NetPeer>,
    val failure: String?,
    val remoteRevoked: Boolean,
) {
    val canSignOut get() = state == "running" || state == "needsApproval" || failure == "logout-state"

    fun banner(loginCancelled: Boolean = false): String = when (state) {
        "running" -> {
            val who = listOfNotNull(account, tailnet).map { SafeText.label(it) }.filter { it.isNotBlank() }
            if (who.isEmpty()) "Signed in" else who.joinToString(" · ")
        }
        "needsApproval" -> "Approve this phone in Tailscale, then return here."
        "starting" -> "Starting AppShare Network…"
        "error" -> when (failure) {
            "interfaces" -> "Couldn't read this phone's network, so AppShare Network did not start."
            "unavailable" -> "AppShare Network isn't available in this build."
            "offline" -> "The phone is offline. The saved sign-in is unchanged."
            "logout-state" -> "AppShare Network is off. The saved sign-in couldn't be removed."
            else -> "AppShare Network couldn't start."
        }
        "needsLogin" -> when {
            remoteRevoked -> "This AppShare sign-in was revoked. Sign in again."
            loginCancelled || failure == "login-unfinished" -> "Sign-in wasn't finished. Try again."
            else -> "Sign in to AppShare Network."
        }
        else -> when (failure) {
            "signed-out" -> "Signed out of AppShare Network."
            "remote-revocation-unconfirmed" -> "Signed out on this phone. Remote sign-out couldn't be confirmed."
            "logout-preference" -> "Signed out on this phone. Couldn't save the auto-start setting."
            "login-unfinished" -> "Sign-in wasn't finished. Try again."
            else -> "Sign in to AppShare Network."
        }
    }
}

/**
 * Terminal evidence for one exact logout request, tied by [generation].
 * [Pending] means the request had not finished when the caller stopped
 * waiting: it is an unknown outcome, never a success.
 */
sealed interface LogoutOutcome {
    val generation: Long

    data class Removed(
        override val generation: Long,
        val failure: String,
        val remoteRevoked: Boolean,
    ) : LogoutOutcome

    data class Failed(override val generation: Long) : LogoutOutcome

    data class Pending(override val generation: Long) : LogoutOutcome

    /** The safe JS envelope; only [Removed] carries a completed local removal. */
    fun toPayload(): Map<String, Any?> = when (this) {
        is Removed -> linkedMapOf(
            "ok" to true,
            "completed" to true,
            "generation" to generation,
            "state" to "stopped",
            "failure" to failure,
            "remoteRevoked" to remoteRevoked,
        )
        is Failed -> linkedMapOf(
            "ok" to false,
            "error" to "logout-state",
            "completed" to true,
            "generation" to generation,
        )
        is Pending -> linkedMapOf(
            "ok" to true,
            "pending" to true,
            "generation" to generation,
        )
    }
}

/**
 * Local account facts projected with one published snapshot, so the
 * generation cannot disagree with the state it describes. [accountSaved] is
 * actual saved-account evidence and is deliberately not [autoStartConsent]:
 * consent alone is not proof of an account.
 */
data class ManagementStatus(
    val snapshot: AccountSnapshot,
    val accountSaved: Boolean?,
    val autoStartConsent: Boolean,
    val canSignOut: Boolean,
    val failure: String?,
    val generation: Long,
    val lastLogout: LogoutOutcome?,
)

object EmbeddedIds {
    fun isStable(id: String): Boolean =
        id.length in 1..128 && id.none { it.isWhitespace() || it == '/' || it == ':' || it == '%' || it == '@' }
}

object TokenProof {
    /** 64 lowercase hex characters, the engine's one-use token. Upper case is rejected. */
    fun decode(hex: String?): ByteArray? {
        if (hex == null || hex.length != 64) return null
        val out = ByteArray(32)
        for (i in 0 until 32) {
            val hiChar = hex[i * 2]
            val loChar = hex[i * 2 + 1]
            if (hiChar !in '0'..'9' && hiChar !in 'a'..'f') return null
            if (loChar !in '0'..'9' && loChar !in 'a'..'f') return null
            val hi = hiChar.digitToInt(16)
            val lo = loChar.digitToInt(16)
            out[i] = ((hi shl 4) or lo).toByte()
        }
        return out
    }
}

object OfficialLogin {
    private val path = Regex("^/a/[A-Za-z0-9_-]{1,256}$")

    fun allows(raw: String): Boolean {
        if (raw.contains('#') || raw.contains('?') || raw.contains('@')) return false
        val uri = try { java.net.URI(raw) } catch (_: Exception) { return false }
        if (!uri.scheme.equals("https", true)) return false
        if (uri.rawUserInfo != null || uri.rawQuery != null || uri.fragment != null) return false
        val host = uri.host?.lowercase() ?: return false
        if (host != "login.tailscale.com" && host != "controlplane.tailscale.com") return false
        return path.matches(uri.rawPath ?: return false)
    }
}

/** Writes the 32 proof bytes to 127.0.0.1 and nowhere else. The bytes are wiped before return. */
object LoopbackDial {
    fun open(port: Int, proof: ByteArray, timeoutMs: Int = Tls.DIAL_TIMEOUT_MS): Socket {
        try {
            if (proof.size != 32 || port !in 1..65535) throw NetError("no-path")
            val raw = Socket()
            try {
                raw.tcpNoDelay = true
                raw.connect(InetSocketAddress(InetAddress.getByAddress(byteArrayOf(127, 0, 0, 1)), port), timeoutMs)
                raw.soTimeout = timeoutMs
                raw.getOutputStream().write(proof)
                raw.getOutputStream().flush()
                return raw
            } catch (_: Exception) {
                try { raw.close() } catch (_: Exception) {}
                throw NetError("no-path")
            }
        } finally {
            proof.fill(0)
        }
    }
}

object NetDir {
    fun prepare(parent: File): File {
        val dir = File(parent, "appshare-net")
        dir.mkdirs()
        try {
            Files.setPosixFilePermissions(
                dir.toPath(),
                setOf(
                    PosixFilePermission.OWNER_READ,
                    PosixFilePermission.OWNER_WRITE,
                    PosixFilePermission.OWNER_EXECUTE,
                ),
            )
        } catch (_: Exception) {
        }
        return dir
    }
}

enum class LeaveReason { CONFIG, AUTH, BACKGROUND }

data class Leave(val releaseSession: Boolean, val stopNode: Boolean, val logout: Boolean)

object EmbeddedLifecycle {
    /** Configuration changes keep the node. Background stops it and keeps the account. Sign-out is separate. */
    fun leave(reason: LeaveReason): Leave = when (reason) {
        LeaveReason.CONFIG -> Leave(releaseSession = false, stopNode = false, logout = false)
        LeaveReason.AUTH -> Leave(releaseSession = true, stopNode = false, logout = false)
        LeaveReason.BACKGROUND -> Leave(releaseSession = true, stopNode = true, logout = false)
    }
}

enum class Plan { DIRECT, EMBEDDED, PIN, SIGN_IN, NO_PATH, REVOKED }

data class DialPlan(val plan: Plan, val nodeId: String?)

object AppShareRoute {
    fun embeddedReady(nodeId: String?, snapshot: AccountSnapshot) =
        nodeId != null && snapshot.state == "running" && snapshot.peers.any { it.online && it.id == nodeId }

    fun directDialTimeout(nodeId: String?, snapshot: AccountSnapshot, nearby: Boolean = false): Int =
        if (nodeId != null && EmbeddedIds.isStable(nodeId) && !snapshot.remoteRevoked &&
            embeddedReady(nodeId, snapshot)) {
            if (nearby) 4_000 else 2_000
        } else Tls.DIAL_TIMEOUT_MS

    fun startDeferredNetworkAfterLanFailure(snapshot: AccountSnapshot, accountEnabled: Boolean, nearby: Boolean): Boolean =
        snapshot.state == "stopped" && !snapshot.remoteRevoked && accountEnabled && !nearby

    /** Keep retrying while the caller has a live foreground reconnect intent. */
    fun reconnectDelay(attempt: Int, jitter: Double): Long {
        val delay = if (attempt in 1..4) 1000L shl (attempt - 1) else 15_000L
        return (delay * (1 + jitter.coerceIn(-1.0, 1.0) * 0.2)).toLong()
    }

    /**
     * Picks a route. A tailnet or loopback [host] is ignored. A saved node that went offline is not
     * replaced by a display name. A missing node id is rediscovered from the Sill pin, not the label.
     */
    fun plan(
        host: String?,
        resolved: List<String>,
        nodeId: String?,
        state: String,
        peers: List<NetPeer>,
        remoteRevoked: Boolean,
    ): DialPlan {
        if (remoteRevoked && state == "needsLogin") return DialPlan(Plan.REVOKED, null)
        val direct = host != null && NetAddress.allowsDirect(host, resolved)
        if (direct) return DialPlan(Plan.DIRECT, null)
        return networkPlan(nodeId, state, peers, remoteRevoked, canProbe = nodeId != null || host != null)
    }

    /** Route an already-paired Mac without using its potentially stale LAN address. */
    fun pairedNetwork(nodeId: String?, snapshot: AccountSnapshot) =
        networkPlan(nodeId, snapshot.state, snapshot.peers, snapshot.remoteRevoked, canProbe = true)

    private fun networkPlan(
        nodeId: String?, state: String, peers: List<NetPeer>, remoteRevoked: Boolean, canProbe: Boolean,
    ): DialPlan {
        if (remoteRevoked && state == "needsLogin") return DialPlan(Plan.REVOKED, null)
        if (state != "running") return DialPlan(Plan.SIGN_IN, null)
        if (nodeId != null && peers.any { it.id == nodeId && it.online }) return DialPlan(Plan.EMBEDDED, nodeId)
        if (nodeId != null && peers.any { it.id == nodeId && !it.online }) return DialPlan(Plan.NO_PATH, nodeId)
        if (canProbe && peers.any { it.online && EmbeddedIds.isStable(it.id) }) return DialPlan(Plan.PIN, null)
        return DialPlan(Plan.NO_PATH, null)
    }
}

/** Which activity may receive callbacks. A replaced owner makes the previous one stale. */
class ProcessOwner {
    private var current: Any? = null

    @Synchronized
    fun attach(owner: Any) { current = owner }

    @Synchronized
    fun detach(owner: Any) { if (current === owner) current = null }

    @Synchronized
    fun isCurrent(owner: Any) = current === owner
}

interface NodeLinks {
    fun start(): Boolean
    fun stop()
}

/**
 * One embedded node. Native calls are serialized. Foreground restore requires a previously
 * enabled sign-in. Logout always names the installation, even with the node stopped.
 */
class EmbeddedController(
    private val prepare: () -> Unit,
    private val transport: (String) -> String,
    private val links: NodeLinks,
    private val role: String = "android",
    private val intervalMs: Long = 1000,
    private val accountEnabled: () -> Boolean = { false },
    private val saveAccountEnabled: (Boolean) -> Unit = {},
    private val readAccountEvidence: () -> String? = { null },
    private val saveAccountEvidence: (Boolean) -> Unit = {},
    private val loginTimeoutMs: Long = 5 * 60_000,
    private val browserReturnGraceMs: Long = 5_000,
    private val displayName: String? = null,
) {
    private val net = AppShareNet(transport)
    private val exec = Executors.newSingleThreadExecutor { Thread(it, "appshare-net").apply { isDaemon = true } }
    private val timer = Executors.newSingleThreadScheduledExecutor { Thread(it, "appshare-net-timer").apply { isDaemon = true } }
    private val epoch = AtomicLong(0)
    private val looping = AtomicBoolean(false)
    private val held = ConcurrentHashMap.newKeySet<String>()
    private val loginGeneration = AtomicLong(0)

    @Volatile var alive = false
        private set
    @Volatile private var configuredDir: String? = null
    private var nodeStarted = false
    private var loginAttempt: Long? = null
    private var loginDeadline = 0L
    private var loginOpened = false
    private var restoreEnabled: Boolean? = null
    private data class Published(val state: AccountSnapshot, val epoch: Long)

    @Volatile private var published = Published(AccountSnapshot("stopped", null, null, null, emptyList(), null, false), 0)
    @Volatile private var lastLogout: MutableStateFlow<LogoutOutcome>? = null
    val snapshot get() = published.state
    internal val routeGeneration get() = epoch.get()

    var onStatus: (AccountSnapshot) -> Unit = {}
    var onLoginUrl: (String, Long) -> Unit = { _, _ -> }

    /**
     * Bring the node up. [authorized] is an explicit Start: it may restore once
     * even when the durable consent was just cleared by an older removal. All
     * durable consent/evidence writes happen on this serial executor, so a
     * later authorization always lands after an earlier removal.
     */
    @Synchronized
    fun foreground(dir: String, authorized: Boolean = false, onChecked: (() -> Unit)? = null) {
        configuredDir = dir
        val ticket = epoch.get()
        exec.execute {
            try {
                if (epoch.get() != ticket) return@execute
                if (alive) pollOnce(ticket)
                else if ((authorized || canRestore()) && bringUp(dir, ticket)) pollOnce(ticket)
            } finally {
                onChecked?.invoke()
            }
        }
    }

    fun background() = stopNodeAsync(null)

    /** A user Stop survives another launch. The saved account remains available to Start. */
    suspend fun stopAndWait(): Boolean {
        val settled = CompletableDeferred<Boolean>()
        stopNodeAsync(settled)
        return withTimeoutOrNull(LOGOUT_WAIT_MS) { settled.await() } == true
    }

    @Synchronized
    private fun stopNodeAsync(settled: CompletableDeferred<Boolean>?) {
        loginGeneration.incrementAndGet()
        alive = false
        val ticket = epoch.incrementAndGet()
        exec.execute {
            clearLogin()
            val saved = if (settled == null) true else {
                restoreEnabled = false
                runCatching { saveAccountEnabled(false) }.isSuccess
            }
            val stopped = stopNode()
            if (stopped && snapshot.state != "stopped" && snapshot.failure != "logout-state") {
                publish(AccountSnapshot("stopped", null, null, null, emptyList(), null, false), ticket)
            }
            settled?.complete(saved && stopped && epoch.get() == ticket)
        }
    }

    /** Reserve the engine order on the caller's queue before the first suspension. */
    suspend fun logout(dir: String?, timeoutMs: Long = LOGOUT_WAIT_MS): LogoutOutcome {
        val outcome = beginLogout(dir)
        return withTimeoutOrNull(timeoutMs) { outcome.first { it !is LogoutOutcome.Pending } } ?: outcome.value
    }

    @Synchronized
    private fun beginLogout(dir: String?): MutableStateFlow<LogoutOutcome> {
        loginGeneration.incrementAndGet()
        alive = false
        val ticket = epoch.incrementAndGet()
        val outcome = MutableStateFlow<LogoutOutcome>(LogoutOutcome.Pending(ticket))
        // Only the latest request is visible to status. Each waiting caller
        // still owns its own result, even if another logout takes this slot.
        lastLogout = outcome
        exec.execute {
            clearLogin()
            restoreEnabled = false
            // A failed removal may retain account data, never automatic startup.
            val saved = runCatching { saveAccountEnabled(false) }.isSuccess
            releaseHeld()
            val remoteRevoked = try {
                if (dir.isNullOrBlank()) throw NetError("invalid-installation")
                prepare()
                net.logout(dir, role)
            } catch (_: Throwable) {
                stopNode()
                publish(AccountSnapshot("error", null, null, null, emptyList(), "logout-state", false), ticket)
                outcome.value = LogoutOutcome.Failed(ticket)
                return@execute
            }
            nodeStarted = false
            stopNode()
            // Reconcile even after Stop, before any later Start can save its own consent.
            val evidenceSaved = runCatching { saveAccountEvidence(false) }.isSuccess
            val failure = when {
                !saved || !evidenceSaved -> "logout-preference"
                remoteRevoked -> "signed-out"
                else -> "remote-revocation-unconfirmed"
            }
            publish(AccountSnapshot("stopped", null, null, null, emptyList(), failure, remoteRevoked), ticket)
            outcome.value = LogoutOutcome.Removed(ticket, failure, remoteRevoked)
        }
        return outcome
    }

    /**
     * One published snapshot with its local account facts. Reading [published]
     * once keeps the state, marker and generation from disagreeing.
     */
    fun managementStatus(): ManagementStatus {
        val logout = lastLogout?.value
        val current = published
        val marker = readAccountEvidence()
        val autoStartConsent = accountEnabled()
        val accountSaved = when (marker) {
            ACCOUNT_REMOVED -> false
            ACCOUNT_SAVED -> true
            else -> if (autoStartConsent) null else false
        }
        return ManagementStatus(
            snapshot = current.state,
            accountSaved = accountSaved,
            autoStartConsent = autoStartConsent,
            canSignOut = current.state.canSignOut || accountSaved != false,
            failure = current.state.failure,
            generation = current.epoch,
            lastLogout = logout,
        )
    }

    fun pollNow() { val ticket = epoch.get(); exec.execute { pollOnce(ticket) } }

    @Synchronized
    fun requestLogin(): Long? {
        val dir = configuredDir ?: return null
        val ticket = epoch.get()
        val attempt = loginGeneration.incrementAndGet()
        exec.execute {
            if (epoch.get() != ticket || !isCurrentLogin(attempt)) return@execute
            if (!alive || snapshot.state == "error") {
                if (nodeStarted) stopNode()
                if (!bringUp(dir, ticket)) return@execute
            }
            loginAttempt = attempt
            loginOpened = false
            loginDeadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(loginTimeoutMs)
            try { net.login() } catch (_: NetError) { abandonLogin(ticket); return@execute }
            pollOnce(ticket)
        }
        return attempt
    }

    fun isCurrentLogin(attempt: Long) = loginGeneration.get() == attempt

    fun isCurrentSnapshot(value: AccountSnapshot): Boolean {
        val current = published
        return current.state === value && current.epoch == epoch.get()
    }

    /** Browser return can race the control-plane response. Poll briefly before ending the attempt. */
    fun browserReturned() {
        val attempt = loginGeneration.get()
        val ticket = epoch.get()
        exec.execute {
            if (loginAttempt != attempt || !isCurrentLogin(attempt) || epoch.get() != ticket) return@execute
            loginDeadline = minOf(loginDeadline, System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(browserReturnGraceMs))
            pollOnce(ticket)
        }
    }

    /**
     * One bridge, or null. [timeoutMs] bounds the caller's wait. An in-flight
     * native dial still occupies the engine executor until it returns.
     */
    fun dial(peerId: String, timeoutMs: Long = 0L): NetBridge? = dial(peerId, timeoutMs, null)

    internal fun dial(peerId: String, timeoutMs: Long, settlement: CompletionStage<*>?): NetBridge? =
        dial(peerId, settlement) { result ->
            if (Thread.interrupted()) throw InterruptedException()
            if (timeoutMs <= 0) result.get() else result.get(timeoutMs, TimeUnit.MILLISECONDS)
        }

    internal fun dial(
        peerId: String,
        settlement: CompletionStage<*>? = null,
        await: (CompletableFuture<NetBridge?>) -> NetBridge?,
    ): NetBridge? {
        val ticket = epoch.get()
        val result = CompletableFuture<NetBridge?>()
        // Register before enqueueing so an already-settled attempt cannot start a native dial.
        settlement?.whenComplete { _, _ -> result.complete(null) }
        exec.execute {
            try {
                if (result.isDone || !alive || epoch.get() != ticket) return@execute
                val bridge = try { net.dial(peerId) } catch (_: NetError) { return@execute }
                if (alive && epoch.get() == ticket) {
                    held.add(bridge.handle)
                    if (result.complete(bridge)) return@execute
                    held.remove(bridge.handle)
                }
                bridge.wipe()
                net.close(bridge.handle)
            } finally {
                result.complete(null)
            }
        }
        val bridge = try {
            await(result)
        } catch (_: TimeoutException) {
            return abandonDial(result, ticket)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            return abandonDial(result, ticket)
        }
        if (bridge != null && (!alive || epoch.get() != ticket)) {
            return abandonDial(result, ticket)
        }
        return bridge
    }

    private fun abandonDial(result: CompletableFuture<NetBridge?>, ticket: Long): NetBridge? {
        // Completing with null gives late cleanup to the engine task. If it already
        // published a bridge, ownership of cleanup passes to this caller.
        if (!result.complete(null)) {
            result.getNow(null)?.let { bridge ->
                bridge.wipe()
                synchronized(this) {
                    // A retired epoch releases its own handles during stop/logout.
                    if (epoch.get() == ticket) release(bridge.handle)
                }
            }
        }
        return null
    }

    fun release(handle: String) {
        exec.execute {
            if (held.remove(handle)) {
                try { net.close(handle) } catch (_: Exception) {}
            }
        }
    }

    fun shutdown() {
        background()
        timer.shutdownNow()
        exec.shutdown()
    }

    private fun bringUp(dir: String, ticket: Long): Boolean {
        if (epoch.get() != ticket) return false
        publish(AccountSnapshot("starting", null, null, null, emptyList(), null, false), ticket)
        try {
            prepare()
        } catch (_: Throwable) {
            try { links.stop() } catch (_: Exception) {}
            publish(AccountSnapshot("error", null, null, null, emptyList(), "unavailable", false), ticket)
            return false
        }
        if (epoch.get() != ticket) return false
        val up = try { links.start() } catch (_: Exception) { false }
        if (!up) {
            try { links.stop() } catch (_: Exception) {}
            publish(AccountSnapshot("error", null, null, null, emptyList(), "interfaces", false), ticket)
            return false
        }
        if (epoch.get() != ticket) {
            try { links.stop() } catch (_: Exception) {}
            return false
        }
        try {
            net.start(dir, role, displayName)
            nodeStarted = true
        } catch (e: NetError) {
            if (e.code == "engine-error" || e.code == "already-started") net.stop()
            stopNode()
            publish(AccountSnapshot("error", null, null, null, emptyList(), e.code, false), ticket)
            return false
        }
        if (epoch.get() != ticket) {
            stopNode()
            return false
        }
        alive = true
        arm()
        return true
    }

    private fun arm() {
        if (!looping.compareAndSet(false, true)) return
        schedule()
    }

    private fun schedule() {
        timer.schedule({
            exec.execute {
                if (!alive) {
                    looping.set(false)
                    return@execute
                }
                pollOnce(epoch.get())
                if (alive) schedule() else looping.set(false)
            }
        }, intervalMs, TimeUnit.MILLISECONDS)
    }

    private fun pollOnce(ticket: Long) {
        if (!alive || epoch.get() != ticket) return
        val status = try { net.status() } catch (e: NetError) {
            if (loginExpired()) {
                abandonLogin(ticket)
                return
            }
            if (e.code != "stale" && alive && epoch.get() == ticket) {
                publish(snapshot.copy(state = "error", peers = emptyList(), failure = "offline", remoteRevoked = false), ticket)
            }
            return
        }
        if (!alive || epoch.get() != ticket) return
        val signedIn = status.state == "running" || status.state == "needsApproval"
        if (signedIn) {
            if (!canRestore()) {
                if (runCatching { saveAccountEnabled(true) }.isSuccess) restoreEnabled = true
            }
            // Actual account evidence, separate from the auto-start consent.
            if (readAccountEvidence() != ACCOUNT_SAVED) runCatching { saveAccountEvidence(true) }
        } else if (loginExpired()) {
            abandonLogin(ticket)
            return
        } else if (status.state == "error" || status.state == "stopped") {
            clearLogin()
            stopNode()
        }
        val url = status.authURL
        val attempt = loginAttempt
        if (!signedIn && attempt != null && isCurrentLogin(attempt) && !loginOpened && url != null && OfficialLogin.allows(url)) {
            loginOpened = true
            onLoginUrl(url, attempt)
        }
        publish(AccountSnapshot(
            state = status.state,
            name = status.name?.let { SafeText.label(it) }?.ifBlank { null },
            account = status.account?.let { SafeText.label(it) }?.ifBlank { null },
            tailnet = status.tailnet?.let { SafeText.label(it) }?.ifBlank { null },
            peers = status.peers,
            failure = snapshot.failure?.takeIf { it == "login-unfinished" && status.state == "needsLogin" },
            remoteRevoked = status.remoteRevoked,
        ), ticket)
        // An observer must see the final state before its matching login ticket retires.
        if (signedIn) clearLogin()
    }

    private fun loginExpired() = loginAttempt != null && System.nanoTime() - loginDeadline >= 0

    private fun canRestore() = restoreEnabled ?: accountEnabled()

    private fun clearLogin() {
        val attempt = loginAttempt ?: return
        loginGeneration.compareAndSet(attempt, attempt + 1)
        loginAttempt = null
        loginOpened = false
    }

    private fun abandonLogin(ticket: Long) {
        if (epoch.get() != ticket) return
        clearLogin()
        // A cancelled first sign-in never enables background or launch restore.
        val state = if (canRestore()) "needsLogin" else "stopped"
        if (state == "stopped") stopNode()
        publish(AccountSnapshot(state, null, null, null, emptyList(), "login-unfinished", false), ticket)
    }

    /** Returns whether the engine acknowledged the Stop, or there was nothing to stop. */
    private fun stopNode(): Boolean {
        alive = false
        releaseHeld()
        val acknowledged = if (nodeStarted) net.stop() else true
        if (acknowledged) nodeStarted = false
        try { links.stop() } catch (_: Exception) {}
        return acknowledged
    }

    private fun publish(next: AccountSnapshot, ticket: Long) {
        if (epoch.get() != ticket) return
        published = Published(next, ticket)
        onStatus(next)
    }

    private fun releaseHeld() {
        val handles = held.toList()
        held.clear()
        for (handle in handles) {
            try { net.close(handle) } catch (_: Exception) {}
        }
    }
}

class AppShareNet(private val transport: (String) -> String) {
    private val generation = AtomicLong(0)
    @Volatile var dir: String? = null
        private set

    fun start(dir: String, role: String = "android", displayName: String? = null) {
        val ticket = generation.get()
        val request = linkedMapOf("op" to "start", "dir" to dir, "role" to role)
        displayName?.let { SafeText.label(it) }?.takeIf { it.isNotBlank() }?.let { request["displayName"] = it }
        invoke(request, ticket)
        this.dir = dir
    }

    fun status(): NetStatus {
        val ticket = generation.get()
        val map = invoke(linkedMapOf("op" to "status"), ticket)
        if (generation.get() != ticket) throw NetError("stale")
        return parseStatus(map)
    }

    fun login() {
        val ticket = generation.get()
        invoke(linkedMapOf("op" to "login"), ticket)
    }

    fun dial(peer: String): NetBridge {
        if (!EmbeddedIds.isStable(peer)) throw NetError("no-path")
        val ticket = generation.get()
        val map = try {
            invoke(linkedMapOf("op" to "dial", "peer" to peer), ticket)
        } catch (e: NetError) {
            if (e.code == "stale") throw e
            throw NetError("no-path")
        }
        val handle = map.str("handle")
        val proof = TokenProof.decode(map.str("token"))
        val port = map.long("port")?.toInt()
        if (generation.get() != ticket) {
            if (handle != null) close(handle)
            proof?.fill(0)
            throw NetError("stale")
        }
        if (handle.isNullOrBlank() || proof == null || port == null || port !in 1..65535) {
            if (!handle.isNullOrBlank()) close(handle)
            proof?.fill(0)
            throw NetError("no-path")
        }
        return NetBridge(port, handle, proof)
    }

    fun close(handle: String) {
        if (handle.isBlank()) return
        try { transport(Json.write(linkedMapOf("op" to "close", "handle" to handle))) } catch (_: Exception) {}
    }

    /** Returns whether the engine acknowledged the Stop; a transport failure is not one. */
    fun stop(): Boolean {
        generation.incrementAndGet()
        val ticket = generation.get()
        return try {
            invoke(linkedMapOf("op" to "stop"), ticket)
            true
        } catch (_: NetError) {
            false
        }
    }

    /** Returns whether the engine acknowledged remote revocation. */
    fun logout(dir: String, role: String): Boolean {
        generation.incrementAndGet()
        val ticket = generation.get()
        val result = invoke(linkedMapOf(
            "op" to "logout",
            "dir" to dir,
            "role" to role,
        ), ticket)
        this.dir = null
        return result.bool("remoteRevoked") == true
    }

    private fun invoke(body: Map<String, Any?>, ticket: Long): Map<String, Any?> {
        if (generation.get() != ticket) throw NetError("stale")
        val text = try { transport(Json.write(body)) } catch (_: Exception) { throw NetError("unavailable") }
        if (generation.get() != ticket) throw NetError("stale")
        val parsed = try { Json.parse(text) as? Map<String, Any?> } catch (_: Exception) { null } ?: throw NetError("bad-reply")
        if (parsed.bool("ok") != true) throw NetError(safeCode(parsed.str("error")))
        return parsed
    }

    private fun parseStatus(map: Map<String, Any?>): NetStatus {
        val peers = map.list("peers").orEmpty().mapNotNull { item ->
            @Suppress("UNCHECKED_CAST")
            val peer = item as? Map<String, Any?> ?: return@mapNotNull null
            val id = peer.str("id") ?: return@mapNotNull null
            if (!EmbeddedIds.isStable(id)) return@mapNotNull null
            val label = peer.str("displayName")?.let { SafeText.label(it) }?.takeIf { it.isNotBlank() }
                ?: SafeText.label(peer.str("name") ?: "")
            NetPeer(id, label, peer.bool("online") == true)
        }
        val state = map.str("state")?.takeIf { it in states } ?: "error"
        return NetStatus(
            state = state,
            name = map.str("name"),
            account = map.str("account"),
            tailnet = map.str("tailnet"),
            peers = peers,
            authURL = map.str("authURL"),
            remoteRevoked = map.bool("remoteRevoked") == true,
        )
    }

    private fun safeCode(raw: String?): String {
        val code = raw ?: return "error"
        if (!code.matches(Regex("[a-z0-9-]{1,32}"))) return "error"
        return code
    }

    private val states = setOf("stopped", "starting", "needsLogin", "needsApproval", "running", "error")
}
