package sill.android.embedded

import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import java.net.InetAddress
import java.net.ServerSocket
import java.security.KeyStore
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit.SECONDS
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSocket
import javax.net.ssl.X509TrustManager
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.B64u
import sill.protocol.DeviceIdentity
import sill.protocol.EmbeddedController
import sill.protocol.Json
import sill.protocol.Kind
import sill.protocol.MacId
import sill.protocol.MessageReader
import sill.protocol.NodeLinks
import sill.protocol.PairingProof
import sill.protocol.Tls
import sill.protocol.TokenProof
import sill.protocol.Wire

class NetworkPairQrTest {
    private val prefix = "appshare://network-pair?"
    private val pin = "ab".repeat(32)
    private val secret = "cd".repeat(32)

    @Test fun pairsToTheSelectedMacUsingTheQrPinAndOneUseBridge() {
        val node = "Mac-_" + "7".repeat(123)
        val phone = DeviceIdentity.generate()
        val mac = DeviceIdentity.generate()
        val macPin = mac.fingerprint.joinToString("") { "%02x".format(it) }
        val payload = "${prefix}pin=$macPin&secret=$secret&node=$node&v=1"
        val matrix = QRCodeWriter().encode(payload, BarcodeFormat.QR_CODE, 320, 320)
        val luminance = ByteArray(matrix.width * matrix.height) { index ->
            if (matrix[index % matrix.width, index / matrix.width]) 0 else 0xff.toByte()
        }
        val decoded = requireNotNull(decodeNetworkPairImage(luminance, matrix.width, matrix.height))
        val qr = requireNotNull(NetworkPairQr.parse(decoded))
        assertEquals(node, qr.nodeID)
        val bridgeProof = "12".repeat(32)
        val running = CountDownLatch(1)
        val closed = CountDownLatch(1)
        val server = Executors.newSingleThreadExecutor()

        try {
            ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { listener ->
                listener.soTimeout = 5_000
                val controller = EmbeddedController(
                    prepare = {},
                    transport = { raw ->
                        val request = Json.parseObject(raw.toByteArray()) ?: error("Bad fixture request")
                        when (request["op"]) {
                            "status" -> Json.write(mapOf("ok" to true, "state" to "running", "peers" to listOf(
                                mapOf("id" to node, "name" to "Fixture Mac", "online" to true),
                            )))
                            "dial" -> {
                                assertEquals(node, request["peer"])
                                Json.write(mapOf("ok" to true, "port" to listener.localPort, "handle" to "fixture", "token" to bridgeProof))
                            }
                            "close" -> {
                                assertEquals("fixture", request["handle"])
                                closed.countDown()
                                "{\"ok\":true}"
                            }
                            else -> "{\"ok\":true}"
                        }
                    },
                    links = object : NodeLinks {
                        override fun start() = true
                        override fun stop() = Unit
                    },
                    accountEnabled = { true },
                )
                controller.onStatus = { if (it.state == "running") running.countDown() }
                try {
                    controller.foreground("fixture")
                    assertTrue(running.await(5, SECONDS))
                    val exchange = server.submit<Unit> {
                        listener.accept().use { raw ->
                            raw.soTimeout = 5_000
                            assertArrayEquals(TokenProof.decode(bridgeProof), raw.getInputStream().readNBytes(32))
                            val socket = tlsServer(mac, phone).socketFactory.createSocket(raw, "sill", listener.localPort, true) as SSLSocket
                            socket.use {
                                it.useClientMode = false
                                it.needClientAuth = true
                                it.sslParameters = it.sslParameters.apply { applicationProtocols = arrayOf(Tls.PAIRING_ALPN) }
                                it.startHandshake()
                                val request = requireNotNull(MessageReader(it.getInputStream()).next())
                                val fields = requireNotNull(Json.parseObject(request.payload))
                                val key = requireNotNull(TokenProof.decode(secret))
                                assertEquals(Kind.PAIR_REQUEST, request.kind)
                                assertEquals("qr", fields["method"])
                                assertEquals(B64u.encode(PairingProof.deviceProof(key, phone.fingerprint, mac.fingerprint)), fields["proof"])
                                it.getOutputStream().write(Wire.encodeJson(Kind.PAIR_RESULT, mapOf(
                                    "ok" to true,
                                    "macID" to MacId.make(mac.fingerprint),
                                    "name" to "Fixture Mac",
                                    "proof" to B64u.encode(PairingProof.macProof(key, mac.fingerprint, phone.fingerprint)),
                                )))
                            }
                        }
                    }
                    val (paired, response) = qr.pair(node, controller, phone, "Fixture Fold", null)
                    exchange.get(5, SECONDS)
                    assertTrue(closed.await(5, SECONDS))
                    assertTrue(response.ok)
                    assertNotNull(paired)
                    assertArrayEquals(mac.fingerprint, paired?.fingerprint)
                } finally {
                    controller.shutdown()
                }
            }
        } finally {
            qr.close()
            server.shutdownNow()
        }
    }

    @Test fun declinesAmbiguousOrNonCanonicalInvitations() {
        val valid = "${prefix}v=1&node=n123&pin=$pin&secret=$secret"
        val rejected = listOf(
            valid + "&node=n456",
            valid + "&a=127.0.0.1",
            valid + "#fragment",
            valid + "&",
            valid.replace("node=n123", "node=%6e123"),
            valid.replace("node=n123", "node=n.123"),
            valid.replace("node=n123", "node=n+123"),
            valid.replace("node=n123", "node=${"1".repeat(129)}"),
            valid.replace("secret=$secret", "secret=${secret.take(32)}"),
            valid.replace("pin=$pin", "pin=${pin.uppercase()}"),
            valid.replace("&pin=$pin", ""),
            valid.replace("v=1", "v=2"),
            valid.replace("network-pair?", "network-pair/?"),
            " $valid",
            "sill://pair?v=1&node=n123&pin=$pin&secret=$secret",
        )
        rejected.forEach { text -> assertNull(NetworkPairQr.parse(text)) }
    }

    private fun tlsServer(mac: DeviceIdentity, phone: DeviceIdentity): SSLContext {
        val password = "fixture".toCharArray()
        val keys = KeyStore.getInstance("PKCS12").apply {
            load(null, null)
            setKeyEntry("mac", mac.privateKey, password, arrayOf(mac.certificate))
        }
        val manager = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply {
            init(keys, password)
        }
        val trust = object : X509TrustManager {
            override fun getAcceptedIssuers() = arrayOf(phone.certificate)

            override fun checkClientTrusted(chain: Array<X509Certificate>, authType: String) {
                if (chain.singleOrNull() != phone.certificate) throw CertificateException("Unexpected fixture phone")
            }

            override fun checkServerTrusted(chain: Array<X509Certificate>, authType: String) =
                throw CertificateException("Server trust isn't used in this fixture")
        }
        return SSLContext.getInstance("TLSv1.3").apply { init(manager.keyManagers, arrayOf(trust), null) }
    }
}
