package expo.modules.appsharemirror

import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

/**
 * Mirror Spaces on the phone: the Mac's desktop offer, the opaque ownership
 * identity a switch is authorized against, the one switch in flight, and the
 * suspended lease while the Mac switches.
 *
 * The Mac publishes its Spaces inside the Mirror grant. This file applies the
 * Mac's own validity rules to that offer and nothing else: a bad offer is no
 * offer, never a closed link. The ownership identity stands for one
 * attachment (connection session, display, control grant); it is minted here
 * and is never the grant itself. Selection is admitted once: no queue, no
 * retry, and an answer that arrives late settles nothing else.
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

  /** A nonzero lowercase UUID, the shape of every live control scope. */
  fun isNonzeroUUID(value: String): Boolean =
    isLowercaseUUID(value) && value != "00000000-0000-0000-0000-000000000000"
}

/** The Mac's Spaces offer for the shown display, after its own rules. */
data class MirrorSpacesOffer(
  val revision: String,
  val current: String,
  val ids: List<String>,
  /**
   * The Mac marks a viewer whose live control grant may switch desktops
   * (`consentSwitch: 1`). Absent from an older Mac, which then gets no row:
   * it would drop the tap silently.
   */
  val consentSwitch: Boolean = false,
) {
  companion object {
    /**
     * `Spaces.valid`: a lowercase UUID revision, at most 32 unique canonical
     * ids, and a current desktop that is one of them.
     */
    fun valid(
      revision: String,
      current: String,
      ids: List<String>,
      consentSwitch: Boolean = false,
    ): MirrorSpacesOffer? {
      if (!MirrorSpacesRules.isLowercaseUUID(revision)) return null
      if (ids.size > MirrorSpacesRules.MAX_COUNT) return null
      if (ids.toSet().size != ids.size) return null
      if (current !in ids) return null
      if (!ids.all(MirrorSpacesRules::isSpaceId)) return null
      return MirrorSpacesOffer(revision, current, ids, consentSwitch)
    }

    /** A malformed offer is no offer; it never rejects the whole list. */
    fun parse(obj: JSONObject?): MirrorSpacesOffer? {
      if (obj == null) return null
      val revision = obj.opt("revision") as? String ?: return null
      val current = obj.opt("current") as? String ?: return null
      val array = obj.optJSONArray("ids") as? JSONArray ?: return null
      val ids = List(array.length()) { index -> array.opt(index) as? String ?: return null }
      // A malformed marker is no marker, never a rejected offer.
      val consent = obj.opt("consentSwitch") == 1
      return valid(revision, current, ids, consent)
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

/**
 * What one control offer says about a switch this phone sent, reduced to the
 * fields the rules read. The session adapts its own offer type, so the rules
 * stay testable without the session.
 */
data class MirrorSpaceConsentFacts(
  val phase: Phase,
  val request: String?,
  val scope: String?,
  val generation: String?,
  val display: String,
  val picture: String,
) {
  enum class Phase { OFFERED, PENDING, GRANTED }
}

/** The Mac's answer to one admitted desktop switch. */
sealed interface MirrorSpaceSwitchAnswer {
  /** No switch is waiting. */
  data object NONE : MirrorSpaceSwitchAnswer

  /** A repeat of the grant the lease still holds: nothing changed. */
  data object UNCHANGED : MirrorSpaceSwitchAnswer

  /** The same request, display and picture with no scope: the Mac is switching. */
  data object SWITCHING : MirrorSpaceSwitchAnswer

  /**
   * The same request, display and picture with a fresh scope: the lease
   * renews under the pending generation the Mac showed.
   */
  data class RENEWED(val scope: String, val generation: String, val pending: String) :
    MirrorSpaceSwitchAnswer

  /** Wrong identity, impossible order or the 12 s bound: control ends as today. */
  data object ENDED : MirrorSpaceSwitchAnswer
}

/** What the phone's own 12 s bound should do when it fires. */
enum class MirrorSpaceTimeout {
  /** No switch was waiting. */
  NONE,

  /**
   * The Mac never showed the switch running and still grants the exact
   * lease: it refused the tap, so only the wait is forgotten.
   */
  FORGET,

  /**
   * End the switch and withdraw or close: the Mac may still hold a grant
   * this phone can no longer trust.
   */
  RETIRE,
}

/**
 * One switch this phone sent under its live whole-display lease, waiting for
 * the Mac. Frozen at the write: only the exact request, display and picture it
 * was sent under can answer it.
 */
data class MirrorSpaceSwitch(
  val request: String,
  val display: String,
  val picture: String,
  /** The live scope the switch was sent under. */
  val scope: String,
  /** The grant generation the switch was sent under. */
  val generation: String,
  val space: String,
  val deadline: Long,
) {
  companion object {
    /** The Mac bounds its own switch at 10 s; the phone gives it two more. */
    const val WAIT_NANOS = 12_000_000_000L
  }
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

  /** Our sent switch, from the write until the Mac renews or ends it. */
  var switchWait: MirrorSpaceSwitch? = null
    private set

  /** The Mac showed our switch running; its pending generation, when listed. */
  var switchPending: String? = null
    private set

  /** Input is off during our switch while the lease and the attachment stay. */
  var suspended: Boolean = false
    private set

  /**
   * The desktop our switch is leaving for, kept past the renewal until the
   * frame that shows the new desktop is drawn.
   */
  var switchMark: String? = null
    private set

  private var attachment: MirrorSpacesAttachment? = null

  /**
   * Whether a switch could be offered now: an offer the Mac marked for this
   * viewer, an ownership, and no switch already running. The live lease and
   * the whole-display share are the caller's checks.
   */
  val canSelect: Boolean
    get() = offer?.consentSwitch == true && ownership != null && !suspended

  /**
   * The desktop a running switch is leaving for, once the Mac showed it; a
   * renewed switch keeps it until the new desktop is drawn.
   */
  val switchingSpace: String? get() = if (suspended) switchWait?.space else switchMark

  /**
   * Rebind to one attachment. Any field change mints a fresh ownership and
   * settles the old switch; null clears both. A renewed switch changes the
   * grant while its mark must still last until the frame.
   */
  fun attach(next: MirrorSpacesAttachment?) {
    if (next == attachment) return
    attachment = next
    ownership = next?.let { makeId() }
    inFlight = null
    val mark = switchMark
    endSwitch()
    if (next != null) switchMark = mark
  }

  /**
   * The Mac's current offer. A new revision settles the old tap: it cannot be
   * about the same request any more. A sent switch is not a tap: it waits for
   * its own answer. A list with no desktops during our switch keeps the last
   * offer, so the row and its mark do not blink out.
   */
  fun publish(next: MirrorSpacesOffer?) {
    if (next?.revision != offer?.revision) inFlight = null
    if (next == null && (switchWait != null || switchMark != null)) return
    offer = next
  }

  /** The frame that shows the renewed desktop was drawn: the mark is done. */
  fun frameDrawn() {
    switchMark = null
  }

  /**
   * Authorize one switch before its write. Ownership, revision, the current
   * desktop and one-at-a-time are checked here; the caller adds the live
   * lease and whole-display checks.
   */
  fun begin(request: MirrorSpaceRequest, attached: Boolean, wholeDisplay: Boolean): MirrorSpaceAdmission {
    val offer = offer
    val ownership = ownership
    if (!attached || !wholeDisplay || offer == null || ownership == null ||
      !offer.consentSwitch || suspended || switchWait != null
    ) {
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

  /** Record the switch the write committed. One at a time, like the tap. */
  fun expect(next: MirrorSpaceSwitch) {
    if (switchWait != null) return
    switchWait = next
    switchPending = null
    suspended = false
    switchMark = next.space
  }

  /**
   * The Mac's answer to our switch, or [MirrorSpaceSwitchAnswer.NONE] when no
   * switch is waiting. [now] is the caller's monotonic clock in ms.
   */
  fun observeSwitch(facts: MirrorSpaceConsentFacts, now: Long): MirrorSpaceSwitchAnswer {
    val wait = switchWait ?: return MirrorSpaceSwitchAnswer.NONE
    if (now >= wait.deadline) {
      endSwitch()
      return MirrorSpaceSwitchAnswer.ENDED
    }
    if (facts.request != wait.request || facts.display != wait.display ||
      facts.picture != wait.picture
    ) {
      endSwitch()
      return MirrorSpaceSwitchAnswer.ENDED
    }
    return when (facts.phase) {
      MirrorSpaceConsentFacts.Phase.OFFERED -> {
        endSwitch()
        MirrorSpaceSwitchAnswer.ENDED
      }
      MirrorSpaceConsentFacts.Phase.PENDING -> {
        // Pending is the switch marker: the Mac suspended the grant and no
        // scope is live. A pending that still carries one is not a suspension.
        if (facts.scope != null) {
          endSwitch()
          MirrorSpaceSwitchAnswer.ENDED
        } else {
          switchPending = facts.generation
          suspended = true
          MirrorSpaceSwitchAnswer.SWITCHING
        }
      }
      MirrorSpaceConsentFacts.Phase.GRANTED -> {
        val scope = facts.scope
        val generation = facts.generation
        when {
          scope == null || generation == null -> {
            endSwitch()
            MirrorSpaceSwitchAnswer.ENDED
          }
          // The grant we already hold, repeated; only a new generation is a
          // replacement this switch never asked for.
          scope == wait.scope -> {
            if (generation == wait.generation) {
              MirrorSpaceSwitchAnswer.UNCHANGED
            } else {
              endSwitch()
              MirrorSpaceSwitchAnswer.ENDED
            }
          }
          // The ordered proof: pending first, then the same request with C2.
          else -> {
            val pending = switchPending
            if (pending == null) {
              endSwitch()
              MirrorSpaceSwitchAnswer.ENDED
            } else {
              // The mark outlives the renewal: only the frame that shows the
              // new desktop may clear it.
              switchWait = null
              switchPending = null
              suspended = false
              MirrorSpaceSwitchAnswer.RENEWED(scope, generation, pending)
            }
          }
        }
      }
    }
  }

  /**
   * The phone's 12 s bound fired. A Mac that never showed the switch running
   * and still grants the exact lease refused the tap silently: nothing was
   * consumed, so only the wait is forgotten. After a pending, or with the
   * grant gone, the lease is no longer trustworthy.
   */
  fun expireSwitch(stillGranted: Boolean): MirrorSpaceTimeout {
    if (switchWait == null) return MirrorSpaceTimeout.NONE
    val sawPending = switchPending != null
    endSwitch()
    return if (!sawPending && stillGranted) MirrorSpaceTimeout.FORGET else MirrorSpaceTimeout.RETIRE
  }

  /** Forget the switch without touching the offer or the attachment. */
  fun endSwitch() {
    switchWait = null
    switchPending = null
    suspended = false
    switchMark = null
  }

  /** No offer, no ownership, no switch. */
  fun clear() {
    attachment = null
    ownership = null
    inFlight = null
    endSwitch()
    offer = null
  }
}

/**
 * Kind 28 `TrackpadGesture` for one exact switch: the Mac's field names, only
 * what it uses. The live scope stamps it like every other control event;
 * without one nothing is encoded.
 */
fun mirrorSpaceGesture(space: String, revision: String, scope: String): ByteArray {
  require(MirrorSpacesRules.isNonzeroUUID(scope))
  return JSONObject()
    .put("gesture", "selectSpace")
    .put("space", space)
    .put("spaceRevision", revision)
    .put("scopedWindowSwitch", scope)
    .toString()
    .toByteArray(Charsets.UTF_8)
}
