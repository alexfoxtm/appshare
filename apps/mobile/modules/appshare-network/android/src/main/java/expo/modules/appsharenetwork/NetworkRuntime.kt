package expo.modules.appsharenetwork

import android.content.Context
import android.os.Build
import android.provider.Settings
import sill.android.embedded.NativeInterfaces
import sill.android.embedded.NativeNode
import sill.protocol.AccountSnapshot
import sill.protocol.EmbeddedController
import sill.protocol.Json
import sill.protocol.NetBridge
import sill.protocol.NetStatus
import sill.protocol.NodeLinks
import sill.protocol.OfficialLogin
import sill.protocol.str
import java.io.File
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermission
import java.util.concurrent.Executors

/**
 * The one embedded node for this process: the engine, the pairing coordinator,
 * the saved Macs and the device key.
 *
 * JavaScript reaches only the safe surface: `call` (the management
 * allowlist), `getMacs`, `pairingState`, `acceptComparison`,
 * `declineComparison`, `cancelPairing`, `forgetPairing`, `resetPairings`.
 * QR intake is native-only through [startNativePairing]; no Expo function
 * takes a pairing URL and no bridge token or handle enters JavaScript.
 */
class NetworkRuntime private constructor(context: Context) : PairingEngine {
  private val app = context.applicationContext
  private val stateDir = File(app.noBackupFilesDir, "appshare-network")
  private val consent = File(app.noBackupFilesDir, "appshare-network-enabled")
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
      if (enabled) consent.writeBytes(byteArrayOf(1)) else consent.delete()
    },
    displayName = Build.MODEL,
  )

  private val coordinator = PairingCoordinator(
    executor = pairingExecutor,
    exchange = { invite, compare, persist ->
      PairingExchange(
        engine = this,
        identity = { keys.identity() },
        deviceName = deviceName,
        model = model,
      ).redeem(invite, compare, persist)
    },
    persist = { mac -> store.save(mac) },
    publish = { state -> onPairingState?.invoke(state) },
    answers = answerExecutor,
  )

  private val dialer = SessionDialer(
    store = store,
    identity = { keys.identityIfPresent() },
    engine = this,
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

  override fun dial(peerId: String): NetBridge? = controller.dial(peerId)

  override fun release(handle: String) = controller.release(handle)

  // MARK: - Native scanner intake (never JavaScript)

  /**
   * Starts one redemption from an already parsed, natively scanned invite.
   * [selectedPeer] is the Mac the person chose; a different node in the code
   * is refused, as is an expired held offer. Consent is the caller's UI: this
   * seam is only reachable from native code after the person confirmed.
   */
  fun startNativePairing(invite: NetworkPairInvite, selectedPeer: String?): Boolean {
    val label = selectedPeer?.let { peer -> store.find(peer)?.name } ?: selectedPeer ?: invite.nodeID
    return coordinator.start(invite, selectedPeer, label)
  }

  // MARK: - JavaScript surface

  fun callEnvelope(request: String): String {
    val parsed = try { Json.parse(request) as? Map<String, Any?> } catch (_: Exception) { null }
      ?: return Json.write(PairingCodes.failureMap(NetworkCallPolicy.INVALID_REQUEST))
    val op = parsed.str("op")
    NetworkCallPolicy.refusal(op, parsed.keys)?.let {
      return Json.write(PairingCodes.failureMap(it))
    }
    return Json.write(call(op!!))
  }

  fun getMacsJson(): String = Json.write(
    store.list().map { mac ->
      linkedMapOf<String, Any?>(
        "peer" to mac.nodeID,
        "macId" to mac.macID,
        "name" to mac.name,
      )
    },
  )

  fun pairingStateJson(): String = Json.write(coordinator.snapshot().toMap())

  fun acceptComparison(): Boolean = coordinator.accept()

  fun declineComparison(): Boolean = coordinator.decline()

  fun cancelPairing(): Boolean = coordinator.cancel()

  fun forgetPairing(peer: String): String =
    Json.write(coordinator.forget(peer) { store.forget(peer) })

  fun resetPairings(): String =
    Json.write(coordinator.reset(clear = { store.forgetAll() }, forgetKey = { keys.delete() }))

  /** Mirror's native seam: pinned session to [peer], released exactly once by the caller. */
  fun dialSession(peer: String): DialedSession = dialer.dial(peer)

  private fun call(op: String): Map<String, Any?> = when (op) {
    "start" -> {
      prepareStateDir()
      // An explicit start is consent to restore this account later.
      if (!consent.exists()) consent.writeBytes(byteArrayOf(1))
      controller.foreground(stateDir.absolutePath)
      acknowledged()
    }
    "status" -> statusPayload()
    "login" -> {
      controller.requestLogin()
      acknowledged()
    }
    "stop" -> {
      authURL = null
      controller.background()
      acknowledged()
    }
    "logout" -> {
      authURL = null
      controller.logout()
      acknowledged()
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
    val status = snapshotStatus()
    return linkedMapOf<String, Any?>(
      "ok" to true,
      "state" to status.state,
      "peers" to status.peers.map { peer ->
        linkedMapOf<String, Any?>("id" to peer.id, "name" to peer.name, "online" to peer.online)
      },
      "name" to status.name,
      "account" to status.account,
      "authURL" to status.authURL,
      "remoteRevoked" to status.remoteRevoked,
    ).filterValues { it != null }
  }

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
    @Volatile
    private var instance: NetworkRuntime? = null

    fun get(context: Context): NetworkRuntime {
      instance?.let { return it }
      return synchronized(this) {
        instance ?: NetworkRuntime(context.applicationContext).also { instance = it }
      }
    }
  }
}
