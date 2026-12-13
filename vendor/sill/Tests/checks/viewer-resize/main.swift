// ViewerResizePolicy: one shared app can keep its window size. The default still lets the host
// match the viewer. Another app still takes that size. WindowSizer asks before either size write,
// and VirtualStage uses the same answer for the stage fit. The stage move still stops when the
// placement no longer owns the write. The host sets the one app with the `keepWindowSizeApp` default.
//   swiftc -O Sources/SillHost/ViewerResizePolicy.swift Tests/checks/viewer-resize/main.swift -o .build/checks/viewer-resize/check
import Foundation

var fails = 0, passes = 0
func check(_ name: String, _ ok: Bool) {
    if ok { passes += 1; print("ok   \(name)") } else { fails += 1; print("FAIL \(name)") }
}

func hostWritesViewerSize(fit: Bool, bundleID: String?) -> Bool {
    fit && ViewerResizePolicy.allowsViewerResize(bundleID: bundleID)
}

func slice(_ text: String, from start: String, to end: String) -> String? {
    guard let a = text.range(of: start), let b = text.range(of: end, range: a.upperBound..<text.endIndex) else { return nil }
    return String(text[a.lowerBound..<b.lowerBound])
}

func ordered(_ text: String?, _ parts: [String]) -> Bool {
    guard var rest = text else { return false }
    for part in parts {
        guard let range = rest.range(of: part) else { return false }
        rest = String(rest[range.upperBound...])
    }
    return true
}

let safari = "com.apple.Safari"
let notes = "com.apple.Notes"
let mail = "com.apple.mail"
let textEdit = "com.apple.TextEdit"

// The host's input: run.sh launches this binary as the host is launched, with no key, a blank
// `-keepWindowSizeApp`, and `-keepWindowSizeApp com.apple.TextEdit`. The policy's first answer
// comes from that launch, before any setter runs.
let args = CommandLine.arguments
let launched: String? = args.firstIndex(of: "-\(ViewerResizePolicy.defaultsKey)").flatMap { i in
    i + 1 < args.count ? args[i + 1].trimmingCharacters(in: .whitespacesAndNewlines) : nil
}.flatMap { $0.isEmpty ? nil : $0 }
if let launched {
    check("the launch key opts \(launched) out and other apps keep today's sizing",
          ViewerResizePolicy.optedOutBundleID == launched
            && ViewerResizePolicy.launchOptOut(from: .standard) == launched
            && !ViewerResizePolicy.allowsViewerResize(bundleID: launched)
            && !hostWritesViewerSize(fit: true, bundleID: launched)
            && hostWritesViewerSize(fit: true, bundleID: safari)
            && hostWritesViewerSize(fit: true, bundleID: nil))
} else {
    check("with no launch key or a blank one, every app takes the viewer's size",
          ViewerResizePolicy.optedOutBundleID == nil
            && ViewerResizePolicy.launchOptOut(from: .standard) == nil
            && hostWritesViewerSize(fit: true, bundleID: textEdit)
            && hostWritesViewerSize(fit: true, bundleID: safari))
}

ViewerResizePolicy.clear()
check("the default lets every app take the viewer's size",
      ViewerResizePolicy.optedOutBundleID == nil
        && ViewerResizePolicy.allowsViewerResize(bundleID: safari)
        && ViewerResizePolicy.allowsViewerResize(bundleID: notes)
        && ViewerResizePolicy.allowsViewerResize(bundleID: nil)
        && hostWritesViewerSize(fit: true, bundleID: safari)
        && hostWritesViewerSize(fit: true, bundleID: notes))
check("fit already off writes no size",
      !hostWritesViewerSize(fit: false, bundleID: safari) && !hostWritesViewerSize(fit: false, bundleID: nil))

ViewerResizePolicy.optOut(bundleID: safari)
check("one app opts out and the others keep today's sizing",
      ViewerResizePolicy.optedOutBundleID == safari
        && !ViewerResizePolicy.allowsViewerResize(bundleID: safari)
        && ViewerResizePolicy.allowsViewerResize(bundleID: notes)
        && ViewerResizePolicy.allowsViewerResize(bundleID: mail)
        && ViewerResizePolicy.allowsViewerResize(bundleID: nil)
        && ViewerResizePolicy.allowsViewerResize(bundleID: "")
        && ViewerResizePolicy.allowsViewerResize(bundleID: "  ")
        && !hostWritesViewerSize(fit: true, bundleID: safari)
        && hostWritesViewerSize(fit: true, bundleID: notes)
        && !hostWritesViewerSize(fit: false, bundleID: notes))
check("spaces around the opted-out identifier still match it",
      !ViewerResizePolicy.allowsViewerResize(bundleID: "  \(safari)  "))

ViewerResizePolicy.optOut(bundleID: "  \(notes)  ")
check("a later opt-out replaces the first, so only one app is skipped",
      ViewerResizePolicy.optedOutBundleID == notes
        && ViewerResizePolicy.allowsViewerResize(bundleID: safari)
        && !ViewerResizePolicy.allowsViewerResize(bundleID: notes)
        && hostWritesViewerSize(fit: true, bundleID: safari)
        && !hostWritesViewerSize(fit: true, bundleID: notes))

ViewerResizePolicy.optOut(bundleID: " \n\t ")
check("a blank opt-out clears it and restores today's sizing",
      ViewerResizePolicy.optedOutBundleID == nil
        && ViewerResizePolicy.allowsViewerResize(bundleID: notes)
        && hostWritesViewerSize(fit: true, bundleID: safari))

ViewerResizePolicy.optOut(bundleID: mail)
ViewerResizePolicy.clear()
check("clear restores today's sizing after an opt-out",
      ViewerResizePolicy.optedOutBundleID == nil
        && hostWritesViewerSize(fit: true, bundleID: mail)
        && hostWritesViewerSize(fit: true, bundleID: safari))

let sizer = (try? String(contentsOfFile: "Sources/SillHost/WindowSizer.swift", encoding: .utf8)) ?? ""
let stage = (try? String(contentsOfFile: "Sources/SillHost/VirtualStage.swift", encoding: .utf8)) ?? ""
let resize = slice(sizer, from: "func resize(window: SCWindow, to size: CGSize)", to: "return fit(ax, of: window, to: size)")
let fit = slice(sizer, from: "func fit(_ ax: AXUIElement, of window: SCWindow", to: "WindowRestore.fit(")
let move = slice(sizer, from: "func move(_ p: Placement, to frame: CGRect", to: "func retrySize(")
check("resize and fit ask before they write a viewer size",
      ordered(resize, ["ViewerResizePolicy.allowsViewerResize(bundleID: window.owningApplication?.bundleIdentifier)",
                       "AXUIElementCreateApplication(pid)"])
        && ordered(fit, ["ViewerResizePolicy.allowsViewerResize(bundleID: window.owningApplication?.bundleIdentifier)",
                         "AXUIElementSetMessagingTimeout(ax, Self.restoreTimeout)"]))
check("the stage fit uses the same answer and still records position-only before a move",
      stage.contains("let mayFit = fit && ViewerResizePolicy.allowsViewerResize(")
        && stage.contains("bundleID: window.owningApplication?.bundleIdentifier ?? ordinaryOwner?.bundleID)")
        && ordered(slice(stage, from: "let mayFit = fit && ViewerResizePolicy.allowsViewerResize(", to: "// (6) Place the window"),
                   ["if !mayFit {", "p.positionOnly = true", "p.positionOnly = false"])
        && stage.contains("HeadlessWindowPolicy.fitMove(mayFit: mayFit, window: wanted, usable: usable.size)"))
check("the stage refit still refuses a size write after the placement is no longer owned",
      ordered(move, ["guard allowsWrite() else { return .cannotComplete }",
                     "note(Self.set(p.element, position: frame.origin))",
                     "if !positionOnly {",
                     "guard allowsWrite() else { return .cannotComplete }",
                     "note(Self.set(p.element, size: frame.size))",
                     "guard allowsWrite() else { return .cannotComplete }",
                     "note(Self.set(p.element, position: frame.origin))"])
        && sizer.contains("func retrySize(_ p: Placement, to size: CGSize)"))

print("\(passes) passed, \(fails) failed")
exit(fails == 0 ? 0 : 1)
