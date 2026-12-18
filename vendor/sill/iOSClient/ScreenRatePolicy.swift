import Foundation

/// Which screen's maximum frame rate a session reads and the rate it asks its Mac for (issue #209).
/// Pure, so Tests/checks/screen-fps can run the rules without UIKit; `StreamClient` supplies this
/// session's own window's screen, the app's connected scenes and Low Power Mode.
enum ScreenRatePolicy {
    /// The lowest rate a screen's ceiling is held to (`StreamClient.screenMaximumFPS`).
    static let floor = 30
    /// The rate assumed before any screen is known, as before the first scene attaches.
    static let assumed = 60

    /// A screen's ceiling: this session's own window's screen (`owning`), else the screen of a
    /// foreground-active connected scene (`foregroundActive`), else the first connected scene's
    /// (`firstConnected`), else 60. Never under 30. `owning` wins whenever it is known, so an
    /// unordered `connectedScenes` set cannot give a session another window's screen rate.
    static func maximum(owning: Int?, foregroundActive: Int?, firstConnected: Int?) -> Int {
        max(floor, owning ?? foregroundActive ?? firstConnected ?? assumed)
    }

    /// The rate a session asks the Mac for: its screen's ceiling, or 60 while Low Power Mode is on
    /// or the session is away from home (`remote`). Low Power Mode caps a ProMotion screen at 60;
    /// a 60 Hz screen stays at 60.
    static func wanted(ceiling: Int, lowPowerMode: Bool, remote: Bool) -> Int {
        let capped = lowPowerMode ? min(60, ceiling) : ceiling
        return remote ? min(60, capped) : capped
    }
}
