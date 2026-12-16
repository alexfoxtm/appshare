@testable import SillMenuBar
import XCTest

/// The open status menu's live refresh: only what changed is touched, so the highlighted item
/// and VoiceOver's place survive an unrelated command's change.
final class MenuLiveRefreshTests: XCTestCase {
    private func entry(_ title: String, action: MenuEntry.Action = .none,
                       children: [MenuEntry] = []) -> MenuEntry {
        MenuEntry(kind: .item, title: title, action: action, children: children)
    }

    /// Applies the steps to `old` as the status menu does: in place for keep and update, removed
    /// and made again for replace, inserted or removed.
    private func applied(_ old: [MenuEntry], _ steps: [MenuLiveRefresh.Step], _ new: [MenuEntry]) -> [MenuEntry] {
        var items = old
        for step in steps {
            switch step {
            case .keep:
                break
            case .update(let i):
                items[i] = new[i]
            case .insert(let i):
                items.insert(new[i], at: i)
            case .remove(let i):
                items.remove(at: i)
            }
        }
        return items
    }

    func testAnUnchangedMenuIsLeftAlone() {
        let menu = [entry("Send File", action: .sendFile), entry("Pair Device", action: .showPairing), .separator]
        XCTAssertEqual(MenuLiveRefresh.steps(old: menu, new: menu), [.keep(0), .keep(1), .keep(2)])
    }

    func testChangedWordsAreUpdatedAndNothingElseIsTouched() {
        let old = [entry("Send File", action: .sendFile), entry("Pair Device", action: .showPairing), entry("Quit", action: .quit)]
        let new = [entry("Sending · 40%", action: .sendFile), entry("Pair Device", action: .showPairing), entry("Quit", action: .quit)]
        XCTAssertEqual(MenuLiveRefresh.steps(old: old, new: new), [.update(0), .keep(1), .keep(2)])
    }

    /// The point of the lane: a command whose identity changed is removed and inserted at its own
    /// index; its neighbours (one of them might be the highlighted item) are never touched.
    func testAChangedCommandIsReplacedWhereItStands() {
        let old = [entry("Cancel File Transfer", action: .cancelFileTransfer(UUID())), entry("Pair Device", action: .showPairing)]
        let new = [entry("Dismiss", action: .setBitrate(128)), entry("Pair Device", action: .showPairing)]
        XCTAssertEqual(MenuLiveRefresh.steps(old: old, new: new), [.remove(0), .insert(0), .keep(1)])
    }

    func testAnAppearingOrGoingCommandIsOnlyInsertedOrRemoved() {
        let a = entry("Pair Device", action: .showPairing), b = entry("Quit", action: .quit), x = entry("Send File", action: .sendFile)
        XCTAssertEqual(MenuLiveRefresh.steps(old: [a, b], new: [x, a, b]), [.insert(0), .keep(1), .keep(2)])
        XCTAssertEqual(MenuLiveRefresh.steps(old: [x, a, b], new: [a, b]), [.remove(0), .keep(0), .keep(1)])
    }

    func testASubmenuThatChangedIsReplaced() {
        let old = [entry("More", children: [entry("Show Log", action: .showLog)])]
        let new = [entry("More", children: [entry("Show Log", action: .showLog), entry("Settings…", action: .showSettings)])]
        XCTAssertEqual(MenuLiveRefresh.steps(old: old, new: new), [.remove(0), .insert(0)])
    }

    /// Below macOS 14.4 a menu item has no subtitle. AppKit speaks a subtitle as part of the item's
    /// name on 14.4+, and VoiceOver never reads a tooltip, so the explanation joins the name there.
    @MainActor
    func testTheExplanationJoinsTheNameWhereThereIsNoSubtitle() {
        XCTAssertEqual(StatusItemController.spokenTitle("Send File", subtitle: "Sends the selected file"),
                       "Send File, Sends the selected file")
        XCTAssertNil(StatusItemController.spokenTitle("Quit", subtitle: nil),
                     "no subtitle leaves the item’s own title")
    }

    func testRandomMenusApplyExactly() {
        var seed: UInt64 = 0x5EED_1234
        func next(_ n: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33) % n
        }
        let commands: [MenuEntry.Action] = [.none, .sendFile, .showPairing, .showLog, .quit]
        for _ in 0..<500 {
            let old = (0..<next(8)).map { entry("old \($0)", action: commands[next(commands.count)]) }
            let new = (0..<next(8)).map { _ in entry("new \(next(3))", action: commands[next(commands.count)]) }
            XCTAssertEqual(applied(old, MenuLiveRefresh.steps(old: old, new: new), new), new)
        }
    }
}
