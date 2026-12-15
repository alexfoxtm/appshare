import XCTest
@testable import AppShareKit
import StreamProtocol

final class KitTests: XCTestCase {
    /// Every kit control reports the token roles it draws with, and every one of those is a role
    /// from the shared palette. A raw colour would not be in the palette.
    func testEveryControlReadsTokenRoles() {
        for control in KitControl.allCases {
            let roles = control.tokenRoles
            XCTAssertFalse(roles.isEmpty, "\(control.rawValue) reports no token roles")
            for role in roles {
                XCTAssertTrue(KitTokenPalette.all.contains(role),
                              "\(control.rawValue) uses a role outside the token palette: \(role)")
            }
        }
    }

    /// The palette itself only holds AppShareDesign roles.
    func testPaletteHoldsSharedDesignRoles() {
        XCTAssertTrue(KitTokenPalette.all.contains(KitColorRole(hex: AppShareDesign.Bg.surface)))
        XCTAssertTrue(KitTokenPalette.all.contains(KitColorRole(hex: AppShareDesign.Text.primary)))
        XCTAssertTrue(KitTokenPalette.all.contains(KitColorRole(hex: AppShareDesign.Action.primary)))
    }

    /// The code input renders two groups of three.
    func testCodeInputRendersTwoGroupsOfThree() {
        XCTAssertEqual(KitCodeEntry.groups, [[0, 1, 2], [3, 4, 5]])
        XCTAssertEqual(KitCodeEntry.groups.map(\.count), [3, 3])
        XCTAssertEqual(KitCodeEntry.groups.flatMap { $0 }, Array(0..<KitCodeEntry.count))
    }

    /// Pasting a whole code fills every cell; anything that is not an ASCII digit is dropped.
    func testCodeEntryFiltersAndTruncates() {
        let entry = KitCodeEntry(" 12-34 56 78")
        XCTAssertEqual(entry.code, "123456")
        XCTAssertTrue(entry.isComplete)
        XCTAssertNil(entry.activeIndex)
        XCTAssertEqual(entry.digit(at: 0), "1")
        XCTAssertNil(entry.digit(at: 6))
    }

    /// A second toast must survive the first task's cancellation: a cancelled timer reports that
    /// it may not clear the message, so it cannot wipe out the newer one.
    func testSecondToastSurvivesFirstTaskCancellation() async {
        let first = Task { await KitToastLifetime.mayClearAfter(seconds: 30) }
        await Task.yield()
        first.cancel()
        let mayClear = await first.value
        XCTAssertFalse(mayClear)
    }

    /// A timer that runs out normally still clears the toast.
    func testExpiredToastTimerClears() async {
        let mayClear = await KitToastLifetime.mayClearAfter(seconds: 0)
        XCTAssertTrue(mayClear)
    }
}
