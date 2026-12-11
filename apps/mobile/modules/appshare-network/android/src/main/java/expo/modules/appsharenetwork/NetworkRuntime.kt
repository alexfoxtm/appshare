package expo.modules.appsharenetwork

import android.content.Context
import android.os.Build
import android.provider.Settings
import java.io.File
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermission
import java.util.concurrent.Executors
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import sill.android.embedded.NativeInterfaces
import sill.android.embedded.NativeNode
import sill.protocol.AccountSnapshot
import sill.protocol.EmbeddedController
import sill.protocol.Json
import sill.protocol.NetBridge
import sill.protocol.NetError
import sill.protocol.NetStatus
import sill.protocol.NodeLinks
import sill.protocol.OfficialLogin
import sill.protocol.str

/**
 * The one embedded node for this process: the engine, the pairing coordinator,
 * the saved Macs and the device key.
 *
 * JavaScript reaches only the safe surface: `call` (the management
 * allowlist), `getMacs` and `pairingState`, plus `forgetPairing` and
 * `resetPairings`. QR intake and the comparison votes are native-only:
 * the scanner/confirmation screen calls [startNativePairing],
 * [acceptComparison], [declineComparison] and [cancelPairing] in-process.
 * No pairing URL, secret, bridge token or handle enters JavaScript.
 */
class NetworkRuntime private constructor(context: Context) : PairingEngine {
  private val app = context.applicationContext
  private val stateDir = File(app.noBackupFilesDir, "appshare-network")
  private val consent = File(app.noBackupFilesDir, "appshare-network-enabled")
  /** Durable evidence that an account was actually saved; "0" records a removal. */
  private val accountEvidence = File(app.noBackupFilesDir, "appshare-network-account")
  private val links = NativeInterfaces(app)
  private val keys = DeviceKeyStore(app)
  private val store = PairedMacs(NoBackupStore(app))
  private val pairingExecutor = Executors.newSingleThreadExecutor { runnable ->
    Thread(runnable, "appshare-pairing").apply { isDaemon = true }
  }
  private val answerExecutor = Executors.newSingleThreadExecutor { runnable ->
    Thread(runnable, "appshare-pairing-answer").apply { isDaemon = true }
  }

  /** Set by the Expo module; receives every safe pairing state change. */
  @Volatile
  var onPairingState: ((PairingState) -> Unit)? = null

  @Volatile
  private var authURL: String? = null

  private val controller = EmbeddedController(
    prepare = {
      prepareStateDir()
      NativeNode.load()
    },
    transport = { request -> NativeNode.call(request) },
    links = object : NodeLinks {
      override fun start(): Boolean = links.start()
      override fun stop() = links.stop()
    },
    accountEnabled = { consent.exists() },
    saveAccountEnabled = { enabled ->
      if (enabled) {
        consent.writeBytes(byteArrayOf(1))
      } else if (consent.exists() && !consent.delete()) {
        // Report a failed durable clear instead of pretending it worked.
        throw java.io.IOException("consent-not-removed")
      }
    },
    hasAccountEvidence = {
      consent.exists() &&
        runCatching { accountEvidence.readText() == ACCOUNT_SAVED }.getOrDefault(false)
    },
    saveAccountEvidence = { saved ->
      accountEvidence.writeText(if (saved) ACCOUNT_SAVED else ACCOUNT_REMOVED)
    },
    displayName = Build.MODEL,
  )

  private val dialer = SessionDialer(
    store = store,
    identity = { keys.identityIfPresent() },
    engine = this,
  )

  private val coordinator = PairingCoordinator(
    executor = pairingExecutor,
    exchange = { invite, compare, persist, io ->
      PairingExchange(
        engine = this,
        deviceName = deviceName,
        model = model,
      ).redeem(invite, compare, persist, io)
    },
    persist = { mac -> store.save(mac) },
    identity = { keys.identity() },
    publish = { state -> onPairingState?.invoke(state) },
    releaseBridge = { bridge ->
      bridge.wipe()
      release(bridge.handle)
    },
    answers = answerExecutor,
  )

  init {
    controller.onLoginUrl = { url, _ ->
      if (OfficialLogin.allows(url)) authURL = url
    }
    controller.onStatus = { snapshot: AccountSnapshot ->
      if (snapshot.state != "needsLogin") authURL = null
    }
  }

  private val deviceName: String
    get() = try {
      Settings.Global.getString(app.contentResolver, Settings.Global.DEVICE_NAME)
        ?.takeIf { it.isNotBlank() }
    } catch (_: Exception) {
      null
    } ?: Build.MODEL

  private val model: String
    get() = "${Build.MANUFACTURER} ${Build.MODEL}".take(64)

  // MARK: - PairingEngine (native only)

  override fun status(): NetStatus = snapshotStatus()

  override fun dial(peerId: String, timeoutMs: Long): NetBridge? = controller.dial(peerId, timeoutMs)

  override fun release(handle: String) = controller.release(handle)

  // MARK: - Native scanner / confirmation interface (never JavaScript)

  /** Codes Match for the displayed attempt; true only once the decision is recorded. */
  fun acceptComparison(attemptId: Long): Boolean = coordinator.accept(attemptId)

  /** Don't Match for the displayed attempt; the decision is recorded before the ack. */
  fun declineComparison(attemptId: Long): Boolean = coordinator.decline(attemptId)

  /** Cancels one displayed attempt (or the current one when null). */
  fun cancelPairing(attemptId: Long? = null): Boolean = coordinator.cancel(attemptId)

  // MARK: - JavaScript surface

  /**
   * Runs on the caller's coroutine. Only the bounded logout wait moves to the
   * IO dispatcher, so Expo's shared async queue is never occupied by it; every
   * other op keeps its previous serialization.
   */
  suspend fun callEnvelope(request: String): String {
    val parsed = try { Json.parse(request) as? Map<String, Any?> } catch (_: Exception) { null }
      ?: return Json.write(PairingCodes.failureMap(NetworkCallPolicy.INVALID_REQUEST))
    val op = parsed.str("op")
    NetworkCallPolicy.refusal(op, parsed.keys)?.let {
      return Json.write(PairingCodes.failureMap(it))
    }
    val reply = if (op == "logout") withContext(Dispatchers.IO) { call(op!!) } else call(op!!)
    return Json.write(reply)
  }

  fun getMacsJson(): String = try {
    Json.write(
      store.list().map { mac ->
        linkedMapOf<String, Any?>(
          "peer" to mac.nodeID,
          "macId" to mac.macID,
          "name" to mac.name,
        )
      },
    )
  } catch (error: StorageUnreadable) {
    Json.write(PairingCodes.failureMap(PairingCodes.failure(error)))
  }

  fun pairingStateJson(): String = Json.write(coordinator.snapshot().toMap())

  fun forgetPairing(peer: String): String =
    Json.write(coordinator.forget(peer) { store.forget(peer) })

  fun resetPairings(): String {
    dialer.cancelPending()
    return Json.write(
      coordinator.reset(clear = { store.forgetAll() }, forgetKey = { keys.delete() }),
    )
  }

  /** Mirror's native seam: pinned session to [peer], released exactly once by the caller. */
  fun dialSession(peer: String): DialedSession = try {
    dialer.dial(peer)
  } catch (error: StorageUnreadable) {
    throw NetError(PairingCodes.failure(error))
  }

  private fun call(op: String): Map<String, Any?> = when (op) {
    "start" -> {
      prepareStateDir()
      // Explicit start authorizes this bring-up; durable consent and account
      // evidence are written only when the engine reports a real account.
      controller.foreground(stateDir.absolutePath, authorized = true)
      acknowledged()
    }
    "status" -> statusPayload()
    "login" -> {
      controller.requestLogin()
      acknowledged()
    }
    "stop" -> {
      authURL = null
      coordinator.cancelAll("stopped")
      dialer.cancelPending()
      controller.background()
      acknowledged()
    }
    "logout" -> {
      authURL = null
      coordinator.cancelAll("logged-out")
      dialer.cancelPending()
      // The canonical installation directory is known without a prior Start;
      // the bounded wait completes off the shared module queue (see the
      // module's Coroutine dispatch).
      controller.logout(stateDir.absolutePath).toPayload()
    }
    else -> PairingCodes.failureMap(NetworkCallPolicy.NOT_ALLOWED)
  }

  private fun acknowledged(): Map<String, Any?> =
    linkedMapOf("ok" to true, "acknowledged" to true)

  /** 0700 on the directory the engine really uses, not a sibling. */
  private fun prepareStateDir() {
    stateDir.mkdirs()
    try {
      Files.setPosixFilePermissions(
        stateDir.toPath(),
        setOf(
          PosixFilePermission.OWNER_READ,
          PosixFilePermission.OWNER_WRITE,
          PosixFilePermission.OWNER_EXECUTE,
        ),
      )
    } catch (_: Exception) {
      // The engine reports an unusable directory itself.
    }
  }

  private fun statusPayload(): Map<String, Any?> {
    // One coherent read: state, marker and generation come from the same
    // published snapshot; only the runtime-owned auth URL is read beside it.
    val facts = controller.managementStatus(
      accountSaved = hasAccountEvidence(),
      autoStartConsent = consent.exists(),
    )
    val snapshot = facts.snapshot
    return linkedMapOf<String, Any?>(
      "ok" to true,
      "state" to snapshot.state,
      "peers" to snapshot.peers.map { peer ->
        linkedMapOf<String, Any?>("id" to peer.id, "name" to peer.name, "online" to peer.online)
      },
      "name" to snapshot.name,
      "account" to snapshot.account,
      "authURL" to authURL,
      "remoteRevoked" to snapshot.remoteRevoked,
      // A stopped node is not a signed-out node. Account evidence and the
      // auto-start consent are reported separately, never inferred from
      // `state`, together with the native sign-out marker and generation.
      "accountSaved" to facts.accountSaved,
      "autoStartConsent" to facts.autoStartConsent,
      "canSignOut" to facts.canSignOut,
      "failure" to facts.failure,
      "generation" to facts.generation,
    ).filterValues { it != null }
  }

  private fun hasAccountEvidence(): Boolean =
    consent.exists() &&
      runCatching { accountEvidence.readText() == ACCOUNT_SAVED }.getOrDefault(false)

  private fun snapshotStatus(): NetStatus {
    val snapshot = controller.snapshot
    return NetStatus(
      state = snapshot.state,
      name = snapshot.name,
      account = snapshot.account,
      tailnet = snapshot.tailnet,
      peers = snapshot.peers,
      authURL = authURL,
      remoteRevoked = snapshot.remoteRevoked,
    )
  }

  companion object {
    /** Contents of [accountEvidence]: a real saved account, or a recorded removal. */
    private const val ACCOUNT_SAVED = "saved"
    private const val ACCOUNT_REMOVED = "removed"

    @Volatile
    private var instance: NetworkRuntime? = null

    /** Throws [NetError] with `unsupported-os` before accessing runtime dependencies. */
    fun get(context: Context): NetworkRuntime {
      AndroidSupport.requireSupported(Build.VERSION.SDK_INT)
      instance?.let { return it }
      return synchronized(this) {
        instance ?: NetworkRuntime(context.applicationContext).also { instance = it }
      }
    }

    /**
     * Takes ownership of the scanned invite after native consent. Returns false
     * for an expired or misaddressed invite. Throws [NetError] with
     * `unsupported-os` or `storage` if admission is unavailable.
     */
    fun startNativePairing(context: Context, invite: NetworkPairInvite, selectedPeer: String): Boolean {
      val runtime: NetworkRuntime
      val label: String?
      try {
        runtime = get(context)
        label = runtime.store.find(selectedPeer)?.name
      } catch (error: Throwable) {
        invite.close()
        if (error is StorageUnreadable) throw NetError(PairingCodes.failure(error))
        throw error
      }
      return runtime.coordinator.start(invite, selectedPeer, label)
    }
  }
}
