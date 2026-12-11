package expo.modules.appsharenetwork

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.MacId
import sill.protocol.PairedMac
import sill.protocol.RecognitionTag

/**
 * Offline checks for the native LAN browse/resolve seam (R1/3). No NSD, no
 * sockets, no Android framework: synthetic resolve events, cancel/generation
 * rotation, duplicate TXT + rename handling, numeric address picks, and the
 * R2-N1 hardening (stray-colon IPv6, embedded NUL, no-resolver numeric
 * parser, canonical dedup).
 */
class LanBrowseSeamTest {
  private val pinA = ByteArray(32) { (it + 1).toByte() }
  private val keyA = ByteArray(32) { 0xA5.toByte() }
  private val macA = PairedMac(
    macID = MacId.make(pinA), name = "Studio", fingerprint = pinA,
    recognitionKey = keyA, nodeID = "node-a",
  )
  private val nonce = byteArrayOf(1, 2, 3, 4, 5, 6)
  private val tagA = RecognitionTag.make(keyA, nonce)

  private fun endpoint(
    host: String = "192.168.1.20",
    port: Int = 7455,
    entries: List<LanTxtEntry>? = null,
    map: Map<String, String>? = null,
    name: String = "Studio",
    iface: String = "wlan0",
    kind: String = "wifi",
  ) = LanResolvedEndpoint(
    serviceName = name, hostLiteral = host, port = port,
    iface = LanInterfaceIdentity(name = iface, kind = kind),
    txtEntries = entries ?: listOf(LanTxtEntry("r", tagA), LanTxtEntry("p", "1")),
    txtMap = map ?: emptyMap(),
  )

  @Test
  fun validEndpointNormalizes() {
    val hit = LanBrowseSeam.normalizeEndpoint(endpoint())!!
    assertEquals("192.168.1.20", hit.hostHint)
    assertEquals(LanDoor.PAIRING_REQUIRED, hit.door)
    assertEquals(tagA, hit.tag)
  }

  @Test
  fun rawEntriesWinOverLossyMap() {
    // Lossy Map says open, raw wire says pairing-required: raw wins.
    val ep = endpoint(
      entries = listOf(LanTxtEntry("r", tagA), LanTxtEntry("p", "1")),
      map = mapOf("r" to tagA, "p" to "0"),
    )
    assertEquals(LanDoor.PAIRING_REQUIRED, LanBrowseSeam.normalizeEndpoint(ep)!!.door)
  }

  @Test
  fun caseVariantDuplicatesRejectWhereDetectable() {
    val ambiguousR = endpoint(entries = listOf(LanTxtEntry("r", tagA), LanTxtEntry("R", tagA), LanTxtEntry("p", "1")))
    assertTrue(LanBrowseSeam.normalizeEndpoint(ambiguousR) == null)
    val ambiguousP = endpoint(entries = listOf(LanTxtEntry("r", tagA), LanTxtEntry("p", "1"), LanTxtEntry("P", "0")))
    assertTrue(LanBrowseSeam.normalizeEndpoint(ambiguousP) == null)
    // Unrelated duplicate-case keys are ignored.
    val unrelated = endpoint(entries = listOf(LanTxtEntry("r", tagA), LanTxtEntry("p", "1"), LanTxtEntry("X", "1"), LanTxtEntry("x", "2")))
    assertTrue(LanBrowseSeam.normalizeEndpoint(unrelated) != null)
  }

  @Test
  fun barePStaysPairingRequired() {
    val ep = endpoint(entries = listOf(LanTxtEntry("r", tagA), LanTxtEntry("p", "")))
    assertEquals(LanDoor.PAIRING_REQUIRED, LanBrowseSeam.normalizeEndpoint(ep)!!.door)
  }

  @Test
  fun plainDoorNeverBinds() {
    val ep = endpoint(entries = listOf(LanTxtEntry("r", tagA)))
    assertTrue(LanBrowseSeam.normalizeEndpoint(ep) == null)
  }

  @Test
  fun noStandInInterface() {
    assertTrue(LanBrowseSeam.normalizeEndpoint(endpoint(iface = "", kind = "wifi")) == null)
    assertTrue(LanBrowseSeam.normalizeEndpoint(endpoint(iface = "wlan0", kind = "cellular")) == null)
    assertTrue(LanBrowseSeam.normalizeEndpoint(endpoint(iface = "wlan0", kind = "")) == null)
  }

  @Test
  fun strictServiceAndPort() {
    assertTrue(LanBrowseSeam.normalizeEndpoint(endpoint(port = 0)) == null)
    assertTrue(LanBrowseSeam.normalizeEndpoint(endpoint(), serviceType = "_sill._tcp") == null)
    assertTrue(LanBrowseSeam.normalizeEndpoint(endpoint(), domain = "example.com.") == null)
  }

  @Test
  fun strayColonIpv6Rejected() {
    assertTrue(LanBrowseSeam.normalizeEndpoint(endpoint(host = ":fd00::5")) == null)
    assertTrue(LanBrowseSeam.normalizeEndpoint(endpoint(host = "fd00:::5")) == null)
    assertTrue(LanBrowseSeam.normalizeEndpoint(endpoint(host = "fd00::5:")) == null)
    // Canonical form still passes.
    assertEquals("fd00::5", LanBrowseSeam.normalizeEndpoint(endpoint(host = "fd00::5"))!!.hostHint)
  }

  @Test
  fun embeddedNulRejects() {
    assertTrue(LanBrowseSeam.normalizeEndpoint(endpoint(host = "192.168.1.20\u0000")) == null)
    assertTrue(LanBrowseSeam.normalizeEndpoint(endpoint(name = "Stu\u0000dio")) == null)
    val nulTxt = endpoint(entries = listOf(LanTxtEntry("r", tagA + "\u0000"), LanTxtEntry("p", "1")))
    assertTrue(LanBrowseSeam.normalizeEndpoint(nulTxt) == null)
    val nulKey = endpoint(entries = listOf(LanTxtEntry("r\u0000", tagA), LanTxtEntry("p", "1")))
    assertTrue(LanBrowseSeam.normalizeEndpoint(nulKey) == null)
  }

  @Test
  fun numericParserNeverResolves() {
    // Names, brackets, zones on v4/ULA, and tailnet shapes all reject without DNS.
    assertTrue(LanBrowseSeam.normalizeEndpoint(endpoint(host = "mac-mini.local")) == null)
    assertTrue(LanBrowseSeam.normalizeEndpoint(endpoint(host = "[fd00::5]")) == null)
    assertTrue(LanBrowseSeam.normalizeEndpoint(endpoint(host = "192.168.1.20%wlan0")) == null)
    assertTrue(LanBrowseSeam.normalizeEndpoint(endpoint(host = "fd00::5%wlan0")) == null)
    assertTrue(LanBrowseSeam.normalizeEndpoint(endpoint(host = "100.64.0.5")) == null)
    assertTrue(LanBrowseSeam.normalizeEndpoint(endpoint(host = "fd7a:115c:a1e0::1")) == null)
    assertTrue(LanBrowseSeam.normalizeEndpoint(endpoint(host = "::ffff:192.168.1.20")) == null)
  }

  @Test
  fun canonicalDedupCollapsesSpellingsAndRenames() {
    val hitLong = LanBrowseSeam.normalizeEndpoint(endpoint(host = "fd00:0:0:0:0:0:0:5"))!!
    val hitShort = LanBrowseSeam.normalizeEndpoint(endpoint(host = "fd00::5"))!!
    assertEquals(hitLong.hostHint, hitShort.hostHint)
    assertEquals("fd00::5", hitShort.hostHint)
  }

  @Test
  fun linkLocalZoneBindsToObservedInterface() {
    val scoped = LanBrowseSeam.normalizeEndpoint(endpoint(host = "fe80::1", iface = "wlan0"))!!
    assertEquals("fe80::1%wlan0", scoped.hostHint)
    assertTrue(LanBrowseSeam.normalizeEndpoint(endpoint(host = "fe80::1%eth0", iface = "wlan0")) == null)
  }

  @Test
  fun addressPickPrefersIpv4ThenPublicFreeIpv6() {
    assertEquals("192.168.1.20", LanBrowseSeam.pickNumericHost(listOf("fd00::5", "192.168.1.20")))
    assertEquals("fd00::5", LanBrowseSeam.pickNumericHost(listOf("fd00::5")))
    assertTrue(LanBrowseSeam.pickNumericHost(listOf("mac-mini.local")) == null)
    assertTrue(LanBrowseSeam.pickNumericHost(listOf("[fd00::5]")) == null)
  }

  @Test
  fun bindToSavedNeedsExactlyOneCompleteRecord() {
    val hit = LanBrowseSeam.normalizeEndpoint(endpoint())!!
    val bound = LanBrowseSeam.bindToSaved(hit, listOf(macA))!!
    assertEquals(macA.macID, bound.macID)
    assertEquals("local", bound.route)
    assertEquals("wlan0", bound.interfaceName)
    // No pin inside: the target carries only IDs + hint.
    assertTrue(bound.hostHint == "192.168.1.20")
    val twin = macA.copy(nodeID = "node-a2", name = "Studio 2")
    assertTrue(LanBrowseSeam.bindToSaved(hit, listOf(macA, twin)) == null)
    assertTrue(LanBrowseSeam.bindToSaved(hit, emptyList()) == null)
  }

  @Test
  fun sessionIsBoundedAndCancelable() {
    val session = LanBrowseSeam.BrowseSession()
    val g1 = session.start()
    assertTrue(session.onFound(g1, endpoint(name = "Mac 1", host = "192.168.1.21")))
    assertTrue(session.onResolved(g1, endpoint(name = "Mac 2", host = "192.168.1.22")))
    assertEquals(2, session.pendingCount())
    assertEquals(2, session.snapshotHits().size)
    // Stale generation does nothing.
    assertTrue(!session.onFound(g1 - 1, endpoint(name = "Stale")))
    assertTrue(!session.onLost(g1 - 1, "Mac 1"))
    // Lost removes.
    assertTrue(session.onLost(g1, "Mac 1"))
    assertEquals(1, session.snapshotHits().size)
    // Restart retires the old generation.
    val g2 = session.restart()
    assertTrue(!session.onFound(g1, endpoint(name = "Old")))
    assertTrue(session.onFound(g2, endpoint()))
    assertEquals(1, session.snapshotHits().size)
    // Close drops everything afterwards.
    session.close()
    assertTrue(session.isClosed())
    assertTrue(!session.onFound(g2, endpoint(name = "Late")))
    assertTrue(session.snapshotHits().isEmpty())
  }

  @Test
  fun sessionCapsAtSixteenCanonicalTargets() {
    val session = LanBrowseSeam.BrowseSession()
    val g = session.start()
    for (i in 1..20) {
      session.onFound(g, endpoint(name = "Mac $i", host = "192.168.1.$i"))
    }
    assertEquals(16, session.snapshotHits().size)
    // Same address under a Bonjour rename does not occupy a second slot.
    val renames = LanBrowseSeam.BrowseSession()
    val gr = renames.start()
    renames.onFound(gr, endpoint(name = "Mac", host = "192.168.1.9"))
    renames.onFound(gr, endpoint(name = "Mac (2)", host = "192.168.1.9"))
    assertEquals(1, renames.snapshotHits().size)
  }

  @Test
  fun selectorHardeningStrayColonAndNul() {
    val base = mapOf("r" to tagA, "p" to "1")
    fun advert(host: String, txt: Map<String, String> = base, name: String = "Studio") =
      LanAdvertisement(serviceName = name, txt = txt, hostLiteral = host, port = 7455, interfaceName = "wlan0", interfaceKind = "wifi")
    assertTrue(LanDiscoverySeam.select(listOf(advert(":fd00::5")), listOf(macA)).isEmpty())
    assertTrue(LanDiscoverySeam.select(listOf(advert("fd00:::5")), listOf(macA)).isEmpty())
    assertTrue(LanDiscoverySeam.select(listOf(advert("fd00::5:")), listOf(macA)).isEmpty())
    assertTrue(LanDiscoverySeam.select(listOf(advert("192.168.1.20\u0000")), listOf(macA)).isEmpty())
    assertTrue(LanDiscoverySeam.select(listOf(advert("192.168.1.20", txt = mapOf("r" to tagA + "\u0000", "p" to "1"))), listOf(macA)).isEmpty())
  }

  @Test
  fun selectorCanonicalDedupIgnoresSpellingAndRename() {
    fun advert(host: String, name: String = "Studio") =
      LanAdvertisement(serviceName = name, txt = mapOf("r" to tagA, "p" to "1"), hostLiteral = host, port = 7455, interfaceName = "wlan0", interfaceKind = "wifi")
    val out = LanDiscoverySeam.select(
      listOf(advert("fd00:0:0:0:0:0:0:5"), advert("fd00::5", name = "Studio (2)")),
      listOf(macA),
    )
    assertEquals(1, out.size)
    assertEquals("fd00::5", out.single().hostHint)
  }
}
