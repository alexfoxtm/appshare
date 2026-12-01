import AppKit
import CoreGraphics
import Foundation

/// The encoder callback reads this before a verified-surface frame can leave.
/// Closing it is synchronous, so the next frame is dropped.
final class VirtualDesktopFrameGate: @unchecked Sendable {
    private let lock = NSLock()
    private var epoch: UUID?

    func open(_ epoch: UUID) { lock.withLock { self.epoch = epoch } }
    func close() { lock.withLock { epoch = nil } }
    func allows(_ epoch: UUID?) -> Bool { lock.withLock { epoch != nil && self.epoch == epoch } }
}

/// The Mac's dedicated display and its wake hold. The rules live in `VirtualDesktopMode`.
/// A failure destroys the display and releases the wake. It never substitutes a physical display.
@MainActor
final class VirtualDesktopHost {
    private var book = VirtualDesktopMode.Book()
    private var ledger = DisplayTopology.Ledger()
    private var display: VirtualDisplay?
    private var wake: NSObjectProtocol?
    private var heldClaim: DisplayTopology.Claim?
    private var syntheticObject: UInt64 = 0
    private var physicalAtCreate: Set<UInt32> = []
    /// Global bounds of the display this host created. Not a crop.
    private(set) var captureRect: CGRect = .zero

    var session: VirtualDesktopMode.Session? { book.session }
    var grantLive: Bool { book.grantLive }
    var control: Bool { book.session?.control == true }
    var resources: VirtualDesktopMode.Resources { book.resources }

    func decide(_ request: VirtualDesktopMode.Request) -> VirtualDesktopMode.Route {
        book.decide(request)
    }

    func admitsControl(_ request: VirtualDesktopMode.Request, windowOnBoundDisplay: Bool) -> Bool {
        book.admitsControl(request, windowOnBoundDisplay: windowOnBoundDisplay)
    }

    @discardableResult
    func retarget(_ request: VirtualDesktopMode.Request, homes: [UInt32: CGRect]) -> (previous: [VirtualDesktopMode.Move], session: VirtualDesktopMode.Session)? {
        book.retarget(request, homes: homes)
    }

    func allows(_ owner: UInt64) -> Bool { book.allows(owner) }

    func bookRetire(_ owner: UInt64) { book.retire(owner) }

    func allowsLease(_ binding: VirtualDesktopMode.Binding) -> Bool {
        ledger.authorizes(lane: .ownedDesktop, object: binding.objectID, id: binding.displayID, revision: binding.lease)
    }

    /// `synthetic` names a display id and never creates one. A real host creates `VirtualDisplay`
    /// at the negotiated surface and keeps it only when the id is dedicated. Unknown bounds
    /// destroy the display. They are not replaced with a rectangle at the origin.
    func open(_ request: VirtualDesktopMode.Request, homes: [UInt32: CGRect], synthetic: Bool,
              surface: VirtualDesktopMode.Surface, still: () -> Bool, mayCreate: () -> Bool,
              onActualCreate: (HeadlessWindowPolicy.CreateEvent) -> Void) async -> VirtualDesktopMode.Session? {
        guard still(), case .virtualDesktop = book.decide(request) else { return nil }
        guard let before = Self.physicalIDs() else { return nil }
        physicalAtCreate = before
        let main = CGMainDisplayID()
        if synthetic {
            guard still() else { return nil }
            let id: UInt32 = 0x5111_0007
            guard case .dedicated = VirtualDesktopMode.claim(id: id, physical: before, main: main) else { return nil }
            let object: UInt64 = 0x5111_0007_0000_0001
            guard let lease = ledger.noteCreated(lane: .ownedDesktop, object: object, id: id) else { return nil }
            let binding = VirtualDesktopMode.Binding(objectID: object, displayID: id, topology: Self.topology(before), lease: lease.revision)
            guard let started = book.begin(request, claim: .dedicated(id), homes: homes, binding: binding, grant: UUID()) else {
                ledger.tearDown(.captureFailure, lane: .ownedDesktop, object: object, revision: lease.revision)
                return nil
            }
            syntheticObject = object
            captureRect = CGRect(x: 64, y: 64, width: CGFloat(surface.width), height: CGFloat(surface.height))
            return started
        }
        guard mayCreate(), still() else { return nil }
        let made: VirtualDisplay
        onActualCreate(.armed)
        do {
            made = try VirtualDisplay(name: "AppShare", widthPt: surface.width, heightPt: surface.height,
                                     scale: surface.scale, refreshHz: Double(surface.hertz),
                                     productID: 0x0002, serialNum: Self.serial(request.recipient))
        } catch {
            onActualCreate(.failed)
            return nil
        }
        onActualCreate(.created)
        guard await made.waitUntilOnline(), still() else {
            made.destroy()
            return nil
        }
        let claim = VirtualDesktopMode.claim(id: made.displayID, physical: before, main: CGMainDisplayID())
        let object = Self.identity(made)
        guard case .dedicated(let id) = claim, object != 0,
              let lease = ledger.noteCreated(lane: .ownedDesktop, object: object, id: id) else {
            made.destroy()
            return nil
        }
        let binding = VirtualDesktopMode.Binding(objectID: object, displayID: id, topology: Self.topology(before), lease: lease.revision)
        guard let started = book.begin(request, claim: .dedicated(id), homes: homes, binding: binding, grant: UUID()) else {
            ledger.tearDown(.captureFailure, lane: .ownedDesktop, object: object, revision: lease.revision)
            made.destroy()
            return nil
        }
        let bounds = CGDisplayBounds(id)
        guard still(), !bounds.isNull, bounds.width >= 1, bounds.height >= 1,
              bounds.origin.x.isFinite, bounds.origin.y.isFinite,
              refreshMatches(id, hertz: surface.hertz) else {
            ledger.tearDown(.captureFailure, lane: .ownedDesktop, object: object, revision: lease.revision)
            _ = book.endAccess(request.owner, at: ProcessInfo.processInfo.systemUptime, reason: .provenance)
            made.destroy()
            return nil
        }
        let token = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled], reason: "AppShare Virtual Desktop")
        guard still() else {
            ProcessInfo.processInfo.endActivity(token)
            ledger.tearDown(.captureFailure, lane: .ownedDesktop, object: object, revision: lease.revision)
            _ = book.endAccess(request.owner, at: ProcessInfo.processInfo.systemUptime, reason: .provenance)
            made.destroy()
            return nil
        }
        wake = token
        display = made
        captureRect = bounds
        return started
    }

    func end(_ owner: UInt64?, at now: Double, reason: VirtualDesktopMode.EndReason) -> VirtualDesktopMode.Ended {
        let ended = book.endAccess(owner, at: now, reason: reason)
        if ended.grantRevoked { releaseWake() }
        if ended.releaseDisplay {
            releaseDisplay()
        } else if let session = book.session {
            heldClaim = nil
        } else if let claim = ledger.live[.ownedDesktop] {
            heldClaim = claim
        }
        return ended
    }

    func cancelHold() -> VirtualDesktopMode.Ended {
        let ended = book.cancelHold()
        if ended.releaseDisplay { releaseDisplay() }
        return ended
    }

    func tick(at now: Double) -> VirtualDesktopMode.Ended {
        let ended = book.tick(at: now)
        if ended.releaseDisplay { releaseDisplay() }
        return ended
    }

    func framesAllowed() -> Bool {
        guard let session = book.session, let observation = liveObservation(session) else { return false }
        return book.framesAllowed(observation)
            && ledger.authorizes(lane: .ownedDesktop, object: observation.objectID,
                                 id: observation.displayID, revision: session.binding.lease)
    }

    /// Applies `surface` to the display this session already owns, then checks the live bounds
    /// and refresh. A failure leaves capture on the previous mode.
    func applySurface(_ surface: VirtualDesktopMode.Surface, still: () -> Bool) async -> Bool {
        guard still() else { return false }
        if display == nil, syntheticObject != 0 {
            guard still() else { return false }
            captureRect = CGRect(x: 64, y: 64, width: CGFloat(surface.width), height: CGFloat(surface.height))
            return captureRect.width == CGFloat(surface.width) && captureRect.height == CGFloat(surface.height)
        }
        guard let display, still(), display.reconfigure(widthPt: surface.width, heightPt: surface.height,
                                               scale: surface.scale, refreshHz: Double(surface.hertz)),
              await display.waitUntilOnline(), still() else { return false }
        let bounds = display.bounds
        guard Int(bounds.width.rounded()) == surface.width, Int(bounds.height.rounded()) == surface.height,
              bounds.origin.x.isFinite, bounds.origin.y.isFinite,
              refreshMatches(display.displayID, hertz: surface.hertz), still() else { return false }
        captureRect = bounds
        return true
    }

    private func refreshMatches(_ displayID: UInt32, hertz: Int) -> Bool {
        guard let mode = CGDisplayCopyDisplayMode(displayID), mode.refreshRate > 0 else { return false }
        return abs(mode.refreshRate - Double(hertz)) <= 1.5
    }

    /// Every on-screen window, on every display. Nil when the list or any rectangle cannot be read.
    func inventory() -> [VirtualDesktopMode.WindowSnap]? {
        guard let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        var snaps: [VirtualDesktopMode.WindowSnap] = []
        for info in raw {
            guard let id = info[kCGWindowNumber as String] as? UInt32, id != 0 else { continue }
            guard let bounds = Self.bounds(info[kCGWindowBounds as String]) else { return nil }
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            let pid = info[kCGWindowOwnerPID as String] as? Int32 ?? 0
            let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
            snaps.append(.init(id: id, bundleID: bundle, frame: bounds, layer: layer, pid: pid))
        }
        return snaps
    }

    /// Every window whose bounds meet `display`, including nonzero layers. Nil when the list,
    /// or any intersecting window's rectangle, cannot be read.
    func windows(on display: CGRect) -> [VirtualDesktopMode.WindowSnap]? {
        guard display.width > 1, display.height > 1,
              let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        var snaps: [VirtualDesktopMode.WindowSnap] = []
        for info in raw {
            guard let id = info[kCGWindowNumber as String] as? UInt32, id != 0 else { continue }
            guard let bounds = Self.bounds(info[kCGWindowBounds as String]) else { return nil }
            guard bounds.intersects(display) else { continue }
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            let pid = info[kCGWindowOwnerPID as String] as? Int32 ?? 0
            let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
            snaps.append(.init(id: id, bundleID: bundle, frame: bounds, layer: layer, pid: pid))
        }
        return snaps
    }

    private func liveObservation(_ session: VirtualDesktopMode.Session) -> VirtualDesktopMode.Observation? {
        let id = session.displayID
        let object: UInt64
        if let display, display.displayID == id {
            object = Self.identity(display)
        } else if syntheticObject != 0, display == nil {
            object = syntheticObject
        } else {
            return nil
        }
        guard let active = Self.physicalIDs() else {
            return VirtualDesktopMode.Observation(objectID: object, displayID: id, topology: session.binding.topology, unreadable: true)
        }
        if display != nil, !active.contains(id) {
            return VirtualDesktopMode.Observation(objectID: object, displayID: id, topology: 0, unreadable: true)
        }
        let others = active.subtracting([id])
        return VirtualDesktopMode.Observation(
            objectID: object, displayID: id, topology: Self.topology(others),
            mirrored: CGDisplayIsInMirrorSet(id) != 0,
            headlessMain: id == CGMainDisplayID() && others.isEmpty,
            physical: physicalAtCreate.contains(id),
            main: id == CGMainDisplayID())
    }

    private func releaseWake() {
        if let wake {
            ProcessInfo.processInfo.endActivity(wake)
            self.wake = nil
        }
        if book.session == nil { captureRect = .zero }
    }

    private func releaseDisplay() {
        if let claim = heldClaim ?? ledger.live[.ownedDesktop],
           ledger.authorizes(lane: .ownedDesktop, object: claim.object, id: claim.id, revision: claim.revision) {
            ledger.tearDown(.stop, lane: .ownedDesktop, object: claim.object, revision: claim.revision)
        }
        heldClaim = nil
        display?.destroy()
        display = nil
        syntheticObject = 0
        physicalAtCreate = []
        captureRect = .zero
    }

    private static func identity(_ display: VirtualDisplay) -> UInt64 {
        UInt64(UInt(bitPattern: ObjectIdentifier(display)))
    }

    private static func topology(_ ids: Set<UInt32>) -> UInt64 { VirtualDesktopMode.topologyHash(ids) }

    /// Nil when the list cannot be read, or when no physical display is attached. The second case
    /// belongs to headless display support, which this mode does not implement.
    private static func physicalIDs() -> Set<UInt32>? {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success, count > 0 else { return nil }
        return Set(ids.prefix(Int(count)).map { $0 })
    }

    private static func serial(_ recipient: String) -> UInt32 {
        var hash: UInt32 = 2166136261
        for byte in recipient.utf8 {
            hash ^= UInt32(byte)
            hash &*= 16777619
        }
        return hash == 0 ? 1 : hash
    }

    private static func bounds(_ value: Any?) -> CGRect? {
        guard let dict = value as? NSDictionary else { return nil }
        guard let rect = CGRect(dictionaryRepresentation: dict), !rect.isNull else { return nil }
        return rect
    }
}
