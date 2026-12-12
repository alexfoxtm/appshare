package expo.modules.appsharenetwork

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.nsd.NsdManager
import android.os.Handler
import android.os.Looper
import sill.protocol.DeviceIdentity
import sill.protocol.RecognitionTag
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.IOException

/** Only a live attributed resolver result can construct an enrollment channel. */
class LanEnrollment(context: Context) : AutoCloseable {
  private val browser = AndroidLanBrowse.Browser(
    checkNotNull(context.getSystemService(ConnectivityManager::class.java)),
    checkNotNull(context.getSystemService(NsdManager::class.java)),
    Handler(Looper.getMainLooper()), object : LanOwnerSource {
      override fun currentOwners() = emptyList<LanOwner>()
      override fun refreshOwners() = Unit
    }, wifiOnly = true, enrolling = true,
  )

  fun start() = browser.start()
  fun services() = browser.services()
  val unavailable get() = browser.state == AndroidLanBrowse.State.NETWORK_UNAVAILABLE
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
    fun channel(pin: ByteArray, identity: DeviceIdentity, deadline: Long, current: () -> Boolean): Channel =
      Channel(AndroidLanSession.pair(this, pin, identity, deadline, current))
  }

  class Channel internal constructor(private val attempt: LanSessionAttempt) : AutoCloseable {
    private lateinit var session: LanAuthenticatedSession
    fun open() { session = attempt.open() }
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
