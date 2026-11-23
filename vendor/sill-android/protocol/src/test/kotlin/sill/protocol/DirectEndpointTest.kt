package sill.protocol

import java.io.IOException
import java.net.InetAddress
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith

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
}
