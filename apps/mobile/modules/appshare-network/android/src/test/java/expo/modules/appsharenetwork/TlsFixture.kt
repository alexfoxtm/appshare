package expo.modules.appsharenetwork

import sill.protocol.DeviceIdentity
import sill.protocol.NetBridge
import sill.protocol.NetPeer
import sill.protocol.NetStatus
import java.net.InetAddress
import java.net.ServerSocket
import java.security.KeyStore
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSocket
import javax.net.ssl.X509TrustManager

/** An in-memory [KeyValueStore], so the store logic runs without Android. */
class MapStore(initial: Map<String, String> = emptyMap()) : KeyValueStore {
  val values = LinkedHashMap(initial)
  var failWrites = false
  var unreadable = false

  override fun getString(key: String): String? {
    if (unreadable) throw StorageUnreadable()
    return values[key]
  }

  override fun putString(key: String, value: String?): Boolean {
    if (failWrites) return false
    if (value == null) values.remove(key) else values[key] = value
    return true
  }
}

/** A [PairingEngine] whose bridge points at a loopback fixture. */
class FixtureEngine(
  private val port: Int,
  private val proof: ByteArray,
  private val status: NetStatus,
) : PairingEngine {
  var releases = 0
    private set
  var dials = 0
    private set
  var lastPeer: String? = null
    private set
  var lastTimeout: Long? = null
    private set

  override fun status(): NetStatus = status

  override fun dial(peerId: String, timeoutMs: Long): NetBridge {
    dials += 1
    lastPeer = peerId
    lastTimeout = timeoutMs
    return NetBridge(port, "fixture-handle", proof.copyOf())
  }

  override fun release(handle: String) {
    releases += 1
  }
}

fun runningStatus(node: String, name: String = "Fixture Mac"): NetStatus =
  NetStatus("running", null, null, null, listOf(NetPeer(node, name, true)), null, false)

/**
 * A loopback TLS door that can read the bridge preamble (32 proof bytes) and
 * then behaves like the Mac's door: P-256 on both ends, the client's key
 * checked, the phone as the only accepted client. Test keys only.
 */
class TlsFixture(
  val mac: DeviceIdentity,
  val phone: DeviceIdentity,
  private val alpn: String?,
  private val bridgePreamble: Boolean = true,
) : AutoCloseable {
  private val server = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1"))
  private val pool: ExecutorService = Executors.newSingleThreadExecutor()
  private val context = serverContext()

  val port: Int get() = server.localPort

  /** Runs one accepted connection on the fixture thread. */
  fun <T> serve(block: (SSLSocket) -> T): CompletableFuture<T> =
    CompletableFuture.supplyAsync({
      server.accept().use { raw ->
        raw.soTimeout = 120_000
        if (bridgePreamble) raw.getInputStream().readNBytes(32)
        val socket = context.socketFactory.createSocket(raw, "appshare", server.localPort, true) as SSLSocket
        socket.use {
          it.useClientMode = false
          it.needClientAuth = true
          it.sslParameters = it.sslParameters.apply {
            applicationProtocols = if (alpn == null) emptyArray() else arrayOf(alpn)
          }
          it.startHandshake()
          block(it)
        }
      }
    }, pool)

  override fun close() {
    try { server.close() } catch (_: Exception) {}
    pool.shutdownNow()
  }

  private fun serverContext(): SSLContext {
    val password = "fixture".toCharArray()
    val keys = KeyStore.getInstance("PKCS12").apply {
      load(null, null)
      setKeyEntry("mac", mac.privateKey, password, arrayOf(mac.certificate))
    }
    val manager = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply {
      init(keys, password)
    }
    val trust = object : X509TrustManager {
      override fun getAcceptedIssuers(): Array<X509Certificate> = arrayOf(phone.certificate)

      override fun checkClientTrusted(chain: Array<X509Certificate>, authType: String) {
        val leaf = chain.firstOrNull()
        if (leaf == null || !leaf.encoded.contentEquals(phone.certificate.encoded)) {
          throw CertificateException("Unexpected fixture phone")
        }
      }

      override fun checkServerTrusted(chain: Array<X509Certificate>, authType: String) =
        throw CertificateException("Server trust is not used in this fixture")
    }
    return SSLContext.getInstance("TLSv1.3").apply {
      init(manager.keyManagers, arrayOf(trust), null)
    }
  }
}
