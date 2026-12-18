// The hardware-encoder hang's software fallback in a single-window share and a Full Screen Mirror:
//
//   Tests/checks/encoder-hang-fallback/run.sh
//
// StreamCoordinator.encoderHung is read as text: the whole host cannot be started here. The
// fallback must be entered, under its own guard, before either mode resets its session, so the
// next pick in that mode starts on the software encoder. Both early returns stay as they were,
// and a software encoder's own hang still never enters the fallback.
import Foundation

var cases = 0, failures = 0
func check(_ ok: Bool, _ what: String) {
    cases += 1
    print((ok ? "ok   " : "FAIL ") + what)
    if !ok { failures += 1 }
}

let environment = ProcessInfo.processInfo.environment
let root = environment["CHECK_ROOT"].map { URL(fileURLWithPath: $0) }
    ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let sourceURL = environment["ENCODER_HANG_SOURCE"].map { URL(fileURLWithPath: $0) }
    ?? root.appendingPathComponent("Sources/SillHost/StreamCoordinator.swift")
let coordinator = (try? String(contentsOf: sourceURL, encoding: .utf8)) ?? ""
check(!coordinator.isEmpty, "StreamCoordinator.swift is read (\(sourceURL.path))")

/// The text between the braces after `signature`, matched by depth.
func block(after signature: String, in text: String) -> String? {
    var marker = signature
    while marker.hasSuffix(" ") { marker.removeLast() }
    if marker.hasSuffix("{") { marker.removeLast() }
    guard let sig = text.range(of: marker),
          let open = text.range(of: "{", range: sig.upperBound..<text.endIndex) else { return nil }
    var depth = 0
    var i = open.lowerBound
    while i < text.endIndex {
        if text[i] == "{" { depth += 1 }
        if text[i] == "}" {
            depth -= 1
            if depth == 0 { return String(text[open.upperBound..<i]) }
        }
        i = text.index(after: i)
    }
    return nil
}

let signature = "private func encoderHung(_ enc: HEVCEncoder, attempt: Int = 0) async"
let hung = block(after: signature, in: coordinator)
check(hung != nil, "encoderHung is found")
let body = hung ?? ""

let fallbackGuard = "if !enc.software, !useSoftwareEncoder, enc.serial > returnSerial {"
let fallbackCall = "enterSoftwareFallback(afterHang: true)"
let singleCondition = "if let share = scopedShare, share.publication.singleWindowID != nil, enc === encoder {"
let singleReset = "resetViewerMode(share.publication.recipient)"
let mirrorCondition = "if let mirror = mirrorCapture, enc === encoder {"
let mirrorReset = "resetViewerMode(mirror.recipient, note: \"The video encoder stopped. Choose Full Screen Mirror to try again.\")"
let mirrorRepublish = "republishPickers()"

// The guard is the one the launch probe and the rest of encoderHung use: a hardware encoder, not
// already on software, and newer than the last return to the hardware (a stale report is ignored).
check(body.contains(fallbackGuard),
      "the fallback keeps its guard: hardware, not already software, newer than the last return")
check(body.components(separatedBy: fallbackCall).count == 2,
      "a hang enters the software fallback exactly once, as a hang")

func at(_ needle: String) -> String.Index? { body.range(of: needle)?.lowerBound }
let fallbackAt = at(fallbackCall)
let singleAt = at(singleCondition)
let mirrorAt = at(mirrorCondition)
check(fallbackAt != nil && singleAt != nil && mirrorAt != nil,
      "the fallback and both early-return branches are found")
if let fallbackAt, let singleAt, let mirrorAt {
    check(fallbackAt < singleAt, "the fallback is entered before the single-window session is reset")
    check(fallbackAt < mirrorAt, "the fallback is entered before the Full Screen Mirror session is reset")
    check(singleAt < mirrorAt, "the single-window branch stays before the Mirror branch")
}

// Both early returns still end their session exactly as before.
let singleBlock = block(after: singleCondition, in: body) ?? ""
check(singleBlock.contains(singleReset), "the single-window branch resets its viewer mode")
check(singleBlock.contains("return"), "the single-window branch still returns")
let mirrorBlock = block(after: mirrorCondition, in: body) ?? ""
check(mirrorBlock.contains(mirrorReset), "the Mirror branch resets its viewer mode with the retry note")
check(mirrorBlock.contains(mirrorRepublish), "the Mirror branch republishes the pickers")
check(mirrorBlock.contains("return"), "the Mirror branch still returns")

print("encoder-hang-fallback: \(cases - failures) of \(cases) checks passed")
exit(failures == 0 ? 0 : 1)
