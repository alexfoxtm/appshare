import Foundation
import CoreGraphics

/// Host-approved Virtual Desktop for one paired recipient.
///
/// The default share stays the existing one-window scope. This mode starts only when the Mac has
/// turned it on for one exact paired device and that device advertises `Hello.virtualDesktop`.
/// Capture is a display AppShare created for the session. A physical display, the main display,
/// and a display that already existed are refused.
///
/// Headless Mac display (Sill #395, `HeadlessDesktopPolicy`) is a different owner. This mode never
/// creates a display because no physical screen works, never adopts `CGMainDisplayID`, and never
/// calls that policy. The two meet only at this rule: an id that is main, or that was already on
/// the Mac, is not a dedicated display.
///
/// Upstream Sill #408 (`dbd9ec65`) and #452 (`60dc694c`) keep a desktop for any showing device,
/// including 30 seconds after the last one leaves and while the Mac is locked, and a failed
/// virtual display falls back to the window on the physical screen. AppShare does not. Stop,
/// disconnect, revoke, lock, a stale owner, or a display that is not dedicated ends the session
/// before another frame, and the windows AppShare moved go back to the frames they had.
package enum VirtualDesktopMode {
    /// `Hello.virtualDesktop`. Older peers omit it and stay on the scoped share.
    package static let helloGeneration = 1
    /// What the existing app list shows for an approved choice. Within `WindowPickerState.maxDetail`.
    package static let choiceDetail = "Virtual Desktop"

    /// How long the dedicated display may remain after the grant has already ended, so windows can
    /// be put back. Host-only, from Sill `4a601439` (`vd-keep`): 5 or 30 seconds, 5 by default.
    /// Nothing on the wire. The grant, capture, input and wake do not use this wait.
    package enum Retention: Int, Equatable, Sendable, Codable {
        case five = 5
        case thirty = 30

        package var seconds: Double { Double(rawValue) }

        package static func host(_ seconds: Int) -> Retention? {
            self.init(rawValue: seconds)
        }
    }

    package struct Approval: Equatable, Sendable, Codable {
        package var enabled = false
        /// Base64url fingerprint of the one paired device. Empty until the Mac names one.
        package var recipient = ""
        package var bundleIDs: [String] = []
        /// Pointer and keyboard. Viewing this display does not include them.
        package var control = false
        /// Mac-only display hold after the grant ends. Not a permission and not sent to a device.
        package var retention: Retention = .five

        package init(enabled: Bool = false, recipient: String = "", bundleIDs: [String] = [],
                     control: Bool = false, retention: Retention = .five) {
            self.enabled = enabled
            self.recipient = recipient
            self.bundleIDs = bundleIDs
            self.control = control
            self.retention = retention
        }

        package func normalized() -> Approval {
            var copy = self
            copy.recipient = Self.recipient(recipient) ?? ""
            var seen: Set<String> = []
            copy.bundleIDs = bundleIDs.compactMap { bundleID($0) }.filter { seen.insert($0).inserted }
            return copy
        }

        package static func recipient(_ text: String) -> String? {
            guard !text.isEmpty, text.count <= 128,
                  text.unicodeScalars.allSatisfy({
                      ($0.value >= 0x30 && $0.value <= 0x39) ||
                      ($0.value >= 0x41 && $0.value <= 0x5A) ||
                      ($0.value >= 0x61 && $0.value <= 0x7A) ||
                      $0 == "-" || $0 == "_"
                  }) else { return nil }
            return text
        }
    }

    package struct Request: Equatable {
        package var approval: Approval
        package var paired: Bool
        package var recipient: String
        package var peerGeneration: Int?
        package var bundleID: String
        package var locked: Bool
        package var offConsole: Bool
        package var revoked: Bool
        package var connected: Bool
        package var owner: UInt64
        package var permissionChanges: [String]
        /// Screen sign-in must not be treated as permission to open this mode.
        package var screenSignInBypass: Bool

        package init(approval: Approval, paired: Bool, recipient: String, peerGeneration: Int?, bundleID: String,
                     locked: Bool, offConsole: Bool, revoked: Bool, connected: Bool, owner: UInt64,
                     permissionChanges: [String] = [], screenSignInBypass: Bool = false) {
            self.approval = approval
            self.paired = paired
            self.recipient = recipient
            self.peerGeneration = peerGeneration
            self.bundleID = bundleID
            self.locked = locked
            self.offConsole = offConsole
            self.revoked = revoked
            self.connected = connected
            self.owner = owner
            self.permissionChanges = permissionChanges
            self.screenSignInBypass = screenSignInBypass
        }
    }

    package enum Reason: Equatable, CustomStringConvertible {
        case notPaired
        case revoked
        case disconnected
        case locked
        case offConsole
        case unapprovedApp
        case staleOwner
        case permission
        case lockBypass
        case physicalDisplay
        case displayUnavailable
        case unapprovedWindow
        case provenance

        package var description: String {
            switch self {
            case .notPaired: return "the device is not paired"
            case .revoked: return "the device was removed"
            case .disconnected: return "the device disconnected"
            case .locked: return "this Mac is locked"
            case .offConsole: return "this session is off the console"
            case .unapprovedApp: return "that app is not approved for Virtual Desktop"
            case .staleOwner: return "that session already ended"
            case .permission: return "Virtual Desktop does not add a permission"
            case .lockBypass: return "signing in does not open Virtual Desktop"
            case .physicalDisplay: return "Virtual Desktop does not use a physical display"
            case .displayUnavailable: return "the dedicated display is not available"
            case .unapprovedWindow: return "an unapproved window is on the dedicated display"
            case .provenance: return "the dedicated display changed"
            }
        }
    }

    /// The display object this session created. A vendor or product id is not a binding.
    /// Headless display support owns topology for a Mac with no working screen. This binding only
    /// records the object, id and topology revision we observed, and drops the session when they move.
    package struct Binding: Equatable, Sendable {
        package var objectID: UInt64
        package var displayID: UInt32
        package var topology: UInt64
        /// `DisplayTopology` revision for `Lane.ownedDesktop`. Zero is not a lease.
        package var lease: UInt64
        package init(objectID: UInt64, displayID: UInt32, topology: UInt64, lease: UInt64 = 0) {
            self.objectID = objectID
            self.displayID = displayID
            self.topology = topology
            self.lease = lease
        }
    }

    package struct Observation: Equatable, Sendable {
        package var objectID: UInt64
        package var displayID: UInt32
        package var topology: UInt64
        package var mirrored = false
        package var headlessMain = false
        package var physical = false
        package var main = false
        /// The display list could not be read. That is not a saved binding.
        package var unreadable = false
        package init(objectID: UInt64, displayID: UInt32, topology: UInt64, mirrored: Bool = false,
                     headlessMain: Bool = false, physical: Bool = false, main: Bool = false,
                     unreadable: Bool = false) {
            self.objectID = objectID
            self.displayID = displayID
            self.topology = topology
            self.mirrored = mirrored
            self.headlessMain = headlessMain
            self.physical = physical
            self.main = main
            self.unreadable = unreadable
        }
    }

    package enum EndReason: Equatable {
        /// The device stopped or disconnected. The grant ends now. The display may remain for the
        /// host's 5 or 30 seconds, with no capture, input or wake.
        case stopped
        case lock, revoke, viewerDisconnect, offConsole, approval, provenance, quit
    }

    package enum Route: Equatable {
        /// Existing one-window share. This is the default, not a failed Virtual Desktop.
        case scoped
        case virtualDesktop
        case deny(Reason)
    }

    package enum Claim: Equatable {
        case dedicated(UInt32)
        case physical(UInt32)
        case main(UInt32)
        case missing
    }

    package struct WindowSnap: Equatable {
        package var id: UInt32
        package var bundleID: String
        package var frame: CGRect
        package var layer: Int
        package var pid: Int32
        package init(id: UInt32, bundleID: String, frame: CGRect, layer: Int = 0, pid: Int32 = 0) {
            self.id = id
            self.bundleID = bundleID
            self.frame = frame
            self.layer = layer
            self.pid = pid
        }
    }

    package struct Move: Equatable {
        package var id: UInt32
        package var frame: CGRect
        package init(id: UInt32, frame: CGRect) {
            self.id = id
            self.frame = frame
        }
    }

    package struct Resources: Equatable {
        package var displays = 0
        package var wakes = 0
    }

    package struct Session: Equatable {
        package var owner: UInt64
        package var recipient: String
        package var bundleID: String
        package var displayID: UInt32
        package var homes: [UInt32: CGRect]
        package var resources: Resources
        package var binding: Binding
        package var control: Bool
        package var grant: UUID
        package var retention: Retention
    }

    package struct Ended: Equatable {
        package var homes: [Move]
        package var resources: Resources
        /// The publication is already gone. True when this call ended it.
        package var grantRevoked: Bool
        /// The display object may be destroyed now. False only while a stop or disconnect is inside
        /// the host's wait, and the grant is already revoked.
        package var releaseDisplay: Bool
    }

    /// The frame rate Virtual Desktop asks of the existing pipeline. It does not add a cap.
    /// `StreamRate` still holds the encoder to the hardware budget.
    package static func frameRate(_ fps: Int) -> Int { fps }

    /// What the scoped server may deliver. A physical desktop picture stays denied.
    /// A verified surface is delivered only for a surface grant, and a window picture
    /// is delivered only for an ordinary window grant.
    package enum PictureKind: Equatable {
        case placeholder, display, window, verifiedSurface
    }

    package static func delivers(picture: PictureKind, surfaceGrant: Bool, locked: Bool,
                                 epochMatches: Bool, catalogMatches: Bool, recipientMatches: Bool,
                                 grantAllows: Bool) -> Bool {
        guard !locked, epochMatches, catalogMatches, recipientMatches, grantAllows else { return false }
        if surfaceGrant { return picture == .verifiedSurface }
        return picture == .window
    }

    /// The recipient's negotiated display. Fit and rotation use the device's panel.
    /// Custom size, scale and rate stay inside the virtual-display limits. Nil is a refusal,
    /// not a substitute rectangle.
    package struct Surface: Equatable {
        package var width: Int
        package var height: Int
        package var scale: Int
        package var hertz: Int
        /// The rate the viewer asked for. The encoder still runs through `StreamRate.capped`.
        package var fps: Int
    }

    package static func surface(width: Double, height: Double, turn: Int, custom: Bool,
                                scale: Double?, fps: Int) -> Surface? {
        guard (0...3).contains(turn), width.isFinite, height.isFinite, fps >= 24, fps <= 120 else { return nil }
        // The viewer measured the panel after rotation. Applying `turn` again would swap a second time.
        let wide = width
        let high = height
        let points = 320.0...8192.0
        guard points.contains(wide), points.contains(high) else { return nil }
        let chosenScale: Int
        if custom {
            guard let scale, scale == 1 || scale == 2, boundedCustom(width: wide, height: high) != nil else { return nil }
            chosenScale = Int(scale)
        } else {
            chosenScale = 2
        }
        let hertz = fps >= 90 ? 120 : 60
        let w = Int(wide.rounded(.down)) & ~1
        let h = Int(high.rounded(.down)) & ~1
        guard w >= 320, h >= 240 else { return nil }
        return Surface(width: w, height: h, scale: chosenScale, hertz: hertz, fps: fps)
    }

    /// Delivered cadence matches the rate the encoder was asked to run, and the reported
    /// frame age is the age that was measured.
    package struct Cadence: Equatable {
        package var asked: Int
        package var pixels: Int
        package var software: Bool
        package var delivered: Int
        package var frameAgeMs: Int
        package var reportedAgeMs: Int
    }

    package static func cadenceMatches(_ sample: Cadence) -> Bool {
        let expected = StreamRate.capped(frameRate(sample.asked), pixels: sample.pixels, software: sample.software)
        return sample.delivered == expected && sample.frameAgeMs == sample.reportedAgeMs && sample.frameAgeMs >= 0
    }

    /// The approved marker is inside the selected window. The excluded marker is not in the frame.
    /// A display-sized frame fails even when the approved marker is named.
    package static func seesApprovedMarker(frameIsSelectedWindow: Bool, captured: String,
                                           approved: String, excluded: String) -> Bool {
        frameIsSelectedWindow && !approved.isEmpty && approved != excluded
            && captured == approved && !captured.contains(excluded)
    }

    /// A start still belongs to this owner. A newer stop, a changed approval, or a moved lock
    /// revision ends it before the next side effect.
    package struct AttemptFence: Equatable {
        package var owner: UInt64
        package var stop: UInt64
        package var approval: Approval
        package var lockRevision: UInt64
        package var epoch: UUID?
        /// The ticket and connection this continuation captured. A later pick does not replace them.
        package var ticket: String = ""
        package var connection: UInt64 = 0
        package var revision: UInt64 = 0
    }

    /// The continuation still names its own connection and the live revision. A missing or newer revision ends it.
    package static func attemptOwns(_ fence: AttemptFence, connection: UInt64, liveRevision: UInt64?) -> Bool {
        guard fence.owner != 0, fence.revision != 0, fence.connection == connection,
              let liveRevision, liveRevision == fence.revision else { return false }
        return true
    }

    /// A waiting list with no grant generation does not reach the live recipient.
    package static func waitingListAdmitted(recipientIsGrant: Bool) -> Bool { !recipientIsGrant }

    /// Software hangs share the existing limit. One more hang does not restart the capture.
    package static func recoveryMayRestart(softwareHangs: Int) -> Bool { softwareHangs <= 3 }

    /// A queued picture is the one this epoch captured. A newer epoch, window, topology,
    /// or a display that is no longer active drops it at drain.
    package struct QueuedFrame: Equatable {
        package var epoch: UUID
        package var liveEpoch: UUID
        package var window: UInt32
        package var liveWindow: UInt32
        package var display: UInt32
        package var liveDisplay: UInt32
        package var displayActive: Bool
        package var topology: UInt64
        package var liveTopology: UInt64
        package var crop: CGRect
        package var liveCrop: CGRect
        package var stream: UInt64 = 0
        package var liveStream: UInt64 = 0
    }

    package static func cropMatches(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1
            && abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
            && a.width >= 40 && a.height >= 40
    }

    package static func queuedFrameAdmitted(_ frame: QueuedFrame) -> Bool {
        frame.epoch == frame.liveEpoch && frame.window != 0 && frame.window == frame.liveWindow
            && frame.display != 0 && frame.display == frame.liveDisplay
            && frame.displayActive && frame.topology == frame.liveTopology
            && frame.stream == frame.liveStream
            && cropMatches(frame.crop, frame.liveCrop)
    }

    /// The geometry a sample observed, compared with the binding published for that capture.
    package struct Sample: Equatable, Sendable {
        package var epoch: UUID
        package var window: UInt32
        package var display: UInt32
        package var topology: UInt64
        package var crop: CGRect
        package var stream: UInt64
    }

    /// The sample's window, display, topology, crop and stream are the published binding.
    /// A snapshot compared with itself is not this check.
    package static func sampleAdmitted(_ sample: Sample, bound: Sample) -> Bool {
        sample.epoch == bound.epoch && sample.window != 0 && sample.window == bound.window
            && sample.display != 0 && sample.display == bound.display
            && sample.topology == bound.topology && sample.stream == bound.stream
            && cropMatches(sample.crop, bound.crop)
    }

    /// What ScreenCaptureKit attached to the sample buffer that carries the pixels. A field is nil when
    /// the key was absent or its value was not a rectangle or a number.
    package struct FrameAttachment: Equatable, Sendable {
        package var screenRect: CGRect?
        package var contentRect: CGRect?
        package var contentScale: Double?
        package init(screenRect: CGRect?, contentRect: CGRect?, contentScale: Double?) {
            self.screenRect = screenRect
            self.contentRect = contentRect
            self.contentScale = contentScale
        }
    }

    package enum FrameProof: Equatable, Sendable {
        case proven
        /// No attachment, or one of the three fields is missing.
        case unavailable
        /// The fields do not describe one rectangle in points.
        case incompatible
        /// A rectangle in points that is not the binding's.
        case mismatched
    }

    /// Whether the sample's own attachment places its pixels on the binding's rectangle.
    ///
    /// SCStream.h gives `SCStreamFrameInfoScreenRect` as "the onscreen location of the captured content"
    /// and names neither its units nor its origin. Two things keep that from being a guess. The size is
    /// compared with the content's own size in points, which the header does define: `contentRect` is
    /// "in points in surface" and `contentScale` is the factor "from original content size to its size
    /// in surface". Then the rectangle has to be `expected`, the binding's crop on the binding's display
    /// in the global points the window server uses, origin at the main display's top-left. The stream is
    /// a filter of the selected window alone (`desktopIndependentWindow`), with no source rectangle, so
    /// "the captured content" is that window and nothing else: the filter names whose pixels these are,
    /// and this attachment says where they were when they were composed. Any other unit, origin or place
    /// is not proven, and the frame is not sent.
    package static func frameProof(_ attached: FrameAttachment?, expected: CGRect) -> FrameProof {
        guard let attached else { return .unavailable }
        guard let screen = attached.screenRect, let content = attached.contentRect,
              let scale = attached.contentScale else { return .unavailable }
        guard rectangleKnown(screen), rectangleKnown(content), scale.isFinite, scale > 0 else { return .incompatible }
        guard abs(content.width / scale - screen.width) <= 1,
              abs(content.height / scale - screen.height) <= 1 else { return .incompatible }
        guard rectangleKnown(expected), cropMatches(screen, expected) else { return .mismatched }
        return .proven
    }

    private static func rectangleKnown(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite && rect.origin.x.isFinite && rect.origin.y.isFinite
            && rect.width.isFinite && rect.height.isFinite && rect.width > 0 && rect.height > 0
    }

    /// The capture filter is the selected window where it was placed, drawn at the surface's own scale.
    /// A window filter is not scaled to the buffer, so any other scale is not the negotiated picture.
    package static func filterTarget(window: UInt32, placed: UInt32, frame: CGRect?, expected: CGRect,
                                     filterScale: Double, surfaceScale: Int) -> Bool {
        guard window != 0, window == placed, let frame, rectangleKnown(frame), rectangleKnown(expected),
              cropMatches(frame, expected), filterScale.isFinite, surfaceScale > 0 else { return false }
        return abs(filterScale - Double(surfaceScale)) < 0.01
    }

    package enum ProofVerdict: Equatable, Sendable {
        /// The published binding admits the sample. That binding has a proof now.
        case admitted
        /// Nothing is published for this capture yet. The sample waits for the binding that names it.
        case pending
        /// The published binding of this capture and stream does not admit the sample. It is closed.
        case refused
        /// Another capture or stream. Nothing changed.
        case stale
    }

    /// Which capture may prove frames, what is published for it, and whether a frame of it was proven.
    /// The server keeps one under its lock. Every transition is here, so the capture queue, the network
    /// queue and the main actor cannot disagree about the order.
    ///
    /// `proof` is zero until a frame of the published capture and stream was proven at the published
    /// place. A refused frame takes it away with the binding. A binding published again after that has
    /// none until another frame is proven. Each grant of proof is a new number, so input stamped under
    /// an earlier one does not pass for the next.
    package struct ProofLedger: Equatable, Sendable {
        package private(set) var producer: UUID?
        package private(set) var bound: Sample?
        package private(set) var proven: Sample?
        package private(set) var proof: UInt64 = 0
        private var serial: UInt64 = 0
        package init() {}

        private mutating func next() -> UInt64 {
            serial &+= 1
            if serial == 0 { serial = 1 }
            return serial
        }

        /// A start announces its capture, or a stop announces none. What another capture left is forgotten.
        package mutating func begin(_ epoch: UUID?) {
            guard producer != epoch else { return }
            producer = epoch
            bound = nil
            proven = nil
            proof = 0
        }

        /// The main actor publishes or closes the binding. A binding for another capture is not published.
        /// One that is already published and proven keeps its proof. Otherwise the last proven sample
        /// has to be one this binding admits.
        package mutating func publish(_ binding: Sample?) {
            guard let binding, let producer, binding.epoch == producer else {
                bound = nil
                proof = 0
                return
            }
            let kept = proof != 0 && bound.map { VirtualDesktopMode.sampleAdmitted(binding, bound: $0) } == true
            bound = binding
            if kept { return }
            proof = proven.map { VirtualDesktopMode.sampleAdmitted($0, bound: binding) } == true ? next() : 0
        }

        /// One frame whose own attachment and live read agree. Only the announced capture's frame counts,
        /// and only the published stream's frame can open or close what is published.
        package mutating func prove(_ sample: Sample) -> ProofVerdict {
            guard let producer, sample.epoch == producer else { return .stale }
            guard let bound else {
                proven = sample
                return .pending
            }
            guard bound.stream == sample.stream else { return .stale }
            guard VirtualDesktopMode.sampleAdmitted(sample, bound: bound) else {
                self.bound = nil
                proven = nil
                proof = 0
                return .refused
            }
            proven = sample
            if proof == 0 { proof = next() }
            return .admitted
        }

        /// A frame of `epoch` and `stream` failed its proof. The binding and the proof go only when they
        /// are that capture's and that stream's. A late callback of an earlier stream changes nothing.
        @discardableResult
        package mutating func invalidate(epoch: UUID, stream: UInt64) -> Bool {
            guard let producer, epoch == producer else { return false }
            if let bound, bound.stream != stream { return false }
            if let proven, proven.stream != stream { return false }
            bound = nil
            proven = nil
            proof = 0
            return true
        }

        /// What every send path and input admission may use: the binding, once a frame of it is proven.
        package var live: Sample? { proof != 0 ? bound : nil }

        package func currentProof(for epoch: UUID?) -> UInt64 {
            guard let epoch, let bound, bound.epoch == epoch else { return 0 }
            return proof
        }
    }

    /// How long a published binding may wait for a proven frame before the session ends.
    package static let proofWait: TimeInterval = 3

    package enum ProofOutcome: Equatable, Sendable { case proven, waiting, overdue }

    /// `since` is when the binding was armed, or when it was last seen proven. A clock that cannot be
    /// read, or one that ran backwards, is overdue.
    package static func proofOutcome(proof: UInt64, since: TimeInterval?, now: TimeInterval) -> ProofOutcome {
        if proof != 0 { return .proven }
        guard let since, since.isFinite, now.isFinite, now >= since, now - since < proofWait else { return .overdue }
        return .waiting
    }

    /// The window server's current bounds. Safe on the capture queue; it does not touch the coordinator.
    package static func liveBounds(of id: UInt32) -> CGRect? {
        guard id != 0,
              let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(id)) as? [[String: Any]],
              let bounds = list.first?[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: bounds as CFDictionary)
    }

    /// The active displays other than the dedicated one, as one number. Never zero.
    package static func topologyHash(_ ids: Set<UInt32>) -> UInt64 {
        var hash: UInt64 = 14695981039346656037
        for id in ids.sorted() {
            hash ^= UInt64(id)
            hash &*= 1099511628211
        }
        return hash == 0 ? 1 : hash
    }

    /// Nil when the display list cannot be read or is empty.
    package static func activeDisplays() -> Set<UInt32>? {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success, count > 0 else { return nil }
        return Set(ids.prefix(Int(count)).map { $0 })
    }

    /// What the window server reports for one frame: the display that holds the window,
    /// the other active displays, and the window's place on that display.
    package struct LiveSurface: Equatable, Sendable {
        package var display: UInt32
        package var topology: UInt64
        package var crop: CGRect
        package init(display: UInt32, topology: UInt64, crop: CGRect) {
            self.display = display
            self.topology = topology
            self.crop = crop
        }
    }

    /// The facts `liveSurface` read, so the rule is checked without a display.
    package struct SurfaceReading: Equatable {
        package var owned: UInt32
        package var active: Set<UInt32>?
        package var mirrored: Bool
        package var main: UInt32
        package var displayBounds: CGRect
        package var windowBounds: CGRect?
        package init(owned: UInt32, active: Set<UInt32>?, mirrored: Bool, main: UInt32,
                     displayBounds: CGRect, windowBounds: CGRect?) {
            self.owned = owned
            self.active = active
            self.mirrored = mirrored
            self.main = main
            self.displayBounds = displayBounds
            self.windowBounds = windowBounds
        }
    }

    /// Display 0 when the dedicated display is gone, mirrored, main, or does not hold the window.
    /// Topology 0 when the list cannot be read. Neither matches a published binding.
    package static func liveSurface(_ reading: SurfaceReading) -> LiveSurface {
        guard reading.owned != 0, let active = reading.active else {
            return LiveSurface(display: 0, topology: 0, crop: .zero)
        }
        let topology = topologyHash(active.subtracting([reading.owned]))
        guard active.contains(reading.owned), !reading.mirrored, reading.main != reading.owned,
              let frame = reading.windowBounds,
              let crop = localCrop(frame, display: reading.displayBounds) else {
            return LiveSurface(display: 0, topology: topology, crop: .zero)
        }
        return LiveSurface(display: reading.owned, topology: topology, crop: crop)
    }

    /// Read from the window server now. Safe on the capture queue; it does not touch the coordinator.
    package static func liveSurface(window: UInt32, owned: UInt32) -> LiveSurface {
        liveSurface(SurfaceReading(owned: owned, active: activeDisplays(),
                                   mirrored: owned != 0 && CGDisplayIsInMirrorSet(owned) != 0,
                                   main: CGMainDisplayID(),
                                   displayBounds: owned == 0 ? .null : CGDisplayBounds(owned),
                                   windowBounds: liveBounds(of: window)))
    }

    /// The binding one completed start left for its pipeline. A retarget disarms it before its first
    /// change, and only that start's epoch and window arm it again.
    package struct CaptureArm: Equatable {
        package var epoch: UUID
        package var window: UInt32
        package var armed: Bool
        package init(epoch: UUID, window: UInt32, armed: Bool) {
            self.epoch = epoch
            self.window = window
            self.armed = armed
        }
    }

    /// The binding may be published for `epoch` only while that start is armed and still names the window.
    package static func bindingPublishable(_ arm: CaptureArm?, epoch: UUID, window: UInt32) -> Bool {
        guard let arm, arm.armed, window != 0 else { return false }
        return arm.epoch == epoch && arm.window == window
    }

    /// A retarget that ended without a replacement pipeline may arm the binding it disarmed only when it is
    /// still the live revision and the capture and window are the ones that binding named.
    package static func bindingResumable(_ arm: CaptureArm?, revision: UInt64, liveRevision: UInt64?,
                                         liveEpoch: UUID?, window: UInt32) -> Bool {
        guard let arm, !arm.armed, revision != 0, liveRevision == revision, window != 0 else { return false }
        return arm.epoch == liveEpoch && arm.window == window
    }

    /// What a retarget may do once its replacement pipeline is installed. The coordinator materializes
    /// the candidate catalog and finishes the live contents and geometry reads before this decision.
    /// The committed catalog, the arm and the watcher are one publication, and only when the final
    /// placement still matches and the original ticket still holds. Either of those failing, while this
    /// revision still owns the attempt, tears that revision down: the capture is already the new one, so
    /// it is not left armed and the binding it replaced is not resumed. A successor is left alone. Any
    /// other miss resumes the disarmed binding.
    package enum RetargetCommit: Equatable { case commit, tearDown, resume }

    package static func retargetCommit(ticketHolds: Bool, contentsAllowed: Bool, geometryMatches: Bool,
                                       grantMatches: Bool, framesAllowed: Bool, epochReady: Bool,
                                       attemptCurrent: Bool, ownsRevision: Bool) -> RetargetCommit {
        let finalPlacement = contentsAllowed && geometryMatches
        if ticketHolds && finalPlacement && grantMatches && framesAllowed && epochReady && attemptCurrent {
            return .commit
        }
        if ownsRevision && (!ticketHolds || !finalPlacement) {
            return .tearDown
        }
        return .resume
    }

    /// One capture start owns the stream slot. A start that a later one overtook while it waited
    /// installs nothing, and stops the stream it made.
    package struct CaptureReservation: Equatable {
        package private(set) var latest: UInt64 = 0
        package init() {}
        package mutating func reserve() -> UInt64 {
            latest &+= 1
            if latest == 0 { latest = 1 }
            return latest
        }
        package func owns(_ ticket: UInt64) -> Bool { ticket != 0 && ticket == latest }

        /// The owner of the capture ended. A start that reserved before this and has not installed yet
        /// owns nothing now.
        package mutating func revoke() { _ = reserve() }

        /// One step, under the caller's lock: the start that still owns the slot takes the installed
        /// stream out of it, to stop it, and drops the callbacks that stream installed. A start that
        /// was overtaken or revoked takes nothing, and the stream its successor installed stays where
        /// it is, callbacks included. An empty slot has no predecessor, so its callbacks stay.
        package func detach<Stream, Frame, Attached>(_ ticket: UInt64, from installed: inout Stream?,
                                                     frame: inout Frame?, attached: inout Attached?) -> (owned: Bool, previous: Stream?) {
            guard owns(ticket) else { return (false, nil) }
            let previous = installed
            installed = nil
            if previous != nil {
                frame = nil
                attached = nil
            }
            return (true, previous)
        }
    }

    /// What the network queue saw when it admitted one input message.
    package struct InputAdmission: Equatable, Sendable {
        package var grant: UUID
        package var recipient: UInt64
        package var epoch: UUID?
        package var window: UInt32
        /// The proof the binding had when the event was admitted. Zero when it had none.
        package var proof: UInt64
        package init(grant: UUID, recipient: UInt64, epoch: UUID?, window: UInt32, proof: UInt64) {
            self.grant = grant
            self.recipient = recipient
            self.epoch = epoch
            self.window = window
            self.proof = proof
        }
    }

    /// The proof an event was admitted under is still the binding's. No proof admits nothing.
    package static func proofHolds(_ stamp: UInt64, live: UInt64) -> Bool { stamp != 0 && stamp == live }

    /// The event still belongs to the grant, recipient, capture and window that admitted it, that
    /// binding is still armed, and the frame proof it was admitted under is still the binding's. An
    /// event admitted with no published, proven capture belongs to none.
    package static func inputOwns(_ admitted: InputAdmission?, sender: UInt64, liveGrant: UUID?,
                                  liveRecipient: UInt64, liveEpoch: UUID?, liveWindow: UInt32, armed: Bool,
                                  liveProof: UInt64) -> Bool {
        guard let admitted, let epoch = admitted.epoch, armed, sender != 0, admitted.window != 0,
              proofHolds(admitted.proof, live: liveProof) else { return false }
        return admitted.recipient == sender && liveRecipient == sender && liveGrant == admitted.grant
            && liveEpoch == epoch && liveWindow == admitted.window
    }

    /// Parameter sets of a verified surface go out only with a sample the binding still admits when the
    /// network queue takes them. Any other picture's are not this rule's.
    package static func parameterSetsAdmitted(verifiedSurface: Bool, sampleAdmitted: Bool?) -> Bool {
        !verifiedSurface || sampleAdmitted == true
    }

    /// Whether a live publication may be reported as the current Virtual Desktop grant. The host's
    /// session exists from the display claim, before the window is placed, and its control flag is
    /// the request's, not what a recipient was granted; only a verified publication that matches
    /// the grant says who the viewer is and whether it controls.
    package static func grantReported(live: UUID?, verifiedSurface: Bool, grant: UUID?) -> Bool {
        guard let grant, let live else { return false }
        return verifiedSurface && live == grant
    }

    package enum InputRoute: Equatable, Sendable { case verifiedSurface, ordinary }

    /// Input the network queue admitted for a verified surface goes to that grant's own check, and to
    /// nothing else, whatever shares the connection by the time the main actor takes it.
    package static func inputRoute(stamped: Bool, virtualPending: Bool) -> InputRoute {
        stamped || virtualPending ? .verifiedSurface : .ordinary
    }

    /// A revision may go on only while the ticket of its own pick and a ticket it took over from the
    /// start it replaced are both inside their deadlines. `nil` is no such ticket.
    package static func pickHolds(own: Bool?, owed: Bool?) -> Bool { own != false && owed != false }

    /// The process that owns the window about to be moved is the one the pick named, in the launch the
    /// pick verified. A launch that was carried has to match now; the same PID from another launch does not.
    package static func placementOwner(expectedPID: Int32, windowPID: Int32, launchCarried: Bool, launchMatches: Bool) -> Bool {
        guard windowPID > 0 else { return false }
        if expectedPID != 0, expectedPID != windowPID { return false }
        return !launchCarried || launchMatches
    }

    /// A start that a ticketless revision of the same owner and connection replaced hands that
    /// revision its picker ticket. A new pick brings its own ticket and inherits nothing.
    package static func successorInheritsPick(replaced: AttemptFence?, owner: UInt64, connection: UInt64,
                                              successorHasTicket: Bool, replacedOwesPick: Bool) -> Bool {
        guard let replaced, !successorHasTicket, replacedOwesPick, owner != 0 else { return false }
        return replaced.owner == owner && replaced.connection == connection
    }

    /// The frame a window had before AppShare first moved it. A later placement does not replace it.
    package static func firstHome(recorded: CGRect?, current: CGRect) -> CGRect { recorded ?? current }

    /// Where a window that already has a home is after a later placement. Verified: the new frame.
    /// Rolled back and read back: the previous frame. Neither: unknown, and the first home is restored at the end.
    package static func replaced(previous: CGRect, asked: CGRect, verified: Bool,
                                 rollbackConfirmed: Bool) -> (placed: CGRect, landed: Bool) {
        if verified { return (asked, true) }
        if rollbackConfirmed { return (previous, true) }
        return (previous, false)
    }

    /// A running row names one process. Workspace must hand back that process, not another copy of the bundle.
    package static func rowProcess(rowPID: Int32, returnedPID: Int32, rowIdentityMatches: Bool) -> Bool {
        rowPID > 0 && rowPID == returnedPID && rowIdentityMatches
    }

    /// Display-local crop placed back into the display's global frame.
    package static func boundFrame(_ local: CGRect, on display: CGRect) -> CGRect {
        CGRect(x: display.minX + local.minX, y: display.minY + local.minY, width: local.width, height: local.height)
    }

    /// Custom size is one of these even point sizes. Fit uses the panel instead.
    package static let customChoices: [(width: Int, height: Int)] = [(1280, 800), (1600, 900), (1920, 1080)]

    package static func boundedCustom(width: Double, height: Double) -> (width: Int, height: Int)? {
        let wide = Int(width.rounded())
        let high = Int(height.rounded())
        return customChoices.first { $0.width == wide && $0.height == high }
    }

    /// A second connection is not the live recipient, even when it presents the same pairing key.
    package static func pickerReserved(liveOwner: UInt64?, connectionOwner: UInt64?) -> Bool {
        guard let liveOwner, liveOwner != 0 else { return false }
        return connectionOwner != liveOwner
    }

    /// The display this attempt acquired is still that attempt's revision.
    /// A newer revision under the same owner and grant is a successor and is left running.
    package static func releaseAcquired(sessionOwner: UInt64, acquiredOwner: UInt64, acquiredRevision: UInt64, liveRevision: UInt64?) -> Bool {
        acquiredOwner != 0 && acquiredRevision != 0 && sessionOwner == acquiredOwner && liveRevision == acquiredRevision
    }

    /// The frontmost window at the point, including a menu or panel. A different id is not the approved window.
    package static func hitTarget(front: UInt32, approved: UInt32) -> Bool {
        front != 0 && front == approved
    }

    /// Replay belongs to the sender that queued it, the live recipient, that grant and window, and the capture epoch.
    package static func replayOwns(sender: UInt64, eventSender: UInt64, grant: UUID, liveGrant: UUID?, window: UInt32, liveWindow: UInt32, epoch: UUID, liveEpoch: UUID?) -> Bool {
        sender != 0 && sender == eventSender && liveGrant == grant && window != 0 && window == liveWindow && liveEpoch == epoch
    }

    /// A failed placement keeps the original home. A partial write is not a later move by the person at the Mac.
    package static func failedPlacementKeepsHome(readBackMatches: Bool) -> Bool { !readBackMatches }

    /// The previous window has left only when the inventory was read and it is absent.
    package static func previousLeft(inventoryRead: Bool, stillThere: Bool) -> Bool {
        inventoryRead && !stillThere
    }

    /// Ordinary cleanup may reset and stop only its own epoch, and never while a virtual grant is current.
    package static func cleanupOwns(virtualGrant: Bool, epoch: UUID, liveEpoch: UUID) -> Bool {
        !virtualGrant && epoch == liveEpoch
    }

    /// The point is inside the approved window, that window is the one under the point, and both sit on the owned display.
    package static func hitAdmitted(point: CGPoint, under: UInt32, approved: UInt32, frame: CGRect, display: CGRect) -> Bool {
        approved != 0 && under == approved && frame.contains(point) && display.contains(point)
            && geometryKnown(frame, on: display)
    }

    /// Keyboard follows the retained Accessibility element, not a window with the same frame.
    package static func focusAdmitted(sameElement: Bool) -> Bool { sameElement }

    /// The home record stays until read-back confirms it, or the Mac user has moved the window.
    package static func homeRecordKept(confirmed: Bool, userMoved: Bool) -> Bool { !confirmed && !userMoved }

    /// A placement that never read back as the destination is not a later user move.
    /// The first home stays until a later read-back confirms the restore.
    package static func partialHomeKept(landed: Bool, confirmed: Bool) -> Bool { !landed && !confirmed }

    /// The process Workspace returned is the bundle that was approved.
    package static func launchedProcess(bundleURL: URL, returnedURL: URL?, pid: Int32, terminated: Bool, identityMatches: Bool, bundleID: String, returnedBundleID: String) -> Bool {
        pid > 0 && !terminated && identityMatches && !bundleID.isEmpty && bundleID == returnedBundleID
            && returnedURL?.resolvingSymlinksInPath() == bundleURL.resolvingSymlinksInPath()
    }

    /// The next window is placed only after the previous one has left the owned display.
    package static func retargetMayPlace(previousStillOnDisplay: Bool) -> Bool { !previousStillOnDisplay }

    /// Normalized wire coordinates land inside the approved window's current global frame.
    /// The point is in that frame's space, which is what the injector posts.
    package static func globalTarget(x: Double, y: Double, window: CGRect) -> CGPoint? {
        guard window.width >= 1, window.height >= 1, x.isFinite, y.isFinite, x >= 0, x <= 1, y >= 0, y <= 1 else { return nil }
        let point = CGPoint(x: window.minX + CGFloat(x) * window.width, y: window.minY + CGFloat(y) * window.height)
        let inside = CGRect(x: window.minX, y: window.minY, width: window.width + 0.5, height: window.height + 0.5)
        return inside.contains(point) ? point : nil
    }

    /// A window belongs to the approved app when its bundle is that app, or a helper whose bundle
    /// extends it the way `RunningApps.extends` does: case-insensitive, the parent is not empty,
    /// and the window bundle is the parent plus a dot suffix. An empty bundle, an unrelated
    /// bundle, and a bundle that only shares a prefix are not the app.
    package static func approves(_ windowBundle: String, approved: String) -> Bool {
        let id = windowBundle.lowercased()
        let base = approved.lowercased()
        guard !base.isEmpty, !id.isEmpty else { return false }
        return id == base || id.hasPrefix(base + ".")
    }

    /// The process placed for a choice macOS listed with no process id. The window's own pid is
    /// used when that window belongs to the approved app. pid -1 is never returned. Several
    /// processes, or none, is not one window.
    package static func windowProcess(_ windows: [WindowSnap], approved: String, exact: UInt32 = 0) -> Int32? {
        let rows = windows.filter { window in
            Self.approves(window.bundleID, approved: approved) && window.pid > 0 && window.layer == 0
                && window.id != 0 && !window.frame.isNull && !window.frame.isInfinite
                && window.frame.width >= 40 && window.frame.height >= 40
                && window.frame.origin.x.isFinite && window.frame.origin.y.isFinite
        }
        if exact != 0 { return rows.first { $0.id == exact }?.pid }
        let pids = Set(rows.map(\.pid))
        guard pids.count == 1, let pid = pids.first else { return nil }
        return pid
    }

    /// The window the ticket named, on whichever display currently contains it.
    /// A window that only exists on the destination cannot be the source of the move.
    /// A helper whose bundle extends the approved app is that app's window, and it keeps its own pid.
    package static func sourceWindow(_ windows: [WindowSnap], approved: String, exact: UInt32?, pid: Int32? = nil) -> WindowSnap? {
        let rows = windows.filter { window in
            Self.approves(window.bundleID, approved: approved) && window.layer == 0 && window.id != 0
                && (pid == nil || pid == 0 || window.pid == pid)
                && !window.frame.isNull && !window.frame.isInfinite
                && window.frame.width >= 40 && window.frame.height >= 40
                && window.frame.origin.x.isFinite && window.frame.origin.y.isFinite
        }
        if let exact, exact != 0 { return rows.first { $0.id == exact } }
        return rows.count == 1 ? rows[0] : nil
    }

    /// Home is recorded before any Accessibility write. A partial write still restores that home.
    package static func placementKept(homeRecorded: Bool, writesSucceeded: Bool, readBackMatches: Bool) -> Bool {
        homeRecorded && writesSucceeded && readBackMatches
    }

    package static func attemptCurrent(_ fence: AttemptFence, stop: UInt64, approval: Approval,
                                       lockRevision: UInt64, paired: Bool, connected: Bool,
                                       revoked: Bool, locked: Bool, offConsole: Bool,
                                       epoch: UUID?) -> Bool {
        guard fence.owner != 0, fence.stop == stop, fence.lockRevision == lockRevision else { return false }
        guard fence.approval.normalized() == approval.normalized() else { return false }
        guard paired, connected, !revoked, !locked, !offConsole else { return false }
        return fence.epoch == nil || fence.epoch == epoch
    }

    /// Where a window goes on the dedicated display: the same share of the free room, never larger
    /// than that room, in whole points. A flush edge stays flush. This is Sill #452's placement,
    /// aimed at the dedicated display only.
    package static func placed(_ frame: CGRect, from: CGRect, to: CGRect) -> CGRect {
        let width = min(max(frame.width, 0), to.width.rounded(.down))
        let height = min(max(frame.height, 0), to.height.rounded(.down))
        let x = to.minX + share(frame.minX, span: frame.width, roomOrigin: from.minX, room: from.width,
                                dest: to.width, size: width)
        let y = to.minY + share(frame.minY, span: frame.height, roomOrigin: from.minY, room: from.height,
                                dest: to.height, size: height)
        return CGRect(x: x.rounded(), y: y.rounded(), width: width.rounded(.down), height: height.rounded(.down))
    }

    package static func fitted(_ frame: CGRect, to area: CGRect) -> Bool {
        frame.width > area.width.rounded(.down) || frame.height > area.height.rounded(.down)
    }

    /// A new id that was not already on the Mac and is not the main display.
    package static func claim(id: UInt32, physical: Set<UInt32>, main: UInt32) -> Claim {
        guard id != 0 else { return .missing }
        if id == main { return .main(id) }
        if physical.contains(id) { return .physical(id) }
        return .dedicated(id)
    }

    /// A window rectangle the display actually reported. A missing, infinite, or empty
    /// rectangle is refused. Nothing is substituted at the origin.
    package static func geometryKnown(_ frame: CGRect, on display: CGRect) -> Bool {
        guard !frame.isNull, !frame.isInfinite, !display.isNull, !display.isInfinite,
              frame.width >= 40, frame.height >= 40,
              display.width >= 1, display.height >= 1,
              frame.origin.x.isFinite, frame.origin.y.isFinite,
              display.contains(frame) else { return false }
        return true
    }

    /// Windows on the dedicated display, every layer. An approved window must exist.
    /// An empty owner, unknown geometry, or any other bundle is a refusal. A helper whose
    /// bundle extends the approved app is that app. AppShare's own windows are not the picture.
    package static func contentsAllowed(_ windows: [WindowSnap], approved: String, ownBundle: String,
                                        on display: CGRect, exact: UInt32 = 0) -> Bool {
        guard bundleID(approved) != nil else { return false }
        var approvedCount = 0
        var exactFound = exact == 0
        for window in windows {
            guard geometryKnown(window.frame, on: display) else { return false }
            if window.bundleID == ownBundle { continue }
            if window.bundleID.isEmpty { return false }
            if !Self.approves(window.bundleID, approved: approved) { return false }
            approvedCount += 1
            if exact != 0, window.id == exact, window.layer == 0 { exactFound = true }
        }
        return approvedCount >= 1 && exactFound
    }

    /// One verified standard window. An exact pick must be that window. An Apps action
    /// with several windows is a refusal, not a move of all of them.
    package static func oneWindow(_ windows: [WindowSnap], approved: String, exact: UInt32?,
                                  on display: CGRect) -> WindowSnap? {
        let rows = windows.filter {
            Self.approves($0.bundleID, approved: approved) && $0.layer == 0 && geometryKnown($0.frame, on: display)
        }
        if let exact, exact != 0 { return rows.first { $0.id == exact } }
        return rows.count == 1 ? rows[0] : nil
    }

    /// Display-local crop. Global display bounds are not a crop.
    package static func localCrop(_ frame: CGRect, display: CGRect) -> CGRect? {
        guard geometryKnown(frame, on: display) else { return nil }
        let local = CGRect(x: frame.minX - display.minX, y: frame.minY - display.minY,
                           width: frame.width, height: frame.height)
        let bounds = CGRect(x: 0, y: 0, width: display.width, height: display.height)
        guard local.minX >= -0.5, local.minY >= -0.5,
              local.maxX <= bounds.width + 0.5, local.maxY <= bounds.height + 0.5 else { return nil }
        return CGRect(x: max(0, local.minX), y: max(0, local.minY), width: local.width, height: local.height)
    }

    package static func placementVerified(asked: CGRect, readBack: CGRect?) -> Bool {
        guard let readBack, geometryKnown(readBack, on: readBack.insetBy(dx: -1, dy: -1)) || readBack.width >= 40 else { return false }
        return abs(readBack.minX - asked.minX) <= 1 && abs(readBack.minY - asked.minY) <= 1
            && abs(readBack.width - asked.width) <= 1 && abs(readBack.height - asked.height) <= 1
    }

    /// Pointer lands only inside the approved window. Keys land only while that window is focused.
    package static func controlHits(pointer: Bool, point: CGPoint?, focused: UInt32?,
                                    approved: UInt32, local: CGRect) -> Bool {
        guard approved != 0, local.width >= 1, local.height >= 1 else { return false }
        if pointer {
            guard let point, local.contains(point) else { return false }
            return true
        }
        return focused == approved
    }

    /// After a stop, a window the Mac user moved is left where it is. If its original display
    /// is gone, the title bar is brought onto the remaining display.
    package static func restoreTarget(original: CGRect, originalDisplayAlive: Bool, placed: CGRect,
                                      current: CGRect, fallback: CGRect) -> CGRect? {
        guard abs(current.minX - placed.minX) <= 1, abs(current.minY - placed.minY) <= 1,
              abs(current.width - placed.width) <= 1, abs(current.height - placed.height) <= 1 else { return nil }
        if originalDisplayAlive { return original }
        return reachableTitle(original, on: fallback)
    }

    package static func reachableTitle(_ frame: CGRect, on display: CGRect) -> CGRect {
        guard display.width >= 1, display.height >= 1, frame.width >= 1, frame.height >= 1 else { return frame }
        var moved = frame
        if moved.minX < display.minX { moved.origin.x = display.minX }
        if moved.maxX > display.maxX { moved.origin.x = max(display.minX, display.maxX - moved.width) }
        let bar: CGFloat = min(28, display.height)
        if moved.maxY > display.maxY { moved.origin.y -= moved.maxY - display.maxY }
        if moved.maxY - bar < display.minY { moved.origin.y = display.minY - moved.height + bar }
        if moved.minY < display.minY - moved.height + bar { moved.origin.y = display.minY - moved.height + bar }
        return moved
    }

    package static func openPlan(_ windows: [WindowSnap], approved: String, from: CGRect, to: CGRect) -> (moves: [Move], homes: [UInt32: CGRect]) {
        var moves: [Move] = []
        var homes: [UInt32: CGRect] = [:]
        for window in windows where Self.approves(window.bundleID, approved: approved) {
            homes[window.id] = window.frame
            moves.append(Move(id: window.id, frame: placed(window.frame, from: from, to: to)))
        }
        return (moves, homes)
    }

    /// Windows AppShare moved go back to those frames. Nothing is sent to the main display by us.
    package static func homePlan(_ homes: [UInt32: CGRect]) -> [Move] {
        homes.keys.sorted().map { Move(id: $0, frame: homes[$0]!) }
    }

    package struct Book: Equatable {
        package private(set) var session: Session?
        package private(set) var resources = Resources()
        package private(set) var retired: Set<UInt64> = []
        /// Oldest first. Enough history to reject a stale owner, not every owner ever pinned.
        package private(set) var retiredRecent: [UInt64] = []
        package static let retiredLimit = 64
        package struct Hold: Equatable {
            package var until: Double
            package var displayID: UInt32
            package var objectID: UInt64
        }

        /// A display whose grant already ended. No frames, input or wake.
        package private(set) var hold: Hold?

        package init() {}

        package var grantLive: Bool { session != nil }

        package func allows(_ owner: UInt64) -> Bool {
            session?.owner == owner && !retired.contains(owner)
        }

        /// An explicit start that never became a session still cannot be reused by its callback.
        /// The newest owners stay. An owner that has fallen out of that history is not reissued.
        package mutating func retire(_ owner: UInt64) {
            rememberRetired(owner)
        }

        package mutating func rememberRetired(_ owner: UInt64) {
            guard owner != 0 else { return }
            if retired.insert(owner).inserted { retiredRecent.append(owner) }
            while retired.count > Self.retiredLimit {
                let oldest = retiredRecent.removeFirst()
                if oldest == owner || oldest == session?.owner {
                    retiredRecent.append(oldest)
                    if retiredRecent.first == oldest { break }
                    continue
                }
                retired.remove(oldest)
            }
        }

        /// Pointer and keyboard. False for a view-only approval, a window off the bound display,
        /// or any session that is not live.
        package func admitsControl(_ request: Request, windowOnBoundDisplay: Bool) -> Bool {
            guard session?.owner == request.owner, session?.control == true, windowOnBoundDisplay else { return false }
            return session?.grant != nil
        }

        /// Another frame may go out only while the bound object, id and topology are unchanged
        /// and the display is still a dedicated one.
        package func framesAllowed(_ observation: Observation) -> Bool {
            guard let binding = session?.binding else { return false }
            return observation.objectID == binding.objectID
                && observation.displayID == binding.displayID
                && observation.topology == binding.topology
                && !observation.mirrored && !observation.headlessMain
                && !observation.physical && !observation.main
                && !observation.unreadable
        }

        package func decide(_ request: Request) -> Route {
            let approval = request.approval.normalized()
            let required = approval.enabled && !approval.recipient.isEmpty
                && request.recipient == approval.recipient
                && request.peerGeneration == helloGeneration
                && approval.bundleIDs.contains(request.bundleID)
            if let live = session, request.recipient == live.recipient, request.peerGeneration == helloGeneration,
               !approval.bundleIDs.contains(request.bundleID) {
                return .deny(.unapprovedApp)
            }
            guard required else { return .scoped }
            guard request.paired else { return .deny(.notPaired) }
            guard request.connected else { return .deny(.disconnected) }
            guard !request.revoked else { return .deny(.revoked) }
            guard !request.locked else { return .deny(.locked) }
            guard !request.offConsole else { return .deny(.offConsole) }
            guard !request.screenSignInBypass else { return .deny(.lockBypass) }
            guard request.permissionChanges.isEmpty else { return .deny(.permission) }
            if retired.contains(request.owner) || hold != nil { return .deny(.staleOwner) }
            if let live = session, live.owner != request.owner { return .deny(.staleOwner) }
            return .virtualDesktop
        }

        package mutating func begin(_ request: Request, claim: Claim, homes: [UInt32: CGRect],
                                    binding: Binding, grant: UUID) -> Session? {
            guard case .virtualDesktop = decide(request) else { return nil }
            guard case .dedicated(let id) = claim, binding.displayID == id, binding.objectID != 0 else { return nil }
            if let live = session, live.owner == request.owner, live.binding == binding { return live }
            guard session == nil, hold == nil else { return nil }
            resources.displays += 1
            resources.wakes += 1
            let started = Session(owner: request.owner, recipient: request.recipient, bundleID: request.bundleID,
                                  displayID: id, homes: homes, resources: resources, binding: binding,
                                  control: request.approval.control, grant: grant, retention: request.approval.retention)
            session = started
            return started
        }

        /// Same display and owner, a different approved app. The binding does not change.
        package mutating func retarget(_ request: Request, homes: [UInt32: CGRect]) -> (previous: [Move], session: Session)? {
            guard case .virtualDesktop = decide(request), var live = session, live.owner == request.owner,
                  live.recipient == request.recipient else { return nil }
            let previous = homePlan(live.homes)
            live.bundleID = request.bundleID
            live.homes = homes
            live.control = request.approval.control
            session = live
            return (previous, live)
        }

        package mutating func endAccess(_ owner: UInt64?, at now: Double, reason: EndReason) -> Ended {
            guard let live = session, owner == nil || owner == live.owner else {
                return Ended(homes: [], resources: resources, grantRevoked: false, releaseDisplay: false)
            }
            let homes = homePlan(live.homes)
            rememberRetired(live.owner)
            let keep = reason == .stopped && live.retention.seconds > 0
            session = nil
            resources.wakes = max(0, resources.wakes - 1)
            if keep {
                hold = Hold(until: now + live.retention.seconds, displayID: live.displayID, objectID: live.binding.objectID)
                return Ended(homes: homes, resources: resources, grantRevoked: true, releaseDisplay: false)
            }
            resources.displays = max(0, resources.displays - 1)
            hold = nil
            return Ended(homes: homes, resources: resources, grantRevoked: true, releaseDisplay: true)
        }

        package mutating func cancelHold() -> Ended {
            guard hold != nil else {
                return Ended(homes: [], resources: resources, grantRevoked: false, releaseDisplay: false)
            }
            hold = nil
            resources.displays = max(0, resources.displays - 1)
            return Ended(homes: [], resources: resources, grantRevoked: false, releaseDisplay: true)
        }

        package mutating func tick(at now: Double) -> Ended {
            guard let hold, now >= hold.until else {
                return Ended(homes: [], resources: resources, grantRevoked: false, releaseDisplay: false)
            }
            return cancelHold()
        }
    }

    package static func bundleID(_ value: String) -> String? {
        guard !value.isEmpty, value.utf8.count <= 256,
              value.unicodeScalars.allSatisfy({
                  ($0.value >= 0x30 && $0.value <= 0x39) ||
                  ($0.value >= 0x41 && $0.value <= 0x5A) ||
                  ($0.value >= 0x61 && $0.value <= 0x7A) ||
                  $0 == "." || $0 == "-" || $0 == "_" || $0 == "+"
              }) else { return nil }
        return value
    }

    private static func share(_ value: CGFloat, span: CGFloat, roomOrigin: CGFloat, room: CGFloat,
                              dest: CGFloat, size: CGFloat) -> CGFloat {
        let free = room - span
        let destFree = dest - size
        guard free > 0, destFree > 0 else { return 0 }
        let fraction = min(max((value - roomOrigin) / free, 0), 1)
        return destFree * fraction
    }

    /// What the receive loop knows about a window-picker or viewport message before it chooses a callback.
    package struct PickerRouteInput: Equatable {
        package var windowPicker: Bool
        package var viewport: Bool
        package var pinned: Bool
        package var locked: Bool
        package var hasModes: Bool
        package var hasCallback: Bool
        package var hasWitness: Bool
        package var hasSelection: Bool
        package var lockMatches: Bool
        package var windowsMode: Bool
        package var permits: Bool

        package init(windowPicker: Bool, viewport: Bool, pinned: Bool, locked: Bool, hasModes: Bool,
                     hasCallback: Bool, hasWitness: Bool, hasSelection: Bool, lockMatches: Bool,
                     windowsMode: Bool, permits: Bool) {
            self.windowPicker = windowPicker
            self.viewport = viewport
            self.pinned = pinned
            self.locked = locked
            self.hasModes = hasModes
            self.hasCallback = hasCallback
            self.hasWitness = hasWitness
            self.hasSelection = hasSelection
            self.lockMatches = lockMatches
            self.windowsMode = windowsMode
            self.permits = permits
        }
    }

    /// Which callback a pick or a viewport message goes to, and whether that callback gets the
    /// current selection and the foreground witness.
    package enum PickerRoute: Equatable {
        case drop
        case scoped(selection: Bool, witness: Bool)
        case message
    }

    /// A pinned, unlocked session. A selected Windows or Mirror pick, a Windows viewport, and a
    /// legacy window pick (no viewer modes) go to the scoped picker callback. Anything else in
    /// this branch goes to the ordinary message callback, or nowhere.
    package static func scopedPickerRoute(_ input: PickerRouteInput) -> PickerRoute {
        guard input.windowPicker || input.viewport else { return .drop }
        guard input.pinned, !input.locked else { return .drop }
        let pickerCallback = input.windowPicker || input.hasModes
        if pickerCallback, input.hasCallback {
            if input.hasModes {
                if input.hasWitness, input.hasSelection, input.lockMatches {
                    let permitted = input.viewport ? input.windowsMode : input.permits
                    if permitted { return .scoped(selection: true, witness: true) }
                }
                return .drop
            } else {
                return .scoped(selection: false, witness: input.hasWitness)
            }
        }
        return .message
    }
}
