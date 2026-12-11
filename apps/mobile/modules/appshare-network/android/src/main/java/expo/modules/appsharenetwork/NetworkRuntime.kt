package expo.modules.appsharenetwork

import android.content.Context
import android.os.Build
import android.provider.Settings
import sill.android.embedded.NativeInterfaces
import sill.android.embedded.NativeNode
import sill.protocol.AccountSnapshot
import sill.protocol.EmbeddedController
import sill.protocol.Json
import sill.protocol.str
import sill.protocol.NetBridge
import sill.protocol.NetDir
import sill.protocol.NetStatus
import sill.protocol.NodeLinks
import sill.protocol.OfficialLogin
import java.io.File

/**
 * The one embedded node for this process: the engine, the saved Macs and the
 * device key. JavaScript reaches it through [AppShareNetworkModule].
 *
 * `start`/`status`/`login`/`stop`/`logout` are the only operations the module
 * forwards. `dial` and `close` stay here: a bridge token or handle never
 * enters JavaScript.
 */
class NetworkRuntime private constructor(context: Context) : PairingEngine {
  private val app = context.applicationContext
  private val stateDir = File(app.noBackupFilesDir, "appshare-network")
  private val consent = File(app.noBackupFilesDir, "appshare-network-enabled")
  private val links = NativeInterfaces(app)
  private val keys = DeviceKeyStore(app)
  private val store = PairedMacs(SharedPreferencesStore(app))

  @Volatile
  private var authURL: String? = null

  private val controller = EmbeddedController(
    prepare = {
      NetDir.prepare(app.noBackupFilesDir)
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

  private val pairing: NetworkPairing by lazy {
    NetworkPairing(
      engine = this,
      identity = keys.identity,
      deviceName = deviceName,
      model = model,
      store = store,
    )
  }

  private val sessionDialer: SessionDialer by lazy { SessionDialer(store, keys.identity, this) }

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

  // MARK: - JavaScript surface

  fun callEnvelope(request: String): String {
    val parsed = try { Json.parse(request) as? Map<String, Any?> } catch (_: Exception) { null }
      ?: return Json.write(linkedMapOf("ok" to false, "error" to "invalid-request"))
    val op = parsed.str("op")
      ?: return Json.write(linkedMapOf("ok" to false, "error" to "invalid-request"))
    return Json.write(call(op))
  }

  fun pairEnvelope(pairingUrl: String): String = Json.write(pairing.pair(pairingUrl))

  /**
   * The session seam Mirror uses: a pinned `appshare/1` socket to a saved
   * Mac. The caller owns the result and must release it.
   */
  fun dialSession(macID: String): DialedSession = sessionDialer.dial(macID)

  fun macs(): List<Map<String, Any?>> = store.list().map { mac ->
    linkedMapOf<String, Any?>("macID" to mac.macID, "name" to mac.name)
  }

  private fun call(op: String): Map<String, Any?> {
    NetworkCallPolicy.refusal(op)?.let { return failure(it) }
    return when (op) {
      "start" -> {
        controller.foreground(stateDir.absolutePath)
        linkedMapOf("ok" to true)
      }
      "status" -> statusPayload()
      "login" -> {
        controller.requestLogin()
        linkedMapOf("ok" to true)
      }
      "stop" -> {
        authURL = null
        controller.background()
        linkedMapOf("ok" to true)
      }
      "logout" -> {
        authURL = null
        controller.logout()
        linkedMapOf("ok" to true)
      }
      else -> failure(NetworkCallPolicy.NOT_ALLOWED)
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

  private fun failure(code: String): Map<String, Any?> = NetworkPairing.failure(code)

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
