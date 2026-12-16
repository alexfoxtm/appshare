package expo.modules.appsharehome

import expo.modules.appsharenetwork.AppSharePairingAnchorView
import expo.modules.appsharenetwork.PairingGate
import expo.modules.appsharenetwork.PairingRefused
import java.io.File
import java.nio.file.Files
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.B64u
import sill.protocol.DeviceIdentity
import sill.protocol.Json
import sill.protocol.MacId

/** A Network pairing against the real Home store: admission, the last gate and Forget. */
class HomeNetworkPairingTest {
  private val dir = Files.createTempDirectory("home-network").toFile()
  private val phone = Phone(File(dir, "appshare-home/paired-macs-v1.json"))
  private val store = HomePairingStore(phone)
  private val home = HomeNetworkPairing(store)

  @After fun clean() {
    dir.deleteRecursively()
  }

  private class Phone(override val file: File) : HomeDevice {
    override var unlocked = true
    var key: DeviceIdentity? = null
    var created = 0
    var beforeCreate: () -> Unit = {}

    override fun identity(createIfAbsent: Boolean, allowed: () -> Boolean): DeviceIdentity? {
      if (key == null && createIfAbsent) {
        beforeCreate()
        if (!allowed()) return null
        created++
        key = DeviceIdentity.generate()
      }
      return key
    }
  }

  private class Gate : PairingGate {
    override var isOpen = true
    var onCommit: () -> Unit = {}

    override fun commit(): Boolean {
      onCommit()
      return isOpen.also { isOpen = false }
    }
  }

  private fun pin(seed: Int) = ByteArray(32) { seed.toByte() }
  private fun id(seed: Int) = MacId.make(pin(seed))
  private fun recognition(seed: Int) = ByteArray(32) { (64 + seed).toByte() }

  private fun pair(seed: Int, gate: Gate = Gate(), node: String = "node-$seed", name: String = "Mac $seed") =
    home.admit(id(seed), pin(seed), node, gate).save(name, recognition(seed))

  private fun savedRows(): List<Map<*, *>> =
    if (!phone.file.exists()) emptyList()
    else ((Json.parse(phone.file.readText()) as Map<*, *>)["rows"] as List<*>).map { it as Map<*, *> }

  private fun listed(): List<Map<*, *>> = (store.snapshot()["rows"] as List<*>).map { it as Map<*, *> }
  private fun revision(seed: Int) = listed().single { it["macId"] == id(seed) }["revision"] as String
  private fun refusal(work: () -> Unit) = assertThrows(PairingRefused::class.java) { work() }.code

  @Test fun aPairedMacIsAnOrdinaryRowWithItsPeerAndThisPhonesKey() {
    pair(1, name = "  Studio‮ ")

    val row = savedRows().single()
    assertEquals(id(1), row["macID"])
    assertEquals(B64u.encode(pin(1)), row["pin"])
    assertEquals("node-1", row["node"])
    assertEquals("Studio", row["name"])
    assertEquals(B64u.encode(phone.key!!.fingerprint), row["device"])
    assertEquals("wifi", listed().single()["source"])
    assertEquals("saved", listed().single()["state"])
    // Another process reads the same list.
    assertEquals(id(1), (HomePairingStore(phone).snapshot()["rows"] as List<*>).map { (it as Map<*, *>)["macId"] }.single())
  }

  @Test fun theAdmissionCannotBeChangedOrUsedTwice() {
    val scanned = pin(1)
    val admission = home.admit(id(1), scanned, "node-1", Gate())
    scanned.fill(9)
    admission.save("Mac 1", recognition(1))

    assertEquals(B64u.encode(pin(1)), savedRows().single()["pin"])
    assertThrows(IllegalStateException::class.java) { admission.save("Again", recognition(2)) }
    assertEquals(1, savedRows().size)
  }

  @Test fun theCheckNamesTheRefusalAndChangesNothing() {
    home.check(id(1), pin(1), "node-1")
    assertNull(phone.key)
    assertFalse(phone.file.exists())

    pair(1)
    val bytes = phone.file.readBytes()
    assertEquals("duplicate", refusal { home.check(id(1), pin(1), "node-9") })
    assertEquals("duplicate", refusal { home.admit(id(1), pin(1), "node-9", Gate()) })
    // The Mac at this peer was reinstalled: its old row has to go first.
    assertEquals("re-pair-required", refusal { home.check(id(2), pin(2), "node-1") })
    // This phone lost the key that row was made with.
    phone.key = DeviceIdentity.generate()
    assertEquals("re-pair-required", refusal { home.check(id(1), pin(1), "node-1") })
    phone.key = null
    assertEquals("re-pair-required", refusal { home.check(id(2), pin(2), "node-2") })
    phone.unlocked = false
    assertEquals("unavailable", refusal { home.check(id(2), pin(2), "node-2") })
    assertArrayEquals(bytes, phone.file.readBytes())
    assertEquals(1, phone.created)
  }

  @Test fun theSeventeenthMacIsUnavailable() {
    for (seed in 1..16) pair(seed)
    assertEquals("unavailable", refusal { home.check(id(17), pin(17), "node-17") })
    assertEquals("unavailable", refusal { home.admit(id(17), pin(17), "node-17", Gate()) })
  }

  @Test fun anEndedAttemptMakesNoKey() {
    assertEquals("unavailable", refusal { home.admit(id(1), pin(1), "node-1", Gate().apply { isOpen = false }) })
    assertEquals(0, phone.created)
  }

  @Test fun anAttemptThatEndsDuringTheKeyStepMakesNoKey() {
    val gate = Gate()
    // The cancel lands after prepare's first check, just before the key would be created.
    phone.beforeCreate = { gate.isOpen = false }

    assertEquals("unavailable", refusal { home.admit(id(1), pin(1), "node-1", gate) })

    assertEquals(0, phone.created)
    assertNull(phone.key)
  }

  @Test fun theGateIsAskedLastAndARefusalLeavesTheCommittedList() {
    pair(1)
    val bytes = phone.file.readBytes()
    val candidate = File("${phone.file}.new")
    var wrote = false
    val gate = Gate()
    gate.onCommit = {
      // Everything but the rename is done, so nothing slow can come between the gate and the save.
      wrote = candidate.length() > bytes.size
      gate.isOpen = false
    }
    val admission = home.admit(id(2), pin(2), "node-2", gate)

    assertThrows(HomeFailure::class.java) { admission.save("Mac 2", recognition(2)) }

    assertTrue(wrote)
    assertFalse(candidate.exists())
    assertArrayEquals(bytes, phone.file.readBytes())
    assertEquals(listOf(id(1)), listed().map { it["macId"] })
  }

  @Test fun aForgetAfterAdmissionStopsTheSave() {
    pair(1)
    val admission = home.admit(id(2), pin(2), "node-2", Gate())

    assertEquals("forgotten", store.forget(id(1), revision(1)) { true })

    assertThrows(IllegalStateException::class.java) { admission.save("Mac 2", recognition(2)) }
    assertTrue(savedRows().isEmpty())
  }

  @Test fun onlyAValidatedForgetEndsThePairing() {
    pair(1)
    var ended = 0
    val end = { ended++; true }
    assertEquals("stale", store.forget(id(1), "old-revision", end))
    assertEquals(0, ended)
    assertEquals("forgotten", store.forget(id(1), revision(1), end))
    assertEquals(1, ended)
  }

  @Test fun aNameCutInsideAnEmojiDoesNotLockTheList() {
    pair(1, name = "M".repeat(63) + "\uD83D")

    assertEquals("M".repeat(63) + "?", listed().single()["name"])
    pair(2)
    assertEquals(2, listed().size)
  }

  /** The sheet mounts one anchor, Home's, and the Network scanner looks it up by its own type. */
  @Test fun theNetworkScannerOpensFromTheHomeSheet() {
    assertTrue(AppSharePairingAnchorView::class.java.isAssignableFrom(HomePairingAnchor::class.java))
    val manifest = File("src/main/AndroidManifest.xml").readText()
    assertTrue("""android:name="dev.appshare.pairing.enabled" android:value="true"""" in manifest)
  }
}
