package expo.modules.appsharemirror

/**
 * The one owned confirmation holding a Home Terminal's window focus.
 *
 * A confirmation dialog is an app window over the Terminal, not a leave: while
 * it holds, a window-focus loss must not start the bounded suspension that ends
 * the shell under a pending answer. Each opening owns a token, so a late release
 * from an older dialog can never clear a newer hold. Real background, lock and
 * teardown never read this hold; they keep their own policy.
 */
internal class HomeTerminalConfirmation {
  @Volatile private var token: Long? = null

  val held: Boolean get() = token != null

  fun hold(token: Long) {
    this.token = token
  }

  /** Only the exact opening that took the hold may end it. */
  fun release(token: Long) {
    if (this.token == token) this.token = null
  }

  fun clear() {
    token = null
  }
}
