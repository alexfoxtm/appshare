import Foundation

typealias N = AppShareDesign.Neutral
typealias L = AppShareDesign.Layout

func lum(_ c: UInt32) -> Double {
    func ch(_ v: UInt32) -> Double {
        let s = Double(v) / 255
        return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * ch((c >> 16) & 0xFF) + 0.7152 * ch((c >> 8) & 0xFF) + 0.0722 * ch(c & 0xFF)
}
func contrast(_ a: UInt32, _ b: UInt32) -> Double {
    let (x, y) = (lum(a), lum(b))
    return (max(x, y) + 0.05) / (min(x, y) + 0.05)
}

let all = [N.canvas, N.surface, N.control, N.divider, N.supporting, N.text, N.action, N.onAction,
           AppShareDesign.State.actionPressed, AppShareDesign.State.pressOverlay]
for c in all {
    precondition((c >> 16) & 0xFF == (c >> 8) & 0xFF && (c >> 8) & 0xFF == c & 0xFF, "neutral only")
}
precondition(N.canvas == 0x000000, "OLED black canvas")
for bg in [N.canvas, N.surface, N.control] {
    precondition(contrast(N.text, bg) >= 7, "text legible")
    precondition(contrast(N.supporting, bg) >= 4.5, "supporting legible")
}
precondition(contrast(N.onAction, N.action) >= 7, "onAction legible")
precondition(contrast(N.divider, N.surface) >= 1.5, "divider visible")
let scale: [Double] = [4, 8, 12, 16, 24]
precondition([AppShareDesign.Space.xs, AppShareDesign.Space.sm, AppShareDesign.Space.md,
              AppShareDesign.Space.lg, AppShareDesign.Space.xl] == scale, "spacing scale")
for v in [L.gutter, L.iconGap, L.lineGap, L.windowPadding] { precondition(scale.contains(v), "spacing step") }
for v in [L.iconSlot, L.accessorySlot, L.textRail, L.rowMinHeight, L.controlRadius, L.cardRadius] {
    precondition(v.truncatingRemainder(dividingBy: 4) == 0, "4-point grid")
}
precondition(L.textRail == L.gutter + L.iconSlot + L.iconGap, "text rail")
precondition(AppShareDesign.MinTarget.mac >= 28 && AppShareDesign.MinTarget.ios >= 44
             && AppShareDesign.MinTarget.android >= 48, "targets")
precondition(L.rowMinHeight >= AppShareDesign.MinTarget.ios, "row fits a touch target")
print("design-tokens: OK")
