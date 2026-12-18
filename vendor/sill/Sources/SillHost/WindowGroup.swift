import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// The UI that belongs to one shared window right now (issue #340): the window W plus its sheets,
/// the menus and popovers it opened, a modal that became key directly from it, and the Open/Save
/// panel service's window when Accessibility on W's app proves it is W's focused sheet or modal.
///
/// Pure: it reads plain rows and AX facts from a snapshot and returns the companions with a kind
/// and a frame. Reading the window server and Accessibility, and observing their notifications,
/// belongs to `WindowGroupResolver`; capturing and input belong to the coordinator.
enum WindowGroup {
    /// What a companion is, for the geometry message and the device's announcement.
    enum Kind: String, Equatable, Sendable {
        case sheet, popup, modal
    }

    /// One window-server row, as `CGWindowListCopyWindowInfo` gives it.
    struct Row: Equatable, Sendable {
        var id: UInt32
        var pid: Int32
        var layer: Int
        var bounds: CGRect
        var alpha: Double
        var bundleID: String?
        var onScreen: Bool = true
    }

    /// One Accessibility window, as far as the group needs it. `id` is the window server's number
    /// when it can be found, never a title match.
    struct AXWindow: Equatable, Sendable {
        var id: UInt32?
        var pid: Int32
        var role: String?
        var subrole: String?
        /// `AXModal` (a dialog that blocks its app).
        var modal: Bool = false
        /// The accessible window or element this one hangs from, when it is a window of its own.
        var parentID: UInt32?
        var parentRole: String?
        /// This window is the app's key window.
        var key: Bool = false
        var frame: CGRect?
    }

    /// Everything one resolution reads. `wasSharedKey` and `latchedModal` carry the previous
    /// resolution, which is what a modal's latch is judged against.
    struct Snapshot: Equatable, Sendable {
        var shared: Row
        var sharedAX: AXWindow
        /// Every window-server row above W, in any process and at any layer.
        var above: [Row] = []
        /// The AX windows of W's app (W itself included).
        var axWindows: [AXWindow] = []
        /// The AX focused window of W's app.
        var focusedAX: AXWindow?
        var appActive: Bool = true
        var wasSharedKey: Bool = false
        var latchedModal: UInt32?
        /// PIDs of the Open and Save Panel Service (`com.apple.appkit.xpc.openAndSavePanelService`).
        var panelServicePIDs: Set<Int32> = []
        /// The display the canvas is clamped to, when one is known.
        var displayBounds: CGRect?
        /// `CGWindowLevelForKey(.popUpMenuWindow)` and the menu bar's level.
        var popUpMenuLevel: Int = 101
        var menuBarLevel: Int = 24
        var ownPID: Int32 = 0
    }

    struct Member: Equatable, Sendable {
        var id: UInt32
        var kind: Kind
        var frame: CGRect
    }

    struct Resolution: Equatable, Sendable {
        /// W's companions only; W is not in the list.
        var members: [Member]
        var latchedModal: UInt32?
        var sharedWasKey: Bool
        /// The focused window when it is W, a member, or a sheet of W.
        var focusedID: UInt32?
        /// The part of the screen the picture shows: W and its companions, clamped and rounded.
        var canvas: CGRect
    }

    /// The bundles whose windows never join: macOS's own interface and the system's dialogs.
    static let neverGrouped: Set<String> = [
        "com.apple.dock",
        "com.apple.controlcenter",
        "com.apple.systemuiserver",
        "com.apple.notificationcenterui",
        "com.apple.SecurityAgent",
        "com.apple.UserNotificationCenter",
        "com.apple.screencaptureui",
        "com.apple.windowmanager",
    ]

    // MARK: Resolving

    static func resolve(_ snapshot: Snapshot) -> Resolution {
        let shared = snapshot.shared
        let sharedAXID = snapshot.sharedAX.id
        // Not the active app: the group is W alone. A modal's latch is kept for when W is active again.
        guard snapshot.appActive else {
            return Resolution(members: [], latchedModal: snapshot.latchedModal, sharedWasKey: false,
                              focusedID: snapshot.focusedAX?.id == shared.id ? shared.id : nil,
                              canvas: canvas(shared: shared.bounds, members: [], display: snapshot.displayBounds))
        }
        var members: [Member] = []

        func isForeignOwner(_ row: Row) -> Bool {
            row.pid == snapshot.ownPID || neverGrouped.contains(row.bundleID ?? "")
        }

        func axWindow(id: UInt32) -> AXWindow? {
            snapshot.axWindows.first { $0.id == id }
        }

        func ancestors(of window: AXWindow) -> [UInt32] {
            var chain: [UInt32] = []
            var seen = Set<UInt32>()
            var parent = window.parentID
            while let id = parent, seen.insert(id).inserted, chain.count < 32 {
                chain.append(id)
                parent = snapshot.axWindows.first { $0.id == id }?.parentID
                    ?? (snapshot.focusedAX?.id == id ? snapshot.focusedAX?.parentID : nil)
            }
            return chain
        }

        func descendsFromShared(_ window: AXWindow) -> Bool {
            guard let sharedAXID else { return false }
            return window.parentID == sharedAXID || ancestors(of: window).contains(sharedAXID)
        }

        func clipsToShared(_ window: AXWindow) -> Bool {
            guard let sharedAXID else { return false }
            if window.id == sharedAXID { return true }
            return descendsFromShared(window)
        }

        // 1. Sheets on W: an AXSheet whose parent is W. A sheet ScreenCaptureKit draws inline is
        // still W's for focus (focusedID below), even when it has no window of its own to add.
        for ax in snapshot.axWindows where ax.role == "AXSheet" && ax.pid == shared.pid && clipsToShared(ax) {
            guard let id = ax.id, id != shared.id, !isForeignOwner(shared) else { continue }
            let row = snapshot.above.first { $0.id == id }
            if let row, isForeignOwner(row) { continue }
            let frame = ax.frame ?? row?.bounds
            guard let frame else { continue }
            add(Member(id: id, kind: .sheet, frame: frame), to: &members)
        }

        // 2. Pop-up UI from W: same process, at the pop-up menu level or above, visible, and either
        // intersecting the group so far or hanging from W in Accessibility. A menu's CG bounds
        // include its shadow; its AX frame is used when it lies inside.
        var groupBounds = union([shared.bounds] + members.map(\.frame))
        for row in snapshot.above where row.pid == shared.pid && !isForeignOwner(row) {
            guard row.layer >= snapshot.popUpMenuLevel, row.layer != snapshot.menuBarLevel,
                  row.alpha > 0, row.onScreen else { continue }
            let ax = axWindow(id: row.id)
            let intersects = !row.bounds.intersection(groupBounds).isNull
            let hangsFromShared = ax.map(descendsFromShared) ?? false
            guard intersects || hangsFromShared else { continue }
            let frame = tightened(row.bounds, ax: ax)
            add(Member(id: row.id, kind: .popup, frame: frame), to: &members)
            groupBounds = groupBounds.union(frame)
        }

        // 3. Modals opened from W. A dialog joins only if it became key directly from W (or from a
        // member) and stays until it closes or focus goes back to W. Other documents, utility
        // panels and inspectors never join, whatever their layer.
        var latched = snapshot.latchedModal
        let focused = snapshot.focusedAX
        if let focused, !isForeignOwner(shared), focused.pid == shared.pid {
            let focusedID = focused.id
            let backOnShared = focusedID == shared.id || focusedID == sharedAXID
            if backOnShared {
                latched = nil
            } else if let id = focusedID, members.contains(where: { $0.id == id }) {
                // Focus moved into a sheet or popup that is already the group's.
            } else if focused.key, snapshot.wasSharedKey {
                let fromShared = focused.parentID == sharedAXID || clipsToShared(focused)
                let appModal = focused.modal && (focused.role == "AXDialog"
                    || focused.subrole == "AXSystemDialog")
                if fromShared || appModal {
                    let row = snapshot.above.first { $0.id == focusedID }
                    if let row, isForeignOwner(row) {
                        // macOS's own dialog: never the group.
                    } else if let id = focusedID {
                        let frame = focused.frame ?? row?.bounds ?? shared.bounds
                        add(Member(id: id, kind: .modal, frame: frame), to: &members)
                        latched = id
                    }
                }
            }
        }
        if let latchedID = latched, !members.contains(where: { $0.id == latchedID }) {
            // Still open and still not W's focus: keep it. Else it closed or focus came back.
            let open = snapshot.above.contains { $0.id == latchedID }
            let focusedBack = focused?.id == shared.id || focused?.id == sharedAXID
            if open, !focusedBack {
                if let row = snapshot.above.first(where: { $0.id == latchedID }) {
                    add(Member(id: latchedID, kind: .modal, frame: row.bounds), to: &members)
                }
            } else {
                latched = nil
            }
        }

        // 4. The panel service's window, only when AX on W's app shows a focused sheet or modal
        // whose frame matches it. No other process's windows ever join.
        if let focused, focused.key, (focused.role == "AXSheet" || focused.modal || focused.role == "AXDialog"),
           let frame = focused.frame {
            for row in snapshot.above where snapshot.panelServicePIDs.contains(row.pid) {
                guard sameFrame(row.bounds, frame) else { continue }
                add(Member(id: row.id, kind: focused.role == "AXSheet" ? .sheet : .modal, frame: row.bounds),
                    to: &members)
            }
        }

        let focusedID: UInt32? = {
            guard let focused else { return nil }
            if focused.id == shared.id || focused.id == sharedAXID { return shared.id }
            if let id = focused.id, members.contains(where: { $0.id == id }) { return id }
            if focused.role == "AXSheet", clipsToShared(focused) { return focused.id ?? shared.id }
            return nil
        }()
        let sharedWasKey = snapshot.appActive && (focused?.id == shared.id || focused?.id == sharedAXID
            || snapshot.sharedAX.key || members.contains { focused?.id == $0.id })
        let canvas = self.canvas(shared: shared.bounds, members: snapshot.appActive ? members : [],
                                 display: snapshot.displayBounds)
        return Resolution(members: members, latchedModal: latched, sharedWasKey: sharedWasKey,
                          focusedID: focusedID, canvas: canvas)
    }

    private static func add(_ member: Member, to members: inout [Member]) {
        guard !members.contains(where: { $0.id == member.id }) else { return }
        members.append(member)
    }

    /// A menu's CG bounds include its shadow. The AX frame is used when it lies inside the CG
    /// bounds, so the group grows by the menu and not by its shadow.
    static func tightened(_ bounds: CGRect, ax: AXWindow?) -> CGRect {
        guard let frame = ax?.frame, !frame.isEmpty, bounds.contains(frame) else { return bounds }
        return frame
    }

    // MARK: Canvas

    /// W and its companions, clamped to the display that holds most of W, then rounded out to a
    /// 16-point grid. Anything on a second display is clipped.
    static func canvas(shared: CGRect, members: [Member], display: CGRect?) -> CGRect {
        let union = self.union([shared] + members.map(\.frame))
        guard let display, !display.isEmpty else { return rounded(union) }
        let held = display.intersection(union)
        guard !held.isNull, !held.isEmpty else { return rounded(shared.intersection(display).isEmpty ? shared : shared.intersection(display)) }
        let expanded = rounded(held)
        let clamped = expanded.intersection(display)
        return clamped.isNull || clamped.isEmpty ? held : clamped
    }

    static func union(_ rects: [CGRect]) -> CGRect {
        rects.dropFirst().reduce(rects.first ?? .zero) { $0.union($1) }
    }

    /// Rounds a rectangle out to whole 16-point cells, in global coordinates.
    static func rounded(_ rect: CGRect, to step: CGFloat = 16) -> CGRect {
        guard step > 0, !rect.isNull, !rect.isEmpty else { return rect }
        let minX = (rect.minX / step).rounded(.down) * step
        let minY = (rect.minY / step).rounded(.down) * step
        let maxX = (rect.maxX / step).rounded(.up) * step
        let maxY = (rect.maxY / step).rounded(.up) * step
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// The display that holds most of W, or the first when W is on none.
    static func display(holding window: CGRect, displays: [CGRect]) -> CGRect? {
        displays.max { a, b in fraction(of: window, inside: a) < fraction(of: window, inside: b) }
    }

    static func fraction(of rect: CGRect, inside area: CGRect) -> CGFloat {
        let i = rect.intersection(area)
        guard !i.isNull, rect.width > 0, rect.height > 0 else { return 0 }
        return (i.width * i.height) / (rect.width * rect.height)
    }

    /// The canvas over time: it grows at once with a companion and shrinks back to W one second
    /// after the last one closes, so a menu opened and closed repeatedly does not rebuild the
    /// encoder each time.
    struct CanvasHold: Equatable, Sendable {
        static let hold: TimeInterval = 1
        private(set) var canvas: CGRect
        private var heldSince: TimeInterval?
        private var hadMembers = false

        init(shared: CGRect) { canvas = shared }

        /// Returns the canvas for this look. `now` is the host's uptime clock.
        mutating func update(shared: CGRect, members: [Member], display: CGRect?, now: TimeInterval) -> CGRect {
            if !members.isEmpty {
                hadMembers = true
                heldSince = nil
                canvas = WindowGroup.canvas(shared: shared, members: members, display: display)
                return canvas
            }
            if hadMembers {
                hadMembers = false
                heldSince = now
            }
            if let heldSince, now - heldSince < Self.hold {
                canvas = canvas.union(shared)
                return canvas
            }
            canvas = shared
            heldSince = nil
            return canvas
        }

        /// The picture shrinks at this time if no companion comes back first.
        var shrinksAt: TimeInterval? { heldSince.map { $0 + Self.hold } }
    }

    // MARK: Input and focus

    /// A hit belongs to the group when the AX element's window is W or a member, or when it is a
    /// menu or menu item owned by W's process.
    static func acceptsHit(window: UInt32?, shared: UInt32, members: Set<UInt32>,
                           role: String?, ownerMatches: Bool) -> Bool {
        if let window, window == shared || members.contains(window) { return true }
        return ownerMatches && (role == "AXMenu" || role == "AXMenuItem")
    }

    /// Keys go to W, a sheet or a modal in the group. A menu takes keys on its own.
    static func deliversKeys(focused: UInt32?, shared: UInt32, members: [Member]) -> Bool {
        guard let focused else { return false }
        if focused == shared { return true }
        return members.contains { $0.id == focused && ($0.kind == .sheet || $0.kind == .modal) }
    }

    /// What VoiceOver hears when a companion appears: menus are silent, their items name themselves.
    static func announcement(for kind: Kind) -> String? {
        switch kind {
        case .sheet: return "Sheet"
        case .modal: return "Dialog"
        case .popup: return nil
        }
    }

    /// The kind a modal's role names, for the announcement and the geometry message.
    static func modalKind(role: String?, subrole: String?) -> Kind? {
        if role == "AXSheet" { return .sheet }
        if role == "AXDialog" || subrole == "AXSystemDialog" { return .modal }
        return nil
    }

    private static func sameFrame(_ a: CGRect, _ b: CGRect, within tolerance: CGFloat = 2) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }
}
