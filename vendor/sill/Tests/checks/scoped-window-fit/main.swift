// ScopedWindowFit (Sources/SillHost/ScopedWindowFit.swift): the one Mac-point size a scoped share
// asks of the shared window. A tablet-class area (600 points wide up to the 1024-point floor) is
// widened at the same aspect when desktop layout is on, then shrunk whole into the display's visible
// frame. A phone or cover, a resolved terminal session, and desktop layout off stay 1:1. The host
// compares the live window, logs "asked" and records the restore against this size.
// Compiled as one module (run.sh, module.py) with ScopedWindowFit.swift, CaptureScale.swift,
// Viewport.swift and StreamMessage.swift.
import CoreGraphics
import Foundation

var failures = 0, checks = 0
func check(_ ok: Bool, _ what: @autoclosure () -> String) {
    checks += 1
    if ok { print("ok   \(what())") } else { failures += 1; print("FAIL \(what())") }
}

func area(_ w: Double, _ h: Double) -> CGSize { CGSize(width: w, height: h) }
func fit(_ w: Double, _ h: Double, _ on: CGSize, terminal: Bool = false, scale: Double? = nil,
         desktop: Bool = true) -> CGSize? {
    ScopedWindowFit.size(for: Viewport(width: w, height: h, scale: scale, fitSharedWindow: true),
                         within: on, terminalSession: terminal, desktopLayout: desktop)
}
func plain(_ w: Double, _ h: Double, _ on: CGSize) -> CGSize? {
    ViewportBounds.sharedWindowSize(Viewport(width: w, height: h, scale: nil, fitSharedWindow: true), within: on)
}
func text(_ s: CGSize?) -> String {
    guard let s else { return "nil" }
    return "\(s.width)×\(s.height)"
}
func pixels(_ s: CGSize, knob: CGFloat = 2, display: CGFloat = 2) -> (width: Int, height: Int) {
    CaptureScale.windowSize(s, knob: knob, displayScale: display)
}

let fold = (w: 752.0, h: 718.0)          // Galaxy Fold inner screen, from the host log
let cover = (w: 360.0, h: 736.0)         // Galaxy Fold cover, folded
let ipad = (w: 1376.0, h: 944.0)         // iPad 13", fitted as asked
let phone = (w: 390.0, h: 844.0)         // a portrait phone-sized area
let roomy = area(2560, 1600)             // a display that holds the widened Fold and the iPad
let tall = area(2560, 2400)              // tall enough that a phone is not capped
let laptop = area(1512, 944)             // a MacBook's visible frame under the menu bar

let foldOnRoomy = fit(fold.w, fold.h, roomy)
check(foldOnRoomy == CGSize(width: 1024, height: 977),
      "Fold 752×718 on a display that holds it: 1024×977, the floor at the same aspect (got \(text(foldOnRoomy)))")
check(ScopedWindowFit.minimumLayoutWidth == 1024, "the layout floor is 1024 points")

let foldPixels = pixels(foldOnRoomy ?? .zero)
check(foldPixels == (2048, 1954),
      "that window at 2× is 2048×1954 through CaptureScale (got \(foldPixels.width)×\(foldPixels.height))")
let ipadPixels = pixels(CGSize(width: ipad.w, height: ipad.h))
check(foldPixels.width * foldPixels.height < ipadPixels.width * ipadPixels.height,
      "the widened Fold is fewer pixels than the iPad at the same 2× (\(foldPixels.width * foldPixels.height) vs \(ipadPixels.width * ipadPixels.height)), inside the bitrate knob's existing frame")
let roomyPixels = pixels(roomy)
check(foldPixels.width <= roomyPixels.width && foldPixels.height <= roomyPixels.height
      && foldPixels.width <= 8192 && foldPixels.height <= 8192,
      "the capture stays inside the visible frame's own capture and the 8192-pixel ceiling")

let ipadOnRoomy = fit(ipad.w, ipad.h, roomy, scale: 1.5)
check(ipadOnRoomy == CGSize(width: 1376, height: 944),
      "iPad 1376×944 is unchanged, text scale ignored (got \(text(ipadOnRoomy)))")
check(fit(1024, 768, roomy) == CGSize(width: 1024, height: 768),
      "an area already at the floor is unchanged")
check(fit(1023, 768, roomy) == CGSize(width: 1024, height: 768),
      "one point under the floor is raised to it (got \(text(fit(1023, 768, roomy))))")

let phoneOnTall = fit(phone.w, phone.h, tall)
check(phoneOnTall == CGSize(width: 390, height: 844),
      "portrait 390×844 stays 1:1: widening a phone only shrinks the text (got \(text(phoneOnTall)))")
let coverOnRoomy = fit(cover.w, cover.h, roomy)
check(coverOnRoomy == CGSize(width: 360, height: 736),
      "a folded cover at 360×736 stays 1:1 (got \(text(coverOnRoomy)))")
check(fit(599, 800, roomy) == CGSize(width: 599, height: 800),
      "599 points stays 1:1, under the tablet band (got \(text(fit(599, 800, roomy))))")
check(fit(600, 800, roomy) == CGSize(width: 1024, height: 1365),
      "600 points takes the floor: 1024×1365 (got \(text(fit(600, 800, roomy))))")
let unfolded = fit(fold.w, fold.h, roomy)
let folded = fit(cover.w, cover.h, roomy)
let unfoldedAgain = fit(fold.w, fold.h, roomy)
check(unfolded == CGSize(width: 1024, height: 977) && folded == CGSize(width: 360, height: 736)
      && unfoldedAgain == unfolded,
      "fold, cover, fold again: the inner screen takes the floor once each time it is open, the cover stays 1:1")
check(fit(fold.w, fold.h, roomy, desktop: false) == CGSize(width: 752, height: 718)
      && fit(600, 800, roomy, desktop: false) == CGSize(width: 600, height: 800),
      "desktop layout off is today's 1:1 fit")

let foldTerminal = fit(fold.w, fold.h, roomy, terminal: true)
check(foldTerminal == CGSize(width: 752, height: 718),
      "a terminal session keeps the Fold's own area (got \(text(foldTerminal)))")
let keyboard = fit(752, 400, roomy, terminal: true)
check(keyboard == CGSize(width: 752, height: 400),
      "a terminal's shorter keyboard area stays 1:1 (got \(text(keyboard)))")
check(fit(752, 400, roomy) == CGSize(width: 1024, height: 544),
      "the same shorter area without a terminal session takes the floor (got \(text(fit(752, 400, roomy))))")

let foldOnLaptop = fit(fold.w, fold.h, laptop)
check(foldOnLaptop == CGSize(width: 988, height: 944),
      "Fold on a 1512×944 visible frame: 988×944, the largest same aspect that fits (got \(text(foldOnLaptop)))")
let phoneOnLaptop = fit(phone.w, phone.h, laptop)
check(phoneOnLaptop == CGSize(width: 390, height: 844),
      "portrait on that frame stays 390×844 (got \(text(phoneOnLaptop)))")
check(fit(cover.w, cover.h, laptop) == CGSize(width: 360, height: 736),
      "a cover on that frame stays 360×736 (got \(text(fit(cover.w, cover.h, laptop))))")
check(fit(1366, 1004, laptop, scale: 1.5) == plain(1366, 1004, laptop)
      && fit(1366, 1004, laptop) == CGSize(width: 1284, height: 944),
      "an area already wider than the floor still shrinks to the frame as the 1:1 fit does, 1284×944")

check(fit(fold.w, fold.h, roomy) == fit(fold.w, fold.h, roomy),
      "the same area asks the same size, so a repeated viewport does not ask for a new fit")
check(fit(882, 344, roomy, terminal: true) == plain(882, 344, roomy),
      "a terminal session is the 1:1 fit, including one the display holds as it is")

func asked(_ w: Double, _ h: Double, _ fitFlag: Bool?) -> CGSize? {
    ScopedWindowFit.size(for: Viewport(width: w, height: h, scale: nil, fitSharedWindow: fitFlag),
                         within: roomy, terminalSession: false)
}
check(asked(fold.w, fold.h, nil) == nil && asked(fold.w, fold.h, false) == nil,
      "no fitSharedWindow, or false: nothing asked")
check(asked(0, 718, true) == nil && asked(1e300, 718, true) == nil && asked(Double.nan, 718, true) == nil,
      "a side outside 1…16384: nothing asked")
check(fit(fold.w, fold.h, .zero) == nil
      && fit(fold.w, fold.h, CGSize(width: CGFloat.infinity, height: 900)) == nil,
      "no visible area: nothing asked")

let skinny = fit(1, 16384, laptop)
check(skinny == CGSize(width: 1, height: 944),
      "the most lopsided area a host takes stays 1:1, then the display caps it (got \(text(skinny)))")

// The host compares the live window with this size through WindowRestore.same, two points on
// either axis. 1022 and 1023 against a 1024-wide target are inside that tolerance, so the host
// does not write them. That decision lives in the coordinator, beside every other fit.
let held = CGSize(width: 1024, height: 977)
let capped = CGSize(width: 988, height: 944)
let note = ScopedWindowFit.note(fitted: held, asked: held, viewport: CGSize(width: fold.w, height: fold.h),
                                desktopLayout: true)
check(note == "Fitted the shared window to 1024×977 pt (asked 1024×977 for a 752×718 area, desktop layout ×1.36)",
      "the fit line names the effective scale (got \(note))")
let cappedNote = ScopedWindowFit.note(fitted: capped, asked: capped, viewport: CGSize(width: fold.w, height: fold.h),
                                      desktopLayout: true)
check(cappedNote == "Fitted the shared window to 988×944 pt (asked 988×944 for a 752×718 area, desktop layout ×1.31)",
      "a display-capped Fold logs the scale it was asked, ×1.31 (got \(cappedNote))")
let offNote = ScopedWindowFit.note(fitted: CGSize(width: 752, height: 718), asked: CGSize(width: 752, height: 718),
                                   viewport: CGSize(width: 752, height: 718), desktopLayout: false)
check(offNote == "Fitted the shared window to 752×718 pt (asked 752×718 for a 752×718 area, desktop layout off)",
      "desktop layout off is named in the line (got \(offNote))")
check(ScopedWindowFit.scaleText(1024.0 / 752.0) == "1.36", "the scale is two digits and a point, 1024/752 → 1.36")

var seed: UInt64 = 0x5eed
func next() -> UInt64 { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return seed }
func unit() -> Double { Double(next() % 10_000) / 10_000 }
var wrongNil = 0, wrongOneToOne = 0, outside = 0, underFloor = 0, captureOver = 0
let hostile: [Double] = [0, -1, 1, 360, 390, 599, 600, 752, 1023, 1024, 1376, 16384, 16385, 1e300, .nan, .infinity, 0.5, 390.5]
for _ in 0..<20_000 {
    let terminal = next() % 5 == 0
    let desktop = next() % 4 != 0
    let w: Double = next() % 8 == 0 ? hostile[Int(next() % UInt64(hostile.count))] : 1 + unit() * 4000
    let h: Double = next() % 8 == 0 ? hostile[Int(next() % UInt64(hostile.count))] : 1 + unit() * 4000
    let aw: Double = next() % 11 == 0 ? hostile[Int(next() % UInt64(hostile.count))] : 64 + unit() * 3000
    let ah: Double = next() % 11 == 0 ? hostile[Int(next() % UInt64(hostile.count))] : 64 + unit() * 2000
    let on = area(aw, ah)
    let got = fit(w, h, on, terminal: terminal, desktop: desktop)
    let raw = plain(w, h, on)
    if (got == nil) != (raw == nil) { wrongNil += 1 }
    let band = desktop && !terminal && w >= ScopedWindowFit.tabletMinimumWidth && w < ScopedWindowFit.minimumLayoutWidth
    if !band, got != raw { wrongOneToOne += 1 }
    guard let got, let raw else { continue }
    if got.width < 1 || got.height < 1 || got.width > on.width + 0.001 || got.height > on.height + 0.001 { outside += 1 }
    // A point of room, so the down-rounding of a shrink that is only just under 1 cannot
    // drop a held floor to 1023 and look like a miss.
    let holdsFloor = band && on.width >= ScopedWindowFit.minimumLayoutWidth + 1
        && on.height >= h * ScopedWindowFit.minimumLayoutWidth / w + 1
    if holdsFloor && abs(got.width - ScopedWindowFit.minimumLayoutWidth) > 0.001 { underFloor += 1 }
    // CaptureScale turns points into an Int. A hostile area of 1e300 is a finite size the fit
    // may accept and then shrink nothing (the window is already inside it); asking that area's
    // own pixel size is the trap the viewport bound exists to avoid. Real displays are far smaller.
    if on.width <= 8192, on.height <= 8192 {
        let frame = pixels(on)
        let asked = pixels(got)
        if asked.width > frame.width || asked.height > frame.height { captureOver += 1 }
    }
}
check(wrongNil == 0 && wrongOneToOne == 0 && outside == 0 && underFloor == 0 && captureOver == 0,
      "20,000 random areas: nil with the 1:1 fit, a phone, a terminal, a wide area and desktop layout off equal to it, a held floor kept, nothing outside the frame, capture inside the frame's (\(wrongNil), \(wrongOneToOne), \(outside), \(underFloor), \(captureOver))")

print("\(checks) checks, \(failures) failed")
exit(failures == 0 ? 0 : 1)
