package expo.modules.appsharemirror

/**
 * The viewer's half of Mirror sound: a pure, default-off policy that turns the
 * Mac's kind 2 grant and this device's Listen press into playback effects for a
 * later adapter. It never touches a socket, audio focus, an AudioTrack or a
 * clock.
 *
 * One subscription is live at a time. Every press carries a fresh S; every
 * loss (offer withdrawn or changed, picture or foreground replaced,
 * interruption, Stop, disconnect) retires G and S, flushes, and leaves the
 * policy off. It never restarts by itself: the next sound needs a new Mac grant
 * and a new press.
 */
internal object MirrorSoundPolicy {
  /**
   * Lifetime cap for retired grants. At the cap no further offer is accepted
   * and nothing is evicted, so an old grant can never be replayed as new.
   */
  private const val RETIRED_LIMIT = 1024

  data class Subscription(val grant: String, val subscription: String)

  data class Playback(val grant: String, val subscription: String, val epoch: Long)

  data class State(
    val binding: MirrorAudioBinding? = null,
    val offer: String? = null,
    val listening: Subscription? = null,
    val playing: Playback? = null,
    val subscriptions: Set<String> = emptySet(),
    /** Withdrawn, replaced or ended grants: a replay of one is refused forever. */
    val retiredGrants: Set<String> = emptySet(),
    /** The last kind 43 epoch this subscription started. */
    val lastEpoch: Long = -1,
  ) {
    fun admits(grant: String, subscription: String, epoch: Long): Boolean {
      val playing = playing ?: return false
      return playing.grant == grant && playing.subscription == subscription && playing.epoch == epoch
    }
  }

  sealed interface Event {
    /** The current whole-display Mirror presentation, or null when none is current. */
    data class Bind(val binding: MirrorAudioBinding?) : Event
    /** Kind 2 `scopedAudio` for this exact presentation: the Mac's grant G, or null when it is withdrawn. */
    data class Offer(val binding: MirrorAudioBinding, val grant: String?) : Event
    data class Listen(val binding: MirrorAudioBinding, val grant: String, val subscription: String) : Event
    data class Format(val grant: String, val subscription: String, val epoch: Long) : Event
    data class Stop(val binding: MirrorAudioBinding, val subscription: String) : Event
    data class End(val reason: Reason) : Event
  }

  enum class Reason { LOSS, INTERRUPTION, REPLACEMENT, STALE, DISCONNECT }

  sealed interface Effect {
    data object AcquirePlaybackFocus : Effect
    data object ReleasePlaybackFocus : Effect
    data class SendListen(val grant: String, val subscription: String, val listen: Boolean) : Effect
    data class StartPlayback(val grant: String, val subscription: String, val epoch: Long) : Effect
    /** Flush and release; no effect waits for the matching SendListen. */
    data class StopPlayback(val grant: String, val subscription: String) : Effect
  }

  data class Transition(val state: State, val effects: List<Effect>)

  val initial: State = State()

  fun reduce(state: State, event: Event): Transition = when (event) {
    is Event.Bind -> bind(state, event.binding)
    is Event.Offer -> offer(state, event)
    is Event.Listen -> listen(state, event)
    is Event.Format -> format(state, event)
    is Event.Stop -> stop(state, event)
    is Event.End -> end(state)
  }

  private fun bind(state: State, binding: MirrorAudioBinding?): Transition {
    if (state.binding == binding) return Transition(state, emptyList())
    val retired = retire(state, clearBinding = true)
    return Transition(
      retired.state.copy(
        binding = binding,
        retiredGrants = remember(retired.state.retiredGrants, state.offer),
      ),
      retired.effects,
    )
  }

  private fun offer(state: State, event: Event.Offer): Transition {
    if (event.binding != state.binding) return Transition(state, emptyList())
    val grant = event.grant?.takeIf { event.binding.admitsToken(it) }
    // A replayed old grant must not disturb its successor.
    if (grant != null && grant in state.retiredGrants) return Transition(state, emptyList())
    if (grant == state.offer) return Transition(state, emptyList())
    val retired = if (state.listening != null) {
      retire(state)
    } else {
      Transition(state.copy(offer = null), emptyList())
    }
    val remembered = remember(retired.state.retiredGrants, state.offer)
    val next = grant?.takeIf { remembered.size < RETIRED_LIMIT }
    return Transition(retired.state.copy(offer = next, retiredGrants = remembered), retired.effects)
  }

  private fun listen(state: State, event: Event.Listen): Transition {
    val binding = state.binding
    val grant = state.offer
    val subscription = event.subscription
    if (binding == null || event.binding != binding) return Transition(state, emptyList())
    if (grant == null || event.grant != grant || state.listening != null) return Transition(state, emptyList())
    if (!binding.admitsToken(subscription) || subscription == grant ||
      subscription in state.subscriptions || state.subscriptions.size >= 1024
    ) {
      return Transition(state, emptyList())
    }
    return Transition(
      state.copy(
        listening = Subscription(grant, subscription),
        subscriptions = state.subscriptions + subscription,
        lastEpoch = -1,
      ),
      listOf(Effect.AcquirePlaybackFocus, Effect.SendListen(grant, subscription, true)),
    )
  }

  private fun format(state: State, event: Event.Format): Transition {
    val listening = state.listening ?: return Transition(state, emptyList())
    if (event.grant != listening.grant || event.subscription != listening.subscription) {
      return Transition(state, emptyList())
    }
    if (event.epoch !in 0L..65535L || event.epoch <= state.lastEpoch) return Transition(state, emptyList())
    return Transition(
      state.copy(
        playing = Playback(event.grant, event.subscription, event.epoch),
        lastEpoch = event.epoch,
      ),
      listOf(Effect.StartPlayback(event.grant, event.subscription, event.epoch)),
    )
  }

  private fun stop(state: State, event: Event.Stop): Transition {
    val listening = state.listening ?: return Transition(state, emptyList())
    if (event.binding != state.binding || event.subscription != listening.subscription) {
      return Transition(state, emptyList())
    }
    val retired = retire(state)
    // The Mac's G stays current: the next Listen needs a new S, not a new grant.
    return Transition(retired.state.copy(offer = listening.grant), retired.effects)
  }

  private fun end(state: State): Transition {
    val retired = retire(state, clearBinding = true)
    return Transition(
      retired.state.copy(retiredGrants = remember(retired.state.retiredGrants, state.offer)),
      retired.effects,
    )
  }

  private fun remember(grants: Set<String>, grant: String?): Set<String> =
    if (grant != null && grants.size < RETIRED_LIMIT) grants + grant else grants

  /**
   * Stops whatever is live under its own G/S, then forgets the offer so a later
   * re-enable can never resume it. The Stop is best-effort under the old tuple
   * only; the local flush does not wait for it.
   */
  private fun retire(state: State, clearBinding: Boolean = false): Transition {
    val binding = if (clearBinding) null else state.binding
    val listening = state.listening
    if (listening == null) {
      return Transition(state.copy(binding = binding, offer = null), emptyList())
    }
    val effects = buildList {
      state.playing?.let { add(Effect.StopPlayback(it.grant, it.subscription)) }
      add(Effect.SendListen(listening.grant, listening.subscription, false))
      add(Effect.ReleasePlaybackFocus)
    }
    return Transition(
      state.copy(binding = binding, offer = null, listening = null, playing = null),
      effects,
    )
  }
}
