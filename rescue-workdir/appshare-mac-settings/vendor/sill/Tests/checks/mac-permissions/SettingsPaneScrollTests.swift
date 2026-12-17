import AppKit
import IPadRefresh
import SwiftUI
@testable import SillMenuBar
import XCTest

/// The Mac Settings panes are Forms, and a Form taller than the Settings window must scroll
/// rather than clip. This hosts a real production pane, pinned as SettingsTabController pins it,
/// and checks its Form sits in a scroll view that scrolls when the window is too short.
/// (It is in this target because MacPermissionsTests is the only XCTest target that links
/// SillMenuBar; the synthetic toolbar check covers the window itself.)
@MainActor
final class SettingsPaneScrollTests: XCTestCase {
    func testProductionPaneFormIsInAScrollView() throws {
        _ = NSApplication.shared
        let page = PageModel(xcode: .signedIn,
                             identity: PageModel.Identity(sha1: "0123456789abcdef", team: "TEAM123456", valid: true),
                             devices: [])
        // As SettingsPane hosts every tab: the grouped Form the fixed window shows.
        let host = NSHostingController(rootView: IPadRefreshPane(page: page, enabled: true).formStyle(.grouped))
        let window = NSWindow(contentViewController: host)
        // The pane is pinned to the window's size, as SettingsTabController pins it (an equal
        // height below the screen cap), so its Form has to scroll.
        let height = host.view.heightAnchor.constraint(equalToConstant: 560)
        height.priority = NSLayoutConstraint.Priority(749)
        height.isActive = true
        let cap = host.view.heightAnchor.constraint(lessThanOrEqualToConstant: 560)
        cap.priority = .defaultHigh
        cap.isActive = true
        window.setContentSize(NSSize(width: 520, height: 560))
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        window.layoutIfNeeded()

        guard let scroll = Self.firstScrollView(in: host.view), let document = scroll.documentView else {
            return XCTFail("the production pane's Form must sit in a scroll view")
        }
        let clip = scroll.contentView

        // A shorter window than the pane: it scrolls instead of clipping.
        height.constant = 300
        window.setContentSize(NSSize(width: 520, height: 300))
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        window.layoutIfNeeded()
        XCTAssertGreaterThan(document.frame.height, clip.bounds.height,
                             "the production pane is taller than a 300 pt window, so it must scroll")
        let end = document.frame.height - clip.bounds.height
        let target = document.isFlipped ? end : 0
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: target))
        scroll.reflectScrolledClipView(clip)
        XCTAssertEqual(clip.bounds.minY, target, accuracy: 0.5, "the Form must scroll to its end")
        window.close()
    }

    private static func firstScrollView(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let scroll = view as? NSScrollView { return scroll }
        for sub in view.subviews { if let scroll = firstScrollView(in: sub) { return scroll } }
        return nil
    }
}
