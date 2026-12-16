import Foundation

// Offline vectors and source audit for the owned Home Terminal confirmation
// (no view, dialog, device or socket):
//   swiftc apps/mobile/modules/appshare-mirror/ios/HomeTerminalConfirmation.swift \
//     apps/mobile/modules/appshare-mirror/tests/HomeTerminalConfirmationProbe.swift \
//     -o /tmp/HomeTerminalConfirmationProbe && /tmp/HomeTerminalConfirmationProbe
//
// The view is a UIKit/ExpoModulesCore subclass and cannot be instantiated by an
// offline swiftc probe, so its exact wiring is audited in the source, the way
// HomeTerminalViewerFocusProbe audits the viewer gate. What only a device can
// prove: that UIKit makes a React Native Alert's own window key, which is the
// blur this hold covers.

@main
private struct HomeTerminalConfirmationProbe {
  static func main() {
    ownership()
    wiring()
    print("PASS home terminal confirmation: one owned hold, no bound under it, real losses unchanged")
  }

  /// Each opening owns its token: a late release never clears a newer hold.
  private static func ownership() {
    let confirmation = HomeTerminalConfirmation()
    precondition(!confirmation.held)
    confirmation.hold(1)
    precondition(confirmation.held)
    // A second dialog opened before the first callback arrived.
    confirmation.hold(2)
    confirmation.release(1)
    precondition(confirmation.held, "the older release must not clear the newer hold")
    confirmation.release(2)
    precondition(!confirmation.held)
    confirmation.hold(7)
    confirmation.clear()
    precondition(!confirmation.held)
    // A late release after teardown is harmless.
    confirmation.release(7)
    precondition(!confirmation.held)
  }

  private static func wiring() {
    let view = source("ios/HomeTerminalView.swift")
    expect(
      view.contains("loseForeground(ownedConfirmation: self.confirmation.held)"),
      "a window-key loss must consult the owned confirmation")

    let loss = memberBody(view, "private func loseForeground(")
    guard let owned = loss.range(of: "if ownedConfirmation {") else {
      preconditionFailure("loseForeground lost its owned-confirmation branch")
    }
    guard let real = loss.range(of: "heldFocusLoss = false", range: owned.upperBound..<loss.endIndex)
    else {
      preconditionFailure("loseForeground lost its real-loss path")
    }
    let arm = String(loss[owned.upperBound..<real.lowerBound])
    expect(arm.contains("suspendInput()"), "the dialog blur still retires input")
    expect(!arm.contains("suspension.suspend("), "the dialog blur must not start the bound")
    expect(!arm.contains("armSuspendExpiry("), "the dialog blur must not arm the expiry")
    expect(!arm.contains("end()"), "the dialog blur must not end the shell")
    let rest = String(loss[real.lowerBound...])
    expect(rest.contains("suspension.suspend(now: now)"), "a real loss still starts the bound")
    expect(rest.contains("armSuspendExpiry(remaining:"), "a real loss still arms the expiry")

    let gain = memberBody(view, "private func gainForeground()")
    expect(gain.contains("heldFocusLoss = false"), "the dialog's blur must end on a real return")
    expect(gain.contains("session?.resumeInput()"), "the kept session takes input again")

    let teardown = memberBody(view, "private func end(")
    expect(teardown.contains("confirmation.clear()"), "teardown ends whatever is held")

    let module = source("ios/AppShareMirrorModule.swift")
    expect(
      module.contains("Function(\"holdHomeTerminalConfirmation\")"),
      "the iOS module must expose the hold JavaScript already calls")
    expect(
      module.contains("HomeTerminalView.holdConfirmation(owner: owner, token: token, held: held)"),
      "the module function must reach the exact owner's view")
  }

  private static func expect(_ condition: Bool, _ message: String) {
    precondition(condition, message)
  }

  private static func moduleRoot() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()  // tests
      .deletingLastPathComponent()  // appshare-mirror
  }

  private static func source(_ relative: String) -> String {
    let url = moduleRoot().appendingPathComponent(relative)
    guard let text = try? String(contentsOf: url, encoding: .utf8) else {
      preconditionFailure("cannot read \(url.path)")
    }
    return text
  }

  /// The text from `signature` to the next member declaration.
  private static func memberBody(_ source: String, _ signature: String) -> String {
    guard let start = source.range(of: signature) else {
      preconditionFailure("missing declaration: \(signature)")
    }
    let rest = source[start.upperBound...]
    let next =
      [
        "\n  private func ", "\n  func ", "\n  private var ", "\n  private let ",
        "\n  private static func ", "\n  static func ",
      ]
      .compactMap { rest.range(of: $0)?.lowerBound }.min() ?? rest.endIndex
    return String(rest[..<next])
  }
}
