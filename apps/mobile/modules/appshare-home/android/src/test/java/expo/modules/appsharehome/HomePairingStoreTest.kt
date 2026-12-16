package expo.modules.appsharehome

import java.io.File
import java.nio.file.Files
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.B64u
import sill.protocol.Json
import sill.protocol.MacId

/**
 * The on-disk Home store at the exact shapes a process kill leaves.
 *
 * API 34+ AtomicFile never writes `.bak`: startWrite migrates it to the base
 * and opens `.new`, finishWrite renames `.new` over the base, failWrite
 * deletes `.new`. So a kill during any write is "committed base + `.new`".
 */
class HomePairingStoreTest {
  private val dir = Files.createTempDirectory("home-store").toFile()
  private val file = File(dir, "appshare-home/paired-macs-v1.json").apply { parentFile!!.mkdirs() }
  private val candidate = File("$file.new")
  private val backup = File("$file.bak")

  @After fun clean() {
    dir.deleteRecursively()
  }

  private fun record(seed: Int, retired: Boolean = false) = HomeRecord(
    macID = MacId.make(ByteArray(32) { seed.toByte() }),
    pin = B64u.encode(ByteArray(32) { seed.toByte() }),
    name = "Mac $seed",
    recognition = B64u.encode(ByteArray(32) { (64 + seed).toByte() }),
    device = B64u.encode(ByteArray(32) { 9 }),
    version = "version-$seed",
    retired = retired,
  )

  private fun storeBytes(rows: List<HomeRecord>) =
    Json.bytes(mapOf("schema" to 1, "rows" to rows.map { it.fields() }))

  private fun write(target: File, rows: List<HomeRecord>) {
    target.parentFile?.mkdirs()
    target.writeBytes(storeBytes(rows))
  }

  private fun read() = HomePairingFiles(file).read(emptyList())

  // --- a kill during each write path -------------------------------------

  @Test fun aKillDuringSaveKeepsTheCommittedBase() {
    val saved = record(1)
    val next = record(2)
    write(file, listOf(saved))
    write(candidate, listOf(saved, next))

    assertEquals(listOf(saved), read())
    assertFalse(candidate.exists())
    assertArrayEquals(storeBytes(listOf(saved)), file.readBytes())
  }

  @Test fun aKillDuringForgetKeepsTheMacTheBaseStillHas() {
    val first = record(1)
    val second = record(2)
    write(file, listOf(first, second))
    write(candidate, listOf(second))

    assertEquals(listOf(first, second), read())
    assertFalse(candidate.exists())
  }

  @Test fun aKillDuringRetireKeepsTheCommittedRows() {
    val active = record(1)
    write(file, listOf(active))
    write(candidate, listOf(active.copy(retired = true)))

    assertEquals(listOf(active), read())
    assertFalse(candidate.exists())
  }

  @Test fun aCommittedForgetIsNotUndoneByALegacyBackup() {
    val first = record(1)
    val second = record(2)
    write(file, listOf(second))
    write(backup, listOf(first, second))

    assertEquals(listOf(second), read())
    assertFalse(backup.exists())
  }

  @Test fun aKillAfterTheRenameLeavesTheNewBase() {
    val saved = record(1)
    val next = record(2)
    write(file, listOf(saved, next))
    write(backup, listOf(saved))

    assertEquals(listOf(saved, next), read())
    assertFalse(backup.exists())
  }

  @Test fun aKilledFirstWriteWithNoBaseIsEmpty() {
    write(candidate, listOf(record(1)))

    assertEquals(emptyList<HomeRecord>(), read())
    assertFalse(candidate.exists())
    assertFalse(file.exists())
  }

  @Test fun aKilledWriteOfNoMacsIsTheCommittedEmptyStore() {
    write(file, emptyList())
    write(candidate, listOf(record(1)))

    assertEquals(emptyList<HomeRecord>(), read())
    assertFalse(candidate.exists())
  }

  // --- the legacy backup ------------------------------------------------

  @Test fun aLegacyBackupWithoutABaseIsTheCommittedState() {
    val saved = record(1)
    write(backup, listOf(saved))

    assertEquals(listOf(saved), read())
    assertTrue(file.exists())
    assertFalse(backup.exists())
  }

  @Test fun aLegacyBackupWinsOverAnUncommittedCandidate() {
    val saved = record(1)
    write(backup, listOf(saved))
    write(candidate, listOf(record(2)))

    assertEquals(listOf(saved), read())
    assertFalse(candidate.exists())
    assertFalse(backup.exists())
  }

  // --- refusal leaves everything alone ----------------------------------

  @Test fun aDamagedBaseIsRefusedAndTheLeftoversKept() {
    file.writeText("not a store")
    write(candidate, listOf(record(1)))
    write(backup, listOf(record(1)))

    assertThrows(Exception::class.java) { read() }
    assertEquals("not a store", file.readText())
    assertTrue(candidate.exists())
    assertTrue(backup.exists())
  }

  @Test fun anOddLeftoverIsRefusedAndNeverTouched() {
    write(file, listOf(record(1)))
    assertTrue(candidate.mkdirs())

    assertThrows(Exception::class.java) { read() }
    assertTrue(candidate.isDirectory)
  }

  @Test fun aSymlinkedLeftoverIsNeverFollowedOrDeleted() {
    write(file, listOf(record(1)))
    val target = File(dir, "elsewhere.json").apply { writeBytes(storeBytes(listOf(record(2)))) }
    Files.createSymbolicLink(candidate.toPath(), target.toPath())

    assertThrows(Exception::class.java) { read() }
    assertTrue(Files.isSymbolicLink(candidate.toPath()))
    assertTrue(target.exists())
  }
}
