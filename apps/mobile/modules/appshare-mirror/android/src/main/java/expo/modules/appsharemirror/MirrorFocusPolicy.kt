package expo.modules.appsharemirror

/**
 * How editable the remotely focused element is, as the host reports it.
 * [UNKNOWN] is a real answer, not a synonym for [EDITABLE]: the host could not
 * classify the element, so it must never open the keyboard. A secure field is
 * never reported as editable.
 */
internal enum class MirrorFocusKind { EDITABLE, NOT_EDITABLE, UNKNOWN }

/**
 * The authorized scope one focus adapter serves: one mirror session and the
 * control lease that granted the keyboard. It is opaque here; editor
 * identities are comparable only inside one scope, never across a session or
 * a lease change.
 */
internal data class MirrorFocusScope(val session: String, val lease: String)

/**
 * One focus notification from the mirror link. [sequence] orders
 * notifications only and must increase: the host may re-publish the same
 * editor with a bigger sequence, which is not a new focus. [editor] is an
 * opaque token, stable for one editor inside one scope; it is never field
 * text, geometry or content.
 */
internal data class MirrorFocusEvent(
  val scope: MirrorFocusScope,
  val sequence: ULong,
  val editor: String?,
  val kind: MirrorFocusKind,
)

/** What the focus policy wants done to the local keyboard. */
internal enum class MirrorFocusDecision { SHOW_KEYBOARD, HIDE_KEYBOARD, NONE }

/**
 * What a manual Hide is waiting on. Hide is bound to the editor that was
 * focused when the user hid the keyboard, so re-publishing that editor with a
 * bigger sequence keeps it hidden. Without a confirmed identity the Hide is
 * unresolved: only a reliable blur, re-entry, scope reset or explicit Show
 * clears it.
 */
internal sealed interface MirrorHideScope {
  data object None : MirrorHideScope
  data class Editor(val identity: String) : MirrorHideScope
  data object Unresolved : MirrorHideScope
}

/**
 * The pure focus policy behind the mirror keyboard. No view, session, socket
 * or field content: it decides only whether the keyboard should be visible.
 *
 * One authorized scope owns the policy at a time. The rules:
 * - Only an [MirrorFocusKind.EDITABLE] focus may open the keyboard.
 * - [MirrorFocusKind.NOT_EDITABLE] ends the editing lifetime and closes the
 *   keyboard; [MirrorFocusKind.UNKNOWN] never opens, never closes, never
 *   clears Hide, and drops the confirmed editor identity because it is no
 *   longer confirmed.
 * - A sequence orders events only and must strictly increase. An equal
 *   sequence is a repeat and changes nothing, whatever it carries. A bigger
 *   sequence from the same editor is still a repeat, never a new focus, so it
 *   never clears a manual Hide.
 * - Manual Hide is bound to a confirmed editor identity at hide time. A
 *   different confirmed identity clears it; the same identity, or no
 *   identity at all, keeps it. A focus report with no identity forgets the
 *   known editor and turns a bound Hide into an unresolved one, because a
 *   later identity cannot be confirmed as a change.
 * - Events outside the scope are ignored.
 *
 * This is the Kotlin equivalent of the reviewed iOS `MirrorFocusPolicy`; the
 * two must answer every vector identically.
 */
internal class MirrorFocusPolicy {
  var scope: MirrorFocusScope? = null
    private set

  /** The last accepted sequence. Null before the first accepted event, so a host may start at any number. */
  var sequence: ULong? = null
    private set

  var editor: String? = null
    private set

  var kind: MirrorFocusKind? = null
    private set

  var hideScope: MirrorHideScope = MirrorHideScope.None
    private set

  var keyboardVisible: Boolean = false
    private set

  /**
   * Editor epochs the host confirmed ended. A confirmed end is final for this
   * scope: a late editable report claiming the same epoch is dropped instead
   * of reopening the keyboard. Only a host-confirmed end records an epoch; a
   * local blur is a re-entry and records nothing.
   */
  private val endedEditors = mutableSetOf<String>()

  /**
   * The last editor identity the host confirmed. An [UNKNOWN] report drops
   * [editor] because it is no longer confirmed, but a later confirmed end
   * still closes this epoch. It never binds Hide and never opens anything.
   */
  private var confirmedEditor: String? = null

  val suppressed: Boolean get() = hideScope != MirrorHideScope.None
  val isMounted: Boolean get() = scope != null

  /**
   * Bind an authorized scope and start a fresh focus lifetime. Anything shown
   * for the previous scope is hidden first.
   */
  fun connect(scope: MirrorFocusScope): MirrorFocusDecision {
    val decision = hide()
    this.scope = scope
    sequence = null
    editor = null
    kind = null
    hideScope = MirrorHideScope.None
    endedEditors.clear()
    confirmedEditor = null
    return decision
  }

  /**
   * Apply one focus notification. Events from another scope, or that do not
   * carry a strictly newer sequence, are ignored without any state change.
   */
  fun apply(event: MirrorFocusEvent): MirrorFocusDecision {
    if (event.scope != scope) return MirrorFocusDecision.NONE
    val current = sequence
    if (current != null && event.sequence <= current) return MirrorFocusDecision.NONE
    sequence = event.sequence

    when (event.kind) {
      MirrorFocusKind.NOT_EDITABLE -> {
        // A definite non-editor focus ends the editing lifetime. The epoch it
        // names and the last confirmed one are both final: a later report
        // reusing either is not a re-entry. A genuinely new epoch is.
        event.editor?.let { endedEditors += it }
        confirmedEditor?.let { endedEditors += it }
        confirmedEditor = null
        editor = null
        kind = MirrorFocusKind.NOT_EDITABLE
        hideScope = MirrorHideScope.None
        return hide()
      }
      MirrorFocusKind.UNKNOWN -> {
        // No claim about editability: never opens, never closes, never clears
        // Hide. It also cannot keep a confirmed editor cached for a later Hide
        // decision, so the identity is reset while everything else survives.
        editor = null
        return MirrorFocusDecision.NONE
      }
      MirrorFocusKind.EDITABLE -> {
        val identity = event.editor
        if (identity != null && identity in endedEditors) {
          // The host already confirmed this epoch ended. Reusing it is not a
          // re-entry, so it can never reopen the keyboard.
          editor = null
          return MirrorFocusDecision.NONE
        }
        kind = MirrorFocusKind.EDITABLE
      }
    }

    val identity = event.editor
    if (identity != null) {
      val hidden = hideScope
      if (hidden is MirrorHideScope.Editor && hidden.identity != identity) {
        hideScope = MirrorHideScope.None
      }
      editor = identity
      confirmedEditor = identity
    } else {
      // No identity cannot confirm which editor this is. Forget the known one
      // and keep a bound Hide conservatively unresolved.
      editor = null
      if (hideScope is MirrorHideScope.Editor) hideScope = MirrorHideScope.Unresolved
    }
    if (hideScope != MirrorHideScope.None) return MirrorFocusDecision.NONE
    return show()
  }

  /**
   * Record a rejected event without applying its content: advance the
   * ordering watermark only. The editor, Hide and visibility cannot change,
   * so a denied event can never be replayed to open the keyboard later.
   */
  fun reject(scope: MirrorFocusScope, rejected: ULong) {
    if (scope != this.scope) return
    val current = sequence
    if (current != null && rejected <= current) return
    sequence = rejected
  }

  /**
   * The user hid the keyboard from the local controls: bind Hide to the
   * confirmed editor (or leave it unresolved without one) and hide now.
   */
  fun manualHide(): MirrorFocusDecision {
    val identity = editor
    hideScope = if (identity != null) MirrorHideScope.Editor(identity) else MirrorHideScope.Unresolved
    return hide()
  }

  /**
   * The user asked for the keyboard explicitly: clear Hide and open when the
   * current focus is editable. Without an editable focus it only clears Hide.
   */
  fun explicitShow(): MirrorFocusDecision {
    hideScope = MirrorHideScope.None
    if (kind != MirrorFocusKind.EDITABLE) return MirrorFocusDecision.NONE
    return show()
  }

  /**
   * Hide without suppressing. Permission loss and teardown use this; a user
   * choice uses [manualHide].
   */
  fun hide(): MirrorFocusDecision {
    if (!keyboardVisible) return MirrorFocusDecision.NONE
    keyboardVisible = false
    return MirrorFocusDecision.HIDE_KEYBOARD
  }

  /**
   * The remote field lost focus: hide and clear the lifetime. The next focus
   * is a re-entry that may open again.
   */
  fun blur(scope: MirrorFocusScope): MirrorFocusDecision {
    if (scope != this.scope) return MirrorFocusDecision.NONE
    val decision = hide()
    editor = null
    confirmedEditor = null
    kind = null
    hideScope = MirrorHideScope.None
    return decision
  }

  /** The mounted surface ended: hide and forget everything. */
  fun teardown(scope: MirrorFocusScope): MirrorFocusDecision {
    if (scope != this.scope) return MirrorFocusDecision.NONE
    return teardown()
  }

  /** Unconditional teardown for unmount paths that own the whole surface. */
  fun teardown(): MirrorFocusDecision {
    val decision = hide()
    scope = null
    sequence = null
    editor = null
    kind = null
    hideScope = MirrorHideScope.None
    endedEditors.clear()
    confirmedEditor = null
    return decision
  }

  private fun show(): MirrorFocusDecision {
    if (keyboardVisible) return MirrorFocusDecision.NONE
    keyboardVisible = true
    return MirrorFocusDecision.SHOW_KEYBOARD
  }
}

/**
 * The live permission the focus keyboard needs: an armed control grant for
 * the exact scope, with the app active. Production binds this to the session
 * lease and route focus; the adapter reads it for every event and never
 * caches it.
 */
internal fun interface MirrorFocusPermission {
  fun permitsFocusKeyboard(scope: MirrorFocusScope): Boolean
}

/**
 * Adapts focus notifications from the mirror link to the pure policy under
 * the live control permission. It owns no field content and no view.
 *
 * The permission is read before an event's content reaches the policy. A
 * denied event advances only the replay watermark, so its claimed editor or
 * kind can never change state, and it can never be replayed to open the
 * keyboard later. A revoked grant hides immediately and leaves the editor
 * and any manual Hide untouched.
 */
internal class MirrorFocusEventAdapter(private val permission: MirrorFocusPermission) {
  var policy = MirrorFocusPolicy()
    private set

  val keyboardVisible: Boolean get() = policy.keyboardVisible

  /**
   * Mount the adapter for one authorized scope. A mount is a fresh keyboard
   * lifetime, so any manual Hide from the previous one ends here.
   */
  fun mount(scope: MirrorFocusScope): MirrorFocusDecision = policy.connect(scope)

  /** Unmount: hide and forget the scope. Safe to call twice. */
  fun unmount(): MirrorFocusDecision = policy.teardown()

  fun receive(event: MirrorFocusEvent): MirrorFocusDecision {
    if (event.scope != policy.scope) return MirrorFocusDecision.NONE
    if (!permission.permitsFocusKeyboard(event.scope)) {
      policy.reject(event.scope, event.sequence)
      return policy.hide()
    }
    return policy.apply(event)
  }

  fun manualHide(): MirrorFocusDecision = policy.manualHide()

  /**
   * Explicit Show is a user action but still needs the grant: without it the
   * keyboard cannot type, and Hide stays in force until it can.
   */
  fun explicitShow(): MirrorFocusDecision {
    val scope = policy.scope
    if (scope == null || !permission.permitsFocusKeyboard(scope)) return MirrorFocusDecision.NONE
    return policy.explicitShow()
  }

  /**
   * The grant changed outside an event. A revoked grant hides now and keeps
   * the editor and Hide: a restored grant resumes the same lifetime and can
   * never open on its own. A new lease arrives as a new scope instead.
   */
  fun permissionChanged(): MirrorFocusDecision {
    val scope = policy.scope
    if (scope == null || permission.permitsFocusKeyboard(scope)) return MirrorFocusDecision.NONE
    return policy.hide()
  }

  fun blur(): MirrorFocusDecision {
    val scope = policy.scope ?: return MirrorFocusDecision.NONE
    return policy.blur(scope)
  }
}
