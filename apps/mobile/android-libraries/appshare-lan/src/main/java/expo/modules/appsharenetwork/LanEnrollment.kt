package expo.modules.appsharenetwork

import android.app.AppOpsManager
import android.content.Context
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.nsd.NsdManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import sill.protocol.DeviceIdentity
import sill.protocol.RecognitionTag
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.IOException

/** Only a live attributed resolver result can construct an enrollment channel. */
class LanEnrollment(context: Context) : AutoCloseable {
  companion object {
    const val LOCAL_PERMISSION = "android.permission.ACCESS_LOCAL_NETWORK"

    fun localNetworkAccess(context: Context): String {
      if (Build.VERSION.SDK_INT < 37) return "unknown"
      return try {
        val granted = context.checkSelfPermission(LOCAL_PERMISSION) == PackageManager.PERMISSION_GRANTED
        val op = AppOpsManager.permissionToOp(LOCAL_PERMISSION)
        val mode = op?.let {
          context.getSystemService(AppOpsManager::class.java)
            ?.checkOpNoThrow(it, context.applicationInfo.uid, context.packageName)
        }
        accessStatus(context.applicationInfo.targetSdkVersion, granted, mode)
      } catch (_: RuntimeException) {
        "unknown"
      }
    }

    internal fun accessStatus(target: Int, granted: Boolean, mode: Int?): String = when {
      mode == AppOpsManager.MODE_IGNORED || mode == AppOpsManager.MODE_ERRORED -> "denied"
      // Legacy targets can inherit access through INTERNET despite a missing explicit grant.
      !granted -> if (target >= 37) "denied" else "unknown"
      mode == AppOpsManager.MODE_ALLOWED || mode == AppOpsManager.MODE_DEFAULT -> "granted"
      else -> "unknown"
    }
  }

  private val application = context.applicationContext
  private val browser = AndroidLanBrowse.Browser(
    checkNotNull(context.getSystemService(ConnectivityManager::class.java)),
    checkNotNull(context.getSystemService(NsdManager::class.java)),
    Handler(Looper.getMainLooper()), object : LanOwnerSource {
      override fun currentOwners() = emptyList<LanOwner>()
      override fun refreshOwners() = Unit
    }, wifiOnly = true, enrolling = true,
    hostRoute = { EmulatorHostRoute.read(application) },
  )

  fun start() = browser.start { localNetworkAccess(application) == "denied" }
  fun services() = browser.services()
  val failureCode get() = when (browser.state) {
    AndroidLanBrowse.State.LOCAL_DENIED -> "local-denied"
    AndroidLanBrowse.State.NETWORK_UNAVAILABLE -> "no-wifi"
    AndroidLanBrowse.State.PLATFORM_UNAVAILABLE -> "unavailable"
    else -> null
  }
  override fun close() = browser.close()

  class Service internal constructor(
    internal val hit: LanBrowseHit,
    internal val connectivity: ConnectivityManager,
    internal val network: Network,
    internal val index: Int,
    private val current: () -> Boolean,
  ) {
    private val lifetime = LanRouteLifetime()
    val label get() = LanBrowseSeam.unescapeServiceName(hit.serviceName)
    val isCurrent get() = lifetime.isCurrent && current() && lifetime.isCurrent
    internal fun watch(close: () -> Unit) = lifetime.observe(close)
    internal fun retire() = lifetime.revoke()
    fun matches(key: ByteArray) = isCurrent && RecognitionTag.matches(hit.tag, key)
    /** A nil pin is the typed code's first dial, before the Mac's key is known. */
    fun channel(pin: ByteArray?, identity: DeviceIdentity, deadline: Long, current: () -> Boolean): Channel =
      Channel(AndroidLanSession.pair(this, pin, identity, deadline, current))
  }

  class Channel internal constructor(private val attempt: LanSessionAttempt) : AutoCloseable {
    private lateinit var session: LanAuthenticatedSession
    fun open() { session = attempt.open() }

    /** The Mac's key as TLS proved it; the code path learns its pin here. */
    fun macFingerprint(): ByteArray? = session.peerFingerprint()
    private fun socket() = session.socketIfCurrent() ?: throw IOException()
    fun checkCurrent() { socket() }
    fun send(payload: ByteArray) {
      require(payload.size in 1..4096)
      DataOutputStream(socket().getOutputStream()).apply {
        writeByte(19)
        writeDouble(System.currentTimeMillis() / 1000.0)
        writeByte(0)
        writeInt(payload.size)
        write(payload)
        flush()
      }
    }
    fun receive(): ByteArray = readResult(DataInputStream(socket().getInputStream()))
    override fun close() = attempt.close()
  }
}

internal fun readResult(input: DataInputStream): ByteArray {
  require(input.readUnsignedByte() == 20 && input.readDouble().isFinite() && input.readUnsignedByte() == 0)
  val length = input.readInt()
  require(length in 1..4096)
  return ByteArray(length).also { input.readFully(it) }
}
