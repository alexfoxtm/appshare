package expo.modules.appsharenetwork

import sill.protocol.DeviceIdentity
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

internal class LanTlsFixture(
  val mac: DeviceIdentity,
  val phone: DeviceIdentity,
  private val alpn: String?,
) : AutoCloseable {
  private val server = ServerSocket(0, 1, InetAddress.getByAddress(byteArrayOf(127, 0, 0, 1)))
  private val pool: ExecutorService = Executors.newSingleThreadExecutor()
  private val context = serverContext()

  val port: Int get() = server.localPort

  /** Runs one accepted connection on the fixture thread. */
  fun <T> serve(block: (SSLSocket) -> T): CompletableFuture<T> =
    CompletableFuture.supplyAsync({
      server.accept().use { raw ->
        raw.soTimeout = 120_000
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
