import Foundation
@testable import SillMenuBar
import XCTest

/// The pairing window's VoiceOver announcements: what changes under the person is said, and a
/// ticking countdown or a close is not. The posting itself needs VoiceOver, so this checks which
/// phases it would say and that each line is about its own phase.
final class PairingWindowAnnouncementTests: XCTestCase {
    private let deadline = Date(timeIntervalSince1970: 1_000_000)

    private func comparing(trusted: Bool) -> PairDeviceView.Phase {
        .comparing(device: "iPad", code: "482913", expiresAt: deadline, trusted: trusted, requestID: UUID())
    }

    /// Every phase that changes under the person announces; a countdown tick and a close do not.
    func testOnlyThePhasesThatChangeUnderThePersonAnnounce() {
        let phases: [(PairDeviceView.Phase, Bool)] = [
            (.waiting(triesLeft: 5, wrongFrom: nil), false),
            (.waiting(triesLeft: 4, wrongFrom: "203.0.113.9"), true),
            (comparing(trusted: false), true),
            (comparing(trusted: true), true),
            (.paired("iPad (iPad14,1)"), true),
            (.stopped, true),
            (.expired, true),
            (.closed, false),
            (.doorDown("Can’t pair while port 7455 is in use."), true),
        ]
        for (phase, announces) in phases {
            XCTAssertEqual(PairDeviceView.announcement(for: phase) != nil, announces, "\(phase)")
        }
    }

    /// A line is about its own phase: the device's name, the address and tries left, the door's
    /// reason. No two phases share one line, so a swapped or fixed line fails.
    func testEachAnnouncementCarriesItsPhase() {
        let device = "iPad (iPad14,1)"
        let phases: [PairDeviceView.Phase] = [
            .waiting(triesLeft: 4, wrongFrom: "203.0.113.9"),
            comparing(trusted: false), comparing(trusted: true),
            .paired(device), .stopped, .expired, .doorDown("Can’t pair while port 7455 is in use."),
        ]
        let lines = phases.compactMap(PairDeviceView.announcement)
        XCTAssertEqual(lines.count, phases.count)
        XCTAssertEqual(Set(lines).count, lines.count, "two phases share one line")
        let paired = PairDeviceView.announcement(for: .paired(device))
        XCTAssertEqual(paired?.contains(device), true, "the paired line names the device")
        XCTAssertEqual(PairDeviceView.announcement(for: .doorDown("Port 7455 is in use.")),
                       "Port 7455 is in use.", "the door's reason is said as it is")
        // The window's warning and the announcement are one line.
        XCTAssertEqual(PairDeviceView.announcement(for: .waiting(triesLeft: 4, wrongFrom: "203.0.113.9")),
                       PairDeviceView.wrongCodeLine(wrongFrom: "203.0.113.9", triesLeft: 4))
    }
}
