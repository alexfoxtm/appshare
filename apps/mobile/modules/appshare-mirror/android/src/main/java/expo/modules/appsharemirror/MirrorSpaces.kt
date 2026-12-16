package expo.modules.appsharemirror

import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

/**
 * Mirror Spaces on the phone: the Mac's desktop offer, the opaque ownership
 * identity a switch is authorized against, and the one switch in flight.
 *
 * The Mac publishes its Spaces inside the Mirror grant. This file applies the
 * Mac's own validity rules to that offer and nothing else: a bad offer is no
 * offer, never a closed link. The ownership identity stands for one attachment
 * (connection session, display, control grant); it is minted here and is never
 * the grant itself. Selection is admitted once: no queue, no retry, and an
 * answer that arrives late settles nothing else.
 */
object MirrorSpacesRules {
  /** `ViewerMirrorState.Spaces.maxCount`. */
  const val MAX_COUNT = 32

  /** Lowercase 8-4-4-4-12 UUID, the Mac's `WindowPickerMessage.isLowercaseUUID`. */
  fun isLowercaseUUID(value: String): Boolean {
    if (value.length != 36 || value.toByteArray(Charsets.UTF_8).size != 36) return false
    return try {
      UUID.fromString(value).toString() == value
    } catch (_: IllegalArgumentException) {
      false
    }
  }

  /**
   * Canonical positive UInt64 decimal: digits only, no leading zero, at most
   * 2^64-1. Parsed as ULong and compared back as text, never as a Double.
   */
  fun isSpaceId(value: String): Boolean {
    if (value.isEmpty() || value[0] == '0') return false
    if (!value.all { it in '0'..'9' }) return false
    val number = value.toULongOrNull() ?: return false
    return number > 0UL && number.toString() == value
  }
}

/** The Mac's Spaces offer for the shown display, after its own rules. */
data class MirrorSpacesOffer(
  val revision: String,
  val current: String,
  val ids: List<String>,
) {
  companion object {
    /**
     * `Spaces.valid`: a lowercase UUID revision, at most 32 unique canonical
     * ids, and a current desktop that is one of them.
     */
    fun valid(revision: String, current: String, ids: List<String>): MirrorSpacesOffer? {
      if (!MirrorSpacesRules.isLowercaseUUID(revision)) return null
      if (ids.size > MirrorSpacesRules.MAX_COUNT) return null
      if (ids.toSet().size != ids.size) return null
      if (current !in ids) return null
      if (!ids.all(MirrorSpacesRules::isSpaceId)) return null
      return MirrorSpacesOffer(revision, current, ids)
    }

    /** A malformed offer is no offer; it never rejects the whole list. */
    fun parse(obj: JSONObject?): MirrorSpacesOffer? {
      if (obj == null) return null
      val revision = obj.opt("revision") as? String ?: return null
      val current = obj.opt("current") as? String ?: return null
      val array = obj.optJSONArray("ids") as? JSONArray ?: return null
      val ids = List(array.length()) { index -> array.opt(index) as? String ?: return null }
      return valid(revision, current, ids)
    }
  }
}

/**
 * The identity one switch is authorized against: the connection session, the
 * shared display and the live control grant. Opaque outside this file; it is
 * never the grant.
 */
data class MirrorSpacesAttachment(val session: String, val display: String, val grant: String)

/** What a tap asked, frozen from the row it displayed. */
data class MirrorSpaceRequest(val ownership: String, val revision: String, val space: String)

/**
 * The owner's answer: sent means dispatch only; a switch is only a later host
 * offer. Stale and unavailable change nothing.
 */
enum class MirrorSpaceAdmission(val outcome: String) {
  SENT("sent"),
  STALE("stale"),
  UNAVAILABLE("unavailable"),
}

/** The phone's whole Spaces authority for one Mirror session. */
class MirrorSpacesState(private val makeId: () -> String = { UUID.randomUUID().toString() }) {
  /** The current offer, only while an attachment holds it. */
  var offer: MirrorSpacesOffer? = null
    private set

  /** The opaque ownership identity of the current attachment. */
  var ownership: String? = null
    private set

  /** The one switch waiting for its write; null admits the next one. */
  var inFlight: MirrorSpaceRequest? = null
    private set

  private var attachment: MirrorSpacesAttachment? = null

  /** A valid offer and an ownership; the lease is the caller's check. */
  val canSelect: Boolean get() = offer != null && ownership != null

  /**
   * Rebind to one attachment. Any field change mints a fresh ownership and
   * settles the old switch; null clears both.
   */
  fun attach(next: MirrorSpacesAttachment?) {
    if (next == attachment) return
    attachment = next
    ownership = next?.let { makeId() }
    inFlight = null
  }

  /** The Mac's current offer. A new revision settles the old switch. */
  fun publish(next: MirrorSpacesOffer?) {
    if (next?.revision != offer?.revision) inFlight = null
    offer = next
  }

  /**
   * Authorize one switch before its write. Ownership, revision, the current
   * desktop and one-at-a-time are checked here; the caller adds the live
   * lease and whole-display checks.
   */
  fun begin(request: MirrorSpaceRequest, attached: Boolean, wholeDisplay: Boolean): MirrorSpaceAdmission {
    val offer = offer
    val ownership = ownership
    if (!attached || !wholeDisplay || offer == null || ownership == null) {
      return MirrorSpaceAdmission.UNAVAILABLE
    }
    if (request.ownership != ownership) return MirrorSpaceAdmission.STALE
    if (request.revision != offer.revision) return MirrorSpaceAdmission.STALE
    if (request.space !in offer.ids || request.space == offer.current) return MirrorSpaceAdmission.STALE
    if (inFlight != null) return MirrorSpaceAdmission.STALE
    inFlight = request
    return MirrorSpaceAdmission.SENT
  }

  /** Settle exactly the switch this answer belongs to; a late one changes nothing. */
  fun settle(request: MirrorSpaceRequest) {
    if (inFlight == request) inFlight = null
  }

  /** No offer, no ownership, no switch. */
  fun clear() {
    attachment = null
    ownership = null
    inFlight = null
    offer = null
  }
}

/** Kind 28 `TrackpadGesture` for one exact switch: the Mac's field names, only what it uses. */
fun mirrorSpaceGesture(space: String, revision: String): ByteArray =
  JSONObject()
    .put("gesture", "selectSpace")
    .put("space", space)
    .put("spaceRevision", revision)
    .toString()
    .toByteArray(Charsets.UTF_8)
