package expo.modules.appsharenetwork

/** Registration, removal and dispatch share one serial delivery queue. */
internal class PairingModuleEvents(private val enqueue: (() -> Unit) -> Unit) {
  private data class Listener(val owner: Any, val deliver: (Map<String, Any?>) -> Unit)

  @Volatile private var listener: Listener? = null

  fun owns(owner: Any): Boolean = listener?.owner === owner

  fun replace(owner: Any, deliver: (Map<String, Any?>) -> Unit) = enqueue {
    listener = Listener(owner, deliver)
  }

  fun remove(owner: Any) = enqueue { if (owns(owner)) listener = null }

  fun publish(state: PairingState) {
    val recipient = listener ?: return
    val observable = PairingScanPolicy.observable(state)
    enqueue {
      if (listener === recipient) recipient.deliver(observable)
    }
  }
}
