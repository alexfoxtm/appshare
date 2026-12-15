import AppKit

// The production truncation (`AppShareNativePopUpButton.displayTitle`) against
// the system font's real metrics. Prints FAIL lines; exits nonzero on any miss.
var failures = 0
func check(_ name: String, _ cond: Bool, _ detail: String = "") {
    if cond { return }
    print("FAIL \(name)\(detail.isEmpty ? "" : " " + detail)")
    failures += 1
}

func width(_ s: String, _ font: NSFont) -> CGFloat {
    (s as NSString).size(withAttributes: [.font: font]).width
}

let font = NSFont.systemFont(ofSize: NSFont.systemFontSize(for: .regular))
let long = "Mail — Inbox (1,204 messages) — draft reply to design review"
let exact = width(long, font)

// A title with room to spare comes back untouched.
check("fits-unchanged",
      AppShareNativePopUpButton.displayTitle(long, font: font, width: exact + 200) == long)
// So does one that fits exactly.
check("exact-boundary",
      AppShareNativePopUpButton.displayTitle(long, font: font, width: exact) == long)

// A title without room is shortened in the middle, never at the end.
let narrow: CGFloat = 120
let short = AppShareNativePopUpButton.displayTitle(long, font: font, width: narrow)
check("narrow-shorter", short.count < long.count, "got \(short)")
check("narrow-ellipsis", short.contains("…"), "got \(short)")
check("narrow-fits", width(short, font) <= narrow + 0.5, "got \(short)")
let parts = short.split(separator: "…")
check("narrow-middle", parts.count == 2 && !parts[0].isEmpty && !parts[1].isEmpty
    && long.hasPrefix(String(parts[0])) && long.hasSuffix(String(parts[1])), "got \(short)")

// Less room never shows more text.
let narrower = AppShareNativePopUpButton.displayTitle(long, font: font, width: 60)
check("narrow-monotonic", narrower.count <= short.count, "got \(narrower) vs \(short)")

// Degenerate titles are left alone, even with no room at all.
check("single-char", AppShareNativePopUpButton.displayTitle("W", font: font, width: 1) == "W")
check("empty", AppShareNativePopUpButton.displayTitle("", font: font, width: 0) == "")

if failures == 0 { print("popup-truncation: all checks passed") }
exit(failures == 0 ? 0 : 1)
