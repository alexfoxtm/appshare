package expo.modules.appsharenetwork

import sill.protocol.DeviceIdentity
import java.net.Socket

/**
 * Optional away route for one saved Home Mac, supplied by the embedded
 * network when it is available. HomeMirrorRoute decides when it may start,
 * keeps the ticket's original deadline and wraps the result in the same
 * lifetime as a LAN lease.
 *
 * Implementations must not create device keys or read another saved-Mac
 * store: [identity] is the current saved key and [pin] the exact captured
 * Home owner's TLS pin. A socket is returned only after native TLS pinned to
 * [pin] with ALPN `appshare/1`.
 */
interface HomePairedFallback {
  val running: Boolean get() = true
  /** Changes on Stop, Sign Out and replacement. Local sessions are independent. */
  val generation: Long get() = 0L

  /**
   * I/O only, after the local browser produced no usable observation. Never
   * signs in, starts the engine or extends [deadlineNanos]. [isCurrent]
   * rechecks the caller and the exact captured owner, including its saved
   * revision; the ticket's original deadline still bounds the attempt.
   */
  fun begin(
    owner: LanOwner,
    pin: ByteArray,
    nodeID: String?,
    identity: DeviceIdentity,
    deadlineNanos: Long,
    isCurrent: () -> Boolean,
  ): Attempt

  /** One bounded resolution; [close] cancels it and releases it exactly once. */
  interface Attempt : AutoCloseable {
    /** I/O. A verified `appshare/1` session to the captured owner, or null. */
    fun open(): PairedSession?
  }

  /** One pin-verified TLS socket. The bridge behind it never leaves native code. */
  interface PairedSession : AutoCloseable {
    /** Borrow only while this exact session is still current. */
    fun socketIfCurrent(): Socket?
  }
}
