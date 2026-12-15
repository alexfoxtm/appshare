package expo.modules.appsharenetwork

interface LanOwnerSource {
  /** Memory only. Publish the same instance until the exact saved record changes. */
  fun currentOwners(): List<LanOwner>

  /** I/O only. Revoke affected owners before replacement or on unreadable storage. */
  fun refreshOwners()
}

interface WifiHomeOwners : LanOwnerSource {
  fun lookup(macId: String, revision: String): LanOwner?
  fun removed(owner: LanOwner)
}

class LanOwner(
  internal val macID: String,
  internal val name: String,
  fingerprint: ByteArray,
  recognitionKey: ByteArray,
  internal val nodeID: String? = null,
) {
  private val pin = fingerprint.copyOf()
  private val key = recognitionKey.copyOf()
  internal val fingerprint: ByteArray get() = pin.copyOf()
  internal val recognitionKey: ByteArray get() = key.copyOf()
  private val lifetime = LanRouteLifetime()
  val isCurrent: Boolean get() = lifetime.isCurrent
  fun observeRevocation(close: () -> Unit): (() -> Unit)? = lifetime.observe(close)
  fun revoke() = lifetime.revoke()
}

internal class LanRouteLifetime {
  private val lock = Any()
  private var revoked = false
  private val closers = mutableMapOf<Any, () -> Unit>()
  val isCurrent: Boolean get() = synchronized(lock) { !revoked }

  fun observe(close: () -> Unit): (() -> Unit)? {
    val id = Any()
    synchronized(lock) {
      if (revoked) return null
      closers[id] = close
    }
    return { synchronized(lock) { closers.remove(id) } }
  }

  fun revoke() {
    val callbacks = synchronized(lock) {
      revoked = true
      closers.values.toList().also { closers.clear() }
    }
    callbacks.forEach { it() }
  }
}
