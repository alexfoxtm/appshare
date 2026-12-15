package expo.modules.appsharenetwork

/** Registration, removal and dispatch share one serial delivery queue. */
internal class PairingModuleEvents(private val enqueue: (() -> Unit) -> Unit) {
  private data class Listener(val owner: Any, val deliver: (Map<String, Any?>) -> Unit)

  @Volatile private var listener: Listener? = null

  fun owns(owner: Any): Boolean = listener?.owner === owner

  fun replace(owner: Any, deliver: (Map<String, Any?>) -> Unit, handoff: () -> Unit) = enqueue {
    handoff()
    listener = Listener(owner, deliver)
  }

  fun remove(owner: Any, retire: () -> Unit) = enqueue {
    if (owns(owner)) {
      listener = null
      retire()
    }
  }

  fun publish(state: PairingState) {
    val recipient = listener ?: return
    val observable = PairingScanPolicy.observable(state)
    enqueue {
      if (listener === recipient) recipient.deliver(observable)
    }
  }
}
