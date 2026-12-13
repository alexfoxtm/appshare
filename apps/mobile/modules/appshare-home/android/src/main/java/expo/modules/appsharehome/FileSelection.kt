package expo.modules.appsharehome

/**
 * The pure part of the Android file pickers. One foreground owner at a time,
 * a fresh generation for every picker handoff, explicit consent before a source may be read,
 * and a destination that only opens for already verified incoming content.
 *
 * No Android type appears here, so the whole policy runs as a plain JVM unit test.
 */

// The Mac host's limits from the files-only channel plan: 100 MiB Mac -> device, 2 GiB device -> Mac.
internal const val FILE_SEND_MAX_BYTES = 2L * 1024 * 1024 * 1024
internal const val FILE_RECEIVE_MAX_BYTES = 100L * 1024 * 1024
internal const val FILE_NAME_MAX_CODE_POINTS = 128
internal const val FILE_NAME_MAX_BYTES = 255

internal enum class FilePickerKind { Source, Destination }

internal data class PickedFile(
  val generation: Long,
  val kind: FilePickerKind,
  val name: String,
  val size: Long?,
)

/**
 * A bounded, path-free display name for a provider-supplied label. Control and format
 * characters become spaces, path separators become underscores, and the result is limited by
 * code points and UTF-8 bytes. It is only ever shown; it is never used as a path.
 */
internal fun safeFileName(raw: String?): String? {
  if (raw == null) return null
  val cleaned = buildString {
    var index = 0
    while (index < raw.length) {
      val point = raw.codePointAt(index)
      index += Character.charCount(point)
      when {
        Character.isISOControl(point) || Character.getType(point) == Character.FORMAT.toInt() -> append(' ')
        point == '/'.code || point == '\\'.code -> append('_')
        else -> appendCodePoint(point)
      }
    }
  }.trim()
  if (cleaned.isEmpty() || cleaned == "." || cleaned == "..") return null
  var codePoints = 0
  var bytes = 0
  val bounded = StringBuilder()
  var index = 0
  while (index < cleaned.length && codePoints < FILE_NAME_MAX_CODE_POINTS) {
    val point = cleaned.codePointAt(index)
    index += Character.charCount(point)
    val width = String(Character.toChars(point)).toByteArray(Charsets.UTF_8).size
    if (bytes + width > FILE_NAME_MAX_BYTES) break
    bounded.appendCodePoint(point)
    codePoints++
    bytes += width
  }
  return bounded.toString().trimEnd().takeIf { it.isNotEmpty() && it != "." && it != ".." }
}

/**
 * The one-owner state machine behind both pickers. A generation is returned by [beginSource] or
 * [beginDestination] and must accompany every later call; anything from an older generation is
 * ignored. [onBackground] retires a delivered selection at once but keeps a launched OS picker
 * handoff alive, because that external activity is what paused us.
 */
internal class FileSelectionGate(
  private val sendMax: Long = FILE_SEND_MAX_BYTES,
  private val receiveMax: Long = FILE_RECEIVE_MAX_BYTES,
) {
  private data class Active(
    val generation: Long,
    val kind: FilePickerKind,
    val verifiedLength: Long? = null,
    var name: String? = null,
    var size: Long? = null,
    var approved: Boolean = false,
  )

  private var next = 0L
  // A bounded stream checks this from a worker thread, so a cancellation on the main thread
  // must be visible there.
  @Volatile private var active: Active? = null
  private var foreground = false

  fun onForeground() {
    foreground = true
  }

  fun onBackground() {
    foreground = false
    // A picker with no result yet owns this pause; its exact generation stays valid for the
    // callback. Anything already delivered is dropped, and consent is never carried over.
    if (active?.name != null) cancel()
  }

  fun beginSource(): Long? {
    if (!foreground || active != null) return null
    val generation = ++next
    active = Active(generation, FilePickerKind.Source)
    return generation
  }

  fun beginDestination(verifiedLength: Long): Long? {
    if (!foreground || active != null) return null
    if (verifiedLength < 0 || verifiedLength > receiveMax) return null
    val generation = ++next
    active = Active(generation, FilePickerKind.Destination, verifiedLength)
    return generation
  }

  fun sourcePicked(generation: Long, rawName: String?, providerSize: Long?): PickedFile? {
    val current = active ?: return null
    if (current.generation != generation || current.kind != FilePickerKind.Source) return null
    if (current.name != null) return null
    val name = safeFileName(rawName) ?: return reject()
    val size = providerSize?.takeIf { it >= 0 }
    if (size != null && size > sendMax) return reject()
    current.name = name
    current.size = size
    return PickedFile(generation, FilePickerKind.Source, name, size)
  }

  fun approveSource(generation: Long): Boolean {
    if (!foreground) return false
    val current = active ?: return false
    if (current.generation != generation || current.kind != FilePickerKind.Source) return false
    if (current.name == null) return false
    current.approved = true
    return true
  }

  fun canOpenSource(generation: Long): Boolean {
    if (!foreground) return false
    val current = active ?: return false
    return current.generation == generation && current.kind == FilePickerKind.Source && current.approved
  }

  fun destinationPicked(generation: Long, rawName: String?): PickedFile? {
    val current = active ?: return null
    if (current.generation != generation || current.kind != FilePickerKind.Destination) return null
    if (current.name != null) return null
    val name = safeFileName(rawName) ?: return reject()
    current.name = name
    return PickedFile(generation, FilePickerKind.Destination, name, current.verifiedLength)
  }

  fun canWriteDestination(generation: Long): Boolean {
    if (!foreground) return false
    val current = active ?: return false
    return current.generation == generation && current.kind == FilePickerKind.Destination &&
      current.name != null && current.verifiedLength != null
  }

  /** The verified incoming length for this exact destination owner, or null. */
  fun confirmedLength(generation: Long): Long? {
    val current = active ?: return null
    return if (current.generation == generation) current.verifiedLength else null
  }

  /** The provider size captured at consent for this exact source owner; null when unknown. */
  fun sourceSize(generation: Long): Long? {
    val current = active ?: return null
    return if (current.generation == generation && current.kind == FilePickerKind.Source) {
      current.size
    } else {
      null
    }
  }

  fun isActive(generation: Long) = active?.generation == generation

  /** Retires exactly this generation after its one use. Never reopens a spent owner. */
  fun finish(generation: Long): Boolean {
    if (!isActive(generation)) return false
    active = null
    return true
  }

  /** Retires the owner and makes every outstanding callback stale. */
  fun cancel(): Long {
    active = null
    next++
    return next
  }

  private fun reject(): PickedFile? {
    cancel()
    return null
  }
}
