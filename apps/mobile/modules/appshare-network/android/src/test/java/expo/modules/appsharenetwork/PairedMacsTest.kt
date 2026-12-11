package expo.modules.appsharenetwork

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.B64u
import sill.protocol.MacId
import sill.protocol.PairedMac

class PairedMacsTest {
  private val fingerprint = ByteArray(32) { (it + 1).toByte() }
  private val macID = MacId.make(fingerprint)

  private fun mac(nodeID: String? = "node-1") = PairedMac(
    macID = macID,
    name = "Studio",
    fingerprint = fingerprint,
    recognitionKey = null,
    nodeID = nodeID,
  )

  @Test
  fun savesAndLoadsAVerifiedMac() {
    val store = PairedMacs(MapStore())
    store.save(mac(), verifiedNode = true, newPairing = true)

    val loaded = store.list().single()
    assertEquals(macID, loaded.macID)
    assertEquals("Studio", loaded.name)
    assertEquals("node-1", loaded.nodeID)
    assertArrayEquals(fingerprint, loaded.fingerprint)
    assertEquals(loaded, store.find(macID))
    assertNull(store.find("not-a-mac"))
  }

  @Test
  fun refusesARecordWhoseIdIsNotItsKey() {
    val store = PairedMacs(MapStore())
    val forged = mac().copy(macID = MacId.make(ByteArray(32) { 9 }))
    assertThrows(IllegalArgumentException::class.java) {
      store.save(forged, verifiedNode = true, newPairing = true)
    }
    assertTrue(store.list().isEmpty())
  }

  @Test
  fun refusesAnUnverifiedNodeId() {
    val store = PairedMacs(MapStore())
    assertThrows(IllegalArgumentException::class.java) {
      store.save(mac(), verifiedNode = false, newPairing = true)
    }
    assertThrows(IllegalArgumentException::class.java) {
      store.save(mac(nodeID = "has space"), verifiedNode = true, newPairing = true)
    }
    assertTrue(store.list().isEmpty())
  }

  @Test
  fun dropsCorruptRecordsInsteadOfTrustingThem() {
    val store = PairedMacs(MapStore(
      mapOf(
        PairedMacs.KEY to "[" +
          "{\"macID\":\"$macID\",\"name\":\"Bad\",\"fingerprint\":\"AAAA\"}," +
          "{\"macID\":\"WRONG\",\"name\":\"Forged\",\"fingerprint\":\"${B64u.encode(fingerprint)}\"}" +
          "]",
      ),
    ))
    assertTrue(store.list().isEmpty())
  }

  @Test
  fun forgetRemovesOnlyThatMac() {
    val store = PairedMacs(MapStore())
    store.save(mac(), verifiedNode = true, newPairing = true)
    store.forget(macID)
    assertTrue(store.list().isEmpty())
    assertNull(store.find(macID))
  }

  @Test
  fun doesNotReadAnotherAppsStore() {
    val native = MapStore(mapOf(PairedMacs.KEY to "[{\"macID\":\"$macID\",\"fingerprint\":\"x\"}]"))
    val ours = PairedMacs(MapStore())
    assertTrue(ours.list().isEmpty())
    assertTrue(native.values.isNotEmpty())
  }
}
