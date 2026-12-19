package expo.modules.appsharenetwork

import expo.modules.appsharenetwork.LanSessionOpenError.Reason
import sill.protocol.Crypto
import sill.protocol.DeviceIdentity
import sill.protocol.LanTlsConstants
import sill.protocol.Spki
import java.io.IOException
import java.net.Socket
import java.security.Principal
import java.security.PrivateKey
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import javax.net.ssl.SNIHostName
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLEngine
import javax.net.ssl.SSLSocket
import javax.net.ssl.X509ExtendedKeyManager
import javax.net.ssl.X509ExtendedTrustManager

/** TLS over the already checked LAN TCP socket, using the existing device key. */
internal object LanPinnedTls {
  fun handshake(raw: Socket, identity: DeviceIdentity, pin: ByteArray?, pairing: Boolean = false): SSLSocket {
    val alpn = if (pairing) LanTlsConstants.PAIRING_ALPN else LanTlsConstants.SESSION_ALPN
    val trust = PinTrust(pin)
    // An attempt gets its own context, so it cannot resume another attempt's TLS session.
    val context = SSLContext.getInstance("TLSv1.3")
    context.init(arrayOf(DeviceKeys(identity)), arrayOf(trust), Crypto.random)
    val socket = context.socketFactory.createSocket(raw, LanTlsConstants.SERVER_NAME, raw.port, false) as SSLSocket
    try {
      socket.sslParameters = socket.sslParameters.apply {
        protocols = arrayOf("TLSv1.3")
        applicationProtocols = arrayOf(alpn)
        serverNames = listOf(SNIHostName(LanTlsConstants.SERVER_NAME))
        endpointIdentificationAlgorithm = null
      }
      socket.startHandshake()
      if (!trust.matched) throw LanSessionOpenError(Reason.PIN)
      if (socket.applicationProtocol != alpn) throw LanSessionOpenError(Reason.ALPN)
      if (socket.session.protocol != "TLSv1.3" ||
        socket.session.localCertificates?.firstOrNull() != identity.certificate) {
        throw LanSessionOpenError(Reason.TRANSPORT)
      }
      // An idle Mirror link is healthy, so reads stay unbounded; the bounded
      // TCP keepalive enabled by the dialer is what errors a silent peer.
      socket.soTimeout = 0
      return socket
    } catch (error: Exception) {
      // The attempt owns the TCP socket. Close it before disposing TLS so a
      // stalled peer cannot block teardown on a TLS close notification.
      try { raw.close() } catch (_: IOException) {}
      try { socket.close() } catch (_: IOException) {}
      if (trust.refused) throw LanSessionOpenError(Reason.PIN)
      throw error
    }
  }

  private class DeviceKeys(private val identity: DeviceIdentity) : X509ExtendedKeyManager() {
    private val alias = "appshare"
    override fun getClientAliases(keyType: String?, issuers: Array<out Principal>?) = arrayOf(alias)
    override fun chooseClientAlias(keyType: Array<out String>?, issuers: Array<out Principal>?, socket: Socket?) = alias
    override fun chooseEngineClientAlias(keyType: Array<out String>?, issuers: Array<out Principal>?, engine: SSLEngine?) = alias
    override fun getServerAliases(keyType: String?, issuers: Array<out Principal>?): Array<String>? = null
    override fun chooseServerAlias(keyType: String?, issuers: Array<out Principal>?, socket: Socket?): String? = null
    override fun getCertificateChain(alias: String?): Array<X509Certificate> = arrayOf(identity.certificate)
    override fun getPrivateKey(alias: String?): PrivateKey = identity.privateKey
  }

  private class PinTrust(private val pin: ByteArray?) : X509ExtendedTrustManager() {
    @Volatile var matched = false
      private set
    @Volatile var refused = false
      private set

    override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
      val spki = chain?.firstOrNull()?.let { leaf ->
        try { Spki.fromCertificate(leaf.encoded) } catch (_: Exception) { null }
      }
      val prefix = Spki.P256_PREFIX
      val valid = spki != null && spki.size == prefix.size + 65 && spki[prefix.size] == 4.toByte() &&
        spki.copyOfRange(0, prefix.size).contentEquals(prefix)
      // A typed code dials with no pin: the PAKE binds this key and the six
      // digits are what the person trusts. Every other path pins exactly.
      matched = valid && (pin == null || Crypto.equal(Spki.fingerprint(spki!!), pin))
      if (!matched) {
        refused = true
        throw CertificateException("pin refused")
      }
    }

    override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?, socket: Socket?) =
      checkServerTrusted(chain, authType)
    override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?, engine: SSLEngine?) =
      checkServerTrusted(chain, authType)

    override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?): Unit =
      throw CertificateException("client trust is unavailable")
    override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?, socket: Socket?) =
      checkClientTrusted(chain, authType)
    override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?, engine: SSLEngine?) =
      checkClientTrusted(chain, authType)

    override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
  }
}
