/// The one owned confirmation holding a Home Terminal's window focus.
///
/// A confirmation dialog is an app window over the Terminal, not a leave: while
/// it holds, a window-key loss must not start the bounded suspension that ends
/// the shell under a pending answer. Each opening owns a token, so a late release
/// from an older dialog can never clear a newer hold. Real background, lock and
/// teardown never read this hold; they keep their own policy.
final class HomeTerminalConfirmation {
  private var token: Double?

  var held: Bool { token != nil }

  func hold(_ token: Double) {
    self.token = token
  }

  /// Only the exact opening that took the hold may end it.
  func release(_ token: Double) {
    if self.token == token { self.token = nil }
  }

  func clear() {
    token = nil
  }
}
