package expo.modules.appsharemirror

import java.io.ByteArrayInputStream
import java.io.File
import java.io.InputStream
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class HomeFilePicksTest {
  @get:Rule
  val temp = TemporaryFolder()

  private val bytes = ByteArray(150_000) { (it % 251).toByte() }

  private class MemorySource(
    override val name: String,
    private val bytes: ByteArray,
    override val declaredSize: Long? = bytes.size.toLong(),
    override val mimeType: String? = null,
    override val seekable: Boolean = true,
  ) : HomeFileSource {
    var closed = false
    var failOnRead = false
    var identity: HomeFileIdentity? = HomeFileIdentity(declaredSize ?: bytes.size.toLong(), 1, "memory")
    var changeIdentityAfterFirstRead = false
    private var reads = 0

    override fun identity(): HomeFileIdentity? = if (seekable) identity else null

    override fun readAt(offset: Long, buffer: ByteArray, length: Int): Int {
      if (failOnRead) throw SecurityException("revoked")
      if (!seekable) throw UnsupportedOperationException("stream only")
      if (offset >= bytes.size) return -1
      val count = minOf(length.toLong(), bytes.size - offset).toInt()
      bytes.copyInto(buffer, 0, offset.toInt(), offset.toInt() + count)
      reads += 1
      if (changeIdentityAfterFirstRead && reads == 1) identity = identity?.copy(size = (identity?.size ?: 0) + 1)
      return count
    }

    override fun openStream(): InputStream = ByteArrayInputStream(bytes)

    override fun close() {
      closed = true
    }
  }

  private fun picks(max: Long = HomeFileWire.MAX_FILE_SIZE) =
    HomeFilePicks(temp.newFolder("copies"), maxFileSize = max)

  @Test
  fun aSeekablePickIsHashedAndReadThroughItsOneSource() {
    val picks = picks()
    val source = MemorySource("clip.mov", bytes, mimeType = "video/quicktime")
    val entry = picks.add(source) ?: error("not added")
    assertEquals("clip.mov", entry.name)
    val prepared = picks.prepare(entry.id) { false } as HomeFilePickResult.Ready
    assertEquals(bytes.size.toLong(), prepared.size)
    assertEquals(HomeFileWire.sha256(bytes), prepared.sha256)
    assertEquals("video/quicktime", prepared.mimeType)
    val buffer = ByteArray(4096)
    assertEquals(4096, picks.read(entry.id, 0, buffer, 4096))
    assertEquals(4096, picks.read(entry.id, 65_536, buffer, 4096))
    assertTrue(picks.unchanged(entry.id))
    picks.close()
    assertTrue(source.closed)
  }

  @Test
  fun aPipeBecomesOneOwnedCopyAndCloseDeletesIt() {
    val picks = picks()
    val source = MemorySource("photo.jpg", bytes, declaredSize = null, seekable = false)
    val entry = picks.add(source) ?: error("not added")
    val prepared = picks.prepare(entry.id) { false } as HomeFilePickResult.Ready
    assertEquals(bytes.size.toLong(), prepared.size)
    val copy = picks.copyForTest(entry.id) ?: error("no copy")
    assertEquals(bytes.size.toLong(), copy.length())
    picks.close()
    assertFalse(copy.exists())
    assertTrue(source.closed)
  }

  @Test
  fun closeDeletesOnlyTheCopiesItRecorded() {
    val root = temp.newFolder("shared-copies")
    val unrelated = File(root, "keep.txt").apply { writeText("mine") }
    val outside = temp.newFile("outside.bin").apply { writeText("original") }
    val picks = HomeFilePicks(root)
    val source = MemorySource("pipe.bin", bytes, declaredSize = null, seekable = false)
    val entry = picks.add(source) ?: error("not added")
    assertTrue(picks.prepare(entry.id) { false } is HomeFilePickResult.Ready)
    picks.close()
    assertTrue(unrelated.exists())
    assertTrue(outside.exists())
    assertEquals("mine", unrelated.readText())
    assertEquals("original", outside.readText())
  }

  @Test
  fun aSameSizeEditBetweenTheReadsIsCaught() {
    val picks = picks()
    val source = MemorySource("clip.mov", bytes).apply { changeIdentityAfterFirstRead = true }
    val entry = picks.add(source) ?: error("not added")
    assertEquals(HomeFileReason.CHANGED, (picks.prepare(entry.id) { false } as HomeFilePickResult.Failed).reason)
    picks.close()
  }

  @Test
  fun aProviderThatLiesAboutSizeIsCaught() {
    val picks = picks()
    val source = MemorySource("notes.pdf", bytes, declaredSize = 10)
    val entry = picks.add(source) ?: error("not added")
    assertEquals(HomeFileReason.CHANGED, (picks.prepare(entry.id) { false } as HomeFilePickResult.Failed).reason)
    picks.close()
  }

  @Test
  fun aRevokedGrantFailsWithoutLeavingACopy() {
    val picks = picks()
    val source = MemorySource("gone.bin", bytes).apply { failOnRead = true }
    val entry = picks.add(source) ?: error("not added")
    assertEquals(HomeFileReason.UNREADABLE, (picks.prepare(entry.id) { false } as HomeFilePickResult.Failed).reason)
    picks.close()
    assertTrue(temp.root.walkTopDown().none { it.name.startsWith("copy-") })
  }

  @Test
  fun anUnknownSizeOverTheHardLimitStopsTheCopy() {
    val picks = picks(max = 8)
    val source = MemorySource("huge.bin", bytes, declaredSize = null, seekable = false)
    val entry = picks.add(source) ?: error("not added")
    assertEquals(HomeFileReason.TOO_LARGE, (picks.prepare(entry.id) { false } as HomeFilePickResult.Failed).reason)
    picks.close()
    assertTrue(temp.root.walkTopDown().none { it.name.startsWith("copy-") })
  }

  @Test
  fun aDeclaredSizeOverTheLimitIsRefusedAtAdd() {
    val picks = picks(max = 8)
    assertNull(picks.add(MemorySource("big.bin", bytes)))
  }

  @Test
  fun aCancelledCopyStopsAndLeavesNothing() {
    val picks = picks()
    val source = MemorySource("pipe.bin", bytes, declaredSize = null, seekable = false)
    val entry = picks.add(source) ?: error("not added")
    var reads = 0
    val result = picks.prepare(entry.id) { reads++ > 0 }
    assertTrue(result is HomeFilePickResult.Failed)
    picks.close()
    assertTrue(temp.root.walkTopDown().none { it.name.startsWith("copy-") })
  }

  @Test
  fun theListIsCappedAtFiftyAndRemovalClosesTheSource() {
    val picks = picks()
    val sources = (0 until HomeFileWire.MAX_FILES).map { MemorySource("file$it", byteArrayOf(1)) }
    val entries = sources.map { picks.add(it) ?: error("not added") }
    val extra = MemorySource("one-too-many", byteArrayOf(1))
    assertNull(picks.add(extra))
    assertTrue(extra.closed)
    picks.remove(entries.first().id)
    assertTrue(sources.first().closed)
    picks.close()
  }

  @Test
  fun readingPastTheEndIsShortNotInvented() {
    val picks = picks()
    val source = MemorySource("tiny.bin", byteArrayOf(1, 2, 3))
    val entry = picks.add(source) ?: error("not added")
    assertTrue(picks.prepare(entry.id) { false } is HomeFilePickResult.Ready)
    val buffer = ByteArray(16)
    assertEquals(3, picks.read(entry.id, 0, buffer, 16))
    assertEquals(-1, picks.read(entry.id, 3, buffer, 16))
    picks.close()
  }

  @Test
  fun aMissingEntryIsUnreadableRatherThanAnException() {
    val picks = picks()
    assertEquals(HomeFileReason.UNREADABLE, (picks.prepare("nope") { false } as HomeFilePickResult.Failed).reason)
    picks.close()
  }

  @Test
  fun aClosedStoreAdoptsNothing() {
    val picks = picks()
    picks.close()
    val late = MemorySource("late.bin", byteArrayOf(1))
    assertNull("a pick after close is refused", picks.add(late))
    assertTrue("and its source is closed", late.closed)
    assertEquals(
      HomeFileReason.UNREADABLE,
      (picks.prepare("anything") { false } as HomeFilePickResult.Failed).reason,
    )
  }

  @Test
  fun aStaleRunIsSweptAtStartAndALiveOneIsKept() {
    val root = temp.newFolder("copies")
    val stale = File(root, "run-stale").apply { mkdirs() }
    File(stale, ".lock").writeText("")
    File(stale, "copy-old.part").writeText("old")
    val live = File(root, "run-live").apply { mkdirs() }
    val channel = java.nio.channels.FileChannel.open(
      File(live, ".lock").toPath(),
      java.nio.file.StandardOpenOption.CREATE, java.nio.file.StandardOpenOption.WRITE,
    )
    val held = channel.lock()
    val picks = HomeFilePicks(root)
    picks.close()
    held.release()
    channel.close()
    assertFalse("a run no lock holds is swept", stale.exists())
    assertTrue("a run still locked is kept", live.exists())
  }

  @Test
  fun aProviderThatNeverDeliversIsGivenUp() {
    val picks = HomeFilePicks(temp.newFolder(), idleTimeoutMillis = 200)
    val entry = picks.add(WedgedSource()) ?: error("not added")
    val started = System.nanoTime()
    val result = picks.prepare(entry.id) { false }
    val tookMillis = (System.nanoTime() - started) / 1_000_000
    picks.close()
    assertEquals(HomeFileReason.UNREADABLE, (result as HomeFilePickResult.Failed).reason)
    assertTrue("gave up after $tookMillis ms", tookMillis < 5_000)
  }

  @Test
  fun anIdentityThatDisappearsIsNotUnchanged() {
    val picks = picks()
    val source = MemorySource("clip.mov", bytes)
    val entry = picks.add(source) ?: error("not added")
    assertTrue(picks.prepare(entry.id) { false } is HomeFilePickResult.Ready)
    source.identity = null
    val same = picks.unchanged(entry.id)
    picks.close()
    assertFalse("a lost identity is not proof", same)
  }

  @Test
  fun closingTheStoreClosesItsLockChannel() {
    val picks = picks()
    val field = HomeFilePicks::class.java.getDeclaredField("runLockChannel").apply { isAccessible = true }
    val channel = field.get(picks) as java.nio.channels.FileChannel
    picks.close()
    assertFalse("the lock's channel is closed", channel.isOpen)
  }

  @Test
  fun aSecondPrepareClosesTheFirstReader() {
    val picks = picks()
    val source = MemorySource("pipe.bin", bytes, declaredSize = null, seekable = false)
    val entry = picks.add(source) ?: error("not added")
    assertTrue(picks.prepare(entry.id) { false } is HomeFilePickResult.Ready)
    val first = readableForTest(picks, entry.id) ?: error("no readable")
    assertTrue(picks.prepare(entry.id) { false } is HomeFilePickResult.Ready)
    val channelField = first.javaClass.getDeclaredField("channel").apply { isAccessible = true }
    val channel = channelField.get(first) as java.nio.channels.FileChannel
    picks.close()
    assertFalse("the first reader's channel is closed", channel.isOpen)
  }

  @Test
  fun aStopEndsAWedgedReadAtOnce() {
    val picks = HomeFilePicks(temp.newFolder(), idleTimeoutMillis = 60_000)
    val entry = picks.add(WedgedSource()) ?: error("not added")
    var checks = 0
    val started = System.nanoTime()
    val result = picks.prepare(entry.id) { ++checks > 2 }
    val tookMillis = (System.nanoTime() - started) / 1_000_000
    picks.close()
    assertTrue("$result", result is HomeFilePickResult.Failed)
    assertTrue("gave up after $tookMillis ms", tookMillis < 5_000)
  }

  @Test
  fun aCancelledPrepareDoesNotCloseTheNewReader() {
    val picks = picks()
    val source = MemorySource("pipe.bin", bytes, declaredSize = null, seekable = false)
    val entry = picks.add(source) ?: error("not added")
    assertTrue(picks.prepare(entry.id) { false } is HomeFilePickResult.Ready)
    val first = readableForTest(picks, entry.id) ?: error("no readable")
    // This prepare is cancelled before its swap: it must leave the reader alone.
    val result = picks.prepare(entry.id) { true }
    val still = readableForTest(picks, entry.id)
    val channelField = first.javaClass.getDeclaredField("channel").apply { isAccessible = true }
    val channel = channelField.get(first) as java.nio.channels.FileChannel
    assertTrue("$result", result is HomeFilePickResult.Failed)
    assertSame("the reader is not swapped", first, still)
    assertTrue("the first reader is still open", channel.isOpen)
    picks.close()
  }

  private class WedgedSource : HomeFileSource {
    override val name = "wedge.bin"
    override val declaredSize: Long? = null
    override val mimeType: String? = null
    override val seekable = false
    override fun identity(): HomeFileIdentity? = null
    override fun readAt(offset: Long, buffer: ByteArray, length: Int): Int =
      throw UnsupportedOperationException()

    override fun openStream(): InputStream = object : InputStream() {
      override fun read(): Int {
        try {
          Thread.sleep(60_000)
        } catch (_: InterruptedException) {
          throw java.io.InterruptedIOException()
        }
        return -1
      }
    }

    override fun close() = Unit
  }

  private fun readableForTest(picks: HomeFilePicks, id: String): Any? {
    val entriesField = HomeFilePicks::class.java.getDeclaredField("entries").apply { isAccessible = true }
    val entry = (entriesField.get(picks) as Map<*, *>)[id] ?: return null
    val readableField = entry.javaClass.getDeclaredField("readable").apply { isAccessible = true }
    return readableField.get(entry)
  }

  private fun HomeFilePicks.copyForTest(id: String): File? {
    val entriesField = HomeFilePicks::class.java.getDeclaredField("entries")
    entriesField.isAccessible = true
    val entries = entriesField.get(this) as Map<*, *>
    val entry = entries[id] ?: return null
    val copyField = entry.javaClass.getDeclaredField("copy")
    copyField.isAccessible = true
    return copyField.get(entry) as File?
  }
}
