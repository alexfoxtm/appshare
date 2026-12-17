@testable import SillMenuBar
import XCTest

/// The Mac microphone's source: one phone at a time. A second phone replaces the first (which is told
/// so), only the source's sound is taken, and Stop tells the source and clears it.
final class PhoneMicrophoneIndicatorTests: XCTestCase {
    func testASecondPhoneReplacesTheFirstAndOnlyOneFeeds() {
        var arbiter = PhoneMicrophoneArbiter()
        let galaxy = PhoneMicrophoneSource(session: 1, name: "Galaxy S24")
        let ipad = PhoneMicrophoneSource(session: 2, name: "iPad")

        XCTAssertEqual(arbiter.arm(galaxy), [PhoneMicrophoneCommand(control: .armed, session: 1)])
        XCTAssertTrue(arbiter.isArmed)
        XCTAssertTrue(arbiter.takesSound(from: 1))
        XCTAssertFalse(arbiter.takesSound(from: 2))

        XCTAssertEqual(arbiter.arm(ipad), [PhoneMicrophoneCommand(control: .replaced, session: 1),
                                           PhoneMicrophoneCommand(control: .armed, session: 2)])
        XCTAssertEqual(arbiter.source, ipad)
        XCTAssertFalse(arbiter.takesSound(from: 1), "the replaced phone’s sound is never mixed in")
        XCTAssertTrue(arbiter.takesSound(from: 2))

        XCTAssertEqual(arbiter.stop(), [PhoneMicrophoneCommand(control: .stopped, session: 2)])
        XCTAssertFalse(arbiter.isArmed)
        XCTAssertFalse(arbiter.takesSound(from: 2))
    }
}
