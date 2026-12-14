package expo.modules.appsharenetwork

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The native path projection: observed facts only, addresses only for the live local path. */
class HomePathStatusTest {
  @Test
  fun noRecordIsUnknown() {
    HomePathStatus.resetForProof()
    assertNull(HomePathStatus.payload(currentGeneration = 1))
  }

  @Test
  fun localPathCarriesObservedFacts() {
    HomePathStatus.resetForProof()
    HomePathStatus.begin(
      HomePathFacts.local("wifi", "192.168.1.5", "192.168.1.20"),
      generation = 7,
    )
    val payload = HomePathStatus.payload(currentGeneration = 7)
    assertEquals("local", payload?.get("kind"))
    assertEquals("wifi", payload?.get("interface"))
    assertEquals("192.168.1.5", payload?.get("localAddress"))
    assertEquals("192.168.1.20", payload?.get("peerAddress"))
    assertEquals(false, payload?.get("stale"))
  }

  @Test
  fun unknownFactsCarryNoAddresses() {
    HomePathStatus.resetForProof()
    HomePathStatus.begin(HomePathFacts.UNKNOWN, generation = 7)
    val payload = HomePathStatus.payload(currentGeneration = 7)
    assertEquals("unknown", payload?.get("kind"))
    assertEquals("unknown", payload?.get("interface"))
    assertEquals(false, payload?.get("stale"))
    assertFalse(payload?.containsKey("localAddress") == true)
    assertFalse(payload?.containsKey("peerAddress") == true)
  }

  @Test
  fun localPathOmitsAnAbsentAddress() {
    HomePathStatus.resetForProof()
    HomePathStatus.begin(HomePathFacts.local("wifi", "192.168.1.5", null), generation = 7)
    val payload = HomePathStatus.payload(currentGeneration = 7)
    assertEquals("192.168.1.5", payload?.get("localAddress"))
    assertFalse(payload?.containsKey("peerAddress") == true)
  }

  @Test
  fun retiredGenerationReadsAsUnknown() {
    HomePathStatus.resetForProof()
    HomePathStatus.begin(
      HomePathFacts.local("ethernet", "10.0.0.5", "10.0.0.20"),
      generation = 7,
    )
    assertNull(HomePathStatus.payload(currentGeneration = 8))
  }

  @Test
  fun overlayNeverCarriesAddresses() {
    HomePathStatus.resetForProof()
    HomePathStatus.begin(
      HomePathFacts("overlay", "cellular", "10.0.0.9", "100.64.0.9"),
      generation = 7,
    )
    val payload = HomePathStatus.payload(currentGeneration = 7)
    assertEquals("overlay", payload?.get("kind"))
    assertEquals("cellular", payload?.get("interface"))
    assertNull(payload?.get("localAddress"))
    assertNull(payload?.get("peerAddress"))
  }

  @Test
  fun lateCloseCannotClearANewerRecord() {
    HomePathStatus.resetForProof()
    val older = HomePathStatus.begin(HomePathFacts.local("wifi", "10.0.0.5", "10.0.0.20"), 7)
    HomePathStatus.begin(HomePathFacts.OVERLAY, 8)
    HomePathStatus.clear(older)
    assertTrue(HomePathStatus.payload(currentGeneration = 8) != null)
    assertEquals("overlay", HomePathStatus.payload(currentGeneration = 8)?.get("kind"))
  }

  @Test
  fun ownerClearsItsRecord() {
    HomePathStatus.resetForProof()
    val token = HomePathStatus.begin(HomePathFacts.OVERLAY, 8)
    HomePathStatus.clear(token)
    assertNull(HomePathStatus.payload(currentGeneration = 8))
  }

  @Test
  fun interfaceVocabularyIsBounded() {
    assertEquals("wifi", HomePathFacts.interfaceKind("wifi"))
    assertEquals("ethernet", HomePathFacts.interfaceKind("wiredEthernet"))
    assertEquals("unknown", HomePathFacts.interfaceKind("cellular"))
    assertEquals("unknown", HomePathFacts.interfaceKind(""))
  }

  @Test
  fun descriptionRedactsAddresses() {
    val text = HomePathFacts.local("wifi", "192.168.1.5", "192.168.1.20").toString()
    assertFalse(text.contains("192.168"))
    assertTrue(text.contains("present"))
  }

  @Test
  fun measuredSampleIsProjectedWithItsAge() {
    HomePathStatus.resetForProof()
    val token = HomePathStatus.begin(
      HomePathFacts.local("wifi", "192.168.1.5", "192.168.1.20"),
      generation = 7,
    )
    HomePathStatus.noteSample(token, rttMs = 24, transport = "tcp", sampledAtNanos = 1_000_000_000)
    val payload = HomePathStatus.payload(currentGeneration = 7, nowNanos = 1_800_000_000)
    assertEquals(24L, payload?.get("rttMs"))
    assertEquals(800L, payload?.get("sampleAgeMs"))
    assertEquals("tcp", payload?.get("transport"))
  }

  @Test
  fun sampleAgeNeverRegresses() {
    HomePathStatus.resetForProof()
    val token = HomePathStatus.begin(HomePathFacts.OVERLAY, generation = 7)
    HomePathStatus.noteSample(token, rttMs = 31, transport = "udp", sampledAtNanos = 1_000_000_000)
    assertEquals(1_000L, HomePathStatus.payload(7, nowNanos = 2_000_000_000)?.get("sampleAgeMs"))
    // A later read with an earlier clock can never make the sample look newer.
    assertEquals(1_000L, HomePathStatus.payload(7, nowNanos = 1_500_000_000)?.get("sampleAgeMs"))
  }

  @Test
  fun aNewSampleRestartsTheAge() {
    HomePathStatus.resetForProof()
    val token = HomePathStatus.begin(HomePathFacts.OVERLAY, generation = 7)
    HomePathStatus.noteSample(token, rttMs = 31, transport = null, sampledAtNanos = 1_000_000_000)
    assertEquals(5_000L, HomePathStatus.payload(7, nowNanos = 6_000_000_000)?.get("sampleAgeMs"))
    // A newer measurement is a new sample, not a regression.
    HomePathStatus.noteSample(token, rttMs = 22, transport = null, sampledAtNanos = 6_500_000_000)
    assertEquals(500L, HomePathStatus.payload(7, nowNanos = 7_000_000_000)?.get("sampleAgeMs"))
    assertEquals(22L, HomePathStatus.payload(7, nowNanos = 7_000_000_000)?.get("rttMs"))
  }

  @Test
  fun retiredGenerationDropsTheMeasuredSampleWhole() {
    HomePathStatus.resetForProof()
    val token = HomePathStatus.begin(
      HomePathFacts.local("wifi", "192.168.1.5", "192.168.1.20"),
      generation = 7,
    )
    HomePathStatus.noteSample(token, rttMs = 24, transport = "tcp", sampledAtNanos = 1_000_000_000)
    assertNull(HomePathStatus.payload(currentGeneration = 8, nowNanos = 2_000_000_000))
  }

  @Test
  fun secondAttemptReplacingFirstSettingsReadsTheNewOne() {
    HomePathStatus.resetForProof()
    HomePathStatus.begin(
      HomePathFacts.local("wifi", "192.168.1.5", "192.168.1.20"),
      generation = 9,
    ).let { first ->
      HomePathStatus.noteSample(first, rttMs = 24, transport = "tcp", sampledAtNanos = 1_000_000_000)
    }
    HomePathStatus.begin(
      HomePathFacts("overlay", "cellular", "10.0.0.9", "100.64.0.9"),
      generation = 9,
    )
    val payload = HomePathStatus.payload(currentGeneration = 9)
    assertEquals("overlay", payload?.get("kind"))
    assertEquals("cellular", payload?.get("interface"))
    assertEquals(false, payload?.get("stale"))
    // The previous attempt is dropped whole: none of its addresses or sample
    // survives into the new record, and even an overlay record that carried
    // addresses exposes none.
    assertNull(payload?.get("localAddress"))
    assertNull(payload?.get("peerAddress"))
    assertFalse(payload?.containsKey("rttMs") == true)
    assertFalse(payload?.containsKey("sampleAgeMs") == true)
    assertFalse(payload?.containsKey("transport") == true)
    // The replaced attempt reads as Unknown under every generation.
    assertNull(HomePathStatus.payload(currentGeneration = 7))
  }

  @Test
  fun retiredAttemptReadsAsUnknownWithNoAddressesOrSample() {
    HomePathStatus.resetForProof()
    val token = HomePathStatus.begin(
      HomePathFacts.local("wifi", "192.168.1.5", "192.168.1.20"),
      generation = 7,
    )
    HomePathStatus.noteSample(token, rttMs = 24, transport = "tcp", sampledAtNanos = 1_000_000_000)
    assertNull(HomePathStatus.payload(currentGeneration = 8, nowNanos = 2_000_000_000))
  }

  @Test
  fun tokenMismatchCannotClearOrFeedTheNewRecord() {
    HomePathStatus.resetForProof()
    val old = HomePathStatus.begin(HomePathFacts.local("wifi", "10.0.0.5", "10.0.0.20"), 9)
    val current = HomePathStatus.begin(HomePathFacts.OVERLAY, 9)
    HomePathStatus.clear(old)
    assertEquals("overlay", HomePathStatus.payload(currentGeneration = 9)?.get("kind"))
    HomePathStatus.noteSample(old, rttMs = 99, transport = "tcp", sampledAtNanos = 2_000_000_000)
    assertFalse(HomePathStatus.payload(9, nowNanos = 3_000_000_000)?.containsKey("rttMs") == true)
    HomePathStatus.noteSample(current, rttMs = 31, transport = "udp", sampledAtNanos = 2_500_000_000)
    val payload = HomePathStatus.payload(9, nowNanos = 3_000_000_000)
    assertEquals(31L, payload?.get("rttMs"))
    assertEquals("udp", payload?.get("transport"))
  }

  @Test
  fun aLateSampleFromAnOldRouteNeverFeedsTheNewOne() {
    HomePathStatus.resetForProof()
    val old = HomePathStatus.begin(HomePathFacts.OVERLAY, generation = 7)
    HomePathStatus.begin(HomePathFacts.OVERLAY, generation = 8)
    HomePathStatus.noteSample(old, rttMs = 99, transport = "tcp", sampledAtNanos = 1_000_000_000)
    val payload = HomePathStatus.payload(currentGeneration = 8, nowNanos = 2_000_000_000)
    assertFalse(payload?.containsKey("rttMs") == true)
  }

  @Test
  fun anOlderSampleTimestampIsDropped() {
    HomePathStatus.resetForProof()
    val token = HomePathStatus.begin(HomePathFacts.OVERLAY, generation = 7)
    HomePathStatus.noteSample(token, rttMs = 10, transport = "udp", sampledAtNanos = 2_000_000_000)
    HomePathStatus.noteSample(token, rttMs = 99, transport = "tcp", sampledAtNanos = 1_000_000_000)
    val payload = HomePathStatus.payload(7, nowNanos = 3_000_000_000)
    assertEquals(10L, payload?.get("rttMs"))
    assertEquals("udp", payload?.get("transport"))
  }

  @Test
  fun transportVocabularyIsBounded() {
    HomePathStatus.resetForProof()
    val token = HomePathStatus.begin(HomePathFacts.OVERLAY, generation = 7)
    HomePathStatus.noteSample(token, rttMs = 10, transport = "quic", sampledAtNanos = 1_000_000_000)
    assertFalse(HomePathStatus.payload(7, nowNanos = 2_000_000_000)?.containsKey("transport") == true)
    HomePathStatus.noteSample(token, rttMs = 10, transport = "UDP", sampledAtNanos = 2_000_000_000)
    assertFalse(HomePathStatus.payload(7, nowNanos = 3_000_000_000)?.containsKey("transport") == true)
    HomePathStatus.noteSample(token, rttMs = 10, transport = "udp", sampledAtNanos = 3_000_000_000)
    assertEquals("udp", HomePathStatus.payload(7, nowNanos = 4_000_000_000)?.get("transport"))
  }

  @Test
  fun aMalformedMeasurementIsDropped() {
    HomePathStatus.resetForProof()
    val token = HomePathStatus.begin(HomePathFacts.OVERLAY, generation = 7)
    HomePathStatus.noteSample(token, rttMs = -1, transport = "tcp", sampledAtNanos = 1_000_000_000)
    val payload = HomePathStatus.payload(7, nowNanos = 2_000_000_000)
    assertFalse(payload?.containsKey("rttMs") == true)
    assertFalse(payload?.containsKey("sampleAgeMs") == true)
  }
}
