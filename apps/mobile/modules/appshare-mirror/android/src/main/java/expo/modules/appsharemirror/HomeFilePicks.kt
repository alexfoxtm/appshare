package expo.modules.appsharemirror

import android.content.Context
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import android.system.Os
import android.system.OsConstants
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.channels.FileLock
import java.nio.file.Files
import java.nio.file.StandardOpenOption
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.ExecutionException
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException

/** One identity snapshot of the opened object: size, time and the provider's own key. */
internal data class HomeFileIdentity(val size: Long, val modified: Long, val key: String)

/**
 * One opened pick. The module opens it while the URI grant is live; the rest
 * of the session never reopens a URI or turns it into a path.
 */
internal interface HomeFileSource : AutoCloseable {
  val name: String
  /** The provider's declared size when it tells one, else null. Never a guess. */
  val declaredSize: Long?
  val mimeType: String?
  /** A stable regular file that can be read at an offset, or only a stream. */
  val seekable: Boolean
  fun identity(): HomeFileIdentity?
  fun readAt(offset: Long, buffer: ByteArray, length: Int): Int
  fun openStream(): InputStream
  /** After a stream is copied: the provider reports any deferred read error here. */
  fun checkComplete() {}
}

internal data class HomeFileEntry(val id: String, val name: String, val declaredSize: Long?)

internal sealed interface HomeFilePickResult {
  data class Ready(
    val id: String,
    val name: String,
    val size: Long,
    val sha256: String,
    val mimeType: String?,
  ) : HomeFilePickResult

  data class Failed(val reason: HomeFileReason) : HomeFilePickResult
}

/**
 * The owner's picked list and the only code allowed to delete a file it
 * created. An opened regular file is read through its one descriptor; a pipe,
 * unknown size, non-seekable or expiring source becomes one owned private copy
 * with a hard 2 GiB stop. Names, sizes and times are checked before hashing,
 * after hashing and before the last piece.
 */
internal class HomeFilePicks(
  private val copyRoot: File,
  private val maxFileSize: Long = HomeFileWire.MAX_FILE_SIZE,
  private val maxFiles: Int = HomeFileWire.MAX_FILES,
  private val chunkSize: Int = HomeFileWire.CHUNK_SIZE,
  /** A provider that delivers no byte for this long is given up on as unreadable. */
  private val idleTimeoutMillis: Long = 120_000,
) {
  private class Entry(val id: String, val name: String, val declaredSize: Long?, val source: HomeFileSource) {
    /** The real object at pick time: size, time and the provider's own key. */
    val pickedIdentity: HomeFileIdentity? = try {
      source.identity()
    } catch (_: Exception) {
      null
    }
    var copy: File? = null
    var readable: Readable? = null
    var hashedSize: Long? = null
    var hashedIdentity: HomeFileIdentity? = null
    /** One stream, one use: a second open would continue where the first stopped. */
    var streamConsumed = false
    var closed = false
  }

  private interface Readable : AutoCloseable {
    fun size(): Long
    fun identity(): HomeFileIdentity?
    fun readAt(offset: Long, buffer: ByteArray, length: Int): Int
  }

  private class SourceReadable(private val source: HomeFileSource) : Readable {
    override fun size(): Long = source.declaredSize ?: -1
    override fun identity(): HomeFileIdentity? = source.identity()
    override fun readAt(offset: Long, buffer: ByteArray, length: Int): Int =
      source.readAt(offset, buffer, length)

    override fun close() = Unit
  }

  private class FileReadable(private val file: File) : Readable {
    private val channel = FileChannel.open(file.toPath(), StandardOpenOption.READ)
    private val identity = channelIdentity(channel, file)

    override fun size(): Long = identity.size
    override fun identity(): HomeFileIdentity? = channelIdentity(channel, file)
    override fun readAt(offset: Long, buffer: ByteArray, length: Int): Int {
      var done = 0
      while (done < length) {
        val read = channel.read(ByteBuffer.wrap(buffer, done, length - done), offset + done)
        if (read < 0) return if (done == 0) -1 else done
        if (read == 0) return done
        done += read
      }
      return done
    }

    override fun close() = channel.close()
  }

  private val lock = Any()
  private val entries = LinkedHashMap<String, Entry>()
  private var copiedBytes = 0L
  /** A closed store adopts nothing: its run directory is gone. */
  private var closed = false
  private val runDir = File(copyRoot, "run-${UUID.randomUUID()}")
  private val runLock: FileLock?
  private val runLockChannel: FileChannel?

  init {
    copyRoot.mkdirs()
    sweepStaleRuns()
    runDir.mkdirs()
    val channel = try {
      FileChannel.open(
        File(runDir, ".lock").toPath(),
        StandardOpenOption.CREATE, StandardOpenOption.WRITE,
      )
    } catch (_: Exception) {
      null
    }
    runLockChannel = channel
    runLock = try {
      channel?.tryLock()
    } catch (_: Exception) {
      null
    }
  }

  /** Adds one opened pick. False when the list is full, closed, or the declared size is already too large. */
  fun add(source: HomeFileSource): HomeFileEntry? = synchronized(lock) {
    if (closed) {
      runCatching { source.close() }
      return null
    }
    if (entries.size >= maxFiles) {
      runCatching { source.close() }
      return null
    }
    val declared = source.declaredSize
    if (declared != null && declared > maxFileSize) {
      runCatching { source.close() }
      return null
    }
    val name = HomeFileWire.clean(source.name)
    if (!HomeFileWire.validName(name)) {
      runCatching { source.close() }
      return null
    }
    val entry = Entry(UUID.randomUUID().toString(), name, declared, source)
    entries[entry.id] = entry
    HomeFileEntry(entry.id, entry.name, entry.declaredSize)
  }

  fun entry(id: String): HomeFileEntry? = synchronized(lock) {
    entries[id]?.let { HomeFileEntry(it.id, it.name, it.declaredSize) }
  }

  fun remove(id: String) {
    val entry = synchronized(lock) { entries.remove(id) } ?: return
    release(entry)
  }

  /**
   * True when a stream was taken but no copy finished: a later prepare cannot
   * read it again, so the row must say unreadable, not ready.
   */
  fun isDead(id: String): Boolean = synchronized(lock) {
    val entry = entries[id] ?: return true
    entry.streamConsumed && entry.copy == null
  }

  /**
   * Hashes one pick and returns what the offer needs. Runs off the main
   * thread; [isCancelled] is checked between chunks so a Stop or a background
   * event ends the read without touching the Mac.
   */
  fun prepare(id: String, isCancelled: () -> Boolean): HomeFilePickResult {
    val entry = synchronized(lock) {
      if (closed) return HomeFilePickResult.Failed(HomeFileReason.UNREADABLE)
      entries[id]
    } ?: return HomeFilePickResult.Failed(HomeFileReason.UNREADABLE)
    val readable = try {
      readableFor(entry, isCancelled) ?: return HomeFilePickResult.Failed(HomeFileReason.UNREADABLE)
    } catch (_: TooLarge) {
      return HomeFilePickResult.Failed(HomeFileReason.TOO_LARGE)
    } catch (_: Exception) {
      return HomeFilePickResult.Failed(HomeFileReason.UNREADABLE)
    }
    // A cancelled prepare must not swap in its reader and close the one a
    // newer batch is already using.
    if (isCancelled()) {
      runCatching { readable.close() }
      return HomeFilePickResult.Failed(HomeFileReason.UNREADABLE)
    }
    val previous = synchronized(lock) { entry.readable.also { entry.readable = readable } }
    runCatching { previous?.close() }
    val picked = entry.pickedIdentity
    val before = readable.identity()
    if (picked != null && before != null && before != picked) {
      return HomeFilePickResult.Failed(HomeFileReason.CHANGED)
    }
    val digest = MessageDigest.getInstance("SHA-256")
    val buffer = ByteArray(chunkSize)
    var offset = 0L
    while (true) {
      if (isCancelled()) return HomeFilePickResult.Failed(HomeFileReason.UNREADABLE)
      if (offset > maxFileSize) return HomeFilePickResult.Failed(HomeFileReason.TOO_LARGE)
      val limit = minOf(chunkSize.toLong(), maxFileSize + 1 - offset).toInt()
      if (limit <= 0) return HomeFilePickResult.Failed(HomeFileReason.TOO_LARGE)
      val read = try {
        bounded(isCancelled) { readable.readAt(offset, buffer, limit) }
      } catch (_: Exception) {
        return HomeFilePickResult.Failed(HomeFileReason.UNREADABLE)
      }
      if (read < 0) break
      if (read == 0) return HomeFilePickResult.Failed(HomeFileReason.UNREADABLE)
      digest.update(buffer, 0, read)
      offset += read
    }
    if (offset > maxFileSize) return HomeFilePickResult.Failed(HomeFileReason.TOO_LARGE)
    // A source that kept going past what it promised is a change, not more file.
    val grew = try {
      bounded(isCancelled) { readable.readAt(offset, buffer, 1) } > 0
    } catch (_: Exception) {
      false
    }
    if (grew) return HomeFilePickResult.Failed(HomeFileReason.CHANGED)
    val after = readable.identity()
    if (before != null && after != null && before != after) {
      return HomeFilePickResult.Failed(HomeFileReason.CHANGED)
    }
    if (picked != null && after != null && after != picked) {
      return HomeFilePickResult.Failed(HomeFileReason.CHANGED)
    }
    // The bytes read must be exactly what was promised: a short provider, a
    // truncated pipe or a grown file never becomes a whole offer.
    val promised = picked?.size ?: entry.declaredSize
    if (promised != null && promised != offset) {
      return HomeFilePickResult.Failed(HomeFileReason.CHANGED)
    }
    val complete = try {
      entry.source.checkComplete()
      true
    } catch (_: Exception) {
      false
    }
    if (!complete) return HomeFilePickResult.Failed(HomeFileReason.CHANGED)
    val mime = HomeFileWire.cleanMimeType(entry.source.mimeType)
    entry.hashedSize = offset
    entry.hashedIdentity = after
    return HomeFilePickResult.Ready(
      id, entry.name, offset,
      digest.digest().joinToString("") { "%02x".format(it) }, mime,
    )
  }

  /** Reads one piece; a read whose object changed under it is a failure, not bytes. */
  fun read(id: String, offset: Long, buffer: ByteArray, length: Int): Int {
    val entry = synchronized(lock) { entries[id] } ?: return -1
    val readable = entry.readable ?: return -1
    val expected = entry.hashedIdentity ?: entry.pickedIdentity
    return try {
      val identity = readable.identity()
      if (expected != null && identity != null && identity != expected) return -1
      readable.readAt(offset, buffer, length)
    } catch (_: Exception) {
      -1
    }
  }

  /** The last identity check before the final piece may leave. */
  fun unchanged(id: String): Boolean {
    val entry = synchronized(lock) { entries[id] } ?: return false
    val expected = entry.hashedSize ?: return false
    val readable = entry.readable ?: return false
    val identity = try {
      readable.identity()
    } catch (_: Exception) {
      null
    }
    if (identity == null) {
      // An identity that was expected but can no longer be read is not proof
      // that nothing changed.
      return entry.hashedIdentity == null && entry.pickedIdentity == null
    }
    if (identity.size != expected) return false
    val picked = entry.pickedIdentity ?: return true
    val hashed = entry.hashedIdentity ?: return true
    return identity == picked && identity == hashed
  }

  fun close() {
    val all = synchronized(lock) {
      if (closed) return
      closed = true
      val copy = entries.values.toList()
      entries.clear()
      copy
    }
    all.forEach(::release)
    runLock?.release()
    runLockChannel?.close()
    runDir.deleteRecursively()
  }

  private fun release(entry: Entry) {
    if (entry.closed) return
    entry.closed = true
    runCatching { entry.readable?.close() }
    entry.readable = null
    runCatching { entry.source.close() }
    // Only a copy this class created is ever deleted, and only under its run dir.
    entry.copy?.let { copy ->
      if (copy.parentFile?.canonicalFile == runDir.canonicalFile) {
        synchronized(lock) { copiedBytes = (copiedBytes - copy.length()).coerceAtLeast(0) }
        copy.delete()
      }
    }
    entry.copy = null
  }

  private fun readableFor(entry: Entry, isCancelled: () -> Boolean): Readable? {
    // A finished copy is the pick from now on: the source stream is never
    // opened a second time, so Send Again sends the same bytes.
    entry.copy?.let { return FileReadable(it) }
    if (entry.streamConsumed) throw Unreadable()
    val source = entry.source
    if (source.seekable && (source.declaredSize != null || source.identity() != null)) {
      return SourceReadable(source)
    }
    // One owned copy for a pipe, an unknown size or a source that cannot seek.
    entry.streamConsumed = true
    val copy = File(runDir, "copy-${UUID.randomUUID()}.part")
    runDir.mkdirs()
    try {
      source.openStream().use { input ->
        Files.newOutputStream(
          copy.toPath(), StandardOpenOption.CREATE_NEW, StandardOpenOption.WRITE,
        ).use { output ->
          val buffer = ByteArray(chunkSize)
          var total = 0L
          while (true) {
            if (isCancelled()) throw Cancelled()
            val read = bounded(isCancelled) { input.read(buffer) }
            if (read < 0) break
            total += read
            if (total > maxFileSize) throw TooLarge()
            synchronized(lock) {
              if (copiedBytes + total > HomeFileWire.MAX_BATCH_SIZE) throw TooLarge()
            }
            output.write(buffer, 0, read)
          }
          (output as? FileOutputStream)?.fd?.sync()
        }
      }
    } catch (failure: Exception) {
      copy.delete()
      throw failure
    }
    entry.copy = copy
    synchronized(lock) { copiedBytes += copy.length() }
    return FileReadable(copy)
  }

  /**
   * One read that may not block for ever on a wedged provider: it runs on its
   * own thread and is waited for in one-second slices. A wait that passes the
   * idle time, or a Stop, gives up without interrupting the read: an interrupt
   * would close the pick's own channel under it.
   */
  private fun bounded(isCancelled: () -> Boolean, read: () -> Int): Int {
    val task = READER.submit(java.util.concurrent.Callable { read() })
    val deadline = System.nanoTime() + idleTimeoutMillis * 1_000_000
    while (true) {
      if (isCancelled()) {
        task.cancel(false)
        throw Unreadable()
      }
      val leftMillis = (deadline - System.nanoTime()) / 1_000_000
      if (leftMillis <= 0) {
        task.cancel(false)
        throw Unreadable()
      }
      try {
        return task.get(minOf(1_000L, leftMillis), TimeUnit.MILLISECONDS)
      } catch (_: TimeoutException) {
        // One slice gone: check the Stop and the deadline again.
      } catch (failure: ExecutionException) {
        throw failure.cause ?: failure
      }
    }
  }

  /** Deletes only run directories whose lock no live run holds. */
  private fun sweepStaleRuns() {
    copyRoot.listFiles()?.forEach { dir ->
      if (!dir.isDirectory || dir == runDir) return@forEach
      val lockFile = File(dir, ".lock")
      if (!lockFile.isFile) return@forEach
      try {
        FileChannel.open(lockFile.toPath(), StandardOpenOption.WRITE).use { channel ->
          val lock = channel.tryLock() ?: return@forEach
          try {
            dir.deleteRecursively()
          } finally {
            lock.release()
          }
        }
      } catch (_: Exception) {
        // A live run holds it, or it is not ours to remove.
      }
    }
  }

  private class TooLarge : Exception()
  private class Cancelled : Exception()
  private class Unreadable : Exception()

  private companion object {
    /**
     * Reads run here so a read that never returns can be given up on: the
     * caller waits with a timeout and interrupts the thread on expiry.
     */
    val READER: ExecutorService = Executors.newCachedThreadPool { task ->
      Thread(task, "home-file-read").apply { isDaemon = true }
    }

    fun channelIdentity(channel: FileChannel, file: File): HomeFileIdentity = try {
      val size = channel.size()
      HomeFileIdentity(size, file.lastModified(), file.canonicalPath)
    } catch (_: Exception) {
      HomeFileIdentity(0, 0, file.canonicalPath)
    }
  }
}

/**
 * The Android side of a pick: the provider's descriptor, its offset and its
 * granted length. A regular file keeps that one descriptor; anything else is
 * read as the bounded stream the provider granted, and HomeFilePicks copies it.
 */
internal class AndroidHomeFileSource private constructor(
  override val name: String,
  override val declaredSize: Long?,
  override val mimeType: String?,
  override val seekable: Boolean,
  private val descriptor: ParcelFileDescriptor,
  private val offset: Long,
  private val length: Long?,
) : HomeFileSource {
  private val stream: FileInputStream by lazy { FileInputStream(descriptor.fileDescriptor) }
  private val channel: FileChannel by lazy { stream.channel }

  override fun identity(): HomeFileIdentity? {
    if (!seekable) return null
    val stat = try {
      Os.fstat(descriptor.fileDescriptor)
    } catch (_: Exception) {
      null
    }
    // Robolectric (and some providers) report no stat fields; the descriptor's
    // own size is still the real one and is checked on every platform.
    val descriptorSize = try {
      descriptor.statSize
    } catch (_: Exception) {
      -1L
    }
    val rawSize = when {
      // The live size wins when it has one: the descriptor's is the snapshot
      // from open, and a same-second replace would pass every other check
      // with it. A zero from fstat beside a real descriptor size is not a
      // size (Robolectric and some providers report none).
      stat != null && stat.st_size > 0 -> stat.st_size
      descriptorSize >= 0 -> descriptorSize
      stat != null -> stat.st_size
      else -> declaredSize ?: return null
    }
    return HomeFileIdentity(
      size = (rawSize - offset).coerceAtLeast(0).let { length?.let { l -> minOf(l, it) } ?: it },
      modified = stat?.st_mtime?.times(1_000) ?: 0,
      key = stat?.let { "${it.st_dev}:${it.st_ino}" } ?: "",
    )
  }

  override fun checkComplete() {
    descriptor.checkError()
  }

  override fun readAt(offset: Long, buffer: ByteArray, length: Int): Int {
    if (offset < 0 || length <= 0) return -1
    val limit = declaredSize?.let { (it - offset).coerceAtMost(length.toLong()) } ?: length.toLong()
    if (limit <= 0) return -1
    return channel.read(ByteBuffer.wrap(buffer, 0, limit.toInt()), this.offset + offset)
  }

  override fun openStream(): InputStream {
    // The wrapper's close ends its stream, and a FileInputStream owns its
    // descriptor: reading the pick's own fd would close it before
    // checkComplete or a later read. The copy gets a dup that it may close.
    val base = ParcelFileDescriptor.AutoCloseInputStream(
      ParcelFileDescriptor.dup(descriptor.fileDescriptor),
    )
    var skipped = 0L
    try {
      while (skipped < offset) {
        val count = base.skip(offset - skipped)
        if (count <= 0) break
        skipped += count
      }
    } catch (failure: Exception) {
      // The dup is ours: a failed skip must not leak it.
      runCatching { base.close() }
      throw failure
    }
    val bounded = length ?: Long.MAX_VALUE
    return object : InputStream() {
      var remaining = bounded

      override fun read(): Int {
        if (remaining <= 0) return -1
        val value = base.read()
        if (value >= 0) remaining -= 1
        return value
      }

      override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
        if (remaining <= 0) return -1
        val read = base.read(buffer, offset, minOf(length.toLong(), remaining).toInt())
        if (read > 0) remaining -= read
        return read
      }

      override fun close() = base.close()
    }
  }

  override fun close() {
    runCatching { stream.close() }
    runCatching { descriptor.close() }
  }

  companion object {
    fun open(context: Context, uri: Uri): HomeFileSource? {
      val resolver = context.contentResolver
      val descriptor = try {
        resolver.openAssetFileDescriptor(uri, "r")
      } catch (_: Exception) {
        null
      } ?: return null
      val pfd = descriptor.parcelFileDescriptor
      val rawName = try {
        resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
          if (cursor.moveToFirst()) cursor.getString(0) else null
        }
      } catch (_: Exception) {
        null
      } ?: uri.lastPathSegment
      val name = rawName?.let(HomeFileWire::clean) ?: run {
        runCatching { descriptor.close() }
        return null
      }
      val stat = try {
        Os.fstat(pfd.fileDescriptor)
      } catch (_: Exception) {
        null
      }
      val regular = stat != null && (stat.st_mode and OsConstants.S_IFMT) == OsConstants.S_IFREG
      val start = descriptor.startOffset.coerceAtLeast(0)
      val granted = descriptor.declaredLength.takeIf { it >= 0L }
      val size = if (regular && stat != null) {
        (stat.st_size - start).coerceAtLeast(0).let { granted?.let { g -> minOf(g, it) } ?: it }
      } else {
        granted
      }
      val mime = try {
        resolver.getType(uri)
      } catch (_: Exception) {
        null
      }
      return AndroidHomeFileSource(name, size, mime, regular, pfd, start, granted)
    }
  }
}
