import AppKit
@testable import SillMenuBar
import XCTest

/// The Full Desktop Mode alert: the risky choice (restart with every paired device able to
/// control the Mac) must never be what Return runs.
@MainActor
final class DesktopModePromptTests: XCTestCase {
    func testCancelIsTheReturnDefaultAndTheRiskyChoiceHasNoKey() {
        let alert = StatusItemController.desktopModeAlert()
        XCTAssertEqual(alert.buttons.map(\.title), ["Cancel", "Start Desktop Mode"])
        XCTAssertEqual(alert.buttons[0].keyEquivalent, "\r", "Return cancels")
        XCTAssertEqual(alert.buttons[1].keyEquivalent, "", "Return never starts it")
    }
}
