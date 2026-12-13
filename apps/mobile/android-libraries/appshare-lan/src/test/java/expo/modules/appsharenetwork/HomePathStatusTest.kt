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
  fun retiredGenerationIsStaleAndDropsAddresses() {
    HomePathStatus.resetForProof()
    HomePathStatus.begin(
      HomePathFacts.local("ethernet", "10.0.0.5", "10.0.0.20"),
      generation = 7,
    )
    val payload = HomePathStatus.payload(currentGeneration = 8)
    assertEquals(true, payload?.get("stale"))
    assertFalse(payload?.containsKey("localAddress") == true)
    assertFalse(payload?.containsKey("peerAddress") == true)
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
}
