@testable import SillMenuBar
import XCTest

/// The rule for a prompt's auto-close: it may close only when nothing is using it.
final class PromptAutoCloseTests: XCTestCase {
    func testAPromptClosesOnlyWhenNothingHoldsIt() {
        XCTAssertTrue(PromptAutoClose.mayClose(voiceOver: false, keyWindow: false, pointerInside: false))
        XCTAssertFalse(PromptAutoClose.mayClose(voiceOver: true, keyWindow: false, pointerInside: false),
                       "VoiceOver may be reading it")
        XCTAssertFalse(PromptAutoClose.mayClose(voiceOver: false, keyWindow: true, pointerInside: false),
                       "someone is using it")
        XCTAssertFalse(PromptAutoClose.mayClose(voiceOver: false, keyWindow: false, pointerInside: true),
                       "the pointer is over it")
    }

    /// The rule reads AppKit windows, so it must be asked on the main thread.
    func testTheWaitAsksOnTheMainThread() async {
        await Task.detached {
            await PromptAutoClose.wait(delay: .zero, step: .milliseconds(1)) {
                XCTAssertTrue(Thread.isMainThread)
                return true
            }
        }.value
    }
}
