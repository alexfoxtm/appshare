package expo.modules.appsharenetwork

import java.net.Socket

/**
 * Bounded TCP keepalive for a LAN socket that has left its handshake.
 *
 * The Mirror reader blocks with no read timeout, so a Mac that sleeps and
 * silently stops answering while its route stays valid would otherwise never
 * produce a close. Keepalive probes turn that silence into a socket error,
 * which the reader already reports as a lost transport for the retry owner.
 */
internal object LanKeepalive {
  /** Seconds of silence before the first probe. */
  const val IDLE_SECONDS = 5

  /** Seconds between unanswered probes. */
  const val INTERVAL_SECONDS = 2

  /** Unanswered probes before the kernel fails the connection. */
  const val PROBES = 3

  // Linux tcp(7) option numbers. OsConstants names TCP_NODELAY and
  // TCP_USER_TIMEOUT but not the keepalive timers.
  const val TCP_KEEPIDLE = 4
  const val TCP_KEEPINTVL = 5
  const val TCP_KEEPCNT = 6

  /** Worst-case silence before the kernel fails the connection. */
  const val BOUND_SECONDS = IDLE_SECONDS + INTERVAL_SECONDS * PROBES

  /** The portable half: SO_KEEPALIVE on the socket itself. */
  fun enable(socket: Socket) {
    socket.keepAlive = true
  }

  /** The bounded timers, applied to the socket's descriptor by the Android route. */
  fun tune(setOption: (name: Int, value: Int) -> Unit) {
    setOption(TCP_KEEPIDLE, IDLE_SECONDS)
    setOption(TCP_KEEPINTVL, INTERVAL_SECONDS)
    setOption(TCP_KEEPCNT, PROBES)
  }
}
