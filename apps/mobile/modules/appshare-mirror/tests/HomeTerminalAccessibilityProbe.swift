import Foundation

// Offline probe for the iOS Home Terminal's VoiceOver policy (no view, device
// or running VoiceOver):
//   swiftc apps/mobile/modules/appshare-mirror/ios/HomeTerminalAccessibility.swift \
//     apps/mobile/modules/appshare-mirror/tests/HomeTerminalAccessibilityProbe.swift \
//     -o /tmp/HomeTerminalAccessibilityProbe && /tmp/HomeTerminalAccessibilityProbe
//
// The reported gap: VoiceOver had no element for the grid. The pure policy is
// executed here; the view's exact wiring is audited in the source, the way
// HomeTerminalViewerFocusProbe audits the viewer gate.

@main
private struct HomeTerminalAccessibilityProbe {
  static func main() {
    value()
    announcement()
    gate()
    wiring()
    print(
      "PASS home terminal VoiceOver: readable value, newest-only announcements, bounded rate, covered grid hidden"
    )
  }

  private static func value() {
    // Trailing blank rows say nothing; the newest lines are what stays.
    expect(HomeTerminalAccessibility.value(from: "one\ntwo\n\n\n") == "one\ntwo", "trailing blanks")
    let long = (1...50).map { "line \($0)" }.joined(separator: "\n")
    let capped = HomeTerminalAccessibility.value(from: long)
    expect(
      capped.split(separator: "\n").count == HomeTerminalAccessibility.valueLineLimit,
      "the value is line-capped")
    expect(capped.hasSuffix("line 50"), "the newest lines are kept")
    let wide = String(repeating: "x", count: HomeTerminalAccessibility.valueCharacterLimit + 50)
    expect(
      HomeTerminalAccessibility.value(from: wide).count
        == HomeTerminalAccessibility.valueCharacterLimit, "the value is character-capped")
  }

  private static func announcement() {
    // Nothing changed, nothing said.
    expect(HomeTerminalAccessibility.announcement(previous: "a\nb", current: "a\nb") == nil)
    // Only the new lines, never the whole screen again.
    expect(HomeTerminalAccessibility.announcement(previous: "a\nb", current: "a\nb\nc") == "c")
    // A burst keeps its newest lines, not its oldest.
    let burst = "a\n" + (1...10).map { "n\($0)" }.joined(separator: "\n")
    let announced = HomeTerminalAccessibility.announcement(previous: "a", current: burst)
    expect(
      announced?.split(separator: "\n").count == HomeTerminalAccessibility.announcementLineLimit,
      "the announcement is line-capped")
    expect(announced?.hasSuffix("n10") == true, "the newest lines are announced")
    // An in-place update (a progress line) is worth one line.
    expect(HomeTerminalAccessibility.announcement(previous: "a\n10%", current: "a\n20%") == "20%")
    // Blank-only churn is never read.
    expect(HomeTerminalAccessibility.announcement(previous: "a\n", current: "a\n\n") == nil)
    // A one-line scroll does not re-read a line that was already visible.
    expect(HomeTerminalAccessibility.announcement(previous: "x\ny", current: "y\nz") == "z")
  }

  private static func gate() {
    var gate = HomeTerminalAnnouncementGate()
    // The first screen speaks at once.
    let first = gate.offer("a", at: 100)
    expect(first.announcement == "a" && first.retryAfter == nil, "first offer")
    // Within the interval nothing is posted; the caller is told when to retry.
    let held = gate.offer("a\nb", at: 100.5)
    expect(held.announcement == nil, "a burst is held")
    expect(abs((held.retryAfter ?? 0) - 1.5) < 0.001, "retry after the interval")
    // The retry reads the latest screen, not the one that was held.
    let flushed = gate.offer("a\nb\nc", at: 102)
    expect(flushed.announcement == "b\nc", "the newest screen is announced once")
    // The same screen again says nothing, however long after.
    expect(gate.offer("a\nb\nc", at: 104).announcement == nil, "no repeat")
    // A rebase (the privacy cover) makes the hidden backlog already-read.
    gate.rebase(to: "a\nb\nc\nsecret")
    expect(gate.offer("a\nb\nc\nsecret", at: 106).announcement == nil, "backlog suppressed")
    expect(gate.offer("a\nb\nc\nsecret\nnew", at: 106).announcement == "new", "new output after")
  }

  private static func wiring() {
    let view = source("ios/HomeTerminalView.swift")
    expect(
      view.contains("accessibleGrid.accessibilityLabel = \"Terminal\""), "the element has a name")
    expect(view.contains("accessibleGrid.accessibilityHint"), "the element says how to type")
    expect(
      view.contains("guard let self, self.accessibilityExposed else { return nil }"),
      "the value refuses to answer while the grid is not exposed")
    expect(
      view.contains("accessibleGrid.activate = { [weak self] in self?.activateAccessibility() ?? false }"),
      "activation reaches the keyboard")

    let exposed = memberBody(view, "private var accessibilityExposed: Bool")
    expect(exposed.contains("viewerActive"), "a covered viewer is not read")
    expect(exposed.contains("cover.isHidden"), "the privacy cover hides the grid")
    expect(exposed.contains("suspension.isSuspended"), "a suspension hides the grid")
    expect(exposed.contains("!ended"), "an ended owner is not read")
    expect(exposed.contains("isForegroundAndKey"), "a background window is not read")
    expect(exposed.contains("!heldFocusLoss"), "a dialog-owned grid is not read")

    // The owned Leave/End dialog flips the stop off, and back on at the gain.
    let owned = section(view, from: "if ownedConfirmation {", to: "heldFocusLoss = false")
    expect(owned.contains("updateAccessibility()"), "the dialog hides the stop")
    let regained = section(view, from: "if heldFocusLoss {", to: "mountIfPossible()")
    expect(regained.contains("updateAccessibility()"), "the dialog return restores the stop")

    let update = memberBody(view, "private func updateAccessibility()")
    expect(
      update.contains("accessibleGrid.isAccessibilityElement = exposed"),
      "the element follows exposure")
    expect(
      update.contains("accessibleGrid.accessibilityElementsHidden = !exposed"),
      "a covered grid is hidden from VoiceOver")
    expect(
      update.contains("announcementGate.rebase"), "a cover suppresses the backlog")

    let activate = memberBody(view, "private func activateAccessibility() -> Bool")
    expect(activate.contains("guard accessibilityExposed"), "a covered grid cannot be activated")
    expect(activate.contains("toggleKeyboard()"), "activation reaches the keyboard")

    let refresh = memberBody(view, "private func refreshAccessibility()")
    expect(refresh.contains("guard accessibilityExposed"), "a covered grid is never announced")
    expect(refresh.contains("UIAccessibility.isVoiceOverRunning"), "nothing is read with VoiceOver off")
    expect(
      refresh.contains("UIAccessibility.post(notification: .announcement"),
      "new output is announced through VoiceOver")

    let note = memberBody(view, "private func noteAccessibilityOutput()")
    expect(note.contains("UIAccessibility.isVoiceOverRunning"), "output is ignored with VoiceOver off")
    expect(note.contains("accessibilityExposed"), "covered output is never queued")

    let terminal = source("../t3-terminal/ios/T3TerminalView.swift")
    expect(
      terminal.contains("public func nativeAccessibilityText() -> String?"),
      "the renderer exposes its visible lines")
    expect(
      terminal.contains("return terminalViewport.viewportText()"),
      "the exposed text is the real viewport")
  }

  private static func expect(_ condition: Bool, _ message: @autoclosure () -> String = "") {
    precondition(condition, message())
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

  /// The text between two markers, for a branch that has no declaration of its own.
  private static func section(_ source: String, from start: String, to end: String) -> String {
    guard let startRange = source.range(of: start),
      let endRange = source.range(of: end, range: startRange.upperBound..<source.endIndex)
    else { preconditionFailure("missing section: \(start) ... \(end)") }
    return String(source[startRange.upperBound..<endRange.lowerBound])
  }
}
