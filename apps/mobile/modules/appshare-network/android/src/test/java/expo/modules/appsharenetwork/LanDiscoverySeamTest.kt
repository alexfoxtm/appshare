package expo.modules.appsharenetwork

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.MacId
import sill.protocol.PairedMac
import sill.protocol.RecognitionTag

/**
 * Pure JVM checks for the native LAN candidate seam (round 1/3). No NSD, no
 * sockets, no Android framework: synthetic IPv4/IPv6/interface fixtures and
 * wrong-proof cases only.
 */
class LanDiscoverySeamTest {
  private val pinA = ByteArray(32) { (it + 1).toByte() }
  private val keyA = ByteArray(32) { 0xA5.toByte() }
  private val pinB = ByteArray(32) { (it + 101).toByte() }
  private val keyB = ByteArray(32) { 0x5A.toByte() }
  private val macA = PairedMac(
    macID = MacId.make(pinA), name = "Studio", fingerprint = pinA,
    recognitionKey = keyA, nodeID = "node-a",
  )
  private val macB = PairedMac(
    macID = MacId.make(pinB), name = "Office", fingerprint = pinB,
    recognitionKey = keyB, nodeID = "node-b",
  )
  private val nonce = byteArrayOf(1, 2, 3, 4, 5, 6)
  private val tagA = RecognitionTag.make(keyA, nonce)

  private fun advert(
    host: String = "192.168.1.20",
    port: Int = 7455,
    txt: Map<String, String>? = null,
    kind: String = "wifi",
    type: String = "_appshare._tcp",
    domain: String = "local.",
    name: String = "Studio",
  ) = LanAdvertisement(
    serviceName = name, serviceType = type, domain = domain,
    txt = txt ?: mapOf("r" to tagA, "p" to "1"),
    hostLiteral = host, port = port, interfaceName = "wlan0", interfaceKind = kind,
  )

  @Test
  fun validIpv4WifiMatchesSavedMac() {
    val out = LanDiscoverySeam.select(listOf(advert()), listOf(macA, macB))
    assertEquals(1, out.size)
    assertEquals("node-a", out.single().nodeID)
    assertEquals("192.168.1.20", out.single().hostHint)
  }

  @Test
  fun serviceNameIsNeverTrusted() {
    val out = LanDiscoverySeam.select(listOf(advert(name = "Evil Twin")), listOf(macA))
    assertEquals("node-a", out.single().nodeID)
  }

  @Test
  fun txtKeysAreCaseInsensitive() {
    val out = LanDiscoverySeam.select(
      listOf(advert(txt = mapOf("R" to tagA, "P" to "1"))), listOf(macA),
    )
    assertEquals(1, out.size)
  }

  @Test
  fun openDoorMatchesButPlainNeverDoes() {
    val open = LanDiscoverySeam.select(
      listOf(advert(txt = mapOf("r" to tagA, "p" to "0"))), listOf(macA),
    )
    assertEquals(LanDoor.OPEN, open.single().door)
    assertTrue(LanDiscoverySeam.select(listOf(advert(txt = mapOf("r" to tagA))), listOf(macA)).isEmpty())
  }

  @Test
  fun wrongUnknownMissingAndMalformedTagsAreRejected() {
    val bad = if (tagA.endsWith("A")) tagA.dropLast(1) + "B" else tagA.dropLast(1) + "A"
    assertTrue(LanDiscoverySeam.select(listOf(advert(txt = mapOf("r" to bad, "p" to "1"))), listOf(macA)).isEmpty())
    val unknown = RecognitionTag.make(ByteArray(32) { 0x77 }, nonce)
    assertTrue(LanDiscoverySeam.select(listOf(advert(txt = mapOf("r" to unknown, "p" to "1"))), listOf(macA)).isEmpty())
    assertTrue(LanDiscoverySeam.select(listOf(advert(txt = mapOf("p" to "1"))), listOf(macA)).isEmpty())
    assertTrue(LanDiscoverySeam.select(listOf(advert(txt = mapOf("r" to "!!!", "p" to "1"))), listOf(macA)).isEmpty())
  }

  @Test
  fun ambiguousTagsNeverDial() {
    val twin = macA.copy(nodeID = "node-a2", name = "Studio 2")
    assertTrue(LanDiscoverySeam.select(listOf(advert()), listOf(macA, twin)).isEmpty())
  }

  @Test
  fun damagedRecordsAreDropped() {
    val shortKey = macA.copy(recognitionKey = ByteArray(8))
    assertTrue(LanDiscoverySeam.select(listOf(advert()), listOf(shortKey)).isEmpty())
    val forged = macA.copy(macID = macB.macID)
    assertTrue(LanDiscoverySeam.select(listOf(advert()), listOf(forged)).isEmpty())
  }

  @Test
  fun hostPolicyRejectsVpnPublicBadPortAndWrongRoute() {
    assertTrue(LanDiscoverySeam.select(listOf(advert(host = "100.64.0.5")), listOf(macA)).isEmpty())
    assertTrue(LanDiscoverySeam.select(listOf(advert(host = "fd7a:115c:a1e0::1")), listOf(macA)).isEmpty())
    assertTrue(LanDiscoverySeam.select(listOf(advert(host = "8.8.8.8")), listOf(macA)).isEmpty())
    assertTrue(LanDiscoverySeam.select(listOf(advert(host = "2001:db8::1")), listOf(macA)).isEmpty())
    assertTrue(LanDiscoverySeam.select(listOf(advert(port = 0)), listOf(macA)).isEmpty())
    assertTrue(LanDiscoverySeam.select(listOf(advert(kind = "cellular")), listOf(macA)).isEmpty())
    assertTrue(LanDiscoverySeam.select(listOf(advert(type = "_sill._tcp")), listOf(macA)).isEmpty())
    assertTrue(LanDiscoverySeam.select(listOf(advert(domain = "example.com.")), listOf(macA)).isEmpty())
  }

  @Test
  fun ipv6UlaAndLinkLocalPassLoopbackNeedsOptIn() {
    assertEquals(1, LanDiscoverySeam.select(listOf(advert(host = "fd00::5")), listOf(macA)).size)
    assertEquals(1, LanDiscoverySeam.select(listOf(advert(host = "fe80::1%wlan0")), listOf(macA)).size)
    assertTrue(LanDiscoverySeam.select(listOf(advert(host = "127.0.0.1")), listOf(macA)).isEmpty())
    assertEquals(
      1,
      LanDiscoverySeam.select(listOf(advert(host = "127.0.0.1")), listOf(macA), allowLoopback = true).size,
    )
  }

  @Test
  fun wiredMatchesLikeWifi() {
    assertEquals(1, LanDiscoverySeam.select(listOf(advert(kind = "wiredEthernet")), listOf(macA)).size)
  }
}
