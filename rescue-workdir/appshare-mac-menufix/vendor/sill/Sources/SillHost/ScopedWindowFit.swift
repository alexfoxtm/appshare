import CoreGraphics
import Foundation
import StreamProtocol

/// The Mac-point size a scoped share asks of the shared window (`Viewport.fitSharedWindow`).
///
/// The host asks for none. The phone fits the picture, and the shared window stays at the size
/// the person left it. `size` returns nil, which is the host's leave-it answer: no position is
/// written and no size is written. A window already resized still goes back through
/// `WindowRestore` (the ledger, `stop`, and `restore` are unchanged). The floor and the log line
/// stay so a fit already recorded can still be described. They are not asked of a window.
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

    /// Nothing. The shared window is not resized to the phone, in portrait or landscape, and it is
    /// not raised to the layout floor. `viewport`, `area`, `terminalSession`, and `desktopLayout`
    /// are the arguments the host still passes; none of them selects a size. Nil leaves the window
    /// where it is, including a window a previous fit already recorded for restore.
    static func size(for _: Viewport, within _: CGSize, terminalSession _: Bool,
                     desktopLayout _: Bool = true) -> CGSize? {
        return nil
    }

    /// Whether this area would have been asked for the layout floor: the Mac's switch on, not a
    /// resolved terminal session, and a width in `[tabletMinimumWidth, minimumLayoutWidth)`.
    /// `size` does not apply it.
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
