package expo.modules.appsharemirror

import java.nio.ByteBuffer
import java.security.MessageDigest
import java.util.UUID
import org.json.JSONObject

/**
 * The device-to-host upload direction of kind 209, ported from the Mac's
 * `UploadWire`, `UploadNames` and `FileTransfer`. The Mac validates every
 * frame again, so this side only composes shapes it accepts.
 */
internal object HomeFileWire {
  const val GENERATION = 1
  const val GRANT_BINDING_GENERATION = 1

  /** The Mac's own limits: 2 GiB a file, 4 GiB and 50 files a list. */
  const val MAX_FILE_SIZE = 2L shl 30
  const val MAX_BATCH_SIZE = 4L shl 30
  const val MAX_FILES = 50

  const val CHUNK_SIZE = 65_536
  const val MAX_WINDOW_BYTES = 4L * CHUNK_SIZE
  const val MAX_CONTROL_PAYLOAD = 2_048
  const val TOKEN_LENGTH = 36
  const val CHUNK_HEADER_BYTES = 1 + TOKEN_LENGTH + 8
  const val MAX_NAME_BYTES = 255
  const val MAX_EXTENSION_BYTES = 16
  const val MAX_MIME_TYPE_BYTES = 128
  const val FALLBACK_NAME = "File"
  const val EMPTY_SHA256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

  enum class Op(val value: Int) {
    OFFER(13), ACCEPT(14), CHUNK(15), ACK(16), COMPLETE(17), CANCEL(18),
  }

  /** The Mac's minimal status answer on a files-only link. */
  data class Status(
    val locked: Boolean,
    val hostFileReceive: Boolean,
    val uploadGrant: String?,
    val filesOnly: Boolean,
  )

  /**
   * Parses the fields this link obeys. Anything absent or of the wrong type
   * is absent, never a default: a malformed list must not read as a grant.
   */
  fun parseStatus(payload: ByteArray): Status? = try {
    val root = JSONObject(payload.decodeToString(throwOnInvalidSequence = true))
    Status(
      locked = flag(root.opt("locked")),
      hostFileReceive = flag(root.opt("hostFileReceive")),
      uploadGrant = (root.opt("uploadGrant") as? String)?.takeIf(::isGrant),
      filesOnly = flag(root.opt("filesOnly")),
    )
  } catch (_: Exception) {
    null
  }

  /** The Mac writes 1 or true for a yes and 0, false or nothing otherwise. */
  private fun flag(value: Any?): Boolean = value == 1 || value == true

  fun isGrant(value: String): Boolean = runCatching {
    // The Mac writes its UUID in uppercase; the string is kept as sent.
    UUID.fromString(value).toString().equals(value, ignoreCase = true)
  }.getOrDefault(false)

  fun isToken(value: String): Boolean =
    value.length == TOKEN_LENGTH && value.all { it in '0'..'9' || it in 'a'..'f' || it == '-' } &&
      runCatching { UUID.fromString(value).toString() == value }.getOrDefault(false)

  fun isSha256(value: String): Boolean =
    value.length == 64 && value.all { it in '0'..'9' || it in 'a'..'f' }

  fun sha256(bytes: ByteArray): String =
    MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

  fun sha256(data: ByteArray, offset: Int, length: Int): String =
    MessageDigest.getInstance("SHA-256").apply { update(data, offset, length) }
      .digest().joinToString("") { "%02x".format(it) }

  /**
   * A name the Mac accepts: no leading dot, no colon, no format characters,
   * cleaned by the same rules the Mac applies to what it saves.
   */
  fun validName(name: String): Boolean =
    name.isNotEmpty() && name.utf8Bytes() <= MAX_NAME_BYTES && !name.startsWith(".") &&
      !name.contains(':') && name.none { it.isFormat() || it.isControl() || it == '/' } &&
      clean(name) == name

  /** `UploadNames.clean`: idempotent, 255 bytes at most, the extension kept whole. */
  fun clean(name: String): String {
    val scalars = StringBuilder()
    for (scalar in name.codePoints()) {
      when {
        scalar == 0 || scalar == '/'.code || scalar == ':'.code || scalar == '\\'.code -> scalars.append('-')
        isControl(scalar) || isFormat(scalar) || isLineSeparator(scalar) -> Unit
        else -> scalars.appendCodePoint(scalar)
      }
    }
    var out = trimmed(scalars.toString())
    if (out.startsWith(".")) out = FALLBACK_NAME + out
    if (out.isEmpty()) out = FALLBACK_NAME
    out = cut(out)
    return out.ifEmpty { FALLBACK_NAME }
  }

  private fun trimmed(value: String): String {
    var start = 0
    var end = value.length
    while (start < end && value[start].isWhitespace()) start += 1
    while (end > start && (value[end - 1].isWhitespace() || value[end - 1] == '.')) end -= 1
    return value.substring(start, end)
  }

  private fun split(name: String): Pair<String, String?> {
    val dot = name.lastIndexOf('.')
    if (dot <= 0 || dot == name.length - 1) return name to null
    val extension = name.substring(dot + 1)
    if (extension.utf8Bytes() > MAX_EXTENSION_BYTES) return name to null
    return name.substring(0, dot) to extension
  }

  private fun cut(name: String): String {
    if (name.utf8Bytes() <= MAX_NAME_BYTES) return name
    val (base, extension) = split(name)
    val budget = MAX_NAME_BYTES - (extension?.let { it.utf8Bytes() + 1 } ?: 0)
    val kept = StringBuilder()
    var used = 0
    for (code in base.codePoints()) {
      val character = String(Character.toChars(code))
      val length = character.utf8Bytes()
      if (used + length > budget) break
      kept.append(character)
      used += length
    }
    if (kept.isEmpty() && extension != null) return trimmed(FALLBACK_NAME + "." + extension)
    return trimmed(kept.toString() + (extension?.let { ".$it" } ?: ""))
  }

  /** A clean MIME type, or null: the Mac rejects a type it would have to sanitize. */
  fun cleanMimeType(raw: String?): String? {
    val value = raw?.trim()?.lowercase() ?: return null
    if (value.isEmpty() || value.utf8Bytes() > MAX_MIME_TYPE_BYTES) return null
    val slash = value.indexOf('/')
    if (slash <= 0 || slash != value.lastIndexOf('/') || slash == value.length - 1) return null
    if (!value.all { it in 'a'..'z' || it in '0'..'9' || it == '.' || it == '-' || it == '+' || it == '_' || it == '/' }) {
      return null
    }
    return value
  }

  fun offer(
    id: String,
    name: String,
    size: Long,
    sha256: String,
    mimeType: String?,
    uploadGrant: String?,
  ): ByteArray {
    require(isToken(id) && validName(name) && size in 0..MAX_FILE_SIZE && isSha256(sha256))
    require(mimeType == null || cleanMimeType(mimeType) == mimeType)
    require(uploadGrant == null || isGrant(uploadGrant))
    val json = JSONObject().apply {
      put("id", id)
      put("name", name)
      put("size", size)
      put("sha256", sha256)
      mimeType?.let { put("mimeType", it) }
      uploadGrant?.let { put("uploadGrant", it) }
    }
    return control(Op.OFFER, json)
  }

  fun chunk(id: String, offset: Long, data: ByteArray, length: Int = data.size): ByteArray {
    require(isToken(id) && length in 1..CHUNK_SIZE && data.size >= length)
    require(offset in 0..MAX_FILE_SIZE && length <= MAX_FILE_SIZE - offset)
    val out = ByteArray(CHUNK_HEADER_BYTES + length)
    out[0] = Op.CHUNK.value.toByte()
    id.toByteArray(Charsets.US_ASCII).copyInto(out, 1)
    ByteBuffer.wrap(out, 1 + TOKEN_LENGTH, 8).putLong(offset)
    data.copyInto(out, CHUNK_HEADER_BYTES, 0, length)
    return out
  }

  fun ack(id: String, received: Long): ByteArray {
    require(isToken(id) && received in 0..MAX_FILE_SIZE)
    return control(Op.ACK, JSONObject().put("id", id).put("received", received))
  }

  fun complete(id: String): ByteArray {
    require(isToken(id))
    return control(Op.COMPLETE, JSONObject().put("id", id))
  }

  fun cancel(id: String, reason: String): ByteArray {
    require(isToken(id))
    require(reason.isNotEmpty() && reason.utf8Bytes() <= 64 && reason.all { it.code in 0x21..0x7e })
    return control(Op.CANCEL, JSONObject().put("id", id).put("reason", reason))
  }

  private fun control(op: Op, json: JSONObject): ByteArray {
    val body = json.toString().toByteArray(Charsets.UTF_8)
    val payload = ByteArray(1 + body.size)
    payload[0] = op.value.toByte()
    body.copyInto(payload, 1)
    require(payload.size <= MAX_CONTROL_PAYLOAD)
    return payload
  }

  /** A frame the Mac sends. Unknown or invalid frames are ignored, never guessed. */
  sealed interface Inbound {
    val id: String

    data class Accept(override val id: String, val window: Long) : Inbound
    data class Ack(override val id: String, val received: Long) : Inbound
    data class Complete(
      override val id: String,
      val savedFolder: String,
      val savedName: String,
    ) : Inbound
    data class Cancel(override val id: String, val reason: String) : Inbound
  }

  fun parseInbound(payload: ByteArray): Inbound? = try {
    require(payload.isNotEmpty())
    val op = Op.entries.firstOrNull { it.value == payload[0].toInt() } ?: return null
    val json = JSONObject(payload.decodeToString(1, payload.size))
    when (op) {
      Op.ACCEPT -> {
        val id = json.getString("id")
        require(isToken(id))
        val window = if (json.has("window") && !json.isNull("window")) json.getLong("window") else CHUNK_SIZE.toLong()
        require(window >= CHUNK_SIZE && window <= MAX_WINDOW_BYTES * 4)
        Inbound.Accept(id, window)
      }
      Op.ACK -> {
        val id = json.getString("id")
        val received = json.getLong("received")
        require(isToken(id) && received in 0..MAX_FILE_SIZE)
        Inbound.Ack(id, received)
      }
      Op.COMPLETE -> {
        val id = json.getString("id")
        val verified = json.getBoolean("verified")
        val folder = json.getString("savedFolder")
        val name = json.getString("savedName")
        require(isToken(id) && verified && validReceipt(folder, name))
        Inbound.Complete(id, folder, name)
      }
      Op.CANCEL -> {
        val id = json.getString("id")
        val reason = json.getString("reason")
        require(isToken(id) && reason.isNotEmpty() && reason.utf8Bytes() <= 64)
        Inbound.Cancel(id, reason)
      }
      Op.OFFER, Op.CHUNK -> null
    }
  } catch (_: Exception) {
    null
  }

  /** The Mac's receipt path rules: absolute, no empty, dot or dotdot component, a valid name. */
  fun validReceipt(folder: String, name: String): Boolean {
    if (!validName(name)) return false
    if (!folder.startsWith("/") || folder.contains('\u0000')) return false
    val components = folder.split('/')
    if (components.size < 2 || components.first() != "") return false
    return components.drop(1).all { it.isNotEmpty() && it != "." && it != ".." }
  }

  private fun String.utf8Bytes(): Int = toByteArray(Charsets.UTF_8).size

  private fun String.codePoints(): Sequence<Int> = sequence {
    var index = 0
    while (index < length) {
      val code = codePointAt(index)
      yield(code)
      index += Character.charCount(code)
    }
  }

  private fun Char.isControl(): Boolean = Character.isISOControl(this)

  private fun Char.isFormat(): Boolean =
    Character.getType(this) == Character.FORMAT.toInt()

  private fun Char.isLineSeparator(): Boolean =
    this == '\u2028' || this == '\u2029'

  private fun isControl(code: Int): Boolean = Character.isISOControl(code)

  private fun isFormat(code: Int): Boolean = Character.getType(code) == Character.FORMAT.toInt()

  private fun isLineSeparator(code: Int): Boolean = code == 0x2028 || code == 0x2029
}
