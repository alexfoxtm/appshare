// ScopedWindowFit (Sources/SillHost/ScopedWindowFit.swift): the host asks the shared window for
// no size. `size` returns nil for every viewport, display, terminal session and desktop layout,
// so the host writes no position and no size. The window the person left stays, including one a
// previous fit already recorded. `raisesToFloor`, `note` and `scaleText` still describe that
// recorded fit. They are not asked of a window. A size that returns a rectangle again fails.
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

/// What the host does with one answer, without compiling the coordinator. Nil writes nothing:
/// the live window stays. A rectangle is the size that would be written.
func windowAfterFit(asked: CGSize?, live: CGSize) -> (writes: Bool, size: CGSize) {
    if let asked { return (true, asked) }
    return (false, live)
}

let left = [CGSize(width: 1280, height: 800), CGSize(width: 900, height: 700)]
func expectLeft(_ asked: CGSize?, _ what: String) {
    let ok = left.allSatisfy { live in
        let decision = windowAfterFit(asked: asked, live: live)
        return asked == nil && decision.writes == false && decision.size == live
    }
    check(ok, "\(what) (asked \(text(asked)))")
}

let fold = (w: 752.0, h: 718.0)          // Galaxy Fold inner screen, from the host log
let cover = (w: 360.0, h: 736.0)         // Galaxy Fold cover, folded
let ipad = (w: 1376.0, h: 944.0)         // iPad 13", fitted as asked
let phone = (w: 390.0, h: 844.0)         // a portrait phone-sized area
let roomy = area(2560, 1600)             // a display that holds the widened Fold and the iPad
let tall = area(2560, 2400)              // tall enough that a phone is not capped
let laptop = area(1512, 944)             // a MacBook's visible frame under the menu bar

check(ScopedWindowFit.minimumLayoutWidth == 1024, "the layout floor constant is 1024 points")
check(ScopedWindowFit.tabletMinimumWidth == 600, "the tablet band still starts at 600 points")

expectLeft(fit(fold.w, fold.h, roomy),
           "Fold 752×718 on a display that holds it asks for nothing, not 1024×977")
expectLeft(fit(ipad.w, ipad.h, roomy, scale: 1.5),
           "iPad 1376×944 asks for nothing, text scale ignored")
expectLeft(fit(1024, 768, roomy), "an area already at the floor asks for nothing")
expectLeft(fit(1023, 768, roomy), "one point under the floor asks for nothing, not 1024×768")
expectLeft(fit(phone.w, phone.h, tall), "portrait 390×844 asks for nothing")
expectLeft(fit(cover.w, cover.h, roomy), "a folded cover at 360×736 asks for nothing")
expectLeft(fit(599, 800, roomy), "599 points asks for nothing")
expectLeft(fit(600, 800, roomy), "600 points asks for nothing, not 1024×1365")
expectLeft(fit(fold.w, fold.h, roomy, desktop: false), "desktop layout off asks for nothing")
expectLeft(fit(600, 800, roomy, desktop: false), "desktop layout off at 600 asks for nothing")
expectLeft(fit(fold.w, fold.h, roomy, terminal: true), "a terminal session asks for nothing")
expectLeft(fit(752, 400, roomy, terminal: true), "a terminal's shorter keyboard area asks for nothing")
expectLeft(fit(752, 400, roomy), "the same shorter area without a terminal session asks for nothing")
expectLeft(fit(fold.w, fold.h, laptop), "Fold on a 1512×944 visible frame asks for nothing, not 988×944")
expectLeft(fit(phone.w, phone.h, laptop), "portrait on that frame asks for nothing")
expectLeft(fit(cover.w, cover.h, laptop), "a cover on that frame asks for nothing")
expectLeft(fit(1366, 1004, laptop, scale: 1.5), "an area wider than the floor asks for nothing, not 1284×944")
expectLeft(fit(882, 344, roomy, terminal: true), "a terminal session the display holds asks for nothing")
expectLeft(fit(1, 16384, laptop), "the most lopsided area a host takes asks for nothing, not a capped 1×944")

func asked(_ w: Double, _ h: Double, _ fitFlag: Bool?) -> CGSize? {
    ScopedWindowFit.size(for: Viewport(width: w, height: h, scale: nil, fitSharedWindow: fitFlag),
                         within: roomy, terminalSession: false)
}
expectLeft(asked(fold.w, fold.h, nil), "no fitSharedWindow: nothing asked")
expectLeft(asked(fold.w, fold.h, false), "fitSharedWindow false: nothing asked")
expectLeft(asked(0, 718, true), "a side of 0: nothing asked")
expectLeft(asked(1e300, 718, true), "a side past 16384: nothing asked")
expectLeft(asked(Double.nan, 718, true), "a NaN side: nothing asked")
expectLeft(fit(fold.w, fold.h, .zero), "no visible area: nothing asked")
expectLeft(fit(fold.w, fold.h, CGSize(width: CGFloat.infinity, height: 900)),
           "an infinite visible area: nothing asked")

// The band is still the old rule, and size still ignores it. A mutant that applies the band
// again returns a rectangle and fails the leave-it checks above. A mutant that moves the band
// fails these.
check(ScopedWindowFit.raisesToFloor(width: 752, desktopLayout: true, terminalSession: false),
      "a Fold width is still the old floor band")
check(!ScopedWindowFit.raisesToFloor(width: 752, desktopLayout: false, terminalSession: false),
      "desktop layout off is not the floor band")
check(!ScopedWindowFit.raisesToFloor(width: 752, desktopLayout: true, terminalSession: true),
      "a terminal session is not the floor band")
check(!ScopedWindowFit.raisesToFloor(width: 390, desktopLayout: true, terminalSession: false)
      && !ScopedWindowFit.raisesToFloor(width: 360, desktopLayout: true, terminalSession: false)
      && !ScopedWindowFit.raisesToFloor(width: 599, desktopLayout: true, terminalSession: false),
      "a phone, a cover and 599 stay under the tablet band")
check(ScopedWindowFit.raisesToFloor(width: 600, desktopLayout: true, terminalSession: false)
      && ScopedWindowFit.raisesToFloor(width: 1023, desktopLayout: true, terminalSession: false),
      "600 and 1023 are the floor band")
check(!ScopedWindowFit.raisesToFloor(width: 1024, desktopLayout: true, terminalSession: false),
      "1024 is already at the floor, so the band does not include it")
check(ScopedWindowFit.raisesToFloor(width: 752, desktopLayout: true, terminalSession: false)
      && fit(fold.w, fold.h, roomy) == nil,
      "the floor band is recorded, and the host still leaves the window alone")

// A fit already written is still described. The host does not ask the window for that size.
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
check(ScopedWindowFit.scaleText(1.05) == "1.05", "a scale under 10 keeps its leading zero (got \(ScopedWindowFit.scaleText(1.05)))")
check(ScopedWindowFit.scaleText(1.009) == "1.01", "the scale rounds to the nearest hundredth (got \(ScopedWindowFit.scaleText(1.009)))")
check(ScopedWindowFit.scaleText(.nan) == "0.00" && ScopedWindowFit.scaleText(-1) == "0.00",
      "a NaN or a negative scale prints 0.00")

var seed: UInt64 = 0x5eed
func next() -> UInt64 { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return seed }
func unit() -> Double { Double(next() % 10_000) / 10_000 }
var rectangles = 0, oneToOne = 0, moved = 0, oldFit = 0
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
    if raw != nil { oldFit += 1 }
    if got != nil { rectangles += 1 }
    if let got, let raw, got == raw { oneToOne += 1 }
    let live = area(1280, 800)
    let decision = windowAfterFit(asked: got, live: live)
    if decision.writes || decision.size != live { moved += 1 }
}
check(rectangles == 0 && oneToOne == 0 && moved == 0 && oldFit > 0,
      "20,000 random areas: size is nil where the 1:1 fit would still return a window, and the host leaves 1280×800 (\(rectangles) rectangles, \(oneToOne) matched 1:1, \(moved) moved, \(oldFit) old fits)")

print("\(checks) checks, \(failures) failed")
exit(failures == 0 ? 0 : 1)
