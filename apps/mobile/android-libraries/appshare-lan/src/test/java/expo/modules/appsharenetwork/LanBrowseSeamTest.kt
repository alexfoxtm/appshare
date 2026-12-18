package expo.modules.appsharenetwork

import android.app.AppOpsManager
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.MacId
import sill.protocol.RecognitionTag

/**
 * Offline checks for the native LAN browse/resolve seam (R2/3). No NSD, no
 * sockets, no Android framework: synthetic resolve events with
 * per-service/interface keys and resolve IDs, tombstoned late-resolve
 * rejection, ingress bounding, active-generation fencing, network-loss
 * cancel, raw-TXT null-vs-empty provenance, dotted IPv6 tails, canonical
 * dedup, match-before-cap paired candidates with deterministic order, and
 * the service-name unescape.
 */
class LanBrowseSeamTest {
  @Test fun legacyAccessNeedsEvidenceBeyondThePermissionBit() {
    assertEquals("unknown", LanEnrollment.accessStatus(36, false, AppOpsManager.MODE_DEFAULT))
    assertEquals("unknown", LanEnrollment.accessStatus(36, true, null))
    assertEquals("granted", LanEnrollment.accessStatus(36, true, AppOpsManager.MODE_ALLOWED))
  }

  @Test fun localDenialIsDistinctFromOtherDiscoveryFailures() {
    assertEquals("denied", LanEnrollment.accessStatus(36, false, AppOpsManager.MODE_IGNORED))
    assertEquals("denied", LanEnrollment.accessStatus(36, true, AppOpsManager.MODE_ERRORED))
    assertEquals("denied", LanEnrollment.accessStatus(37, false, AppOpsManager.MODE_DEFAULT))
    assertEquals(AndroidLanBrowse.State.LOCAL_DENIED, AndroidLanBrowse.nsdFailure(7))
    assertEquals(AndroidLanBrowse.State.PLATFORM_UNAVAILABLE, AndroidLanBrowse.nsdFailure(0))
  }

  @Test fun registrationReplacementIgnoresLateCallbacksAndHoldsRetiringSlot() {
    assertTrue(!AndroidLanBrowse.supportsAttribution(33))
    assertTrue(AndroidLanBrowse.supportsAttribution(34))
    val registrations = LanNsdRegistrations<Any>(2)
    val old = Any()
    val replacement = Any()
    registrations.add("Mac", old)
    assertTrue(registrations.retire("Mac") === old)
    registrations.add("Mac", replacement)
    assertTrue(!registrations.hasCapacity)
    assertTrue(!registrations.owns("Mac", old))
    registrations.finish("Mac", old)
    assertTrue(registrations.owns("Mac", replacement))
    registrations.finishRetiring(old)
    assertTrue(registrations.hasCapacity)
    assertTrue(registrations.owns("Mac", replacement))
  }

  @Test fun incompletePairedLookupGetsOneFreshAttemptAfterRetirement() {
    val budget = LanNsdRetryBudget()
    val registrations = LanNsdRegistrations<Any>(1)
    val browse = LanBrowseSeam.BrowseSession()
    val generation = browse.start()
    val first = Any()
    registrations.add("Studio", first)
    val foundOnly = endpoint(host = "", port = 0, entries = null)
    assertTrue(browse.onFound(generation, foundOnly))
    assertTrue(browse.onResolved(generation, resolved()))
    assertEquals(5_000L, budget.timeoutMillis)

    assertTrue(browse.onFound(generation, foundOnly))
    assertTrue(registrations.retire("Studio") === first)
    assertEquals(1_000L, budget.claim(canRetry = true))
    assertTrue(!registrations.hasCapacity)
    assertTrue(browse.snapshotPairedCandidates(listOf(macA)).isEmpty())

    registrations.finishRetiring(first)
    val retry = Any()
    registrations.add("Studio", retry)
    assertEquals(10_000L, budget.timeoutMillis)
    assertTrue(!registrations.owns("Studio", first))
    assertTrue(browse.onResolved(generation, endpoint(resolveId = 2)))
    assertEquals(macA.macID, browse.snapshotPairedCandidates(listOf(macA)).single().macID)
  }

  @Test fun retryBudgetBacksOffWithoutGivingUpAndRequiresAnOwner() {
    val budget = LanNsdRetryBudget()
    assertNull(budget.claim(canRetry = false))
    assertTrue(!budget.isRetry)
    val delays = List(7) { budget.claim(canRetry = true) }
    assertEquals(listOf(1_000L, 2_000L, 4_000L, 8_000L, 8_000L, 8_000L, 8_000L), delays)
    assertTrue(budget.isRetry)
    budget.reset()
    assertEquals(5_000L, budget.timeoutMillis)
    assertEquals(1_000L, budget.claim(canRetry = true))
  }

  private val pinA = ByteArray(32) { (it + 1).toByte() }
  private val keyA = ByteArray(32) { 0xA5.toByte() }
  private val macA = LanOwner(
    macID = MacId.make(pinA), name = "Studio", fingerprint = pinA,
    recognitionKey = keyA, nodeID = "node-a",
  )
  private val nonce = byteArrayOf(1, 2, 3, 4, 5, 6)
  private val tagA = RecognitionTag.make(keyA, nonce)

  private fun endpoint(
    host: String = "192.168.1.20",
    port: Int = 7455,
    entries: List<LanTxtEntry>? = listOf(LanTxtEntry("r", tagA), LanTxtEntry("p", "1")),
    map: Map<String, String> = emptyMap(),
    name: String = "Studio",
    type: String = "_appshare._tcp",
    domain: String = "local.",
    iface: String = "wlan0",
    kind: String = "wifi",
    resolveId: Long = 0,
  ) = LanResolvedEndpoint(
    serviceName = name, serviceType = type, domain = domain,
    hostLiteral = host, port = port,
    iface = LanInterfaceIdentity(name = iface, kind = kind),
    txtEntries = entries, txtMap = map, resolveId = resolveId,
  )

  private fun resolved(
    name: String = "Studio",
    host: String = "192.168.1.20",
    iface: String = "wlan0",
    resolveId: Long = 1,
  ) = endpoint(name = name, host = host, iface = iface, resolveId = resolveId)

  @Test
  fun validEndpointNormalizes() {
    val hit = LanBrowseSeam.normalizeEndpoint(endpoint())!!
    assertEquals("192.168.1.20", hit.hostHint)
    assertEquals(LanDoor.PAIRING_REQUIRED, hit.door)
    assertEquals(tagA, hit.tag)
  }

  @Test
  fun observedServiceAndDomainAreChecked() {
    assertTrue(LanBrowseSeam.normalizeEndpoint(endpoint(type = "_sill._tcp")) == null)
    assertTrue(LanBrowseSeam.normalizeEndpoint(endpoint(domain = "example.com.")) == null)
    assertTrue(LanBrowseSeam.normalizeEndpoint(endpoint(port = 0)) == null)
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
  fun unavailableRawFallsBackToMap() {
    // Null raw record: the Map path applies.
    val ep = endpoint(entries = null, map = mapOf("r" to tagA, "p" to "0"))
    assertEquals(LanDoor.OPEN, LanBrowseSeam.normalizeEndpoint(ep)!!.door)
  }

  @Test
  fun authoritativeEmptyRawIgnoresMap() {
    // Empty raw list is an observed empty record (no TXT bytes): it reads a
    // plain door even beside a populated map — never a candidate.
    val ep = endpoint(entries = emptyList(), map = mapOf("r" to tagA, "p" to "1"))
    assertTrue(LanBrowseSeam.normalizeEndpoint(ep) == null)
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
  fun strayColonIpv6Rejected() {
    assertTrue(LanBrowseSeam.normalizeEndpoint(endpoint(host = ":fd00::5")) == null)
    assertTrue(LanBrowseSeam.normalizeEndpoint(endpoint(host = "fd00:::5")) == null)
    assertTrue(LanBrowseSeam.normalizeEndpoint(endpoint(host = "fd00::5:")) == null)
    // Canonical form still passes.
    assertEquals("fd00::5", LanBrowseSeam.normalizeEndpoint(endpoint(host = "fd00::5"))!!.hostHint)
  }

  @Test
  fun dottedIpv6Tails() {
    // Valid embedded-IPv4 ULA normalizes to its canonical form.
    val hit = LanBrowseSeam.normalizeEndpoint(endpoint(host = "fd00::192.0.2.1"))!!
    assertEquals("fd00::c000:201", hit.hostHint)
    // Malformed triple-colon dotted tail rejects.
    assertTrue(LanBrowseSeam.normalizeEndpoint(endpoint(host = "fd00:::192.0.2.1")) == null)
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
    // NUL-bearing candidates never win.
    assertEquals("192.168.1.20", LanBrowseSeam.pickNumericHost(listOf("fd00::5\u0000", "192.168.1.20")))
  }

  @Test
  fun eligiblePickSkipsVpnPublicLiterals() {
    val base = endpoint(host = "", port = 7455)
    // A leading VPN literal cannot mask a usable ULA behind it.
    val (winner, hit) = LanBrowseSeam.normalizeFirst(
      listOf("100.64.0.5", "fd00::5"), base,
    )!!
    assertEquals("fd00::5", hit.hostHint)
    assertEquals("fd00::5", winner.hostLiteral)
    // Nothing eligible: all VPN.
    assertTrue(LanBrowseSeam.normalizeFirst(listOf("100.64.0.5", "8.8.8.8"), base) == null)
  }

  @Test
  fun serviceNameUnescapeIsDisplayOnly() {
    assertEquals("Mac Mini", LanBrowseSeam.unescapeServiceName("Mac\\032Mini"))
    assertEquals("Mac", LanBrowseSeam.unescapeServiceName("Mac"))
    // Matching still keys on the raw name: the escaped form normalizes.
    val hit = LanBrowseSeam.normalizeEndpoint(endpoint(name = "Mac\\032Mini"))!!
    assertEquals("Mac\\032Mini", hit.serviceName)
  }

  @Test
  fun generationZeroAndStaleGenerationsReject() {
    val session = LanBrowseSeam.BrowseSession()
    // No start yet: generation 0 events are rejected.
    assertTrue(!session.onFound(0, endpoint()))
    assertTrue(!session.onResolved(0, resolved()))
    assertTrue(!session.onLost(0, "Studio", "wlan0"))
    assertTrue(session.snapshotHits().isEmpty())
    assertTrue(session.snapshotPairedCandidates(listOf(macA)).isEmpty())
    val g1 = session.start()
    assertTrue(session.onFound(g1, endpoint(name = "Mac 1", host = "192.168.1.21")))
    assertTrue(!session.onFound(g1 - 1, endpoint(name = "Stale")))
    assertTrue(!session.onLost(g1 - 1, "Mac 1", "wlan0"))
  }

  @Test
  fun perInterfaceKeysKeepSurvivorOnLoss() {
    val session = LanBrowseSeam.BrowseSession()
    val g = session.start()
    assertTrue(session.onFound(g, endpoint(name = "Mac", host = "192.168.1.21", iface = "wlan0")))
    assertTrue(session.onFound(g, endpoint(name = "Mac", host = "192.168.1.21", iface = "eth0", kind = "wiredEthernet")))
    assertEquals(2, session.pendingCount())
    // Losing Wi-Fi keeps the wired row.
    assertTrue(session.onLost(g, "Mac", "wlan0"))
    assertEquals(1, session.pendingCount())
    assertEquals(1, session.snapshotHits().size)
    assertEquals("eth0", session.snapshotHits().single().interfaceName)
  }

  @Test
  fun lateResolveAfterLossIsRejected() {
    val session = LanBrowseSeam.BrowseSession()
    val g = session.start()
    assertTrue(session.onFound(g, endpoint(name = "Mac")))
    assertTrue(session.onLost(g, "Mac", "wlan0"))
    assertEquals(0, session.pendingCount())
    // Delayed resolve for the tombstoned key dies, even with a fresh ID.
    assertTrue(!session.onResolved(g, resolved(name = "Mac", resolveId = 7)))
    assertTrue(session.snapshotHits().isEmpty())
    // Re-announce clears the tombstone; a newer resolve lands.
    assertTrue(session.onFound(g, endpoint(name = "Mac")))
    assertTrue(session.onResolved(g, resolved(name = "Mac", resolveId = 8)))
    assertEquals(1, session.snapshotHits().size)
  }

  @Test
  fun resolveIdsMustIncrease() {
    val session = LanBrowseSeam.BrowseSession()
    val g = session.start()
    assertTrue(session.onFound(g, endpoint(name = "Mac")))
    assertTrue(!session.onResolved(g, resolved(name = "Mac", resolveId = 0)))
    assertTrue(session.onResolved(g, resolved(name = "Mac", resolveId = 2)))
    // Stale and duplicate IDs reject.
    assertTrue(!session.onResolved(g, resolved(name = "Mac", resolveId = 1)))
    assertTrue(!session.onResolved(g, resolved(name = "Mac", resolveId = 2)))
    assertTrue(session.onResolved(g, resolved(name = "Mac", resolveId = 3)))
    assertEquals(1, session.snapshotHits().size)
  }

  @Test
  fun stopAndNetworkLossCancelAllPending() {
    val session = LanBrowseSeam.BrowseSession()
    val g = session.start()
    assertTrue(session.onFound(g, endpoint(name = "Mac 1")))
    assertTrue(session.onResolved(g, resolved(name = "Mac 1", resolveId = 1)))
    session.close()
    assertTrue(session.isClosed())
    assertTrue(!session.onFound(g, endpoint(name = "Late")))
    assertTrue(!session.onResolved(g, resolved(name = "Late", resolveId = 9)))
    assertTrue(session.snapshotHits().isEmpty())
    assertTrue(session.snapshotPairedCandidates(listOf(macA)).isEmpty())
    // Network loss behaves the same on a fresh session.
    val g2 = session.restart()
    assertTrue(session.onFound(g2, endpoint(name = "Mac 2")))
    session.onNetworkLoss()
    assertTrue(session.isClosed())
    assertTrue(!session.onFound(g2, endpoint(name = "Later")))
    assertEquals(0, session.pendingCount())
  }

  @Test
  fun ingressBoundEjectsOldest() {
    val session = LanBrowseSeam.BrowseSession(maxEndpoints = 1024)
    val g = session.start()
    for (i in 1..(LanBrowseSeam.MAX_PENDING + 5)) {
      assertTrue(session.onFound(g, endpoint(name = "Mac $i", host = "192.168.2.${i % 250 + 1}")))
    }
    assertEquals(LanBrowseSeam.MAX_PENDING, session.pendingCount())
  }

  @Test
  fun pairedCandidatesMatchBeforeCapInOrder() {
    // 16 junk-tag rows first, then the valid Mac: the valid Mac survives
    // because matching runs before the 16 cap, in insertion order.
    val session = LanBrowseSeam.BrowseSession()
    val g = session.start()
    for (i in 1..16) {
      val junk = endpoint(
        name = "Junk $i", host = "192.168.1.$i",
        entries = listOf(LanTxtEntry("r", "AAAAAAAAAAAAAAAA"), LanTxtEntry("p", "1")),
      )
      assertTrue(session.onFound(g, junk))
      assertTrue(session.onResolved(g, junk.copy(resolveId = i.toLong())))
    }
    assertTrue(session.onFound(g, endpoint(name = "Studio", host = "192.168.1.99")))
    assertTrue(session.onResolved(g, resolved(name = "Studio", host = "192.168.1.99", resolveId = 17)))
    // snapshotHits (diagnostics) caps at 16 and may hide the valid row...
    assertEquals(16, session.snapshotHits().size)
    // ...but paired candidates match first, so the valid Mac is present.
    val paired = session.snapshotPairedCandidates(listOf(macA))
    assertEquals(1, paired.size)
    assertEquals(macA.macID, paired.single().macID)
    assertEquals("192.168.1.99", paired.single().hostHint)
    // Deterministic: repeated snapshots agree exactly.
    val again = session.snapshotPairedCandidates(listOf(macA))
    assertEquals(paired, again)
  }

  @Test
  fun pairedCandidatesCapAtSixteenAfterMatch() {
    val session = LanBrowseSeam.BrowseSession()
    val g = session.start()
    for (i in 1..20) {
      assertTrue(session.onFound(g, endpoint(name = "Mac $i", host = "192.168.1.$i")))
      assertTrue(
        session.onResolved(
          g, resolved(name = "Mac $i", host = "192.168.1.$i", resolveId = i.toLong()),
        ),
      )
    }
    val paired = session.snapshotPairedCandidates(listOf(macA))
    assertEquals(16, paired.size)
    // Same address under a Bonjour rename does not occupy a second slot.
    val renames = LanBrowseSeam.BrowseSession()
    val gr = renames.start()
    assertTrue(renames.onFound(gr, endpoint(name = "Mac", host = "192.168.1.9")))
    assertTrue(renames.onResolved(gr, resolved(name = "Mac", host = "192.168.1.9", resolveId = 1)))
    assertTrue(renames.onFound(gr, endpoint(name = "Mac (2)", host = "192.168.1.9")))
    assertTrue(renames.onResolved(gr, resolved(name = "Mac (2)", host = "192.168.1.9", resolveId = 2)))
    assertEquals(1, renames.snapshotPairedCandidates(listOf(macA)).size)
  }

  @Test
  fun pairedCandidatesNeedExactlyOneUsableRecord() {
    val session = LanBrowseSeam.BrowseSession()
    val g = session.start()
    assertTrue(session.onFound(g, endpoint()))
    assertTrue(session.onResolved(g, resolved(resolveId = 1)))
    assertEquals(1, session.snapshotPairedCandidates(listOf(macA)).size)
    assertTrue(session.snapshotPairedCandidates(emptyList()).isEmpty())
    val twin = macA.copy(nodeID = "node-a2", name = "Studio 2")
    assertTrue(session.snapshotPairedCandidates(listOf(macA, twin)).isEmpty())
  }

  @Test
  fun interfaceKindOfTruthTable() {
    assertEquals("wifi", LanBrowseSeam.interfaceKindOf(wifi = true, ethernet = false, vpn = false, cellular = false, notVpn = true))
    assertEquals("wiredEthernet", LanBrowseSeam.interfaceKindOf(wifi = false, ethernet = true, vpn = false, cellular = false, notVpn = true))
    // Ambiguous, VPN, cellular, or VPN-capable transports never route.
    assertTrue(LanBrowseSeam.interfaceKindOf(wifi = true, ethernet = true, vpn = false, cellular = false, notVpn = true) == null)
    assertTrue(LanBrowseSeam.interfaceKindOf(wifi = false, ethernet = false, vpn = false, cellular = false, notVpn = true) == null)
    assertTrue(LanBrowseSeam.interfaceKindOf(wifi = true, ethernet = false, vpn = true, cellular = false, notVpn = true) == null)
    assertTrue(LanBrowseSeam.interfaceKindOf(wifi = true, ethernet = false, vpn = false, cellular = true, notVpn = true) == null)
    assertTrue(LanBrowseSeam.interfaceKindOf(wifi = true, ethernet = false, vpn = false, cellular = false, notVpn = false) == null)
  }

  @Test
  fun ownerMatchesBindsExactIdentity() {
    val hit = LanBrowseSeam.normalizeEndpoint(endpoint())!!
    val paired = LanDiscoverySeam.select(
      listOf(LanAdvertisement(serviceName = "Studio", txt = mapOf("r" to tagA, "p" to "1"), hostLiteral = "192.168.1.20", port = 7455, interfaceName = "wlan0", interfaceKind = "wifi")),
      listOf(macA),
    ).single()
    assertTrue(LanBrowseSeam.ownerMatches(paired, tagA, macA, "wlan0"))
    // Wrong interface, wrong record, tampered tag, or blank tag: no bind.
    assertTrue(!LanBrowseSeam.ownerMatches(paired, tagA, macA, "eth0"))
    assertTrue(!LanBrowseSeam.ownerMatches(paired, tagA, macA.copy(macID = "AAAAAAAAAAAAAAAA"), "wlan0"))
    val badTag = if (tagA.endsWith("A")) tagA.dropLast(1) + "B" else tagA.dropLast(1) + "A"
    assertTrue(!LanBrowseSeam.ownerMatches(paired, badTag, macA, "wlan0"))
    assertTrue(!LanBrowseSeam.ownerMatches(paired, "", macA, "wlan0"))
    assertTrue(!LanBrowseSeam.ownerMatches(paired.copy(door = LanDoor.PLAIN), tagA, macA, "wlan0"))
    assertEquals(hit.hostHint, paired.hostHint)
  }

  @Test
  fun rawRejectionNeverFallsBackToMap() {
    // Ambiguous raw TXT beside a clean lossy map: hard reject, no fallback.
    val ambiguousRaw = endpoint(
      entries = listOf(LanTxtEntry("r", tagA), LanTxtEntry("R", tagA), LanTxtEntry("p", "1")),
      map = mapOf("r" to tagA, "p" to "1"),
    )
    // Per-key occurrence counting is independent: the unambiguous p still
    // reads pairing-required, but the ambiguous r kills the tag and the row.
    assertTrue(LanBrowseSeam.doorFor(ambiguousRaw) == LanDoor.PAIRING_REQUIRED)
    assertTrue(LanBrowseSeam.tagFor(ambiguousRaw) == null)
    assertTrue(LanBrowseSeam.normalizeEndpoint(ambiguousRaw) == null)
    val ambiguousP = endpoint(
      entries = listOf(LanTxtEntry("r", tagA), LanTxtEntry("p", "1"), LanTxtEntry("P", "1")),
      map = mapOf("r" to tagA, "p" to "1"),
    )
    assertTrue(LanBrowseSeam.normalizeEndpoint(ambiguousP) == null)
  }

  @Test
  fun resolveRequiresTrackedRow() {
    val session = LanBrowseSeam.BrowseSession()
    val g = session.start()
    // Resolve with no prior found: rejected even with a fresh ID.
    assertTrue(!session.onResolved(g, resolved(resolveId = 1)))
    assertTrue(session.snapshotHits().isEmpty())
  }

  @Test
  fun evictionClearsResolveState() {
    val session = LanBrowseSeam.BrowseSession(maxEndpoints = 1024)
    val g = session.start()
    assertTrue(session.onFound(g, endpoint(name = "Mac 1", host = "192.168.1.101")))
    assertTrue(session.onResolved(g, resolved(name = "Mac 1", host = "192.168.1.101", resolveId = 5)))
    // Saturate: oldest ("Mac 1") is evicted with its resolve ID.
    for (i in 2..(LanBrowseSeam.MAX_PENDING + 1)) {
      session.onFound(g, endpoint(name = "Mac $i", host = "192.168.2.${i % 250 + 1}"))
    }
    assertTrue(!session.isTracked("Mac 1", "wlan0"))
    // Re-announce starts over: a low resolve ID is accepted again.
    assertTrue(session.onFound(g, endpoint(name = "Mac 1", host = "192.168.1.101")))
    assertTrue(session.onResolved(g, resolved(name = "Mac 1", host = "192.168.1.101", resolveId = 1)))
  }

  @Test
  fun tombstonesAreCappedOldestFirst() {
    val session = LanBrowseSeam.BrowseSession()
    val g = session.start()
    // Plant more tombstones than the cap with unknown names.
    for (i in 1..(LanBrowseSeam.MAX_TOMBSTONES + 5)) {
      session.onLost(g, "Gone $i", "wlan0")
    }
    // An evicted (oldest) tombstone no longer fences: found + resolve lands.
    assertTrue(session.onFound(g, endpoint(name = "Gone 1", host = "192.168.1.50")))
    assertTrue(session.onResolved(g, resolved(name = "Gone 1", host = "192.168.1.50", resolveId = 1)))
    // A retained (recent) tombstone still fences a late resolve.
    assertTrue(!session.onResolved(g, resolved(name = "Gone ${LanBrowseSeam.MAX_TOMBSTONES + 5}", host = "192.168.1.51", resolveId = 2)))
  }

  @Test
  fun pairedCandidateUnderIngressSaturation() {
    val session = LanBrowseSeam.BrowseSession()
    val g = session.start()
    // Saturate pending with matching rows: all 64 match the saved record.
    for (i in 1..LanBrowseSeam.MAX_PENDING) {
      session.onFound(g, endpoint(name = "Mac $i", host = "10.0.0.${i % 250 + 1}"))
      session.onResolved(g, resolved(name = "Mac $i", host = "10.0.0.${i % 250 + 1}", resolveId = i.toLong()))
    }
    val first = session.snapshotPairedCandidates(listOf(macA))
    assertEquals(16, first.size)
    // Deterministic: insertion order, first 16 admitted, stable reruns.
    assertEquals("Mac 1", first.first().serviceName)
    assertEquals("Mac 16", first.last().serviceName)
    assertEquals(first, session.snapshotPairedCandidates(listOf(macA)))
  }

  @Test
  fun oldResolveAfterReannounceNeedsNewId() {
    val session = LanBrowseSeam.BrowseSession()
    val g = session.start()
    assertTrue(session.onFound(g, endpoint(name = "Mac")))
    assertTrue(session.onResolved(g, resolved(name = "Mac", resolveId = 4)))
    assertTrue(session.onLost(g, "Mac", "wlan0"))
    assertTrue(session.onFound(g, endpoint(name = "Mac")))
    // The pre-loss ID is stale even though the tombstone cleared: IDs only
    // increase per key and the generation's clock did not rewind.
    assertTrue(!session.onResolved(g, resolved(name = "Mac", resolveId = 4)))
    assertTrue(session.onResolved(g, resolved(name = "Mac", resolveId = 5)))
  }

  @Test
  fun serviceTypePresentationIsNormalized() {
    assertTrue(LanBrowseSeam.isOurServiceType("_appshare._tcp"))
    assertTrue(LanBrowseSeam.isOurServiceType("_APPSHARE._TCP"))
    assertTrue(LanBrowseSeam.isOurServiceType("_appshare._tcp."))
    assertTrue(LanBrowseSeam.isOurServiceType("._appshare._tcp."))
    assertTrue(!LanBrowseSeam.isOurServiceType("_sill._tcp"))
    assertTrue(!LanBrowseSeam.isOurServiceType(""))
    assertTrue(!LanBrowseSeam.isOurServiceType("_appshare._tcp\u0000"))
    // Endpoints carrying the presentation still normalize (observed kept).
    val dotted = endpoint(type = "_appshare._tcp.")
    assertEquals("192.168.1.20", LanBrowseSeam.normalizeEndpoint(dotted)!!.hostHint)
  }

  @Test
  fun repeatedUpdatesReplaceInPlace() {
    // API-34 style: repeated deliveries for one registration, stamped at
    // delivery with strictly increasing IDs, update the row in place.
    val session = LanBrowseSeam.BrowseSession()
    val g = session.start()
    assertTrue(session.onFound(g, endpoint(name = "Mac", host = "192.168.1.20")))
    assertTrue(session.onResolved(g, resolved(name = "Mac", host = "192.168.1.20", resolveId = 1)))
    assertTrue(session.onResolved(g, resolved(name = "Mac", host = "192.168.1.21", resolveId = 2)))
    assertEquals(1, session.pendingCount())
    assertEquals("192.168.1.21", session.snapshotHits().single().hostHint)
    // Paired evidence follows the update.
    assertEquals("192.168.1.21", session.snapshotPairedCandidates(listOf(macA)).single().hostHint)
  }

  @Test
  fun ownerMatchesChecksInterfaceIndex() {
    val session = LanBrowseSeam.BrowseSession()
    val g = session.start()
    assertTrue(session.onFound(g, endpoint(name = "Mac", host = "192.168.1.20")))
    assertTrue(session.onResolved(g, resolved(name = "Mac", host = "192.168.1.20", resolveId = 1)))
    val paired = session.snapshotPairedCandidates(listOf(macA)).single()
    // The snapshot carries the observed OS index (default fixture has none).
    assertEquals(null, paired.interfaceIndex)
    val indexed = paired.copy(interfaceIndex = 7)
    assertTrue(LanBrowseSeam.ownerMatches(indexed, tagA, macA, "wlan0", 7))
    assertTrue(!LanBrowseSeam.ownerMatches(indexed, tagA, macA, "wlan0", 8))
    // A null observation binds without an index check (selector fixtures).
    assertTrue(LanBrowseSeam.ownerMatches(paired, tagA, macA, "wlan0", null))
  }

  @Test
  fun selectorHardeningStrayColonAndNul() {
    fun advert(host: String, txt: Map<String, String> = mapOf("r" to tagA, "p" to "1"), name: String = "Studio") =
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
