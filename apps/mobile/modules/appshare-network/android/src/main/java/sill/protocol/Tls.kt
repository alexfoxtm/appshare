package sill.protocol

import java.io.IOException
import java.net.InetAddress
import java.net.InetSocketAddress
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

/**
 * TLS 1.3 to a Mac's door (RemoteTLS.swift): both ends present self-signed P-256 certificates and
 * trust is the pin, the SHA-256 of the Mac's SPKI, never a CA or a host name. ALPN `appshare/1` for a
 * session, `appshare-pair/1` for one pairing exchange.
 */
object Tls {
    const val SESSION_ALPN = LanTlsConstants.SESSION_ALPN
    const val PAIRING_ALPN = LanTlsConstants.PAIRING_ALPN
    const val SERVER_NAME = LanTlsConstants.SERVER_NAME
    const val DIAL_TIMEOUT_MS = LanTlsConstants.DIAL_TIMEOUT_MS
    /** Cold DERP setup. LAN dials keep [DIAL_TIMEOUT_MS]. */
    const val EMBEDDED_HANDSHAKE_MS = 20_000

    /** The Mac presented another key than the one this device paired with. */
    class PinRefused(val presented: ByteArray) : IOException("the Mac presented another key")

    class AlpnRefused(val got: String?) : IOException("the Mac answered ALPN ${got ?: "none"}")

    class Connection(val socket: Socket, val macFingerprint: ByteArray?)

    /**
     * Dials [host]:[port] and completes the handshake. With [pin] the Mac's key must match it or
     * [PinRefused] is thrown before a byte is sent; without one any key is taken (pairing by code,
     * where the proofs bind both keys, and a door that lets any device in).
     */
    fun connect(host: String, port: Int, identity: DeviceIdentity, alpn: String, pin: ByteArray?,
                timeoutMs: Int = DIAL_TIMEOUT_MS, shareTimeout: Boolean = false): Connection =
        connectDirect(directEndpoint(host, port), identity, alpn, pin, timeoutMs, shareTimeout)

    internal fun connectDirect(endpoint: InetSocketAddress, identity: DeviceIdentity, alpn: String, pin: ByteArray?,
                               timeoutMs: Int, shareTimeout: Boolean, raw: Socket = Socket()): Connection {
        try {
            raw.tcpNoDelay = true
            val started = System.nanoTime()
            raw.connect(endpoint, timeoutMs)
            val elapsed = if (shareTimeout) (System.nanoTime() - started) / 1_000_000 else 0
            val remaining = timeoutMs - elapsed
            if (remaining <= 0) throw java.net.SocketTimeoutException("direct dial timed out")
            raw.soTimeout = remaining.toInt()
            return layer(raw, identity, alpn, pin)
        } catch (e: Exception) {
            try { raw.close() } catch (_: Exception) {}
            throw e
        }
    }

    // Pairing, reconnect, and ordinary local streaming use this same lookup.
    // Pin the socket to an approved DNS answer so it cannot resolve again on connect.
    internal fun directEndpoint(host: String, port: Int,
                                resolve: (String) -> Array<InetAddress> = InetAddress::getAllByName): InetSocketAddress {
        if (host.isBlank() || !NetAddress.allowsDirect(host)) throw IOException("no local path")
        val addresses = resolve(host)
        if (addresses.isEmpty() || addresses.any { it.isAnyLocalAddress || it.isLoopbackAddress || it.isMulticastAddress } ||
            !NetAddress.allowsDirect(host, addresses.map { it.hostAddress.orEmpty().substringBefore('%') })) {
            throw IOException("no local path")
        }
        return InetSocketAddress(addresses.first(), port)
    }

    /**
     * TLS on a socket that already carries the embedded bridge preamble.
     * The peer must be 127.0.0.1. The pin is checked before the caller sends a pairing proof.
     */
    fun handshake(connected: Socket, identity: DeviceIdentity, alpn: String, pin: ByteArray?,
                  timeoutMs: Int = EMBEDDED_HANDSHAKE_MS): Connection {
        val remote = connected.inetAddress?.address
        val loopback = remote != null && remote.size == 4 &&
            remote[0] == 127.toByte() && remote[1] == 0.toByte() && remote[2] == 0.toByte() && remote[3] == 1.toByte()
        if (!loopback) {
            try { connected.close() } catch (_: Exception) {}
            throw IOException("bridge")
        }
        connected.soTimeout = timeoutMs
        return try {
            layer(connected, identity, alpn, pin)
        } catch (e: Exception) {
            try { connected.close() } catch (_: Exception) {}
            throw e
        }
    }

    /** Pairing handshake on a prepared loopback socket, closed before return. */
    fun fingerprintOn(connected: Socket, identity: DeviceIdentity, pin: ByteArray? = null,
                      timeoutMs: Int = EMBEDDED_HANDSHAKE_MS): ByteArray? = try {
        val c = handshake(connected, identity, PAIRING_ALPN, pin, timeoutMs)
        try { c.socket.close() } catch (_: Exception) {}
        c.macFingerprint
    } catch (e: PinRefused) {
        throw e
    } catch (_: Exception) { null }

    private fun layer(raw: Socket, identity: DeviceIdentity, alpn: String, pin: ByteArray?): Connection {
        val trust = PinTrust(pin)
        val ctx = SSLContext.getInstance("TLSv1.3")
        ctx.init(arrayOf(IdentityKeys(identity)), arrayOf(trust), Crypto.random)
        val remotePort = (raw.remoteSocketAddress as? InetSocketAddress)?.port ?: raw.port
        val s = ctx.socketFactory.createSocket(raw, SERVER_NAME, remotePort, true) as SSLSocket
        val p = s.sslParameters
        p.protocols = arrayOf("TLSv1.3")
        p.applicationProtocols = arrayOf(alpn)
        p.serverNames = listOf(SNIHostName(SERVER_NAME))
        p.endpointIdentificationAlgorithm = null
        s.sslParameters = p
        try {
            s.startHandshake()
        } catch (e: IOException) {
            trust.refused?.let { throw PinRefused(it) }
            throw e
        }
        trust.refused?.let { s.close(); throw PinRefused(it) }
        val got = s.applicationProtocol
        if (got != alpn) { s.close(); throw AlpnRefused(got) }
        s.soTimeout = 0
        return Connection(s, trust.presented)
    }

    /**
     * Which key a door presents, without asking it for anything: a pairing connection (ALPN
     * appshare-pair/1) closed straight after its handshake, which a Mac neither counts as a refusal
     * nor answers. Null if the door could not be reached or did not speak TLS.
     */
    fun fingerprintOf(host: String, port: Int, identity: DeviceIdentity, timeoutMs: Int = DIAL_TIMEOUT_MS): ByteArray? = try {
        val c = connect(host, port, identity, PAIRING_ALPN, null, timeoutMs)
        try { c.socket.close() } catch (_: Exception) {}
        c.macFingerprint
    } catch (_: Exception) { null }

    /** A plain TCP connection: SillHost without --pairing, and development builds. */
    fun connectPlain(host: String, port: Int, timeoutMs: Int = DIAL_TIMEOUT_MS): Connection {
        val endpoint = directEndpoint(host, port)
        val raw = Socket()
        raw.tcpNoDelay = true
        raw.connect(endpoint, timeoutMs)
        return Connection(raw, null)
    }

    private class IdentityKeys(private val identity: DeviceIdentity) : X509ExtendedKeyManager() {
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
        @Volatile var presented: ByteArray? = null
        @Volatile var refused: ByteArray? = null

        private fun check(chain: Array<out X509Certificate>?) {
            val leaf = chain?.firstOrNull() ?: throw CertificateException("no certificate")
            val fp = Spki.fingerprint(Spki.fromCertificate(leaf.encoded))
            presented = fp
            if (pin != null && !Crypto.equal(fp, pin)) {
                refused = fp
                throw CertificateException("pin refused")
            }
        }

        override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) = check(chain)
        override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?, socket: Socket?) = check(chain)
        override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?, engine: SSLEngine?) = check(chain)
        override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) = throw CertificateException("client")
        override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?, socket: Socket?) = throw CertificateException("client")
        override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?, engine: SSLEngine?) = throw CertificateException("client")
        override fun getAcceptedIssuers(): Array<X509Certificate> = arrayOf()
    }
}
