package expo.modules.appsharenetwork

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import com.facebook.react.bridge.LifecycleEventListener
import com.facebook.react.bridge.ReactContext
import com.facebook.react.common.LifecycleState
import java.io.File
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermission
import java.util.concurrent.CompletionStage
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import sill.android.embedded.NativeInterfaces
import sill.android.embedded.NativeNode
import sill.protocol.ACCOUNT_REMOVED
import sill.protocol.ACCOUNT_SAVED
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
    readAccountEvidence = { runCatching { accountEvidence.readText() }.getOrNull() },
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
    publish = { state -> pairingEvents.publish(state) },
    releaseBridge = { bridge ->
      bridge.wipe()
      release(bridge.handle)
    },
    answers = answerExecutor,
    lock = scanner.lock,
  )

  /**
   * The one native interactive sign-in driver. It shares this runtime's
   * embedded controller, so start/login/stop are the same serialized engine
   * operations as every other caller, and it is the only path that opens the
   * verified login URL in the Android browser.
   */
  private val signInDriver = NetworkSignIn(object : SignInEngine {
    override fun signInStatus(): SignInStatus {
      val facts = controller.managementStatus()
      return SignInStatus(
        state = facts.snapshot.state,
        account = facts.snapshot.account,
        accountSaved = facts.accountSaved,
      )
    }

    override fun signInStart(onChecked: () -> Unit): Boolean = try {
      controller.foreground(stateDir.absolutePath, authorized = true, onChecked = onChecked)
      true
    } catch (_: Exception) {
      false
    }

    override fun signInStop(): Boolean = try {
      controller.background()
      true
    } catch (_: Exception) {
      false
    }

    override fun loginCurrent(ticket: Long) = controller.isCurrentLogin(ticket)

    override fun signInLogin(): Long? = try {
      controller.requestLogin()
    } catch (_: Exception) {
      null
    }
  })

  init {
    controller.onLoginUrl = { url, ticket -> signInDriver.onLoginUrl(url, ticket) }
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

  internal fun pairedFallback(): HomePairedFallback =
    HomePairedRoute(this, dialer, { controller.routeGeneration })

  // MARK: - PairingEngine (native only)

  override fun status(): NetStatus = snapshotStatus()

  override fun dial(peerId: String, timeoutMs: Long): NetBridge? = controller.dial(peerId, timeoutMs)

  override fun dial(peerId: String, timeoutMs: Long, settlement: CompletionStage<*>): NetBridge? =
    controller.dial(peerId, timeoutMs, settlement)

  override fun release(handle: String) = controller.release(handle)

  // MARK: - Native scanner / confirmation interface (never JavaScript)

  /** Codes Match for the displayed attempt; true only once the decision is recorded. */
  fun acceptComparison(attemptId: Long): Boolean = coordinator.accept(attemptId)

  /** Don't Match for the displayed attempt; the decision is recorded before the ack. */
  fun declineComparison(attemptId: Long): Boolean = coordinator.decline(attemptId)

  /** Cancels one displayed attempt (or the current one when null). */
  fun cancelPairing(attemptId: Long? = null): Boolean = coordinator.cancel(attemptId)

  // MARK: - JavaScript surface

  suspend fun callEnvelope(request: String): String {
    val parsed = try { Json.parse(request) as? Map<String, Any?> } catch (_: Exception) { null }
      ?: return Json.write(PairingCodes.failureMap(NetworkCallPolicy.INVALID_REQUEST))
    val op = parsed.str("op")
    NetworkCallPolicy.refusal(op, parsed.keys)?.let {
      return Json.write(PairingCodes.failureMap(it))
    }
    return Json.write(call(op!!))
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

  fun pairingStateJson(): String = Json.write(PairingScanPolicy.observable(coordinator.snapshot()))

  fun forgetPairing(peer: String): String =
    Json.write(scanner.forget(coordinator, peer) { store.forget(peer) })

  fun resetPairings(): String {
    dialer.cancelPending()
    return Json.write(
      scanner.reset(coordinator, clear = { store.forgetAll() }, forgetKey = { keys.delete() }),
    )
  }

  /** Mirror's native seam: pinned session to [peer], released exactly once by the caller. */
  fun dialSession(peer: String): DialedSession = try {
    dialer.dial(peer)
  } catch (error: StorageUnreadable) {
    throw NetError(PairingCodes.failure(error))
  }

  /**
   * The Expo sign-in entry: JS names one opaque request id, never a URL.
   * [owner] is the module instance; [active] is its liveness, and [react] is
   * the only foreground source (React's own lifecycle).
   */
  fun signIn(
    requestId: String,
    owner: Any,
    active: () -> Boolean,
    react: ReactContext?,
    reply: (String) -> Unit,
  ) {
    signInDriver.begin(requestId, owner, AndroidSignInHost(react), active) { payload ->
      reply(Json.write(payload))
    }
  }

  /** Synchronous cancel for exactly that request, even before its begin is dispatched. */
  fun cancelSignIn(requestId: String) = signInDriver.cancel(requestId)

  /** Module loss: ends only this owner's attempt. */
  fun cancelSignInForOwner(owner: Any) = signInDriver.cancelAll(owner)

  fun restoreIfEnabled() {
    // The controller reads its persisted opt-in on the engine executor.
    controller.foreground(stateDir.absolutePath)
  }

  private suspend fun call(op: String): Map<String, Any?> {
    return when (op) {
      "status" -> statusPayload()
      "stop" -> {
        val reset = signInDriver.beginReset()
          ?: return PairingCodes.failureMap(NetworkCallPolicy.BUSY)
        try {
          scanner.cancelAll(coordinator, "stopped")
          dialer.cancelPending()
          if (controller.stopAndWait()) acknowledged() else PairingCodes.failureMap("stop-failed")
        } finally {
          reset.close()
        }
      }
      "logout" -> {
        val reset = signInDriver.beginReset()
          ?: return PairingCodes.failureMap(NetworkCallPolicy.BUSY)
        try {
          scanner.cancelAll(coordinator, "logged-out")
          dialer.cancelPending()
          controller.logout(stateDir.absolutePath).toPayload()
        } finally {
          reset.close()
        }
      }
      else -> PairingCodes.failureMap(NetworkCallPolicy.NOT_ALLOWED)
    }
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
    val facts = controller.managementStatus()
    val snapshot = facts.snapshot
    return linkedMapOf<String, Any?>(
      "ok" to true,
      "state" to snapshot.state,
      "peers" to snapshot.peers.map { peer ->
        linkedMapOf<String, Any?>("id" to peer.id, "name" to peer.name, "online" to peer.online)
      },
      "name" to snapshot.name,
      "account" to snapshot.account,
      "remoteRevoked" to snapshot.remoteRevoked,
      // A stopped node is not a signed-out node. Account evidence and the
      // auto-start consent are reported separately, never inferred from
      // `state`, together with the native sign-out marker and generation.
      "accountSaved" to facts.accountSaved,
      "autoStartConsent" to facts.autoStartConsent,
      "canSignOut" to facts.canSignOut,
      "failure" to facts.failure,
      "generation" to facts.generation,
      "lastLogout" to facts.lastLogout?.toPayload(),
      // The Home Mirror path in use, exactly as the route decision observed
      // it. Stale records carry no address; the overlay path carries none.
      "path" to HomePathStatus.payload(controller.routeGeneration),
    ).filter { (key, value) -> value != null || key == "accountSaved" }
  }

  private fun snapshotStatus(): NetStatus {
    val snapshot = controller.snapshot
    return NetStatus(
      state = snapshot.state,
      name = snapshot.name,
      account = snapshot.account,
      tailnet = snapshot.tailnet,
      peers = snapshot.peers,
      authURL = null,
      remoteRevoked = snapshot.remoteRevoked,
    )
  }

  companion object {
    @Volatile
    private var instance: NetworkRuntime? = null

    private val scanner = PairingScanAdmission(
      admissions = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "appshare-scan-admission").apply { isDaemon = true }
      },
      actions = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "appshare-scan-actions").apply { isDaemon = true }
      },
    )

    private val pairingEvents by lazy {
      val main = Handler(Looper.getMainLooper())
      PairingModuleEvents { task -> main.post(task) }
    }

    internal fun ownsPairingModule(owner: Any): Boolean = pairingEvents.owns(owner)

    internal fun registerPairingModule(owner: Any, listener: (Map<String, Any?>) -> Unit) =
      pairingEvents.replace(owner, listener) { scanner.replaceModule(owner) }

    internal fun unregisterPairingModule(owner: Any) =
      pairingEvents.remove(owner) { scanner.removeModule(owner) }

    internal fun scannerProvider(owner: Any, context: Context): PairingScanProvider {
      val app = context.applicationContext
      return scanner.provider(owner) { peer ->
        val runtime = get(app)
        PairingScanAdmission.Target(runtime.coordinator, runtime.store.find(peer)?.name)
      }
    }

    /** Throws [NetError] with `unsupported-os` before accessing runtime dependencies. */
    fun get(context: Context): NetworkRuntime {
      AndroidSupport.requireSupported(Build.VERSION.SDK_INT)
      instance?.let { return it }
      return synchronized(this) {
        instance ?: NetworkRuntime(context.applicationContext).also { instance = it }
      }
    }

    /** Module loss from a lifecycle hook that may no longer have a React context. */
    internal fun cancelPendingSignIn(owner: Any) {
      instance?.cancelSignInForOwner(owner)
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

/**
 * The Android seam for [NetworkSignIn]. React's own lifecycle is the only
 * foreground source (no second application lifecycle composition): leaving it
 * retires a pre-handoff attempt, while the browser handoff is exempt because
 * it deliberately backgrounds the app. One daemon serial queue runs the
 * driver's engine steps, and the verified URL leaves only through the system
 * browser intent.
 */
internal class AndroidSignInHost(private val react: ReactContext?) : SignInHost {
  private val main = Handler(Looper.getMainLooper())

  override fun now(): Long = System.nanoTime() / 1_000_000L

  override fun isForeground(): Boolean = try {
    react?.lifecycleState == LifecycleState.RESUMED
  } catch (_: Exception) {
    false
  }

  override fun watchForeground(onLeave: () -> Unit): AutoCloseable {
    val context = react ?: return AutoCloseable {}
    val listener = object : LifecycleEventListener {
      override fun onHostResume() = Unit
      override fun onHostPause() = onLeave()
      override fun onHostDestroy() = onLeave()
    }
    if (!main.post { context.addLifecycleEventListener(listener) }) return AutoCloseable {}
    return AutoCloseable { main.post { context.removeLifecycleEventListener(listener) } }
  }

  override fun schedule(delayMs: Long, task: () -> Unit): AutoCloseable =
    DeadlineScheduler.default.schedule(delayMs, task)

  override fun serial(task: () -> Unit) {
    try {
      executor.execute(task)
    } catch (_: RejectedExecutionException) {
    }
  }

  override fun openBrowser(url: String, commit: () -> Boolean, result: (Boolean) -> Unit) {
    val posted = main.post {
      val context = react?.currentActivity
      if (context == null || context.isFinishing || context.isDestroyed || !isForeground()) return@post result(false)
      val opened = try {
        val uri = Uri.parse(url)
        if (uri.scheme != "https" || !OfficialLogin.allows(url)) false
        else {
          val intent = Intent(Intent.ACTION_VIEW, uri)
          if (!commit()) return@post result(false)
          context.startActivity(intent)
          true
        }
      } catch (_: Exception) {
        false
      }
      result(opened)
    }
    if (!posted) result(false)
  }

  private companion object {
    private val executor = Executors.newSingleThreadExecutor { runnable ->
      Thread(runnable, "appshare-sign-in").apply { isDaemon = true }
    }
  }
}
