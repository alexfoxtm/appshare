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
class IdentityUnverified : Exception("the Mac key was not verified")

class LinkTransport private constructor(
  private val socket: SSLSocket,
  private val onFrame: (ByteArray) -> Unit,
  private val onEnd: () -> Unit,
) {
  private val output = DataOutputStream(socket.outputStream)

  fun send(frame: ByteArray) {
    if (frame.size > MAX_FRAME) {
      close()
      onEnd()
      throw IllegalStateException("frame too large")
    }
    synchronized(this) {
      output.writeInt(frame.size)
      output.write(frame)
      output.flush()
    }
  }

  /** Starts the reader. The owner installs the session first. */
  fun start() {
    readLoop()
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
        try {
          socket.close()
        } catch (_: Exception) {
        }
        onEnd()
      }
    }
  }

  companion object {
    const val ALPN = "appshare-rpc/1"
    const val SERVER_NAME = "appshare"
    const val HANDSHAKE_MS = 20_000
    internal const val MAX_FRAME = 4 * 1024 * 1024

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
      val deadline = System.nanoTime() + HANDSHAKE_MS * 1_000_000L
      fun remaining(): Int = (((deadline - System.nanoTime()) / 1_000_000L).coerceAtLeast(1)).toInt()
      val finished = java.util.concurrent.atomic.AtomicBoolean(false)
      val timedOut = java.util.concurrent.atomic.AtomicBoolean(false)
      val watchdog = Thread {
        try {
          Thread.sleep(remaining().toLong())
          if (finished.compareAndSet(false, true)) {
            timedOut.set(true)
            raw.close()
          }
        } catch (_: Exception) {
        }
      }
      watchdog.isDaemon = true
      watchdog.start()
      try {
        raw.tcpNoDelay = true
        raw.connect(InetSocketAddress("127.0.0.1", port), remaining())
        raw.soTimeout = remaining()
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
        try {
          val parameters = socket.sslParameters
          parameters.protocols = arrayOf("TLSv1.3")
          parameters.applicationProtocols = arrayOf(ALPN)
          parameters.serverNames = listOf(SNIHostName(SERVER_NAME))
          parameters.endpointIdentificationAlgorithm = null
          socket.sslParameters = parameters
          socket.soTimeout = remaining()
          socket.startHandshake()
        } catch (error: Exception) {
          trust.refused?.let { throw PinRefused(it) }
          if (isNoAlpn(error)) throw AlpnRefused(null)
          if (trust.unverified || isMissingCertificate(error)) throw IdentityUnverified()
          throw error
        }
        trust.refused?.let {
          socket.close()
          throw PinRefused(it)
        }
        if (trust.presented == null) {
          socket.close()
          throw IdentityUnverified()
        }
        val negotiated = socket.applicationProtocol
        if (negotiated != ALPN) {
          socket.close()
          throw AlpnRefused(negotiated)
        }
        // One atomic winner: timeout, or transfer to the live session.
        if (System.nanoTime() >= deadline || !finished.compareAndSet(false, true)) {
          throw java.net.SocketTimeoutException("open timed out")
        }
        watchdog.interrupt()
        socket.soTimeout = 0
        return LinkTransport(socket, onFrame, onEnd)
      } catch (error: Exception) {
        watchdog.interrupt()
        try {
          raw.close()
        } catch (_: Exception) {
        }
        if (timedOut.get()) throw java.net.SocketTimeoutException("open timed out")
        throw error
      }
    }

    internal fun fingerprint(certificate: X509Certificate): String {
      val digest = MessageDigest.getInstance("SHA-256").digest(certificate.publicKey.encoded)
      return Base64.getUrlEncoder().withoutPadding().encodeToString(digest)
    }

    private fun isMissingCertificate(error: Throwable?): Boolean {
      var current = error
      while (current != null) {
        val message = current.message.orEmpty()
        if (
          message.contains("PEER_DID_NOT_RETURN_A_CERTIFICATE", ignoreCase = true) ||
          message.contains("NO_CERTIFICATES_RETURNED", ignoreCase = true) ||
          message.contains("no certificate", ignoreCase = true)
        ) {
          return true
        }
        current = current.cause
      }
      return false
    }

    private fun isNoAlpn(error: Exception): Boolean {
      val text = "${error.message} ${error.cause?.message}"
      return text.contains("no application protocol", ignoreCase = true) ||
        text.contains("no_application_protocol", ignoreCase = true)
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
    @Volatile var unverified = false

    private fun check(chain: Array<out X509Certificate>?) {
      val leaf = chain?.firstOrNull() ?: run {
        unverified = true
        throw CertificateException("no certificate")
      }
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
