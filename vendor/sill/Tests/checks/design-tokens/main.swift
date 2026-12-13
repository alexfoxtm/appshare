import Foundation

typealias D = AppShareDesign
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
func isNeutral(_ c: UInt32) -> Bool { (c >> 16) & 0xFF == (c >> 8) & 0xFF && (c >> 8) & 0xFF == c & 0xFF }

// Chroma: hue lives only in the brand and status scales. The gray scale and the v1 names stay neutral,
// so screens that still read them render exactly as before.
let gray = [D.Gray.s25, D.Gray.s50, D.Gray.s100, D.Gray.s200, D.Gray.s300, D.Gray.s400,
            D.Gray.s500, D.Gray.s600, D.Gray.s700, D.Gray.s800, D.Gray.s900, D.Gray.s950]
let v1 = [N.canvas, N.surface, N.control, N.divider, N.supporting, N.text, N.action, N.onAction,
          D.State.actionPressed, D.State.pressOverlay]
for c in gray + v1 { precondition(isNeutral(c), "neutral only outside the chroma scales") }
for c in [D.Brand.s400, D.Success.s400, D.Warning.s400, D.Error.s400] { precondition(!isNeutral(c), "chroma scales carry hue") }
for (a, b) in zip(gray, gray.dropFirst()) { precondition(lum(a) > lum(b), "gray steps darken") }

// Canvas and the v1 aliases.
precondition(N.canvas == 0x000000 && D.Bg.canvas == 0x000000, "OLED black canvas")
precondition(N.surface == D.Bg.surface && N.control == D.Bg.control && N.divider == D.Border.primary
             && N.supporting == D.Text.secondary && N.text == D.Text.primary && N.onAction == D.Text.onAction,
             "v1 names alias their v2 roles")

// Contrast floors (WCAG 2.x).
for bg in [N.canvas, N.surface, N.control] {
    precondition(contrast(N.text, bg) >= 7, "text legible")
    precondition(contrast(N.supporting, bg) >= 4.5, "supporting legible")
    precondition(contrast(D.Text.tertiary, bg) >= 4.5, "tertiary legible")
    precondition(contrast(D.Border.focus, bg) >= 3, "focus ring visible")
}
precondition(contrast(N.onAction, N.action) >= 7 && contrast(N.onAction, D.State.actionPressed) >= 7, "v1 onAction legible")
for fill in [D.Action.primary, D.Action.primaryPressed, D.Action.destructive, D.Action.destructivePressed,
             D.Success.s400, D.Warning.s400] {
    precondition(contrast(D.Text.onAction, fill) >= 7, "label on a solid fill")
}
precondition(contrast(D.Text.brand, D.Bg.canvas) >= 7 && contrast(D.Text.brand, D.Bg.surface) >= 7
             && contrast(D.Text.brand, D.Bg.control) >= 4.5, "brand text legible")
for status in [D.Text.success, D.Text.warning, D.Text.error] {
    precondition(contrast(status, D.Bg.surface) >= 4.5, "status words legible")
}
for (label, fill) in [(D.Brand.s200, D.Bg.brandSubtle), (D.Success.s200, D.Bg.successSubtle),
                      (D.Warning.s200, D.Bg.warningSubtle), (D.Error.s200, D.Bg.errorSubtle)] {
    precondition(contrast(label, fill) >= 7, "badge label on its subtle fill")
}
precondition(contrast(N.divider, N.surface) >= 1.5 && contrast(D.Border.brand, D.Bg.canvas) >= 1.5, "outlines visible")
for a in [D.Bg.scrimAlpha, D.State.pressOverlayAlpha, D.State.selectionTextAlpha, D.Border.secondaryOnVideoAlpha] {
    precondition(a > 0 && a < 1, "washes are translucent")
}

// Space, radius and geometry.
let scale: [Double] = [4, 8, 12, 16, 24, 32, 48]
precondition([D.Space.xs, D.Space.sm, D.Space.md, D.Space.lg, D.Space.xl, D.Space.xxl, D.Space.xxxl] == scale,
             "spacing scale")
for v in [L.gutter, L.iconGap, L.lineGap, L.windowPadding] { precondition(scale.contains(v), "spacing step") }
let radii = [D.Radius.xs, D.Radius.sm, D.Radius.md, D.Radius.lg, D.Radius.xl]
for (a, b) in zip(radii, radii.dropFirst()) { precondition(a < b, "radius steps grow") }
for v in radii + [L.iconSlot, L.accessorySlot, L.textRail, L.rowMinHeight, L.controlRadius, L.cardRadius] {
    precondition(v.truncatingRemainder(dividingBy: 4) == 0, "4-point grid")
}
precondition(D.Radius.full > D.Component.Button.lg, "full radius makes a capsule")
precondition(L.controlRadius == D.Radius.sm && L.cardRadius == D.Radius.md, "v1 radii are radius steps")
precondition(L.textRail == L.gutter + L.iconSlot + L.iconGap, "text rail")

// Targets and component sizes.
precondition(D.MinTarget.mac >= 28 && D.MinTarget.ios >= 44 && D.MinTarget.android >= 48, "targets")
precondition(L.rowMinHeight >= D.MinTarget.ios, "row fits a touch target")
typealias B = AppShareDesign.Component.Button
precondition(B.sm < B.md && B.md < B.lg && B.mdAndroid < B.lgAndroid, "button sizes grow")
precondition(B.md >= D.MinTarget.ios && B.mdAndroid >= Double(D.MinTarget.android), "default button is a full target")
typealias F = AppShareDesign.Component.FeaturedIcon
precondition(F.sm < F.md && F.md < F.lg && F.glyphSm < F.sm && F.glyphMd < F.md && F.glyphLg < F.lg, "featured icons")
typealias G = AppShareDesign.Component.Badge
precondition(G.sm < G.md && G.dot < G.sm && G.glyph < G.sm, "badges")
precondition(AppShareDesign.Component.CodeCell.count == 6 && AppShareDesign.Component.CodeCell.count % 2 == 0,
             "six cells in two groups")
precondition(AppShareDesign.Component.CodeCell.height >= D.MinTarget.ios, "a code cell is a full target")

// Motion and type roles.
precondition(0 < D.Motion.fast && D.Motion.fast < D.Motion.base && D.Motion.base < D.Motion.slow
             && D.Motion.slow <= 0.5, "motion durations in seconds")
precondition(D.Motion.scaleIn > 0.9 && D.Motion.scaleIn < 1, "modal scale-in")
precondition(D.TypeRole.allCases.map(\.rawValue) == ["display", "screenTitle", "title", "headline", "body",
                                                     "callout", "footnote", "caption", "barLabel", "mono"],
             "type roles")
let light = D.Appearance.light.palette(systemIsDark: true)
let dark = D.Appearance.dark.palette(systemIsDark: false)
let custom = D.Appearance.custom.palette(systemIsDark: false)
precondition(D.Appearance.system.palette(systemIsDark: false) == light)
precondition(D.Appearance.system.palette(systemIsDark: true) == dark)
precondition(D.Appearance.custom.palette(systemIsDark: true) == custom)
precondition(Set([light, dark, custom].map(\.bgSurface)).count == 3)
precondition(Set([light, dark, custom].map(\.actionPrimary)).count == 3)
// Canvas, divider and control roles are read by Connect, settings and live chrome.
precondition([dark.bgCanvas, light.bgCanvas, custom.bgCanvas] == [D.Bg.canvas, D.Gray.s25, D.Brand.s950])
precondition([dark.borderPrimary, light.borderPrimary, custom.borderPrimary] == [D.Border.primary, D.Gray.s400, D.Brand.s700])
precondition([dark.bgControlOpen, light.bgControlOpen, custom.bgControlOpen] == [D.Bg.controlOpen, D.Gray.s300, D.Brand.s700])
for palette in [light, dark, custom] {
    precondition(contrast(palette.textPrimary, palette.bgSurface) >= 4.5)
    precondition(contrast(palette.textOnAction, palette.actionPrimary) >= 4.5)
}

print("design-tokens: OK")
