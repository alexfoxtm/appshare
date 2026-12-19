import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Which of ScreenCaptureKit's on-screen windows the catalog lists: the tiles in a device's window
/// strip (WindowCatalog.refreshWindows). Pure, on plain values, so `Tests/checks/catalog-windows`
/// holds it.
///
/// An app's window is one whose owner has a name (the window server's own windows, the menu bar's
/// and the wallpaper's backstops, have none), on the normal layer 0 (the wallpaper, the desktop's
/// icons and its widgets sit below it; the menu bar, the Dock and panels above), larger than
/// 100 × 100 points, and not this process's (Sill's Settings, its log, the pairing window with its
/// code). Of those, a helper's window (`Helper`) is left out too: it has no picture of its own, and
/// a device showed it as a blank tile that nothing could bring forward (issue #114).
enum CatalogWindows {
    /// One window as ScreenCaptureKit lists it: an SCWindow and its owningApplication, in plain values.
    struct Window: Equatable {
        var title: String?
        /// The owner's name: nil without an owning application, empty for the window server's own
        /// windows (macOS 27 lists those under an owner with no name and no bundle identifier).
        var appName: String?
        /// The owner's bundle identifier: empty for a process with no bundle (a tool run from a
        /// shell, whose windows macOS lists under its executable's name).
        var bundleID: String?
        var pid: Int32
        var layer: Int
        var width: Double
        var height: Double
    }

    /// Why a window that passes `isAppWindow` is still no app's window.
    enum Helper: Equatable {
        /// "LayerProbeParent": AppKit and SwiftUI make one for themselves when a display appears (an
        /// off-screen window that probes layer backing on the new screen). It carries the app's name
        /// and no content, showed up as a duplicate tile with a blank thumbnail, and the window server
        /// drops it onto a real display when a virtual display goes away.
        case layerProbe
        /// A window of macOS's own interface (`systemInterface`), whatever its title: Stage Manager's
        /// strip and, from macOS 27, the wallpaper (WindowManager), the Dock and Mission Control,
        /// Control Center, the menu bar's extras, notifications and widgets, the screenshot tools.
        /// None is an app's window, and WindowManager, SystemUIServer, Notification Center and the
        /// screenshot tools have no icon of their own, so a device showed macOS's generic app icon on
        /// a blank tile (issue #114).
        case systemInterface
        /// An untitled window of a process with no bundle identifier: a tool's overlay or helper (a
        /// window border, a highlight), with no title or icon to show it by.
        case untitledWithoutBundle
    }

    /// The owners whose windows are macOS's own interface, lowercased (bundle identifiers compare
    /// without regard to case). The same owners ScreenCaptureKit recorders leave out of their
    /// window pickers. Not the open and save panel service (`com.apple.appkit.xpc.*`): apps' Open and
    /// Save panels are its windows (ordinary apps' too: Chrome's and Keychain Access's on macOS 27.0.1,
    /// the verification of 2026-10-29), and they are windows someone works in.
    static let systemInterface: Set<String> = [
        "com.apple.windowmanager",          // Stage Manager, window tiling; the wallpaper from macOS 27
        "com.apple.dock",                   // the Dock, Mission Control, the wallpaper before macOS 27
        "com.apple.controlcenter",
        "com.apple.systemuiserver",
        "com.apple.notificationcenterui",
        "com.apple.screencaptureui",
    ]

    /// The catalog's filter before issue #114: an app's window by its owner, layer, size and process.
    static func isAppWindow(_ w: Window, ownPID: Int32) -> Bool {
        guard let name = w.appName, !name.isEmpty else { return false }
        return w.layer == 0 && w.width > 100 && w.height > 100 && w.pid != ownPID
    }

    /// Which helper's window this is, if any (judged on its own, not only for an app's window).
    static func helper(_ w: Window) -> Helper? {
        if (w.title ?? "").lowercased().contains("layerprobe") { return .layerProbe }
        let id = (w.bundleID ?? "").lowercased()
        if systemInterface.contains(id) { return .systemInterface }
        let untitled = (w.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if untitled && id.isEmpty { return .untitledWithoutBundle }
        return nil
    }

    /// Whether a device's window strip gets this window.
    static func lists(_ w: Window, ownPID: Int32) -> Bool {
        isAppWindow(w, ownPID: ownPID) && helper(w) == nil
    }

    /// Whether the single-window chooser lists this window: an app's window, and either on screen
    /// or named by a title. A window on another Space, minimized or in a hidden app is off screen
    /// but still open; its title is what a pick and a reveal name it by. An untitled surface that
    /// is off screen names nothing, so it is left out.
    static func listsForSingleWindow(_ w: Window, ownPID: Int32, onScreen: Bool) -> Bool {
        guard lists(w, ownPID: ownPID) else { return false }
        if onScreen { return true }
        return !(w.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The ScreenCaptureKit snapshot uses global coordinates, including displays left of or above the main one.
    static func pickerVisible(_ frame: CGRect, onScreen: Bool, displays: [CGRect]) -> Bool {
        onScreen && (displays.isEmpty || pickerIntersectsDisplay(frame, displays: displays))
    }

    static func pickerIntersectsDisplay(_ frame: CGRect, displays: [CGRect]) -> Bool {
        displays.contains {
            let visible = frame.intersection($0)
            return !visible.isNull && visible.width > 0 && visible.height > 0
        }
    }

    static func scopedSibling(_ window: Window, ownPID: Int32, pid: Int32, sameLaunch: Bool) -> Bool {
        sameLaunch && window.pid == pid && lists(window, ownPID: ownPID)
    }

    /// The peer's hello selects the transport for a follow. Only live switching publishes a scope.
    enum ScopedSwitchMode {
        case disabled, reconnect, live

        init(live: Bool, legacy: Bool) {
            self = live ? .live : legacy ? .reconnect : .disabled
        }

        func scope(_ generation: UUID) -> String? {
            self == .live ? generation.uuidString.lowercased() : nil
        }

        func acceptsPick(_ id: UInt32, active: UInt32, listed: Set<UInt32>) -> Bool {
            self == .live && id != active && listed.contains(id)
        }
    }

    /// The old generation has already been retired only when this attempt owns the capture slot.
    static func scopedRollbackReservation(_ retired: UUID?, closing: Bool, wanted: Bool,
                                          windowLive: @autoclosure () -> Bool) -> UUID? {
        guard let retired, !closing, wanted, windowLive() else { return nil }
        return retired
    }

    static func canFollowScopedWindow(routesInputToField: Bool, hasAttachedDialog: @autoclosure () -> Bool) -> Bool {
        !routesInputToField && !hasAttachedDialog()
    }

    struct ScopedFollow {
        var seen: Set<UInt32> = []
        private var history: [UInt32] = []
        private(set) var suppressed: UInt32?

        /// CG supplies visibility and order. A stale ScreenCaptureKit omission cannot turn a
        /// still-visible window into a newly visible one. A retained ID may appear again.
        mutating func observe(order: [UInt32], listed: Set<UInt32>, active: UInt32) -> UInt32? {
            if let suppressed, !order.contains(suppressed) { self.suppressed = nil }
            let appeared = order.first { $0 != active && $0 != suppressed && listed.contains($0) && !seen.contains($0) }
            seen.formIntersection(order)
            seen.formUnion(order.filter(listed.contains))
            return appeared
        }

        mutating func switched(from id: UInt32, closing: Bool = false) {
            suppressed = closing ? nil : id
            history.removeAll { $0 == id }
            history.append(id)
        }

        func fallback(order: [UInt32], active: UInt32) -> UInt32? {
            history.reversed().first { $0 != active && order.contains($0) } ?? order.first { $0 != active }
        }
    }

    enum Focus<Element> {
        case notFrontmost
        case noWindow
        case window(Element)
    }

    static func siblingGainedFocus<Element>(before: Focus<Element>?, sameWindow: (Element, Element) -> Bool,
                                            verifiedSibling: () -> Element?) -> Bool {
        guard let before, let sibling = verifiedSibling() else { return false }
        if case .window(let previous) = before { return !sameWindow(previous, sibling) }
        return true
    }

    /// Compare both orders against the same eligible IDs. A sibling can already be stacked above
    /// a panel without being the focused window.
    static func siblingAdvanced(front: UInt32, atClick: [UInt32], eligible: Set<UInt32>,
                                becameFocused: @autoclosure () -> Bool) -> Bool {
        atClick.first(where: eligible.contains) != front || becameFocused()
    }

    /// A window the app still has open, so a device's pick of the app must not ask it to reopen.
    ///
    /// The catalog's own size (larger than 100 × 100) on layer 0 or above, with an owner, and not a
    /// helper's window. A menu bar (as wide as the display and about 30 points tall) and a 1 × 1 probe
    /// are layer 0 and carry the app's name, and ScreenCaptureKit lists them, but nobody can share
    /// them. Counting every layer-0 window as open skipped reopen for Calendar while Accessibility
    /// listed no standard window (macOS 27.0.1). The same shape applies to any bundled app left
    /// running with only those windows. A real window that is off screen still counts, so a minimized
    /// or hidden document is not opened again. A negative layer (the desktop) does not.
    static func countsAsOpen(_ w: Window) -> Bool {
        if (w.appName ?? "").isEmpty { return false }
        if helper(w) != nil { return false }
        if w.width <= 100 || w.height <= 100 { return false }
        return w.layer >= 0
    }

    // MARK: A shared window's presence

    /// What one look at a shared window's own window-server row says. The row is found by the
    /// selected window's id and owner process, never by app name or another window of the app, so
    /// a sibling can never stand in for the selection.
    enum ScopedPresence: Equatable {
        /// Open, on screen, at this frame.
        case live(CGRect)
        /// Open but off screen: minimized, on another Space, or its app is hidden. The bounds are
        /// what the window server still reports, when it reports any. The window is not closed:
        /// the share keeps its exact selection and waits for it to return.
        case offscreen(CGRect?)
        /// Enumerated, and no row for that id and owner: closed, or its app quit.
        case closed
        /// The window server could not be read this time (a nil enumeration). Says nothing about
        /// the window, so it is never a reason to end the selection.
        case unknown

        /// The frame only while the window is on screen: stale bounds are never input's or capture's.
        var liveBounds: CGRect? {
            guard case .live(let bounds) = self else { return nil }
            return bounds
        }
    }

    /// A row that exists is open, whether or not it is on screen; only a missing row is closed, and
    /// a failed enumeration is unknown. An on-screen claim with no (or empty) bounds is not live.
    static func scopedPresence(listed: Bool?, onScreen: Bool, bounds: CGRect?) -> ScopedPresence {
        guard let listed else { return .unknown }
        guard listed else { return .closed }
        guard onScreen, let bounds, !bounds.isEmpty else { return .offscreen(bounds) }
        return .live(bounds)
    }

    /// Whether the selected window is still the one to keep: open off screen as well as live, and
    /// not decided by an enumeration that failed. Only a confirmed close ends it.
    static func keepsSelectedWindow(_ presence: ScopedPresence) -> Bool {
        switch presence {
        case .live, .offscreen, .unknown: return true
        case .closed: return false
        }
    }

    /// Whether a look still agrees with the frame a frozen single-window choice is bound to. Off
    /// screen or unknown keeps the choice (it is not another window); only a confirmed close, or
    /// the same window at another frame, ends it.
    static func windowStillChosen(_ presence: ScopedPresence, bound frame: CGRect) -> Bool {
        switch presence {
        case .live(let bounds): return bounds == frame
        case .offscreen, .unknown: return true
        case .closed: return false
        }
    }

    /// Why a shared window that is still open waits off screen (#390), as its device is told: the
    /// app hidden, Accessibility's minimized answer for the exact window, else another Space.
    enum WaitReason: String, Equatable, Sendable {
        case minimized, otherSpace, appHidden
    }

    /// The reason for one off-screen look, or nil while the window is live, closed or not yet
    /// judged. The app being hidden is known without Accessibility; every other off-screen look
    /// is another Space unless Accessibility says the window is minimized.
    static func waitReason(_ presence: ScopedPresence, appHidden: Bool, minimized: Bool?) -> WaitReason? {
        guard case .offscreen = presence else { return nil }
        if appHidden { return .appHidden }
        return minimized == true ? .minimized : .otherSpace
    }

    /// A rollback has already disclosed this exact window and need not match its former title.
    static func matchesPick(_ window: Window, ownPID: Int32, pid: Int32, title: String?) -> Bool {
        window.pid == pid && (title == nil || (window.title ?? "") == title) && lists(window, ownPID: ownPID)
    }

    /// The lines the catalog prints for the windows one look left out that the filter before issue
    /// #114 would have listed: one per owner for as long as the host runs (`named` keeps which), so
    /// Sill.log names what a device no longer sees. LayerProbeParent's windows were left out before
    /// and print nothing.
    static func leftOutLines(_ windows: [Window], ownPID: Int32, named: inout Set<String>) -> [String] {
        var lines: [String] = []
        for w in windows where isAppWindow(w, ownPID: ownPID) {
            guard let kind = helper(w), kind != .layerProbe else { continue }
            let name = w.appName ?? "", id = w.bundleID ?? ""
            guard named.insert("\(id) \(name)").inserted else { continue }
            lines.append(kind == .systemInterface
                ? "Catalog: leaving out the windows of \(name) (\(id)): they are macOS's own, not an app's."
                : "Catalog: leaving out the untitled windows of \(name) (no bundle identifier): a helper's, not an app's.")
        }
        return lines
    }

    // MARK: Native tab switches (#366)

    /// An on-screen window's identity and frame, for spotting a macOS native tab switch (issue #366):
    /// in a group of macOS's own window tabs (Ghostty's, the issue's; any app that uses them) each tab
    /// is its own NSWindow with its own CGWindowID, and only the active tab is on screen, at the same
    /// frame. A browser that draws its own tabs (Chrome) keeps one window and needs none of this.
    struct Tab: Equatable {
        var id: UInt32
        var pid: Int32
        var x: Double
        var y: Double
        var width: Double
        var height: Double

        func sameFrame(as other: Tab) -> Bool {
            abs(x - other.x) <= 2 && abs(y - other.y) <= 2
                && abs(width - other.width) <= 2 && abs(height - other.height) <= 2
        }
    }

    /// Native tab switches between two looks (`oldID -> newID`, issue #366): an on-screen window that
    /// left the list while a new on-screen window of the same process appeared at the same frame
    /// (±2 pt). Paired one-to-one in list order.
    static func tabSwaps(from previous: [Tab], to current: [Tab]) -> [UInt32: UInt32] {
        let currentIDs = Set(current.map(\.id))
        let previousIDs = Set(previous.map(\.id))
        let gone = previous.filter { !currentIDs.contains($0.id) }
        let arrived = current.filter { !previousIDs.contains($0.id) }
        var used = Set<UInt32>()
        var swaps: [UInt32: UInt32] = [:]
        for old in gone {
            if let next = arrived.first(where: { !used.contains($0.id) && $0.pid == old.pid && $0.sameFrame(as: old) }) {
                swaps[old.id] = next.id
                used.insert(next.id)
            }
        }
        return swaps
    }

    /// The bar's window order (`seenOrder`) updated for `currentIDs`, keeping a swapped tab in the
    /// slot its previous tab held (#366) and appending genuinely new windows at the end.
    static func orderedIDs(seenOrder: [UInt32], currentIDs: [UInt32], swaps: [UInt32: UInt32]) -> [UInt32] {
        let live = Set(currentIDs)
        var replaced: [UInt32] = []
        for id in seenOrder {
            let mapped = swaps[id] ?? id
            if live.contains(mapped), !replaced.contains(mapped) {
                replaced.append(mapped)
            }
        }
        for id in currentIDs where !replaced.contains(id) {
            replaced.append(id)
        }
        return replaced
    }

    /// The tab switches still to follow after a look (`old -> newest`), from those the coordinator has
    /// not taken (`existing`) and this look's (`next`). A chain leads to the tab that shows now (`A -> B`
    /// then `B -> C`: `A -> C`, and `B -> C` for a device that picked B meanwhile); a switch back is the
    /// switch it is (`A -> B` then `B -> A`: `B -> A`, so a device that streams B follows it to A), and
    /// none goes from a tab to itself. One is kept only while its new tab is on the screen (`onScreen`,
    /// this look's: one closed or minimized is nothing to follow) and its old window off it, but for the
    /// window that streams (`streaming`), whose switch is owed to it while a switch in flight holds the
    /// coordinator back. A window on the screen again that streams nothing was not replaced after all (a
    /// tab moved into a window of its own): a device that picks it later must not follow a switch from
    /// before. A switch owed stands against a later one of the same window, which it can make only once it
    /// is on the screen again: when the tab it switched to was moved into a window of its own, the person
    /// went with that tab, not with the group the window shows in again. Without these, a switch made
    /// while another window streamed lost the one back to it (`A -> B` then `B -> A` came to nothing), and
    /// a window picked after it was moved out of its tabs followed the switch made before (#368's review).
    static func mergedSwaps(existing: [UInt32: UInt32], next: [UInt32: UInt32], onScreen: Set<UInt32>,
                            streaming: UInt32?) -> [UInt32: UInt32] {
        var out: [UInt32: UInt32] = [:]
        for (old, mid) in existing { out[old] = next[mid] ?? mid }
        for (old, new) in next where out[old] == nil { out[old] = new }
        return out.filter { $0.key != $0.value && onScreen.contains($0.value) && ($0.key == streaming || !onScreen.contains($0.key)) }
    }
}
