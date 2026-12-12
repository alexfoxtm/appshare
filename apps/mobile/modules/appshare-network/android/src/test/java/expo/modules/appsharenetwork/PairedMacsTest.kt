package expo.modules.appsharenetwork

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.Json
import sill.protocol.MacId
import sill.protocol.PairedMac
import java.io.IOException

class PairedMacsTest {
  private val fingerprint = ByteArray(32) { (it + 1).toByte() }
  private val macID = MacId.make(fingerprint)
  private val recognition = ByteArray(32) { 2 }

  private fun mac(nodeID: String? = "node-1", fp: ByteArray = fingerprint) = PairedMac(
    macID = MacId.make(fp),
    name = "Studio",
    fingerprint = fp,
    recognitionKey = recognition,
    nodeID = nodeID,
  )

  @Test
  fun savesAndLoadsAVerifiedMac() {
    val store = PairedMacs(MapStore())
    store.save(mac())

    val loaded = store.list().single()
    assertEquals(macID, loaded.macID)
    assertEquals("Studio", loaded.name)
    assertEquals("node-1", loaded.nodeID)
    assertArrayEquals(fingerprint, loaded.fingerprint)
    assertEquals(loaded, store.find("node-1"))
    assertEquals(loaded, store.findByMacID(macID))
    assertNull(store.find("not-a-mac"))
  }

  @Test
  fun onlyAnUnchangedFullRecordRetainsItsLanOwner() {
    val prefs = MapStore()
    val store = PairedMacs(prefs)
    val owners = store.lanOwners
    val row = mac().copy(lastHost = "192.168.1.2", lastPort = 7455)
    store.save(row)
    val original = owners.currentOwners().single()
    owners.refreshOwners()
    assertSame(original, owners.currentOwners().single())
    var revoked = 0
    original.observeRevocation { revoked++ }
    store.save(row.copy(lastPort = 7456))
    assertEquals(1, revoked)
    assertFalse(original.isCurrent)
    val changed = owners.currentOwners().single()
    assertTrue(changed.isCurrent)
    prefs.unreadable = true
    owners.refreshOwners()
    assertFalse(changed.isCurrent)
    assertTrue(owners.currentOwners().isEmpty())
    prefs.unreadable = false
    owners.refreshOwners()
    val restored = owners.currentOwners().single()
    assertTrue(restored !== changed && restored.isCurrent)
    assertTrue(store.forgetAll())
    assertFalse(restored.isCurrent)
    store.save(row)
    val replacement = owners.currentOwners().single()
    assertTrue(replacement !== original && replacement.isCurrent)
    prefs.values.remove(PairedMacs.KEY)
    owners.refreshOwners()
    assertFalse(replacement.isCurrent)
    assertTrue(owners.currentOwners().isEmpty())
  }

  @Test
  fun refusesARecordWhoseIdIsNotItsKey() {
    val store = PairedMacs(MapStore())
    val forged = mac().copy(macID = MacId.make(ByteArray(32) { 9 }))
    assertThrows(IllegalArgumentException::class.java) { store.save(forged) }
    assertTrue(store.list().isEmpty())
  }

  @Test
  fun refusesAnUnverifiedNodeId() {
    val store = PairedMacs(MapStore())
    assertThrows(IllegalArgumentException::class.java) { store.save(mac(nodeID = "has space")) }
    assertTrue(store.list().isEmpty())
    // A Mac without a node may be saved; it simply cannot be dialed.
    store.save(mac(nodeID = null))
    assertNull(store.find("node-1"))
    assertEquals(macID, store.list().single().macID)
    val legacy = mac().toJson() - "nodeID"
    val legacyStore = PairedMacs(MapStore(mapOf(PairedMacs.KEY to Json.write(listOf(legacy)))))
    assertNull(legacyStore.list().single().nodeID)
  }

  @Test
  fun refusesARecordWithoutIdentityFields() {
    val store = PairedMacs(MapStore())
    assertThrows(IllegalArgumentException::class.java) { store.save(mac().copy(recognitionKey = null)) }
    assertThrows(IllegalArgumentException::class.java) { store.save(mac().copy(recognitionKey = ByteArray(8))) }
    assertThrows(IllegalArgumentException::class.java) { store.save(mac().copy(name = " ")) }
    assertTrue(store.list().isEmpty())
  }

  @Test
  fun aDurableWriteFailureIsReportedAndSavesNothing() {
    val prefs = MapStore()
    prefs.failWrites = true
    val store = PairedMacs(prefs)
    assertThrows(IOException::class.java) { store.save(mac()) }
    assertTrue(store.list().isEmpty())
  }

  @Test
  fun aNewPinOnASavedNodeIsAConflict() {
    val store = PairedMacs(MapStore())
    store.save(mac())
    val other = ByteArray(32) { 9 }
    val error = assertThrows(IllegalStateException::class.java) { store.save(mac(fp = other)) }
    assertEquals("identity-mismatch", error.message)
    assertEquals(1, store.list().size)
  }

  @Test
  fun aMalformedStoreFailsClosedInsteadOfReadingEmpty() {
    val store = PairedMacs(MapStore(mapOf(PairedMacs.KEY to "[{\"macID\":\"$macID\"}]")))
    assertThrows(StorageUnreadable::class.java) { store.list() }
    // A save cannot silently overwrite the unreadable records.
    assertThrows(StorageUnreadable::class.java) { store.save(mac()) }
    // Only an explicit reset clears it.
    assertTrue(store.forgetAll())
    assertTrue(store.list().isEmpty())
  }

  @Test
  fun aMalformedStoredNodeCannotDiscardTheSavedPin() {
    val prefs = MapStore()
    val store = PairedMacs(prefs)
    for (invalid in listOf("", "has space", 123, false, listOf("node-1"))) {
      val damaged = Json.write(listOf(mac().toJson() + ("nodeID" to invalid)))
      prefs.values[PairedMacs.KEY] = damaged
      assertThrows(StorageUnreadable::class.java) { store.list() }
      assertThrows(StorageUnreadable::class.java) { store.save(mac(fp = ByteArray(32) { 9 })) }
      assertEquals(damaged, prefs.values[PairedMacs.KEY])
    }
  }

  @Test
  fun anUnreadableFileFailsClosedInsteadOfReadingEmpty() {
    val prefs = MapStore()
    prefs.unreadable = true
    val store = PairedMacs(prefs)
    assertThrows(StorageUnreadable::class.java) { store.list() }
    assertThrows(StorageUnreadable::class.java) { store.save(mac()) }
    assertTrue(store.forgetAll())
  }

  @Test
  fun forgetRemovesOnlyThatMac() {
    val store = PairedMacs(MapStore())
    store.save(mac())
    assertTrue(store.forget("node-1"))
    assertTrue(store.list().isEmpty())
    assertTrue(store.forgetAll())
  }

  @Test
  fun doesNotReadAnotherAppsStore() {
    val native = MapStore(mapOf(PairedMacs.KEY to "[{\"macID\":\"$macID\",\"fingerprint\":\"x\"}]"))
    val ours = PairedMacs(MapStore())
    assertTrue(ours.list().isEmpty())
    assertTrue(native.values.isNotEmpty())
  }
}
