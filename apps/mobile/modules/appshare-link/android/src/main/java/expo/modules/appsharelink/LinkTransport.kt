package expo.modules.appsharelink

import java.io.DataInputStream
import java.io.DataOutputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.security.KeyStore
import java.security.MessageDigest
import java.security.Principal
import java.security.PrivateKey
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.util.Base64
import javax.net.ssl.SNIHostName
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLEngine
import javax.net.ssl.SSLSocket
import javax.net.ssl.X509ExtendedKeyManager
import javax.net.ssl.X509ExtendedTrustManager
import kotlin.concurrent.thread

// Ported from AppShare's Apache-2.0 source:
//   Sill Android protocol/src/main/kotlin/sill/protocol/Tls.kt
// The client half is kept: the proof write, TLS 1.3, the pinned-key trust
// manager and the ALPN check. See the module README for the notice.

class PinRefused(val presented: String?) : Exception("the Mac presented another key")
class AlpnRefused(val got: String?) : Exception("the Mac answered ALPN ${got ?: "none"}")

class LinkTransport private constructor(
  private val socket: SSLSocket,
  private val onFrame: (ByteArray) -> Unit,
  private val onEnd: () -> Unit,
) {
  private val output = DataOutputStream(socket.outputStream)

  fun send(frame: ByteArray) {
    synchronized(this) {
      output.writeInt(frame.size)
      output.write(frame)
      output.flush()
    }
  }

  fun close() {
    try {
      socket.close()
    } catch (_: Exception) {
    }
  }

  private fun readLoop() {
    thread(isDaemon = true, name = "appshare-link") {
      try {
        val input = DataInputStream(socket.inputStream)
        while (true) {
          val length = input.readInt()
          if (length <= 0 || length > MAX_FRAME) break
          val frame = ByteArray(length)
          input.readFully(frame)
          onFrame(frame)
        }
      } catch (_: Exception) {
      } finally {
        onEnd()
      }
    }
  }

  companion object {
    const val ALPN = "appshare-rpc/1"
    const val SERVER_NAME = "appshare"
    const val HANDSHAKE_MS = 20_000
    private const val MAX_FRAME = 4 * 1024 * 1024

    fun open(
      port: Int,
      proof: ByteArray,
      expectedFingerprint: String,
      identity: KeyStore.PrivateKeyEntry,
      onFrame: (ByteArray) -> Unit,
      onEnd: () -> Unit,
    ): LinkTransport {
      require(port in 1..65535 && proof.size == 32)
      val raw = Socket()
      try {
        raw.tcpNoDelay = true
        raw.connect(InetSocketAddress("127.0.0.1", port), HANDSHAKE_MS)
        raw.soTimeout = HANDSHAKE_MS
        // The bridge consumes these bytes locally before AppShare TLS starts.
        raw.getOutputStream().apply {
          write(proof)
          flush()
        }
        proof.fill(0)
        val trust = PinTrust(expectedFingerprint)
        val context = SSLContext.getInstance("TLSv1.3")
        context.init(arrayOf(IdentityKeyManager(identity)), arrayOf(trust), null)
        val socket = context.socketFactory.createSocket(raw, SERVER_NAME, port, true) as SSLSocket
        val parameters = socket.sslParameters
        parameters.protocols = arrayOf("TLSv1.3")
        parameters.applicationProtocols = arrayOf(ALPN)
        parameters.serverNames = listOf(SNIHostName(SERVER_NAME))
        parameters.endpointIdentificationAlgorithm = null
        socket.sslParameters = parameters
        try {
          socket.startHandshake()
        } catch (error: Exception) {
          trust.refused?.let { throw PinRefused(it) }
          throw error
        }
        trust.refused?.let {
          socket.close()
          throw PinRefused(it)
        }
        val negotiated = socket.applicationProtocol
        if (negotiated != ALPN) {
          socket.close()
          throw AlpnRefused(negotiated)
        }
        socket.soTimeout = 0
        val transport = LinkTransport(socket, onFrame, onEnd)
        transport.readLoop()
        return transport
      } catch (error: Exception) {
        try {
          raw.close()
        } catch (_: Exception) {
        }
        throw error
      }
    }

    internal fun fingerprint(certificate: X509Certificate): String {
      val digest = MessageDigest.getInstance("SHA-256").digest(certificate.publicKey.encoded)
      return Base64.getUrlEncoder().withoutPadding().encodeToString(digest)
    }

    internal fun equal(left: String, right: String): Boolean {
      val a = left.toByteArray()
      val b = right.toByteArray()
      if (a.size != b.size) return false
      var difference = 0
      for (index in a.indices) difference = difference or (a[index].toInt() xor b[index].toInt())
      return difference == 0
    }
  }

  private class IdentityKeyManager(
    private val identity: KeyStore.PrivateKeyEntry,
  ) : X509ExtendedKeyManager() {
    private val alias = "appshare"

    override fun getClientAliases(keyType: String?, issuers: Array<out Principal>?) = arrayOf(alias)
    override fun chooseClientAlias(
      keyType: Array<out String>?,
      issuers: Array<out Principal>?,
      socket: Socket?,
    ) = alias

    override fun chooseEngineClientAlias(
      keyType: Array<out String>?,
      issuers: Array<out Principal>?,
      engine: SSLEngine?,
    ) = alias

    override fun getServerAliases(keyType: String?, issuers: Array<out Principal>?): Array<String>? = null
    override fun chooseServerAlias(
      keyType: String?,
      issuers: Array<out Principal>?,
      socket: Socket?,
    ): String? = null

    override fun getCertificateChain(alias: String?): Array<X509Certificate> =
      identity.certificateChain.filterIsInstance<X509Certificate>().toTypedArray()

    override fun getPrivateKey(alias: String?): PrivateKey = identity.privateKey
  }

  private class PinTrust(
    private val expected: String,
  ) : X509ExtendedTrustManager() {
    @Volatile var presented: String? = null
    @Volatile var refused: String? = null

    private fun check(chain: Array<out X509Certificate>?) {
      val leaf = chain?.firstOrNull() ?: throw CertificateException("no certificate")
      val fingerprint = fingerprint(leaf)
      presented = fingerprint
      if (!equal(fingerprint, expected)) {
        refused = fingerprint
        throw CertificateException("pin refused")
      }
    }

    override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) = check(chain)
    override fun checkServerTrusted(
      chain: Array<out X509Certificate>?,
      authType: String?,
      socket: Socket?,
    ) = check(chain)

    override fun checkServerTrusted(
      chain: Array<out X509Certificate>?,
      authType: String?,
      engine: SSLEngine?,
    ) = check(chain)

    override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) =
      throw CertificateException("client")

    override fun checkClientTrusted(
      chain: Array<out X509Certificate>?,
      authType: String?,
      socket: Socket?,
    ) = throw CertificateException("client")

    override fun checkClientTrusted(
      chain: Array<out X509Certificate>?,
      authType: String?,
      engine: SSLEngine?,
    ) = throw CertificateException("client")

    override fun getAcceptedIssuers(): Array<X509Certificate> = arrayOf()
  }
}
