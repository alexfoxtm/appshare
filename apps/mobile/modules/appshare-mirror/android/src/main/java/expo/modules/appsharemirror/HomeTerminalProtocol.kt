package expo.modules.appsharemirror

import java.nio.ByteBuffer
import java.util.UUID
import org.json.JSONObject

/**
 * The dedicated Terminal channel's exact wire subset: Hello (23), the
 * Terminal consent carried by the viewer-mode catalog (2), the one-use
 * request (216) and the Mac Terminal attachment (210).
 *
 * This object is deliberately separate from [MirrorTransport]: a Terminal
 * offer is not a Mirror offer, and no general capability list, window,
 * control scope or legacy `macTerminal` grant is accepted as permission.
 */
internal object HomeTerminalProtocol {
  const val VERSION = 1
  const val MAX_REQUEST_BYTES = 256

  const val HEADER_BYTES = 37
  const val MAX_DATA_BYTES = 4096
  const val MAX_PAYLOAD_BYTES = HEADER_BYTES + MAX_DATA_BYTES

  private const val ZERO_UUID = "00000000-0000-0000-0000-000000000000"
  private const val MAX_MAC_NAME = 128
  private const val LAST_END_REASON = 7
  private val rootKeys = setOf(
    "macName", "protocol", "scopedWindow", "launchID", "active", "windows", "viewerModes",
  )
  private val offeredModeKeys = setOf("generation", "offered", "terminalConsent")
  private val grantedModeKeys = setOf("generation", "offered", "active", "terminalConsent")

  /** Lowercase canonical UUID, 36 ASCII bytes, never the zero UUID. */
  fun canonicalUUID(token: String): Boolean {
    if (token.length != 36 || token.toByteArray(Charsets.UTF_8).size != 36) return false
    val parsed = try {
      UUID.fromString(token)
    } catch (_: IllegalArgumentException) {
      return false
    }
    return parsed.toString() == token && token != ZERO_UUID
  }

  /** The single request this channel may send. No user identifier is accepted. */
  fun request(generation: String): ByteArray {
    require(canonicalUUID(generation))
    val payload = JSONObject()
      .put("generation", generation)
      .put("mode", "terminal")
      .put("terminalConsent", VERSION)
      .toString()
      .toByteArray(Charsets.UTF_8)
    require(payload.size <= MAX_REQUEST_BYTES)
    return payload
  }

  sealed interface Offer {
    val macName: String
    val launchID: String
    val generation: String

    data class Offered(
      override val macName: String,
      override val launchID: String,
      override val generation: String,
    ) : Offer

    data class Pending(
      override val macName: String,
      override val launchID: String,
      override val generation: String,
      val request: String,
    ) : Offer

    data class Granted(
      override val macName: String,
      override val launchID: String,
      override val generation: String,
      val request: String,
      val attachment: String,
    ) : Offer
  }

  /**
   * Parses exactly the Terminal catalog. Null for anything else, including a
   * Mirror offer, a legacy `macTerminal` grant, a locked Mac, extra keys or a
   * phase whose fields do not match its examples.
   */
  fun parseOffer(payload: ByteArray): Offer? = try {
    val text = payload.decodeToString(throwOnInvalidSequence = true)
    require(TerminalJson.depthWithin(text))
    val root = JSONObject(text)
    TerminalJson.requireConforming(text, root)
    require(TerminalJson.keys(root) == rootKeys)
    val macName = TerminalJson.string(root, "macName")
    require(macName.isNotEmpty() && macName.length <= MAX_MAC_NAME)
    require(TerminalJson.int(root, "protocol") == 1)
    require(TerminalJson.boolean(root, "scopedWindow"))
    val launchID = TerminalJson.string(root, "launchID")
    require(canonicalUUID(launchID))
    val active = root.getJSONObject("active")
    require(active.length() == 1 && active.getJSONObject("none").length() == 0)
    require(root.getJSONArray("windows").length() == 0)
    val modes = root.getJSONObject("viewerModes")
    val generation = TerminalJson.string(modes, "generation")
    require(canonicalUUID(generation))
    val offered = modes.getJSONArray("offered")
    require(offered.length() == 1 && offered.get(0) == "terminal")
    val consent = modes.getJSONObject("terminalConsent")
    require(TerminalJson.int(consent, "version") == VERSION)
    val offer = when (TerminalJson.string(consent, "phase")) {
      "offered" -> {
        require(TerminalJson.keys(modes) == offeredModeKeys)
        require(TerminalJson.keys(consent) == setOf("version", "phase"))
        Offer.Offered(macName, launchID, generation)
      }
      "pending" -> {
        require(TerminalJson.keys(modes) == offeredModeKeys)
        require(TerminalJson.keys(consent) == setOf("version", "phase", "request"))
        val request = TerminalJson.string(consent, "request")
        require(canonicalUUID(request) && request != generation)
        Offer.Pending(macName, launchID, generation, request)
      }
      "granted" -> {
        require(TerminalJson.keys(modes) == grantedModeKeys)
        require(TerminalJson.string(modes, "active") == "terminal")
        require(TerminalJson.keys(consent) == setOf("version", "phase", "request", "attachment"))
        val request = TerminalJson.string(consent, "request")
        val attachment = TerminalJson.string(consent, "attachment")
        require(canonicalUUID(request) && canonicalUUID(attachment))
        require(request != generation && attachment != generation && attachment != request)
        Offer.Granted(macName, launchID, generation, request, attachment)
      }
      else -> throw IllegalArgumentException("phase")
    }
    // The launch, offer, pending, granted and attachment IDs are five distinct
    // UUIDs across the whole handshake; a reused one is never a real grant.
    val ids = when (offer) {
      is Offer.Offered -> listOf(launchID, offer.generation)
      is Offer.Pending -> listOf(launchID, offer.generation, offer.request)
      is Offer.Granted -> listOf(launchID, offer.generation, offer.request, offer.attachment)
    }
    require(ids.size == ids.toSet().size)
    offer
  } catch (_: Exception) {
    null
  }

  /**
   * Keys the actual AppShare Mac host can put on the empty, ungranted catalog
   * it publishes before it has read a Hello: the ordinary scoped fields of an
   * idle list, the dedicated waiting list (macName/windows/active), and lock
   * markers that are only ever accepted as false. No offer, grant, source
   * inventory, display inventory or input scope is ever on this list.
   */
  private val waitingKeys = setOf(
    "macName", "windows", "active", "scopedWindow", "pointerTilt", "launchID", "hostVersion",
    "protocol", "scopedViewport", "locked", "offConsole",
  )

  /**
   * The pre-offer waiting catalog carries no grant. It may be ignored while
   * no offer exists; it is never read as an offer or a fallback. Every field
   * it allows is inert metadata with an exact type and no inventory: a
   * capability marker is a positive integer, a display name is never listed,
   * and a locked Mac never proceeds.
   */
  fun isHarmlessWaitingList(payload: ByteArray): Boolean = try {
    val text = payload.decodeToString(throwOnInvalidSequence = true)
    require(TerminalJson.depthWithin(text))
    val root = JSONObject(text)
    TerminalJson.requireConforming(text, root)
    require(TerminalJson.keys(root).all { it in waitingKeys })
    require(!root.has("viewerModes"))
    val macName = TerminalJson.string(root, "macName")
    require(macName.isNotEmpty() && macName.length <= MAX_MAC_NAME)
    require(root.getJSONArray("windows").length() == 0)
    val active = root.getJSONObject("active")
    require(active.length() == 1 && active.getJSONObject("none").length() == 0)
    if (root.has("scopedWindow")) require(root.get("scopedWindow") == true)
    for (flag in listOf("locked", "offConsole")) require(!root.has(flag) || root.get(flag) == false)
    // The waiting list is sent before any offer: its launch UUID is inert and the
    // host does not lowercase it. The offer's launchID stays canonical lowercase.
    if (root.has("launchID")) {
      val launch = TerminalJson.string(root, "launchID")
      require(launch.length == 36)
      require(runCatching { UUID.fromString(launch) }.isSuccess)
    }
    // This host stamps a pen's pressure and tilt on its pointer, so the one
    // capability marker an idle scoped list may carry is pointerTilt.
    if (root.has("pointerTilt")) require(TerminalJson.int(root, "pointerTilt") >= 1)
    if (root.has("protocol")) require(TerminalJson.int(root, "protocol") >= 1)
    if (root.has("scopedViewport")) require(TerminalJson.int(root, "scopedViewport") == 1)
    if (root.has("hostVersion")) {
      val version = TerminalJson.string(root, "hostVersion")
      require(version.isNotEmpty() && version.length <= 64)
    }
    true
  } catch (_: Exception) {
    false
  }

  // MARK: - Kind 210 attachment

  /** A Mac Terminal grid. The same bounds as the Mac's `MacTerminal.validSize`. */
  data class Size(val columns: Int, val rows: Int) {
    init {
      require(columns in 2..360 && rows in 2..120)
    }
  }

  sealed interface Event {
    val id: String

    data class Opened(override val id: String) : Event

    class Output(override val id: String, val bytes: ByteArray) : Event

    data class Ended(override val id: String, val reason: Int) : Event
  }

  /**
   * The presentation phase an ended event leaves. An exited shell is a normal
   * end even before the attachment was ready, as on iOS; the other reasons
   * keep their buckets: the host went away, or the link did.
   */
  fun endPhase(reason: Int): String = when (reason) {
    0 -> "ended"
    1, 2, 4, 7 -> "unavailable"
    5, 6 -> "closed"
    else -> "failed"
  }

  fun open(id: String, size: Size): ByteArray = dimensions(1, id, size)

  fun resize(id: String, size: Size): ByteArray = dimensions(5, id, size)

  fun input(id: String, bytes: ByteArray): ByteArray {
    require(bytes.size in 1..MAX_DATA_BYTES)
    return header(3, id, bytes.size).put(bytes).array()
  }

  /**
   * One renderer reply is the aggregate of a whole feed and may exceed one
   * input frame. Splits it in order into complete frames of at most
   * [MAX_DATA_BYTES]; the caller authorizes and writes each frame separately,
   * exactly as it would a frame of user input.
   */
  fun inputChunks(id: String, bytes: ByteArray): Sequence<ByteArray> = sequence {
    var offset = 0
    while (offset < bytes.size) {
      val end = minOf(offset + MAX_DATA_BYTES, bytes.size)
      yield(input(id, bytes.copyOfRange(offset, end)))
      offset = end
    }
  }

  fun close(id: String): ByteArray = header(6, id, 0).array()

  /** Decodes only opened, output and ended, and only for a canonical id. */
  fun readEvent(payload: ByteArray): Event? {
    if (payload.size !in HEADER_BYTES..MAX_PAYLOAD_BYTES) return null
    val operation = payload[0].toInt() and 0xFF
    val bodyLength = payload.size - HEADER_BYTES
    if (when (operation) {
        2 -> bodyLength != 0
        4 -> bodyLength == 0
        7 -> bodyLength != 1 || (payload[HEADER_BYTES].toInt() and 0xFF) > LAST_END_REASON
        else -> true
      }
    ) {
      return null
    }
    val token = String(payload, 1, HEADER_BYTES - 1, Charsets.US_ASCII)
    if (!canonicalUUID(token)) return null
    return when (operation) {
      2 -> Event.Opened(token)
      4 -> Event.Output(token, payload.copyOfRange(HEADER_BYTES, payload.size))
      else -> Event.Ended(token, payload[HEADER_BYTES].toInt() and 0xFF)
    }
  }

  private fun dimensions(operation: Int, id: String, size: Size): ByteArray =
    header(operation, id, 4)
      .putShort(size.columns.toShort())
      .putShort(size.rows.toShort())
      .array()

  private fun header(operation: Int, id: String, bodyLength: Int): ByteBuffer {
    require(canonicalUUID(id))
    return ByteBuffer.allocate(HEADER_BYTES + bodyLength)
      .put(operation.toByte())
      .put(id.toByteArray(Charsets.US_ASCII))
  }
}
