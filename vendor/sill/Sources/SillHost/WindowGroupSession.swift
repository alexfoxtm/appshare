import AppKit
import CoreGraphics
import ScreenCaptureKit
import StreamProtocol

/// Keeps one shared window's capture group current (issue #340): it watches the AX notifications
/// that mean a menu, sheet or dialog may have opened or closed, resolves the group through
/// `WindowGroup`, holds the canvas for a second after the last companion, and hands the coordinator
/// a new filter and geometry only when the mapping changed.
@MainActor
final class WindowGroupSession {
    /// One capture geometry: the filter to run, the crop of it (display-local points), the encoded
    /// size, and the stamp a device reads its taps against.
    struct Plan {
        var filter: SCContentFilter
        /// Nil for the shared window alone; display-local points for a group.
        var sourceRect: CGRect?
        var width: Int
        var height: Int
        var isGroup: Bool
        var stamp: CaptureGeometryPolicy.Stamp
    }

    private let shared: UInt32
    private let pid: pid_t
    private let scale: () -> CGFloat
    /// The encoded size the existing single-window path asks for, so switching back is not a resize.
    private let singleSize: (CGSize) -> (width: Int, height: Int)
    /// Applies a plan and says whether the capture took it. False leaves the generation
    /// uncommitted, so the next tick may try the same open menu again.
    private let onPlan: (Plan) async -> Bool
    private var observer: WindowGroupObserver?
    private var previous = WindowGroupResolver.Previous()
    private var hold: WindowGroup.CanvasHold
    private var lifeline = CaptureGeometryPolicy.Lifeline()
    private var refreshTask: Task<Void, Never>?
    /// One look when the canvas hold runs out, so the group goes back to the window after the menus close.
    private var shrinkTask: Task<Void, Never>?
    private var lastGeneration: UInt32 = 0
    private var wasGroup = false
    private var refreshSerial = 0
    private var stopped = false

    init(shared: UInt32, pid: pid_t, frame: CGRect, scale: @escaping () -> CGFloat,
         singleSize: @escaping (CGSize) -> (width: Int, height: Int),
         onPlan: @escaping (Plan) async -> Bool) {
        self.shared = shared
        self.pid = pid
        self.scale = scale
        self.singleSize = singleSize
        self.onPlan = onPlan
        hold = WindowGroup.CanvasHold(shared: frame)
    }

    func start() {
        guard !stopped else { return }
        observer = WindowGroupObserver(pid: pid) { [weak self] in self?.schedule() }
        schedule()
    }

    /// The geometry tick's backstop, and anything else that suspects a change.
    func tick() { schedule() }

    func stop() {
        stopped = true
        refreshTask?.cancel()
        refreshTask = nil
        shrinkTask?.cancel()
        shrinkTask = nil
        observer?.stop()
        observer = nil
    }

    deinit {
        refreshTask?.cancel()
        shrinkTask?.cancel()
    }

    private func schedule() {
        guard !stopped else { return }
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            // Menus post several notifications as one opens; one look after they settle.
            try? await Task.sleep(for: .milliseconds(30))
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

    private func refresh() async {
        guard !stopped else { return }
        refreshSerial += 1
        let serial = refreshSerial
        guard let resolution = WindowGroupResolver.resolve(shared: shared, pid: pid, previous: previous) else { return }
        previous = WindowGroupResolver.Previous(wasSharedKey: resolution.sharedWasKey,
                                               latchedModal: resolution.latchedModal)
        guard let content = await WindowCatalog.shareableContent(excludingDesktopWindows: false,
                                                                  onScreenWindowsOnly: true, timeout: 0.5),
              let window = content.windows.first(where: { $0.windowID == shared }) else { return }
        guard !stopped, serial == refreshSerial else { return }
        let displays = content.displays.map(\.frame)
        let display = WindowGroup.display(holding: window.frame, displays: displays)
            ?? content.displays.first.map(\.frame)
        let canvas = hold.update(shared: window.frame, members: resolution.members, display: display,
                                 now: ProcessInfo.processInfo.systemUptime)
        // A held canvas is let go on time even when no AX notification comes again.
        if let shrinksAt = hold.shrinksAt {
            shrinkTask?.cancel()
            let wait = max(0, shrinksAt - ProcessInfo.processInfo.systemUptime)
            shrinkTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(Int(wait * 1000) + 20))
                guard !Task.isCancelled else { return }
                self?.tick()
            }
        } else {
            shrinkTask?.cancel()
            shrinkTask = nil
        }
        let isGroup = !resolution.members.isEmpty || canvas != window.frame
        let listed = content.windows.filter { window in resolution.members.contains { $0.id == window.windowID } }
        let companions = resolution.members.compactMap { member -> CaptureGeometry.Companion? in
            guard listed.contains(where: { $0.windowID == member.id }) else { return nil }
            let inside = member.frame.intersection(canvas)
            guard !inside.isNull, !inside.isEmpty else { return nil }
            return CaptureGeometry.Companion(
                kind: CaptureGeometry.Kind(rawValue: member.kind.rawValue) ?? .popup,
                rect: .init(inside.offsetBy(dx: -canvas.minX, dy: -canvas.minY)))
        }
        let scale = max(0.25, scale())
        let pixels = isGroup ? (width: evenPixels(canvas.width * scale), height: evenPixels(canvas.height * scale))
                             : singleSize(window.frame.size)
        let pixelWidth = max(2, pixels.width)
        let pixelHeight = max(2, pixels.height)
        guard let stamp = lifeline.next(canvas: canvas,
                                        shared: window.frame.offsetBy(dx: -canvas.minX, dy: -canvas.minY),
                                        companions: companions, pixelWidth: pixelWidth, pixelHeight: pixelHeight)
        else { return }
        guard stamp.generation != lastGeneration else { return }
        // The first look of a plain window changes nothing: it is already captured alone.
        guard isGroup || wasGroup else {
            lastGeneration = stamp.generation
            return
        }
        let filter: SCContentFilter
        var sourceRect: CGRect?
        if isGroup, let display, let displayObject = content.displays.first(where: { $0.frame == display }) {
            let ids = Set(listed.map(\.windowID)).union([shared])
            let windows = content.windows.filter { ids.contains($0.windowID) }
            filter = SCContentFilter(display: displayObject, including: windows)
            if #available(macOS 14.2, *) { filter.includeMenuBar = false }
            sourceRect = canvas.offsetBy(dx: -display.minX, dy: -display.minY)
        } else {
            filter = SCContentFilter(desktopIndependentWindow: window)
        }
        // Commit the generation only once the capture has it: a restored filter must still be
        // allowed to update while the same menu is open.
        guard await onPlan(Plan(filter: filter, sourceRect: sourceRect, width: pixelWidth, height: pixelHeight,
                                isGroup: isGroup, stamp: stamp)) else { return }
        lastGeneration = stamp.generation
        wasGroup = isGroup
    }
}
