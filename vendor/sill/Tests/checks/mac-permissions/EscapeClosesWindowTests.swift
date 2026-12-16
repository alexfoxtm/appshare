import AppKit
@testable import SillMenuBar
import XCTest

/// Escape closes the windows whose only button is Return (the paired state, the cable notice),
/// when nothing in them takes Escape first.
@MainActor
final class EscapeClosesWindowTests: XCTestCase {
    func testEscapeClosesTheWindow() {
        let window = EscapeClosesWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                                        styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        var closed = false
        let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                                              object: window, queue: nil) { _ in closed = true }
        defer { NotificationCenter.default.removeObserver(observer) }
        window.cancelOperation(nil)
        XCTAssertTrue(closed)
    }
}
