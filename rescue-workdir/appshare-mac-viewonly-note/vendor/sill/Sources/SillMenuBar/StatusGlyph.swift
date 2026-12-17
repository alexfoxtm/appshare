import AppKit
import StreamProtocol
import SwiftUI

/// The Mac's native wrapper for StreamProtocol's `AppShareDesign` tokens (design/tokens.json). Colours
/// come only from here; lengths are `AppShareDesign.Space`/`Layout` read directly. design/README.md.
enum AppShareAppearance {
    // Each read from its v2 role. `action` stays the v1 white until the pairing lane moves the Mac's
    // primary to `actionPrimary` (Tide) where the phone's design shows through (Pair Device).
    static let canvas = Color(appShareRGB: AppShareDesign.Bg.canvas)
    static let surface = Color(appShareRGB: AppShareDesign.Bg.surface)
    static let control = Color(appShareRGB: AppShareDesign.Bg.control)
    static let outline = Color(appShareRGB: AppShareDesign.Border.primary)
    static let secondary = Color(appShareRGB: AppShareDesign.Text.secondary)
    static let ink = Color(appShareRGB: AppShareDesign.Text.primary)
    static let action = Color(appShareRGB: AppShareDesign.Neutral.action)
    static let onAction = Color(appShareRGB: AppShareDesign.Text.onAction)
    static let canvasColor = NSColor(appShareRGB: AppShareDesign.Bg.canvas)
    // v2 roles for the Mac surfaces the phone's design shows through.
    static let tertiary = Color(appShareRGB: AppShareDesign.Text.tertiary)
    static let actionPrimary = Color(appShareRGB: AppShareDesign.Action.primary)
    static let focusRing = Color(appShareRGB: AppShareDesign.Border.focus)
    /// The native checkbox's box and gap (a Mac metric, not a grid step), so a caption under a
    /// checkbox starts under its title.
    static let checkboxTextInset: CGFloat = 20

    /// A divider: one hairline in the divider neutral, hidden from VoiceOver.
    static var divider: some View {
        Rectangle().fill(outline).frame(height: AppShareDesign.Layout.hairline).accessibilityHidden(true)
    }

    @MainActor
    static func apply(to window: NSWindow) {
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = canvasColor
        window.titlebarAppearsTransparent = true
    }
}

extension View {
    /// AppShare's primary action on the Mac: the native prominent push button filled with the action
    /// neutral (white) and labelled in onAction (black), at `MinTarget.mac`, instead of the system
    /// accent a default (Return) button otherwise draws. Apply it to the Button itself; add
    /// `.keyboardShortcut(.defaultAction)` where Return should press it.
    func appSharePrimaryAction() -> some View {
        modifier(AppShareActionAppearance(primary: true))
    }

    /// A secondary action beside a primary one: the native bordered button at the same control size,
    /// so both share a height and centre line.
    func appShareSecondaryAction() -> some View {
        modifier(AppShareActionAppearance(primary: false))
    }
}

private struct AppShareActionAppearance: ViewModifier {
    let primary: Bool
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        if isEnabled {
            content.buttonStyle(.borderedProminent)
                .tint(primary ? AppShareAppearance.action : AppShareAppearance.control)
                .foregroundStyle(primary ? AppShareAppearance.onAction : AppShareAppearance.ink)
                .controlSize(.large)
        } else {
            // AppKit's inactive prominent button uses dark text on a dark fill. The actual Button
            // stays disabled, with an explicit neutral label and the same height as the active row.
            content.buttonStyle(AppShareUnavailableAction())
        }
    }
}

private struct AppShareUnavailableAction: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(AppShareAppearance.secondary)
            .padding(.horizontal, AppShareDesign.Space.md)
            .frame(minHeight: AppShareDesign.MinTarget.mac)
            .background(AppShareAppearance.surface, in: Capsule())
    }
}

extension Color {
    /// 0xRRGGBB from `AppShareDesign`, in sRGB.
    init(appShareRGB rgb: UInt32) {
        self.init(.sRGB, red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255,
                  blue: Double(rgb & 0xFF) / 255, opacity: 1)
    }
}

extension NSColor {
    convenience init(appShareRGB rgb: UInt32) {
        self.init(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}

extension VerticalAlignment {
    private enum ControlCenter: AlignmentID {
        static func defaultValue(in d: ViewDimensions) -> CGFloat { d[VerticalAlignment.center] }
    }
    /// Lines up a control's centre with a neighbour's (a pop-up under its label beside a glyph or a
    /// button), instead of the centre of the label-plus-control stack.
    static let appShareControlCenter = VerticalAlignment(ControlCenter.self)
}

/// The AppShare mark, drawn as a template so the menu bar supplies the foreground.
/// Paths are the mark in `assets/appshare-logo.svg` and `assets/icon.svg`: the back window is the
/// open path that stops short of the front window, and the arrow is `M30.5 37H43.5 M38.5 32L43.5 37 38.5 42`.
enum StatusGlyph {
    enum State: Equatable, CaseIterable { case idle, connected, streaming, attention }

    /// 18 pt tall: 16 pt of drawing and a point above and below, like the system's own items.
    static let size = NSSize(width: 21, height: 18)

    /// The plain brand mark (both windows outlined, arrow in the front window). Headers use this.
    /// The menu bar uses `image(_:)` so a connected or streaming session can fill the front window.
    static var brandMark: NSImage { image(.idle) }

    static let symbolFallback: NSImage? = {
        let image = NSImage(systemSymbolName: "macbook.and.ipad", accessibilityDescription: AppModel.displayName)
        image?.isTemplate = true
        return image
    }()

    static func image(_ state: State) -> NSImage {
        let image = NSImage(size: size, flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            draw(state, in: ctx)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = AppModel.displayName
        return image
    }

    /// Stroke 3.5 in the logo's path space is 1.45 pt in this image. The path's centre is (31.5, 32).
    private static let stroke: CGFloat = 1.45
    private static let unit: CGFloat = stroke / 3.5
    /// Front-window fill when a viewer is connected and nothing is streaming.
    private static let connectedFill: CGFloat = 0.45

    private static func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: size.width / 2 + (x - 31.5) * unit, y: size.height / 2 + (y - 32) * unit)
    }

    private struct Mark {
        var back: CGPath
        var front: CGPath
        var arrow: CGPath
        var frontBounds: CGRect
    }

    private static func mark() -> Mark {
        let back = CGMutablePath()
        back.move(to: pt(18, 37))
        back.addLine(to: pt(17, 37))
        back.addQuadCurve(to: pt(13, 33), control: pt(13, 37))
        back.addLine(to: pt(13, 19))
        back.addQuadCurve(to: pt(17, 15), control: pt(13, 15))
        back.addLine(to: pt(36, 15))
        back.addQuadCurve(to: pt(40, 19), control: pt(40, 15))

        let origin = pt(24, 25)
        let far = pt(50, 49)
        let bounds = CGRect(x: origin.x, y: origin.y, width: far.x - origin.x, height: far.y - origin.y)
        let radius = 4 * unit
        let front = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)

        let arrow = CGMutablePath()
        arrow.move(to: pt(30.5, 37))
        arrow.addLine(to: pt(43.5, 37))
        arrow.move(to: pt(38.5, 32))
        arrow.addLine(to: pt(43.5, 37))
        arrow.addLine(to: pt(38.5, 42))
        return Mark(back: back, front: front, arrow: arrow, frontBounds: bounds)
    }

    private static func draw(_ state: State, in ctx: CGContext) {
        let mark = mark()
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.setStrokeColor(NSColor.black.cgColor)
        ctx.setLineWidth(stroke)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(mark.back)
        ctx.strokePath()

        switch state {
        case .idle, .attention:
            ctx.addPath(mark.front)
            ctx.strokePath()
            ctx.addPath(mark.arrow)
            ctx.strokePath()
        case .connected, .streaming:
            let alpha: CGFloat = state == .connected ? connectedFill : 1
            ctx.setFillColor(NSColor.black.withAlphaComponent(alpha).cgColor)
            ctx.addPath(mark.front)
            ctx.fillPath()
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.addPath(mark.front)
            ctx.strokePath()
            // The arrow is a hole, so the menu bar shows through the filled window.
            ctx.setBlendMode(.clear)
            ctx.addPath(mark.arrow)
            ctx.strokePath()
            ctx.setBlendMode(.normal)
        }
        if state == .attention { drawAttentionDot(on: mark.frontBounds, in: ctx) }
    }

    /// The existing knocked-out dot, on the front window's lower-right and clear of the arrow.
    private static func drawAttentionDot(on front: CGRect, in ctx: CGContext) {
        let diameter: CGFloat = 5
        let halo: CGFloat = 1.15
        let radius = diameter / 2
        var center = CGPoint(x: front.maxX, y: front.maxY)
        if center.y > size.height - radius - 0.2 { center.y = size.height - radius - 0.2 }
        if center.x > size.width - radius - 0.2 { center.x = size.width - radius - 0.2 }
        let dot = CGRect(x: center.x - radius, y: center.y - radius, width: diameter, height: diameter)
        ctx.setBlendMode(.clear)
        ctx.fillEllipse(in: dot.insetBy(dx: -halo, dy: -halo))
        ctx.setBlendMode(.normal)
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fillEllipse(in: dot)
    }
}
