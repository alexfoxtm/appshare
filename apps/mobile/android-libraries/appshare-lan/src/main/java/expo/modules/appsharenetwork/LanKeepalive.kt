package expo.modules.appsharenetwork

import java.net.Socket

/**
 * Bounded TCP liveness for a LAN socket that has left its handshake.
 *
 * The Mirror reader blocks with no read timeout, so a Mac that sleeps and
 * silently stops answering while its route stays valid would otherwise never
 * produce a close. Keepalive probes turn that silence into a socket error,
 * which the reader already reports as a lost transport for the retry owner.
 * Linux pauses probes while outbound data is unacknowledged, so the user
 * timeout carries the same bound for that case.
 */
internal object LanKeepalive {
  /** Seconds of silence before the first probe. */
  const val IDLE_SECONDS = 5

  /** Seconds between unanswered probes. */
  const val INTERVAL_SECONDS = 2

  /** Unanswered probes before the kernel fails the connection. */
  const val PROBES = 3

  /** Seconds of unacknowledged outbound data before the kernel fails the connection. */
  const val DROP_SECONDS = 15

  /** TCP_USER_TIMEOUT takes milliseconds. */
  const val DROP_MILLIS = DROP_SECONDS * 1000

  // Linux tcp(7) option numbers. OsConstants names TCP_NODELAY and
  // TCP_USER_TIMEOUT but not the keepalive timers.
  const val TCP_KEEPIDLE = 4
  const val TCP_KEEPINTVL = 5
  const val TCP_KEEPCNT = 6
  const val TCP_USER_TIMEOUT = 18

  /**
   * Worst-case silence before the kernel fails the connection. The user
   * timeout (15 s) governs unacknowledged outbound data, and Linux applies
   * it to keepalive failure as well (tcp(7)); the probes are idle 5 s, 2 s
   * apart, 3 probes. Do not promise a tighter figure from the probe budget.
   */
  const val BOUND_SECONDS = DROP_SECONDS

  /** The portable half: SO_KEEPALIVE on the socket itself. */
  fun enable(socket: Socket) {
    socket.keepAlive = true
  }

  /** The bounded timers, applied to the socket's descriptor by the Android route. */
  fun tune(setOption: (name: Int, value: Int) -> Unit) {
    setOption(TCP_KEEPIDLE, IDLE_SECONDS)
    setOption(TCP_KEEPINTVL, INTERVAL_SECONDS)
    setOption(TCP_KEEPCNT, PROBES)
    setOption(TCP_USER_TIMEOUT, DROP_MILLIS)
  }
}
