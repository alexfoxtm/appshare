package expo.modules.appsharemirror

/**
 * The viewer's half of Mirror microphone: a pure, default-off policy that
 * turns the Mac's kind 2 grant, the one app the person at the Mac chose, the
 * local OS permission and this device's Share press into capture effects for a
 * later adapter. It never records, opens a device, asks the OS or writes a
 * driver.
 *
 * One arm per grant. The Mac's matching kind 16 `inUse` is the only thing that
 * opens capture; an offer alone, a permission alone or a cached state never
 * does. Every loss ends the arm under its own M/A and leaves the policy off:
 * there is no automatic restart, and a re-enable is a fresh press.
 */
internal object MirrorMicPolicy {
  data class ReceivingApp(
    val name: String,
    val bundleID: String,
    val launchID: String,
    val pid: Int,
  ) {
    init {
      require(name.isNotEmpty())
      require(bundleID.isNotEmpty())
      require(MirrorMirrorGrant.isDisplayID(launchID))
      require(pid > 0)
    }
  }

  enum class Permission { UNKNOWN, NOT_DETERMINED, GRANTED, DENIED, RESTRICTED }

  enum class Availability { UNKNOWN, AVAILABLE, BUSY, MISSING_CODEC, OTHER_DEVICE }

  data class Offer(val grant: String, val app: ReceivingApp)

  data class Arm(
    val binding: MirrorAudioBinding,
    val grant: String,
    val arm: String,
    val app: ReceivingApp,
  )

  data class Capture(val grant: String, val arm: String, val epoch: Long)

  // A prompt can lose focus before any offer is sent. Retain just enough to
  // distinguish a fresh tap on that same source from a replacement or withdrawal.
  data class Observation(val binding: MirrorAudioBinding, val offer: Offer) {
    fun matches(source: MirrorAudioBinding, value: Offer?): Boolean =
      offer == value && source.copy(focusId = binding.focusId, revision = binding.revision) == binding
  }

  data class State(
    val binding: MirrorAudioBinding? = null,
    val offer: Offer? = null,
    val observation: Observation? = null,
    val permission: Permission = Permission.UNKNOWN,
    val pending: Arm? = null,
    val arm: Arm? = null,
    val demand: Boolean = false,
    val capture: Capture? = null,
    val spentTokens: Set<String> = emptySet(),
    /** The last kind 48 epoch this arm sent. */
    val lastEpoch: Long = -1,
  ) {
    fun admitsPacket(grant: String, arm: String, epoch: Long): Boolean {
      val capture = capture ?: return false
      return demand && capture.grant == grant && capture.arm == arm && capture.epoch == epoch
    }
  }

  sealed interface Event {
    /** The current whole-display Mirror presentation, or null when none is current. */
    data class Bind(val binding: MirrorAudioBinding?) : Event
    /** Kind 2 `microphone`/`scopedMic` for this exact presentation plus the app the Mac chose, or a withdrawal. */
    data class Offer(val binding: MirrorAudioBinding, val grant: String?, val app: ReceivingApp?) : Event
    data class PermissionChanged(val value: Permission) : Event
    data class PermissionResult(
      val request: Arm,
      val value: Permission,
      val availability: Availability,
    ) : Event
    /** The press plus the OS permission read at press time; the cached state never stands in for it. */
    data class Share(
      val binding: MirrorAudioBinding,
      val offer: MirrorMicPolicy.Offer,
      val arm: String,
      val availability: Availability,
      val permission: Permission,
    ) : Event
    /** Kind 16 for this exact presentation: the Mac's grant and arm, or the (null, null, false) retirement. */
    data class MacState(
      val binding: MirrorAudioBinding,
      val grant: String?,
      val arm: String?,
      val inUse: Boolean,
    ) : Event
    /** The adapter opened capture and produced the epoch format. */
    data class Captured(val grant: String, val arm: String, val epoch: Long) : Event
    data class Stop(val binding: MirrorAudioBinding, val arm: String) : Event
    data class End(val reason: Reason) : Event
  }

  enum class Reason { LOSS, INTERRUPTION, REPLACEMENT, STALE, DISCONNECT, PERMISSION }

  sealed interface Effect {
    /** The only effect a press may produce without permission; nothing is sent. */
    data class RequestMicrophonePermission(val request: Arm) : Effect
    /** The type 1 offer without a codec, inside 4·M·A. */
    data class SendOffer(val grant: String, val arm: String) : Effect
    data class OpenCapture(val grant: String, val arm: String) : Effect
    data class SendFormat(val grant: String, val arm: String, val epoch: Long) : Effect
    /** Stop the tap and recorder, but only for this exact arm. */
    data class CloseCapture(val grant: String, val arm: String) : Effect
    /** Type 3 End, best effort under the old tuple. */
    data class SendEnd(val grant: String, val arm: String) : Effect
    data object ReleaseMicrophone : Effect
  }

  data class Transition(val state: State, val effects: List<Effect>)

  val initial: State = State()

  fun reduce(state: State, event: Event): Transition = when (event) {
    is Event.Bind -> bind(state, event.binding)
    is Event.Offer -> offer(state, event)
    is Event.PermissionChanged -> permission(state, event.value)
    is Event.PermissionResult -> resolved(state, event)
    is Event.Share -> share(state, event)
    is Event.MacState -> macState(state, event)
    is Event.Captured -> captured(state, event)
    is Event.Stop -> stop(state, event)
    is Event.End -> retire(state, clearBinding = true)
  }

  private fun bind(state: State, binding: MirrorAudioBinding?): Transition {
    if (state.binding == binding) return Transition(state, emptyList())
    val retired = retire(state, clearBinding = true)
    return Transition(retired.state.copy(binding = binding), retired.effects)
  }

  private fun offer(state: State, event: Event.Offer): Transition {
    if (event.binding != state.binding) return Transition(state, emptyList())
    val next = if (event.grant != null && event.app != null && event.binding.admitsToken(event.grant) &&
      event.grant != event.app.launchID
    ) {
      Offer(event.grant, event.app)
    } else {
      null
    }
    if (next != null && next == state.offer) return Transition(state, emptyList())
    if (next != null && next.grant != state.offer?.grant && next.grant in state.spentTokens) {
      return Transition(state, emptyList())
    }
    val prior = state.observation
    val spent = if (prior != null && !prior.matches(event.binding, next)) {
      state.spentTokens + prior.offer.grant
    } else {
      state.spentTokens
    }
    val retired = retire(state)
    val fresh = next?.takeUnless { it.grant in spent || spent.size > 2046 }
    return Transition(
      retired.state.copy(
        offer = fresh,
        observation = fresh?.let { Observation(event.binding, it) },
        spentTokens = spent,
      ),
      retired.effects,
    )
  }

  private fun permission(state: State, value: Permission): Transition {
    if (state.permission == value) return Transition(state, emptyList())
    if (state.pending != null && value == Permission.GRANTED) {
      // A passive permission change must never substitute for this press's explicit answer.
      return retire(state.copy(permission = value))
    }
    if (value != Permission.GRANTED && (state.arm != null || state.pending != null)) {
      val retired = retire(state)
      return Transition(retired.state.copy(permission = value), retired.effects)
    }
    return Transition(state.copy(permission = value), emptyList())
  }

  private fun resolved(state: State, event: Event.PermissionResult): Transition {
    val request = event.request
    if (request != state.pending || request.binding != state.binding ||
      state.offer != Offer(request.grant, request.app) || state.arm != null ||
      state.permission != Permission.NOT_DETERMINED
    ) return Transition(state, emptyList())
    if (event.value != Permission.GRANTED || event.availability != Availability.AVAILABLE) {
      return retire(state.copy(permission = event.value))
    }
    return arm(state.copy(permission = event.value, pending = null), request)
  }

  private fun arm(state: State, request: Arm) = Transition(
    state.copy(
      arm = request,
      demand = false,
      capture = null,
      lastEpoch = -1,
      // M is spent exactly when the offer goes on the wire, so a cancelled
      // prompt leaves the still-current M tappable with a new A only.
      spentTokens = state.spentTokens + request.grant,
      observation = null,
    ),
    listOf(Effect.SendOffer(request.grant, request.arm)),
  )

  private fun share(state: State, event: Event.Share): Transition {
    if (event.availability != Availability.AVAILABLE) return Transition(state, emptyList())
    val binding = state.binding ?: return Transition(state, emptyList())
    val offer = state.offer ?: return Transition(state, emptyList())
    if (event.binding != binding || event.offer != offer || state.arm != null || state.pending != null) {
      return Transition(state, emptyList())
    }
    if (!binding.admitsToken(event.arm) || event.arm == offer.grant || event.arm == offer.app.launchID ||
      event.arm in state.spentTokens || offer.grant in state.spentTokens || state.spentTokens.size > 2046
    ) {
      return Transition(state, emptyList())
    }
    val request = Arm(binding, offer.grant, event.arm, offer.app)
    // A is spent by the press, prompt or not, so it is never reused; M only at SendOffer.
    val pressed = state.copy(spentTokens = state.spentTokens + event.arm)
    return when (event.permission) {
      Permission.GRANTED -> arm(pressed.copy(permission = Permission.GRANTED), request)
      Permission.NOT_DETERMINED -> Transition(
        pressed.copy(permission = Permission.NOT_DETERMINED, pending = request),
        listOf(Effect.RequestMicrophonePermission(request)),
      )
      Permission.UNKNOWN, Permission.DENIED, Permission.RESTRICTED ->
        Transition(state.copy(permission = event.permission), emptyList())
    }
  }

  private fun macState(state: State, event: Event.MacState): Transition {
    if (event.binding != state.binding) return Transition(state, emptyList())
    val arm = state.arm ?: return Transition(state, emptyList())
    if (event.grant == null && event.arm == null && !event.inUse) {
      // The Mac retires after inUse with (nil, nil, false): end the exact old
      // arm now instead of waiting for a separate kind 2 withdrawal.
      if (!state.demand && state.capture == null) return Transition(state, emptyList())
      return retire(state)
    }
    if (event.grant != arm.grant || event.arm != arm.arm) return Transition(state, emptyList())
    if (!event.inUse) {
      if (!state.demand && state.capture == null) return Transition(state, emptyList())
      return retire(state)
    }
    if (state.demand) return Transition(state, emptyList())
    return Transition(
      state.copy(demand = true),
      listOf(Effect.OpenCapture(arm.grant, arm.arm)),
    )
  }

  private fun captured(state: State, event: Event.Captured): Transition {
    val arm = state.arm ?: return Transition(state, emptyList())
    if (!state.demand || event.grant != arm.grant || event.arm != arm.arm) {
      return Transition(state, emptyList())
    }
    if (event.epoch !in 0L..65535L || event.epoch <= state.lastEpoch) return Transition(state, emptyList())
    return Transition(
      state.copy(
        capture = Capture(event.grant, event.arm, event.epoch),
        lastEpoch = event.epoch,
      ),
      listOf(Effect.SendFormat(event.grant, event.arm, event.epoch)),
    )
  }

  private fun stop(state: State, event: Event.Stop): Transition {
    val arm = state.arm ?: state.pending ?: return Transition(state, emptyList())
    if (event.binding != state.binding || event.arm != arm.arm) return Transition(state, emptyList())
    return retire(state)
  }

  // Before SendOffer, Cancel ends only the prompt. Once sent, End consumes
  // the grant and clears capture before emitting any cleanup requests.
  private fun retire(state: State, clearBinding: Boolean = false): Transition {
    val binding = if (clearBinding) null else state.binding
    val permission = if (clearBinding) Permission.UNKNOWN else state.permission
    val arm = state.arm
    if (arm == null) {
      return Transition(
        state.copy(
          binding = binding,
          offer = if (clearBinding) null else state.offer,
          pending = null,
          permission = permission,
        ),
        emptyList(),
      )
    }
    val effects = buildList {
      if (state.demand) add(Effect.CloseCapture(arm.grant, arm.arm))
      add(Effect.SendEnd(arm.grant, arm.arm))
      add(Effect.ReleaseMicrophone)
    }
    return Transition(
      state.copy(
        binding = binding,
        offer = null,
        pending = null,
        arm = null,
        demand = false,
        capture = null,
        permission = permission,
      ),
      effects,
    )
  }
}
