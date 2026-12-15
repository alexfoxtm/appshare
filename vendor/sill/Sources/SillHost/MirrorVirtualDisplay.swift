import CoreGraphics
import CryptoKit
import Foundation
import StreamProtocol

/// One full-screen Mirror selection. Only its owner may add the returned stop to its display list.
@MainActor
final class MirrorVirtualDisplay {
    var onLoss: (() -> Void)?
    private var display: VirtualDisplay?
    private var ledger = DisplayTopology.Ledger()
    private var target: (stop: DesktopDisplays.Display, revision: UInt64)?

    /// Scale both axes together. A narrow panel needs the HiDPI floor without becoming a square.
    nonisolated static func surface(width: Double, height: Double, fps: Int) -> VirtualDesktopMode.Surface? {
        guard ViewportBounds.sides.contains(width), ViewportBounds.sides.contains(height) else { return nil }
        let factor = max(Double(VirtualDisplaySize.minSide) / min(width, height),
                         min(1, Double(EncoderLimit.side / 2) / max(width, height)))
        guard max(width, height) * factor <= Double(VirtualDisplaySize.maxSide) else { return nil }
        func even(_ side: Double) -> Double { (side * factor / 2).rounded() * 2 }
        return VirtualDesktopMode.surface(width: even(width), height: even(height), turn: 0,
                                           custom: false, scale: nil, fps: fps)
    }

    func open(recipient: String, width: Double, height: Double, fps: Int, still: () -> Bool,
              onActualCreate: (HeadlessWindowPolicy.CreateEvent) -> Void) async -> DesktopDisplays.Display? {
        guard display == nil, !recipient.isEmpty, !Task.isCancelled, still(),
              let size = Self.surface(width: width, height: height, fps: fps),
              let before = VirtualDesktopMode.activeDisplays() else { return nil }

        // The window server remembers arrangements by serial. Keep Mirror distinct from a staged app.
        let hash = SHA256.hash(data: Data("AppShare.Mirror.\(recipient)".utf8))
        let serial = max(1, hash.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
        guard !before.contains(where: {
            CGDisplayVendorNumber($0) == DesktopDisplays.sillVendor &&
            CGDisplayModelNumber($0) == DesktopDisplays.desktopProduct && CGDisplaySerialNumber($0) == serial
        }), still() else { return nil }

        let made: VirtualDisplay
        onActualCreate(.armed)
        do {
            made = try VirtualDisplay(name: "AppShare Mirror", widthPt: size.width, heightPt: size.height,
                                      scale: size.scale, refreshHz: Double(size.hertz),
                                      vendorID: DesktopDisplays.sillVendor,
                                      productID: DesktopDisplays.desktopProduct, serialNum: serial)
        } catch {
            onActualCreate(.failed)
            return nil
        }
        display = made
        onActualCreate(.created)
        made.onTerminated = { [weak self, weak made] in
            Task { @MainActor in
                guard let self, let made, self.display === made else { return }
                self.onLoss?()
                self.stop()
            }
        }
        defer { if target == nil, display === made { stop() } }
        let id = made.displayID
        guard case .dedicated = VirtualDesktopMode.claim(id: id, physical: before, main: CGMainDisplayID()),
              let claim = ledger.noteCreated(lane: .ownedDesktop, object: Self.identity(made), id: id) else { return nil }

        // Do not select a mode after a stop, or while the OS is mirroring a different display here.
        let deadline = ContinuousClock.now + .seconds(3)
        var nextSelect = ContinuousClock.now
        while display === made, !Task.isCancelled, still(), ContinuousClock.now < deadline {
            if Self.dedicated(made) {
                if made.hasRequestedMode, let uuid = WindowCatalog.displayUUID(id)?.lowercased(),
                   ViewerMirrorState.isDisplayID(uuid), made.bounds.origin.x.isFinite, made.bounds.origin.y.isFinite {
                    let stop = DesktopDisplays.Display(id: id, uuid: uuid, frame: made.bounds, role: .sillDesktop,
                                                       refreshHz: made.refreshHz, name: made.name)
                    target = (stop, claim.revision)
                    return stop
                }
                if ContinuousClock.now >= nextSelect {
                    made.selectRequestedMode()
                    nextSelect = ContinuousClock.now + .milliseconds(500)
                }
            }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return nil }
        }
        return nil
    }

    var isLive: Bool {
        guard let display, let (stop, revision) = target else { return false }
        return ledger.authorizes(lane: .ownedDesktop, object: Self.identity(display), id: stop.id,
                                 revision: revision) && display.displayID == stop.id
            && Self.dedicated(display) && display.bounds == stop.frame && display.hasRequestedMode
            && WindowCatalog.displayUUID(stop.id)?.lowercased() == stop.uuid
    }

    private static func identity(_ display: VirtualDisplay) -> UInt64 {
        UInt64(UInt(bitPattern: ObjectIdentifier(display)))
    }

    private static func dedicated(_ display: VirtualDisplay) -> Bool {
        let id = display.displayID
        return display.isAlive && id != 0 && id != CGMainDisplayID()
            && CGDisplayIsOnline(id) > 0 && CGDisplayIsActive(id) > 0 && CGDisplayIsInMirrorSet(id) == 0
            && CGDisplayVendorNumber(id) == display.vendorID && CGDisplayModelNumber(id) == display.productID
            && CGDisplaySerialNumber(id) == display.serialNum
    }

    func stop() {
        target = nil
        ledger.tearDown(.stop, lane: .ownedDesktop)
        display?.destroy()
        display = nil
    }
}
