import Foundation
@testable import SillMenuBar
import XCTest

/// The view-only vs control presentation mapping for a live one-window share
/// (AppShareStatusPanel.sharingDetail): view-only states the limit factually, control states
/// nothing extra and never carries the view-only note.
final class ViewOnlyNoteTests: XCTestCase {
    func testControlKeepsTheBaseLine() {
        XCTAssertEqual(AppShareStatusPanel.sharingDetail("Sharing with iPad", controlActive: true),
                       "Sharing with iPad")
    }

    func testViewOnlyAppendsTheNote() {
        let detail = AppShareStatusPanel.sharingDetail("Sharing with iPad", controlActive: false)
        XCTAssertTrue(detail.hasPrefix("Sharing with iPad"),
                      "the base line stays first: \(detail)")
        XCTAssertTrue(detail.contains(AppShareStatusPanel.viewOnlyNote),
                      "view-only uses the shared note: \(detail)")
    }

    func testControlNeverCarriesViewOnly() {
        for base in ["Sharing with iPad",
                     "Sharing a verified display with iPad"] {
            XCTAssertFalse(AppShareStatusPanel.sharingDetail(base, controlActive: true)
                .contains(AppShareStatusPanel.viewOnlyNote))
            XCTAssertFalse(AppShareStatusPanel.sharingDetail(base, controlActive: true)
                .localizedCaseInsensitiveContains("view only"))
        }
    }

    func testViewOnlyNoteStatesNoControl() {
        XCTAssertEqual(AppShareStatusPanel.viewOnlyNote,
                       "View only. The device can’t control your Mac.",
                       "the same short factual note as the share confirmation, word for word")
        XCTAssertFalse(AppShareStatusPanel.viewOnlyNote.localizedCaseInsensitiveContains("can control"),
                       "no positive control claim: \(AppShareStatusPanel.viewOnlyNote)")
    }
}
