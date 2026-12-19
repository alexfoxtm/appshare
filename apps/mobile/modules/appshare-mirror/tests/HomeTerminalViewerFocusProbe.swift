import Foundation

// Offline source audit of the iOS Home Terminal viewer gate (no view, device,
// IME or socket):
//   swiftc apps/mobile/modules/appshare-mirror/ios/HomeTerminalWire.swift \
//     apps/mobile/modules/appshare-mirror/tests/HomeTerminalViewerFocusProbe.swift \
//     -o /tmp/HomeTerminalViewerFocusProbe && /tmp/HomeTerminalViewerFocusProbe
//
// The view is a UIKit/ExpoModulesCore subclass and cannot be instantiated by
// an offline swiftc probe, so its exact wiring is audited in the source:
//
// - a viewer return restores the editor but never raises the IME: a mask hides
//   the IME by gating the viewer, and that hide clears the mask, so refocusing
//   would reopen the keyboard and mask again forever;
// - viewer loss drops the responder, so no hidden input keeps the IME up;
// - the explicit keyboard key still focuses, so Dismiss/reopen is preserved;
// - the ready status carries the renderer's real cell height.

@main
private struct HomeTerminalViewerFocusProbe {
  static func main() {
    // The native floor the mask budgets for, read from the shipped contract.
    precondition(HomeTerminalLimits.minRows == 2)

    let view = source("ios/HomeTerminalView.swift")
    let apply = memberBody(view, "private func applyViewerActive()")
    expect(!apply.contains("focusInput()"), "a viewer return must not raise the IME")
    expect(
      apply.contains("inputResponder.acceptsInput = accepting"),
      "a viewer return still restores the editor")
    guard let gap = apply.range(of: "} else {") else {
      preconditionFailure("applyViewerActive lost its covered arm")
    }
    let covered = String(apply[gap.upperBound...])
    expect(covered.contains("resignFirstResponder()"), "viewer loss must drop the responder")
    expect(!covered.contains("acceptsInput = true"), "viewer loss must keep input off")

    let toggle = memberBody(view, "private func toggleKeyboard()")
    expect(toggle.contains("focusInput()"), "the explicit keyboard key must still focus")

    let publish = memberBody(view, "private func publishModifier()")
    expect(publish.contains("cellHeight"), "the ready status must carry the real cell height")

    let resized = memberBody(view, "private func rendererResized(cols: Int, rows: Int)")
    guard let published = resized.range(of: "publishCellHeightIfChanged()"),
      let rejected = resized.range(of: "HomeTerminalLimits.minRows")
    else {
      preconditionFailure("rendererResized lost its cell report or its fit floor")
    }
    expect(
      published.lowerBound < rejected.lowerBound,
      "a font change must republish the cell height before an unusable fit is rejected")

    let terminal = source("../t3-terminal/ios/T3TerminalView.swift")
    expect(
      terminal.contains("nativeCellHeight"),
      "the renderer must expose its measured cell height")
    // The readable text margins are the renderer's own per-side insets,
    // forwarded by the host: not a symmetric padding and not a wrapper-only offset.
    expect(
      view.contains("terminal.contentInsetLeft = CGFloat"),
      "the host must forward the leading text inset to the renderer")
    expect(
      terminal.contains("viewportLeading?.constant = max(0, contentInsetLeft)"),
      "the renderer must keep the text margin on its leading side")
    expect(
      terminal.contains("public var contentInsetLeft: CGFloat"),
      "the renderer's leading text inset must stay public for its host")
    expect(
      terminal.contains("guard oldValue != contentInsetLeft else { return }"),
      "an unchanged leading inset must not request another layout")
    expect(
      terminal.contains(
        "let viewportLeading = terminalViewport.leadingAnchor.constraint(equalTo: leadingAnchor)"),
      "the renderer must own the viewport's leading constraint for the inset")
    expect(
      terminal.contains("self.viewportLeading = viewportLeading"),
      "the renderer must retain its leading constraint")
    expect(
      view.contains(
        "terminal.contentInsetLeft = CGFloat(contentInsetLeft.isFinite ? max(0, contentInsetLeft) : 0)"
      ),
      "the host must clamp a negative or non-finite leading inset to none")
    let module = source("ios/AppShareMirrorModule.swift")
    expect(
      module.contains("Prop(\"contentInsetLeft\") { (view: HomeTerminalView, value: Double) in"),
      "the module must register the leading text inset prop")
    expect(
      module.contains("view.contentInsetLeft = value"),
      "the leading text inset prop must reach the host")
    expect(
      view.contains("terminal.contentInsetTop = CGFloat"),
      "the host must forward the top text inset to the renderer")
    expect(
      terminal.contains("viewportTop?.constant = max(0, contentInsetTop)"),
      "the renderer must keep the text margin on its top side")
    print(
      "PASS home terminal viewer focus: no auto reopen, responder dropped, explicit key kept, cell reported"
    )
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
        "\n  private static func ",
      ]
      .compactMap { rest.range(of: $0)?.lowerBound }.min() ?? rest.endIndex
    return String(rest[..<next])
  }
}
