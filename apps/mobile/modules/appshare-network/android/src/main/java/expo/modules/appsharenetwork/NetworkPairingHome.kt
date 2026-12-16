package expo.modules.appsharenetwork

import java.util.concurrent.atomic.AtomicReference
import sill.protocol.DeviceIdentity

/**
 * The saved-Mac list a Network pairing writes to. AppShareHome owns the list and registers it at
 * app start; without one no pairing can begin. Every refusal is a [PairingRefused].
 */
interface NetworkPairingHome {
  /** Refuses a Mac that cannot be admitted. Creates no key and changes no saved Mac. */
  fun check(macID: String, pin: ByteArray, node: String)

  /** Binds one attempt to this Mac and to the device key, which is created here when absent. */
  fun admit(macID: String, pin: ByteArray, node: String, gate: PairingGate): Admission

  interface Admission {
    val identity: DeviceIdentity

    /**
     * One use. Writes only after [PairingGate.commit] returned true, asked as the last step before
     * the write becomes permanent. Returning means the Mac is in the list.
     */
    fun save(name: String, recognitionKey: ByteArray)
  }

  companion object {
    private val registered = AtomicReference<NetworkPairingHome?>()

    val current: NetworkPairingHome? get() = registered.get()

    fun register(home: NetworkPairingHome): Boolean = registered.compareAndSet(null, home)
  }
}

/** A refusal with a fixed code that JavaScript may show. */
class PairingRefused(val code: String) : Exception(code) {
  companion object {
    const val DUPLICATE = "duplicate"
    const val RE_PAIR_REQUIRED = "re-pair-required"
    const val UNAVAILABLE = "unavailable"
  }
}

/** One attempt's right to continue. Once closed it never opens again. */
interface PairingGate {
  val isOpen: Boolean

  /** True once, when nothing ended the attempt first. Nothing can end it afterwards. */
  fun commit(): Boolean
}

/**
 * Cancelling and committing race here and nowhere else. Every call is short and takes no other
 * lock, so the main thread, the JS thread and Forget (under the store lock) can all close it.
 */
internal class AttemptGate : PairingGate {
  private enum class State { OPEN, COMMITTED, REVOKED }

  private var state = State.OPEN
  private var affirmed = false
  private var granted = false
  private var reading = false

  /** Why the attempt ended. The first reason stays. */
  @get:Synchronized
  var reason: String? = null
    private set

  override val isOpen: Boolean @Synchronized get() = state == State.OPEN

  /** The Mac may trust this phone from here on, whatever this phone learns later. */
  val macMayTrust: Boolean @Synchronized get() = affirmed || granted

  /** The Mac's answer is being read, so its trust may still arrive. */
  val answerPending: Boolean @Synchronized get() = reading

  /** The answer read and the trust it carries are one step; its own thread reports the result. */
  @Synchronized
  fun answerStarted() {
    reading = true
  }

  @Synchronized
  fun answerFinished() {
    reading = false
  }

  /** False when the save already won. */
  @Synchronized
  fun revoke(because: String): Boolean {
    if (state == State.COMMITTED) return false
    if (state == State.OPEN) {
      state = State.REVOKED
      reason = because
    }
    return true
  }

  /** The last check before Codes Match leaves this phone. */
  @Synchronized
  fun affirm(): Boolean {
    if (state != State.OPEN) return false
    affirmed = true
    return true
  }

  /** The Mac answered that it paired. It is not proof that this phone agreed. */
  @Synchronized
  fun macGranted() {
    granted = true
  }

  @Synchronized
  override fun commit(): Boolean {
    if (state != State.OPEN || !affirmed || !granted) return false
    state = State.COMMITTED
    return true
  }
}
