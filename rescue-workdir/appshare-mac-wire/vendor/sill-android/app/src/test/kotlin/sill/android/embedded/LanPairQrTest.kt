package sill.android.embedded

import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import java.net.InetAddress
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import sill.protocol.B64u
import sill.protocol.MacId

class LanPairQrTest {
    private val pin = ByteArray(32) { it.toByte() }
    private val secret = ByteArray(16) { (20 + it).toByte() }
    private val link = "appshare://pair?v=1&m=${MacId.make(pin)}&k=${B64u.encode(pin)}" +
        "&s=${B64u.encode(secret)}&n=Fixture%20Mac&p=58943"

    @Test fun aScannedMacLinkRetainsOnlyLanCandidates() {
        val payload = link + "&a=192.168.1.9&a=public.example.org&a=100.64.12.1&a=Mac-mini.local:58944&a=fd01::1"
        val image = QRCodeWriter().encode(payload, BarcodeFormat.QR_CODE, 320, 320)
        val luminance = ByteArray(image.width * image.height) { index ->
            if (image[index % image.width, index / image.width]) 0 else 0xff.toByte()
        }
        val scanned = requireNotNull(decodeNetworkPairImage(luminance, image.width, image.height))
        val parsed = requireNotNull(parseLanPairQr(scanned))
        try {
            assertEquals("Fixture Mac", parsed.name)
            assertArrayEquals(pin, parsed.fingerprint)
            assertArrayEquals(secret, parsed.secret)
            assertEquals(
                listOf("192.168.1.9" to 58943, "10.2.3.4" to 58944, "fd01::1" to 58943),
                resolveLanPairAddresses(parsed.addresses) { host ->
                    assertEquals("Mac-mini.local.", host)
                    arrayOf(InetAddress.getByAddress(byteArrayOf(10, 2, 3, 4)))
                },
            )
        } finally {
            parsed.secret.fill(0)
        }
    }

    @Test fun lanScanRejectsOtherSchemesAndUnusableRoutes() {
        val embedded = "appshare://network-pair?v=1&node=fixture&pin=${"ab".repeat(32)}&secret=${"cd".repeat(32)}"
        listOf(
            embedded,
            link.replace("appshare://", "sill://") + "&a=192.168.1.9",
            link + "&a=1.1.1.1&a=127.0.0.1&a=100.99.2.2&a=fd7a:115c:a1e0::3&a=mac.ts.net",
            link + "&a=10.2.3.256",
            link + "&a=192.168.1.9&n=broken%",
            link + "&a=192.168.1.9#fragment",
        ).forEach { assertNull(parseLanPairQr(it)) }
        // LAN names must resolve solely to local addresses before a numeric destination is returned.
        val mixed = resolveLanPairAddresses(listOf("fake.local" to 58943)) {
            arrayOf(InetAddress.getByAddress(byteArrayOf(10, 2, 3, 4)), InetAddress.getByAddress(byteArrayOf(1, 1, 1, 1)))
        }
        assertEquals(emptyList<Pair<String, Int>>(), mixed)
    }
}
