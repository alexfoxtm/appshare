import CoreGraphics
import Foundation
import StreamProtocol

/// The Mac-point size a scoped share asks of the shared window (`Viewport.fitSharedWindow`).
///
/// The device sends its usable area and draws the frame aspect-fit, with touches as fractions of
/// that frame (the iOS client's `HEVCDisplayView.videoRect`, the Android client's letterboxed
/// picture). Widening the Mac window at the same aspect still fills the device: the device scales
/// the picture down and the fractions still land on the window. One function is the size the host
/// asks for, compares with the live bounds, logs as "asked" and records for the restore, so a
/// viewport that did not change cannot start a refit loop.
///
/// Pure: Foundation, CoreGraphics and StreamProtocol. Tests/checks/scoped-window-fit.
enum ScopedWindowFit {
    /// Narrowest logical width, in Mac points, asked of a tablet-class shared window.
    ///
    /// 1024 clears the common CSS layout breakpoints at 768 and 1024. The window frame is the
    /// layout width in Mac points, which a web view and AppKit treat as CSS pixels, and
    /// `min-width: 1024px` matches at 1024. 768 alone still leaves the compact layout many apps
    /// keep until 1024: a Galaxy Fold inner screen at 752 falls through both. An area already
    /// that wide (an iPad 13" at 1376) is left as it is. Wider than 1024 (Bootstrap's 1200, Tailwind's
    /// 1280) makes a Fold's nearly square area taller than many laptop visible frames, and the
    /// display cap below would then shrink it back under 1024. At 2× a 1024-point side is 2048
    /// pixels. `CaptureScale` asks for those pixels the same way it asks for any window, held to
    /// the display's own scale, and the cap keeps the frame inside the visible area, so the
    /// capture is never larger than capturing that area. The bitrate knob is unchanged: a fitted
    /// iPad at 1376×944 and 2× is already more pixels than a Fold raised to this floor.
    ///
    /// On a visible frame about 944 points tall the Fold's same-aspect frame lands near 988×944,
    /// under this floor. That is the display cap, accepted as it is: no second floor at 960.
    static let minimumLayoutWidth: Double = 1024

    /// Narrowest device-area width, in points, that is asked for the floor. Below it the area is a
    /// phone or a folded cover (a Fold cover is about 360×736, a portrait phone about 390×844).
    /// Widening those only shrinks the text, and the app stays on its compact layout. 600 is where
    /// a tablet-class width starts. The floor is the upper bound: an area already at 1024 is left.
    static let tabletMinimumWidth: Double = 600

    /// The size to ask for, or nil when `viewport` does not ask for a fit, is outside the sides a
    /// host takes, or `area` has no size: the window is left alone. A tablet-class width (from
    /// `tabletMinimumWidth` up to but not including `minimumLayoutWidth`) is raised to that floor
    /// and the height by the same factor, then shrunk whole into `area` (`ViewportBounds.fitting`).
    /// When the display cannot hold the widened size, the result is the largest same-aspect size
    /// that does, which can land under the floor.
    ///
    /// `desktopLayout` off is today's 1:1 fit. The Mac's Settings switch, on by default.
    /// `terminalSession` skips the floor. The host passes true only when the iTerm session resolved:
    /// a grant that asked for terminal input and got none is pointer control, and takes the floor.
    /// A glyph grid has no responsive breakpoint and wants the largest type that fills the device,
    /// including when the on-screen keyboard sends a shorter area.
    static func size(for viewport: Viewport, within area: CGSize, terminalSession: Bool,
                     desktopLayout: Bool = true) -> CGSize? {
        guard viewport.fitSharedWindow == true,
              ViewportBounds.sides.contains(viewport.width),
              ViewportBounds.sides.contains(viewport.height) else { return nil }
        let logical: CGSize
        if raisesToFloor(width: viewport.width, desktopLayout: desktopLayout, terminalSession: terminalSession) {
            logical = CGSize(width: minimumLayoutWidth,
                             height: viewport.height * minimumLayoutWidth / viewport.width)
        } else {
            logical = CGSize(width: viewport.width, height: viewport.height)
        }
        return ViewportBounds.fitting(logical, within: area)
    }

    /// Whether this area is asked for the layout floor: the Mac's switch on, not a resolved terminal
    /// session, and a width in `[tabletMinimumWidth, minimumLayoutWidth)`.
    static func raisesToFloor(width: Double, desktopLayout: Bool, terminalSession: Bool) -> Bool {
        desktopLayout && !terminalSession
            && width >= tabletMinimumWidth && width < minimumLayoutWidth
    }

    /// The host's one line for a fit that changed the window. The scale is the size asked over the
    /// device's area, two decimal places, so support can see the effective scale.
    static func note(fitted: CGSize, asked: CGSize, viewport: CGSize, desktopLayout: Bool) -> String {
        let scale = viewport.width > 0 ? asked.width / viewport.width : 1
        let layout = desktopLayout ? "desktop layout ×\(scaleText(scale))" : "desktop layout off"
        return "Fitted the shared window to \(ViewportBounds.whole(fitted)) pt (asked \(ViewportBounds.whole(asked)) "
            + "for a \(ViewportBounds.whole(viewport)) area, \(layout))"
    }

    /// "1.36" for 1.3617, with a point, independent of the locale.
    static func scaleText(_ scale: Double) -> String {
        guard scale.isFinite, scale >= 0 else { return "0.00" }
        let cents = Int((scale * 100).rounded())
        return "\(cents / 100).\(String(format: "%02d", cents % 100))"
    }
}
