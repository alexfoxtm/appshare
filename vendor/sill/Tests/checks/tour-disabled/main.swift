// Source-text check for issue #187: disabled Take the Tour and What's New rows in Settings › About
// are muted, say why they are unavailable, and What's New is not blocked just because Take the Tour is.
import Foundation

var failures = 0
var checks = 0
func check(_ ok: Bool, _ what: @autoclosure () -> String) {
    checks += 1
    if !ok {
        failures += 1
        print("FAIL " + what())
    }
}

func read(_ path: String) -> String {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
        fatalError("could not read \(path)")
    }
    return text
}

func between(_ text: String, _ start: String, _ end: String) -> String {
    guard let a = text.range(of: start) else { return "" }
    let rest = text[a.lowerBound...]
    guard let b = rest.range(of: end) else { return String(rest) }
    return String(rest[..<b.lowerBound])
}

let settings = read("iOSClient/HostSettingsPanel.swift")
let policy = read("iOSClient/TourPolicy.swift")
let screen = read("iOSClient/StreamScreen.swift")

let about = between(settings, "private var devicePart:", "private func settingsHeading")
let tour = between(settings, "private var tour: some View", "private func tourButton")
let button = between(settings, "private func tourButton", "/// Full Screen")
let footnote = between(policy, "static func takeTourFootnote", "/// The title as VoiceOver reads it")
let block = between(policy, "enum TourBlock", "enum TourDecision")
let unavailable = between(screen, "private var tourUnavailableBlock", "private var offeredFileID")
let whatsNew = between(screen, "private var whatsNewUnavailable", "private func stepUnavailable")
let replay = between(screen, "private func replayTour(from", "private func cancelTourHandoff")
let start = between(screen, "private func startTour", "private func tourNext")

check(!about.contains(".disabled(") && about.contains("settingsHeading(\"About\")\n        tour\n        versionLine"),
      "the About group does not disable both tour rows together")
check(button.contains(".foregroundStyle(available ? Palette.accent : Palette.muted)")
      && button.contains(".disabled(!available)")
      && button.contains(".accessibilityHint(available ? hint : (unavailableReason ?? hint))"),
      "a disabled tour row is muted, disabled on its own, and gives VoiceOver the reason")
check(tour.contains("available: tourAvailable")
      && tour.contains("available: whatsNewAvailable")
      && tour.contains("unavailableReason: tourReason")
      && !about.contains(".disabled(!tourAvailable)"),
      "Take the Tour and What's New have separate availability arguments")
check(tour.contains("tourButton(TourPolicy.whatsNewTitle")
      && between(tour, "tourButton(TourPolicy.whatsNewTitle", "}").contains("available: whatsNewAvailable"),
      "What's New is not disabled just because Take the Tour is")
check(tour.contains("Footnote(text: TourPolicy.takeTourFootnote(device: device, reason: tourReason))"),
      "the shared footnote is given the unavailable reason")

check(footnote.contains("static func takeTourFootnote(device: String, reason: String? = nil) -> String {")
      && footnote.contains("if let reason { return reason }")
      && footnote.contains("Review the controls on this \\(device) or see what’s new in AppShare."),
      "the footnote can say the reason and still has its normal sentence")
check(block.contains("case locked") && block.contains("case fileTransfer")
      && block.contains("var sentence: String")
      && block.contains("The tour isn’t available while the Mac is locked.")
      && block.contains("The tour isn’t available while a file transfer from the Mac is in progress."),
      "the unavailable reason is one sentence for a locked Mac or a file transfer from the Mac")

check(screen.contains("tourReason: tourUnavailableBlock?.sentence")
      && screen.contains("whatsNewAvailable: !whatsNewUnavailable"),
      "StreamScreen passes the reason and What's New's own availability to Settings")
check(unavailable.contains("if fileReceiver.state != .idle || fileReceiver.export != nil { return .fileTransfer }")
      && unavailable.contains("if usesScopedViewer")
      && unavailable.contains("return client.macLocked || client.lockShade != nil || client.lockView ? .locked : nil"),
      "Take the Tour is blocked by a file transfer, the scoped viewer's own blocks and a locked Mac")
check(whatsNew.contains("if fileReceiver.state != .idle || fileReceiver.export != nil { return true }")
      && whatsNew.contains("if usesScopedViewer { return tourUnavailable }")
      && whatsNew.contains("return false")
      && !whatsNew.contains("client.macLocked")
      && !whatsNew.contains("client.lockShade")
      && !whatsNew.contains("client.lockView"),
      "What's New stays available while the Mac is locked and still yields to a file transfer")
check(replay.contains("guard settingsOpen, !tourOwnsInput, !stepUnavailable(step), !sessionModalOpen else { return }")
      && replay.contains("scopedTourPicture == owner, !settingsOpen, !stepUnavailable(step), !sessionModalOpen")
      && start.contains("guard let run, !runUnavailable(run), !overlayShown else { return }")
      && screen.contains("return tourOwner == scopedTourPicture && !overlayShown && !runUnavailable(tour)"),
      "the handoff, start and live screen use each row's own availability")

print("tour-disabled: \(checks - failures) of \(checks) checks passed")
exit(failures == 0 ? 0 : 1)
