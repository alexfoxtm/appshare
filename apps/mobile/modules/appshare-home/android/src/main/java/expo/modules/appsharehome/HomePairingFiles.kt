package expo.modules.appsharehome

import java.io.File
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import sill.protocol.Json

/**
 * The on-disk Home store and its interrupted-write recovery.
 *
 * API 34+ [android.util.AtomicFile] writes only `.new`: `startWrite` migrates a
 * legacy `.bak` into the base and opens `.new`, `finishWrite` renames `.new`
 * over the base, and `failWrite` deletes `.new`. A process killed between
 * `startWrite` and `finishWrite` therefore leaves the committed base untouched
 * beside a `.new` that was never committed. `.new` is never promoted: it may be
 * half-written, and after a save, a forget or a retire it holds a state no
 * commit ever approved.
 *
 * This version never writes `.bak`; it can only be a leftover from an older
 * writer. With a base present it is older than the base, and renaming it into
 * place (as `AtomicFile.openRead` would) could bring back a forgotten Mac, so
 * it is dropped after the base has been read. With no base it is the last
 * committed state, so it is validated and renamed into place.
 */
internal class HomePairingFiles(private val file: File) {
  private val candidate = File("$file.new")
  private val backup = File("$file.bak")

  fun read(published: List<HomeRecord>): List<HomeRecord> {
    // Only ordinary files are ever read, renamed or deleted. A symlink or an
    // odd type is refused and left exactly as it is.
    for (leftover in listOf(candidate, backup)) {
      check(Files.notExists(leftover.toPath(), NOFOLLOW_LINKS) ||
        Files.isRegularFile(leftover.toPath(), NOFOLLOW_LINKS))
    }
    if (Files.notExists(file.toPath(), NOFOLLOW_LINKS) && Files.exists(backup.toPath(), NOFOLLOW_LINKS)) {
      val rows = parse(bytes(backup))
      check(backup.renameTo(file))
      drop(candidate)
      return rows
    }
    if (Files.notExists(file.toPath(), NOFOLLOW_LINKS)) {
      drop(candidate)
      check(published.isEmpty())
      return emptyList()
    }
    val rows = parse(bytes(file))
    drop(candidate)
    drop(backup)
    return rows
  }

  private fun drop(leftover: File) {
    if (Files.exists(leftover.toPath(), NOFOLLOW_LINKS)) Files.delete(leftover.toPath())
  }

  private fun bytes(source: File): ByteArray {
    check(Files.isRegularFile(source.toPath(), NOFOLLOW_LINKS) && source.length() in 1..32768)
    return source.inputStream().use { it.readNBytes(32769) }.also { require(it.size in 1..32768) }
  }

  private fun parse(bytes: ByteArray): List<HomeRecord> {
    val root = Json.parse(bytes.decodeToString(throwOnInvalidSequence = true)) as Map<*, *>
    require(root.keys == setOf("schema", "rows") && root["schema"] == 1L)
    val all = (root["rows"] as List<*>).map(HomeRecord::parse)
    require(all.size <= 16 && all.distinctBy { it.macID }.size == all.size &&
      all.distinctBy { it.version }.size == all.size && all.distinctBy { it.recognition }.size == all.size)
    require(bytes.contentEquals(Json.bytes(mapOf("schema" to 1, "rows" to all.map { it.fields() }))))
    return all
  }
}
