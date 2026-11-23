import AppKit
import StreamProtocol
import SwiftUI

/// The Mac's native wrapper for StreamProtocol's `AppShareDesign` tokens (design/tokens.json). Colours
/// come only from here; lengths are `AppShareDesign.Space`/`Layout` read directly. design/README.md.
enum AppShareAppearance {
    static let canvas = Color(appShareRGB: AppShareDesign.Neutral.canvas)
    static let surface = Color(appShareRGB: AppShareDesign.Neutral.surface)
    static let control = Color(appShareRGB: AppShareDesign.Neutral.control)
    static let outline = Color(appShareRGB: AppShareDesign.Neutral.divider)
    static let secondary = Color(appShareRGB: AppShareDesign.Neutral.supporting)
    static let ink = Color(appShareRGB: AppShareDesign.Neutral.text)
    static let action = Color(appShareRGB: AppShareDesign.Neutral.action)
    static let onAction = Color(appShareRGB: AppShareDesign.Neutral.onAction)
    static let canvasColor = NSColor(appShareRGB: AppShareDesign.Neutral.canvas)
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

/// An offset pair of windows, drawn as a template so the menu bar supplies its own foreground.
enum StatusGlyph {
    enum State: Equatable, CaseIterable { case idle, connected, streaming, attention }

    /// 18 pt tall: 16 pt of drawing and a point above and below, like the system's own items.
    static let size = NSSize(width: 21, height: 18)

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

    private static func draw(_ state: State, in ctx: CGContext) {
        let back = CGRect(x: 2.5, y: 2.0, width: 13, height: 10.5)
        let front = CGRect(x: 6.0, y: 5.5, width: 12.5, height: 10.5)
        let backWindow = CGPath(roundedRect: back, cornerWidth: 2.2, cornerHeight: 2.2, transform: nil)
        let frontWindow = CGPath(roundedRect: front, cornerWidth: 2.2, cornerHeight: 2.2, transform: nil)
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.setStrokeColor(NSColor.black.cgColor)
        ctx.setLineWidth(1.45)
        ctx.addPath(backWindow)
        ctx.strokePath()
        ctx.setBlendMode(.clear)
        ctx.addPath(frontWindow)
        ctx.fillPath()
        ctx.setBlendMode(.normal)
        ctx.addPath(frontWindow)
        ctx.strokePath()

        switch state {
        case .idle: break
        case .connected:
            ctx.fillEllipse(in: CGRect(x: front.midX - 1.45, y: front.midY - 1.45, width: 2.9, height: 2.9))
        case .streaming:
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.move(to: CGPoint(x: 9.4, y: 10.75))
            ctx.addLine(to: CGPoint(x: 15.1, y: 10.75))
            ctx.move(to: CGPoint(x: 12.8, y: 8.45))
            ctx.addLine(to: CGPoint(x: 15.1, y: 10.75))
            ctx.addLine(to: CGPoint(x: 12.8, y: 13.05))
            ctx.strokePath()
        case .attention:
            let dot = CGRect(x: 15.5, y: 11.5, width: 5.0, height: 5.0)
            ctx.setBlendMode(.clear)
            ctx.fillEllipse(in: dot.insetBy(dx: -1.15, dy: -1.15))
            ctx.setBlendMode(.normal)
            ctx.fillEllipse(in: dot)
        }
    }
}
