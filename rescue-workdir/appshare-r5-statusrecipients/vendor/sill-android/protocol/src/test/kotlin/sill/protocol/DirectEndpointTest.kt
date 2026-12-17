package sill.protocol

import java.io.IOException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketAddress
import java.net.SocketTimeoutException
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

class DirectEndpointTest {
    @Test fun directSocketUsesTheAlreadyCheckedAddress() {
        val lan = InetAddress.getByAddress(byteArrayOf(192.toByte(), 168.toByte(), 5, 4))
        var lookups = 0
        val endpoint = Tls.directEndpoint("mac.local", 7455) { lookups++; arrayOf(lan) }
        assertEquals(1, lookups)
        assertEquals(lan, endpoint.address)
    }

    @Test fun unrelatedAliasCannotSelectTheStandaloneTailnet() {
        val lan = InetAddress.getByAddress(byteArrayOf(10, 0, 0, 2))
        val overlay = InetAddress.getByAddress(byteArrayOf(100, 68, 1, 2))
        assertFailsWith<IOException> {
            Tls.directEndpoint("mac.example", 7455) { arrayOf(lan, overlay) }
        }
    }

    @Test fun directTlsCanShareTheTcpHandshakeBudget() {
        val loopback = InetAddress.getByName("127.0.0.1")
        ServerSocket(0, 2, loopback).use { server ->
            val endpoint = InetSocketAddress(loopback, server.localPort)
            val identity = DeviceIdentity.generate()
            val budget = 500
            for (shared in listOf(false, true)) {
                val raw = object : Socket() {
                    var handshakeTimeout = 0
                    override fun connect(endpoint: SocketAddress, timeout: Int) {
                        assertEquals(budget, timeout)
                        Thread.sleep(100)
                        super.connect(endpoint, timeout)
                    }

                    override fun setSoTimeout(timeout: Int) {
                        super.setSoTimeout(timeout)
                        if (handshakeTimeout == 0) handshakeTimeout = timeout
                    }
                }
                // The listening socket accepts TCP in the kernel but sends no TLS record.
                assertFailsWith<SocketTimeoutException> {
                    Tls.connectDirect(endpoint, identity, Tls.SESSION_ALPN, null, budget, shared, raw)
                }
                if (shared) assertTrue(raw.handshakeTimeout in 1..400)
                else assertEquals(budget, raw.handshakeTimeout)
                assertTrue(raw.isClosed)
            }
        }
    }
}
