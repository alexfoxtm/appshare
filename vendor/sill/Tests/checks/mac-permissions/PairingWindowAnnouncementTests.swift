import Foundation
@testable import SillMenuBar
import XCTest

/// The pairing window's VoiceOver announcements: what changes under the person is said, and a
/// ticking countdown or a close is not. The posting itself needs VoiceOver, so this checks the
/// lines it would post.
final class PairingWindowAnnouncementTests: XCTestCase {
    private let deadline = Date(timeIntervalSince1970: 1_000_000)

    private func comparing(trusted: Bool) -> PairDeviceView.Phase {
        .comparing(device: "iPad", code: "482913", expiresAt: deadline, trusted: trusted, requestID: UUID())
    }

    func testTheComparisonAndItsOutcomeAreAnnounced() {
        XCTAssertEqual(PairDeviceView.announcement(for: comparing(trusted: false)),
                       "Compare the six digits with iPad.")
        XCTAssertEqual(PairDeviceView.announcement(for: comparing(trusted: true)),
                       "Waiting for iPad to confirm the code.")
        XCTAssertEqual(PairDeviceView.announcement(for: .paired("iPad (iPad14,1)")),
                       "Paired with iPad (iPad14,1).")
        XCTAssertEqual(PairDeviceView.announcement(for: .stopped),
                       "Pairing stopped after 5 wrong codes.")
        XCTAssertEqual(PairDeviceView.announcement(for: .expired), "This code expired.")
        XCTAssertEqual(PairDeviceView.announcement(for: .doorDown("Can’t pair while port 7455 is in use.")),
                       "Can’t pair while port 7455 is in use.")
    }

    func testTheCountdownAndACloseAreNotAnnounced() {
        XCTAssertNil(PairDeviceView.announcement(for: .waiting(triesLeft: 5, wrongFrom: nil)))
        XCTAssertNil(PairDeviceView.announcement(for: .closed))
    }

    func testAWrongCodeIsAnnouncedWithItsTriesLeft() {
        let phase = PairDeviceView.Phase.waiting(triesLeft: 4, wrongFrom: "203.0.113.9")
        XCTAssertEqual(PairDeviceView.announcement(for: phase),
                       "A wrong code came from 203.0.113.9. 4 tries left.")
        // The window's warning and the announcement are one line.
        XCTAssertEqual(PairDeviceView.wrongCodeLine(wrongFrom: "203.0.113.9", triesLeft: 1),
                       "A wrong code came from 203.0.113.9. 1 try left.")
    }
}
