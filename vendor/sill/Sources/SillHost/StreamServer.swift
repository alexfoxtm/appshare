import CoreGraphics
import Foundation
import Network
import os
import StreamProtocol

/// Advertises _appshare._tcp over Bonjour and pushes messages to every connected client.
/// Slow clients drop delta frames rather than building a queue (that queue is latency).
///
/// Test only, read once from the environment, never set outside a test and not in the README:
/// `SILL_TEST_SERVICE_TYPE=_appsharetest._tcp` registers a host that otherwise does not advertise (the
/// `--synthetic` hosts) as "AppShare test ‹pid›" under that type, with the listener's own peer-to-peer
/// flag, so a dns-sd browse can check whether the registration includes AWDL while no device (they
/// browse `_appshare._tcp` only) ever finds it. `SILL_TEST_SWAP_FAIL=port` makes a Direct Wireless
/// replacement's same-port bind fail as EADDRINUSE without binding, and `=all` its any-port bind
/// too, so the fallback and the listener-failure rule can be exercised without a real conflict.
/// `SILL_TEST_PEER_TO_PEER_INTERFACE=en0` counts a client whose address is scoped to that interface
/// as one on peer-to-peer Wi-Fi, so turning Direct Wireless off disconnects it: a link-local test
/// client on en0 stands in for a device on awdl0, which no test can reach.
/// `SILL_TEST_ORIGIN=vpn|internet` makes loopback sources classify as that origin, so the origin
/// gate can refuse a test client; `SILL_TEST_REMOTE_ORIGIN=vpn|internet` does so at the remote door
/// alone, so one loopback host serves a device away from home (the remote door) beside one at home
/// (the home door, where loopback stays loopback): docs/remote-bundle-plan.md's H8 and S4. At the
/// remote door a loopback client is a relay on this Mac, away from home, without either
/// (OriginPolicy.atRemoteDoor, issue #326); `SILL_TEST_REMOTE_ORIGIN=lan` makes it this network
/// instead, a device at home that dialled the remote door ("by address"). `SILL_TEST_MIN_DEVICE_VERSION=1.2` raises the device floor
/// (DeviceGate) from "0", so the gate below runs, and `SILL_TEST_GOODBYE='<JSON>'` makes its
/// refusals send that kind 22 payload instead (a reason this build does not know, for the device's
/// tests). `SILL_TEST_LOOPBACK=1` makes both doors listen on 127.0.0.1 alone, so a test host takes
/// no connection from another machine (the Application Firewall never asks) and `lsof` shows it as
/// `127.0.0.1:PORT`: devices and test clients on this Mac, the simulator included, reach it by
/// 127.0.0.1. All are honoured only on a test host (DoorPolicy.isTestHost: one that does not
/// advertise and is not Sill.app's own executable), so a stray variable can never touch a real host.
///
/// The home door (this listener) admits only loopback, link-local (AWDL included) and this Mac's
/// own networks (OriginPolicy): a refused connection is cancelled with zero bytes from Sill and
/// only counted, one summary line a minute at most. Every client message is capped at
/// `StreamMessage.maxClientPayload`. It speaks one of three ways (`HomeDoorMode`,
/// docs/home-pairing-plan.md §4.5): plain TCP as it always has (the CLI without --pairing), its
/// origin checked at `.ready`; TLS 1.3 with both keys pinned, admitted by `Door(.home)` exactly as
/// the remote door admits (Sill.app, SillHost --pairing), with `p` in its TXT record; or not at all
/// (the identity could not be loaded: fail closed).
///
/// The device gate (DeviceGate, `gate`): with the floor above "0", a ready session on any door is
/// held unregistered until its first message, which must be a hello the floor admits; any other
/// device gets kind 22 "update" and is closed, never registered. At a TLS door (the remote door,
/// and the home door in Sill.app and SillHost --pairing) the hello is the first message inside TLS
/// and the gate runs in its Door once the key is admitted, one place for both doors; the Door then
/// judges again what changed while it was held (DoorPolicy.afterGate: the key removed, Require
/// pairing turned on, Remote Access or internet access off, the session limit; and at home Direct
/// Wireless turned off). The plain home door (the CLI without --pairing) runs it at `.ready`, Direct
/// Wireless's change included. With the floor at "0" (every build that ships so far) nothing
/// waits, and a device's hello is only logged.
///
/// Each TLS door's Door hands its admitted sessions here (`serve`), so every door shares the
/// framing, the catalog and the stream. FramePacing decides what each connection can queue.
final class StreamServer {
    private struct CreditFrame {
        let bytes: Data
        let format: Data?
        let recovery: Bool
        let queuedAt: TimeInterval
        let encodedAt: TimeInterval
        let cropOwner: PiPPictureOwner?
        let picture: LockPolicy.Picture?
        let generation: UUID?
        let captureEpoch: UUID?
        let window: UInt32
        let display: UInt32
        let topology: UInt64
        let crop: CGRect
        let stream: UInt64
    }

    /// The verified-surface capture both send paths compare with a frame.
    private struct VerifiedCapture {
        var epoch: UUID
        var window: UInt32
        var display: UInt32
        var topology: UInt64
        var crop: CGRect
        var stream: UInt64
        var displayActive: Bool
        /// The frame proof this binding has. Never zero here: an unproven binding is not handed out.
        var proof: UInt64
    }
    /// The announced capture, its published binding and its frame proof (VirtualDesktopMode.ProofLedger).
    /// The capture queue, the network queue and the main actor all change it under `verifiedLock`.
    private var verified = VirtualDesktopMode.ProofLedger()
    private let verifiedLock = NSLock()
    private var verifiedForeground: (@Sendable () -> Bool)?

    /// A Virtual Desktop start announces its capture before its stream exists, and a stop announces none.
    /// Frames of any other capture prove nothing and close nothing from then on.
    func beginVerifiedProducer(_ epoch: UUID?) {
        verifiedLock.lock()
        verified.begin(epoch)
        verifiedForeground = nil
        verifiedLock.unlock()
    }

    /// Published from the main actor when the verified-surface gate opens or closes.
    /// The network queue reads it while draining a frame that was encoded earlier.
    /// Publishing does not prove anything: the binding is handed out only once a frame of it is proven.
    @discardableResult
    func setVerifiedCapture(epoch: UUID?, window: UInt32, display: UInt32, topology: UInt64,
                            crop: CGRect, displayActive: Bool, stream: UInt64 = 0,
                            foreground: (@Sendable () -> Bool)? = nil,
                            publishBefore deadline: TimeInterval = .infinity) -> Bool {
        verifiedLock.lock()
        defer { verifiedLock.unlock() }
        // The publication lock may be busy even after the caller checked the lifecycle and ticket.
        guard epoch == nil || (foreground?() == true && verified.producer == epoch),
              ProcessInfo.processInfo.systemUptime < deadline else { return false }
        verifiedForeground = foreground
        if let epoch, displayActive, window != 0, display != 0, crop.width >= 40, crop.height >= 40 {
            verified.publish(VirtualDesktopMode.Sample(epoch: epoch, window: window, display: display,
                                                       topology: topology, crop: crop, stream: stream))
        } else {
            verified.publish(nil)
        }
        return true
    }

    func clearVerifiedCapture() {
        setVerifiedCapture(epoch: nil, window: 0, display: 0, topology: 0, crop: .zero, displayActive: false)
    }

    /// The capture queue reports one frame whose attachment and live read agree.
    func proveVerifiedFrame(_ sample: VirtualDesktopMode.Sample) -> VirtualDesktopMode.ProofVerdict {
        verifiedLock.lock()
        defer { verifiedLock.unlock() }
        return verified.prove(sample)
    }

    /// The capture queue reports a frame that failed its proof. One step under the lock, and only for
    /// the capture and stream that are announced and published now.
    @discardableResult
    func invalidateVerified(epoch: UUID, stream: UInt64) -> Bool {
        verifiedLock.lock()
        defer { verifiedLock.unlock() }
        return verified.invalidate(epoch: epoch, stream: stream)
    }

    /// The proof of the binding published for `epoch`. Zero when there is none.
    func verifiedProof(epoch: UUID?) -> UInt64 {
        verifiedLock.lock()
        defer { verifiedLock.unlock() }
        guard verifiedForeground?() == true else { return 0 }
        return verified.currentProof(for: epoch)
    }

    /// The capture a binding is published for, proven or not.
    func verifiedEpoch() -> UUID? {
        verifiedLock.lock()
        defer { verifiedLock.unlock() }
        return verified.bound?.epoch
    }

    /// Input for a verified surface, with the grant, recipient, capture and window the network queue
    /// admitted it under. The main actor compares them again before the event lands.
    var onVerifiedInput: ((StreamMessage, NWConnection, LockGate.Snapshot, VirtualDesktopMode.InputAdmission) -> Void)?

    /// The sample's own geometry against the published, proven binding. No such binding admits nothing.
    func admitsVerifiedSurface(_ sample: VirtualDesktopMode.Sample) -> Bool {
        guard let live = currentVerifiedCapture() else { return false }
        let bound = VirtualDesktopMode.Sample(epoch: live.epoch, window: live.window, display: live.display,
                                              topology: live.topology, crop: live.crop, stream: live.stream)
        return VirtualDesktopMode.sampleAdmitted(sample, bound: bound)
    }

    private func currentVerifiedCapture() -> VerifiedCapture? {
        verifiedLock.lock()
        defer { verifiedLock.unlock() }
        guard verifiedForeground?() == true, let live = verified.live else { return nil }
        return VerifiedCapture(epoch: live.epoch, window: live.window, display: live.display, topology: live.topology,
                               crop: live.crop, stream: live.stream, displayActive: true, proof: verified.proof)
    }

    /// The one bounded read kept active while a dedicated Terminal open awaits capacity. The
    /// open's own read is suspended until its callback resumes, so without this a close, goodbye,
    /// EOF or protocol failure queued meanwhile would be read only after a PTY was made. A
    /// withdrawal clears the exact foreground stamp the open's witness reads, under its lock,
    /// and the open is checked against that witness directly before it creates a process.
    private final class TerminalOpening {
        let attachment: UUID
        let stamp: UUID
        /// The open callback finished (the coordinator's `done`).
        var done = false
        /// This watch's one read finished, with a message taken or an end.
        var readFinished = false
        /// The peer ended the connection (EOF or error); nothing more can be served.
        var peerEnded = false
        /// The one message the watch took, handled after the open rather than dropped.
        var message: (header: StreamHeader, payload: Data, lock: LockGate.Snapshot)?

        init(attachment: UUID, stamp: UUID) {
            self.attachment = attachment
            self.stamp = stamp
        }
    }

    private final class Client {
        let connection: NWConnection
        var inflight = 0          // every message still unacknowledged (backpressure for delta drops)
        var frameTimes = FramePacing.FrameTimes()
        var lastFrameDrainAt: TimeInterval?
        var pacing = FramePacing.State()
        /// Its Mirror pressure, one sample a second (MirrorPressure).
        var mirrorPressure = MirrorPressure()
        var evicted = false
        var reportsPiPOwner = false
        var lastPiPOwner: PiPPictureOwner?
        var firstPictureQueued = false
        var deferredCatalog: [(StreamMessageKind, Data)]?
        var deferredCatalogBytes = 0
        var idleCatalogListSentAt: DispatchTime?
        var legacyCatalogRTT: TimeInterval?
        var pacedIdleCatalog = false
        var catalogFallback = false
        var nextIdleCatalogBatch: TimeInterval = 0
        var waitsForCatalogRelease: Bool {
            deferredCatalog != nil || (!bulk.isEmpty && !firstPictureQueued)
        }
        var credit: ViewerCredit?
        var stampsCreditPongs = false
        var waitingFrames: [CreditFrame] = []
        var awayVideo: AwayVideoQuality?
        var awayVideoScope: UUID?
        var awayProbeNeedsCadence = false
        /// The credit offset where the last video keyframe sent to it ends.
        var videoKeyframeEnd: UInt64 = 0
        var videoKeyframeAt: TimeInterval?
        /// The last keyframe's size, until its acknowledgement measures the link (`observeKeyframeDelivery`).
        var videoKeyframeBytes = 0
        var bulk: [(StreamMessageKind, Data)] = []
        var bulkBytes = 0
        struct PendingFileTransfer {
            let data: Data
            let live: @Sendable () -> Bool
            let completion: (@Sendable (FileTransferSendResult) -> Void)?
        }
        var pendingFileTransfers: [PendingFileTransfer] = []
        var pendingFileTransferBytes = 0
        var compactProbe: CompactQuality.Probe?
        var compactProbeUntil: TimeInterval = 0
        /// When it was admitted (registered), which is when the dead-peer grace starts.
        var connectedAt = Date().timeIntervalSince1970
        var lastStatsPrint = 0.0  // CFAbsoluteTime of the last clientStats line, to rate-limit the log
        /// The worst frame age and rtt reported since that line, -1 for none. The next line prints
        /// them, so a report the rate limit skips still shows its spike. Only newer clients send maxima.
        var worstFrameAgeSincePrint = -1
        var worstRttSincePrint = -1
        /// The sound's packets too late to play (ClientStats.audioLate) reported since that line.
        var audioLateSincePrint = 0
        /// Which door and from where: `.home(origin, peer:)` decided at `.ready`, or the remote door's.
        var route = ClientRoute.home(.loopback, peer: nil)
        /// The device's own name from its last ClientStats, cleaned (SafeText), for its stats line
        /// and the line that says why it was disconnected; nil until its first report.
        var device: String?
        /// A home client's link (ClientLink.route) as last reported (`onClientConnected`, then
        /// `onClientRouteChanged` on a change): Wired, Wi-Fi, Direct or nil. Read once it is
        /// registered (admitted at `.ready`): a path update before that reports nothing, the device
        /// has no row yet. Always nil for a remote session, whose card names its route instead.
        var link: ClientLink.Route?
        /// The last header received from it (remote clients: silence eviction).
        var lastHeardAt = Date().timeIntervalSince1970
        /// Viewer is in a 5-minute background hold (capture paused; coordinator owns expiry).
        var backgroundPaused = false
        var scopedPictureGeneration: UUID?
        // Only the capture whose list reached this socket may supply decoder state.
        var independentMirror: ScopedPublication.IndependentMirror?
        var independentParameterSets: Data?
        /// When a message was last handed to it (TLS clients skip a tick right after one).
        var lastSentAt: TimeInterval = 0
        /// Its connection is TLS: every remote session, and every home session at a TLS home door.
        var encrypted = false
        /// A TLS home session over the USB cable to an iPhone or iPad (CableLink, read at
        /// registration): no radio to keep awake, so no ticks.
        var onCable = false
        /// Bytes handed to the connection that it has not taken yet (`.contentProcessed`), every
        /// message `inflight` counts and the sound's (`sendAudio`, which `inflight` leaves out):
        /// every client's, which its link judge and pacing read; and, remote clients only, the keyframes among them it is
        /// still taking (sequence number and size, oldest first), with their bytes. Usually none or
        /// one; two when a keyframe comes while another is still being taken: a restarted stream's
        /// first (a pick, a rotation, a settings change), or the next one on a link that takes a
        /// keyframe longer than the time between two.
        var pendingBytes = 0
        var keyframesInFlight: [(seq: Int, bytes: Int)] = []
        var keyframeBytesInFlight = 0
        var homeKeyframe = FramePacing.HomeKeyframe()
        var homeFollowerHold = FramePacing.HomeFollowerHold()
        var keyframeSeq = 0
        /// Its link (docs/remote-bundle-plan.md §6): this second's frames sent and withheld (not
        /// those before its first keyframe) and the bytes its connection took, closed by the sweep
        /// each second into the judge.
        var sentThisSecond = 0
        var withheldThisSecond = 0
        var takenThisSecond = 0
        var judge = LinkJudge()
        /// The plain home door's device gate is reading its first message (floor above "0"): not
        /// registered yet. (A TLS door's gate runs in its Door, before the session reaches `serve`.)
        var judging = false
        /// Plain home door: the listener that accepted it included peer-to-peer Wi-Fi (Direct
        /// Wireless on), so it may run over AWDL; the gate checks again as it admits one.
        var acceptedPeerToPeer = false
        /// Why this connection is ending, for the "Client left" line: the Mac refused or ended it,
        /// a newer connection replaced it, or the device closed it. Set before the close it names,
        /// on the network queue.
        enum Departure {
            case rejected(String)
            case replaced(String)
            case closedByClient

            var text: String {
                switch self {
                case .rejected(let why): return why.isEmpty ? "rejected" : "rejected: \(why)"
                case .replaced(let why): return why.isEmpty ? "replaced" : "replaced: \(why)"
                case .closedByClient: return "closed by the client"
                }
            }
        }
        var departure: Departure?
        /// A hello (kind 23) came on this connection: only the first counts.
        var helloSeen = false
        /// The Mac no longer serves it (`closeSessions`: its pairing removed, Remote Access or internet
        /// access off, Require pairing on), set as it is told goodbye: until its connection closes (at
        /// most `within`, 0.25 s), its receive loop hands on nothing but the up of a key or a button
        /// (RevokedInput.mayLetGo), which the coordinator posts only if it lets go of something this
        /// device holds down on the Mac. Security scan finding 10.
        var revoked = false
        /// The input messages (kind 8) read from it. Every kind 26 sent to it carries the count, so the
        /// device can drop one the host built before it read that device's latest input
        /// (docs/pointer-visibility-plan.md §3.3).
        var inputsRead = 0
        /// The last kind 26 sent to it; nil also while it drives the pointer, so the next one goes out
        /// whatever it says.
        var lastPointer: MacPointer?
        /// The codec of the Mac's sound it gets, from its hello (`AudioCodec.choose`); nil for a device
        /// that plays none (every device before 2026-09-27, a test client without --audio), which is
        /// sent no kind 43.
        var audioCodec: String?
        /// The epoch whose format it was sent: a packet of another epoch goes after that epoch's format.
        var audioEpochSent: Int?
        /// Sound messages handed to its connection and not taken yet (`audioCap`).
        var audioUnsent = 0
        var lastAudioSentAt: TimeInterval = 0
        /// AppShare: its hello's `scopedAudio` (0 for none), and the grant and epoch whose format it was sent.
        var scopedAudio = 0
        var scopedAudioSent: (stamp: ScopedAudioStamp, epoch: Int)?
        /// AppShare: its hello's `fileReceive` (1 when this paired session can receive explicit Mac → device files).
        var fileReceive = 0
        var fileSend = false
        var filesOnly = false
        /// What the gate had begun to read of it; the receive loop's first read takes it.
        var firstHeader: FirstHeader?
        var lastRateReply = -Double.infinity
        var uploadOffers = [TimeInterval]()
        // One accept/ack authorizes framing one more chunk. Only the live grant permits delivery.
        var uploadWindow: (id: String, offset: UInt64, bytes: Int, grant: UUID, foreground: UUID, lock: LockGate.Snapshot)?
        let uploadSlots = DispatchSemaphore(value: 8)
        let uploadOverflow = DispatchSemaphore(value: 1)

        var macTerminal = false
        var viewerModes: HostViewerModeSession?
        var sentTerminalGeneration: String?
        var macTerminalResume = false
        var macTerminalPersistence = false
        /// The dedicated Terminal open awaiting capacity: its one bounded read stays active.
        var terminalOpening: TerminalOpening?
        /// 1 when this paired phone's hello offered sudo approval.
        var approval = 0
        let viewerForeground = OSAllocatedUnfairLock(initialState: Optional(UUID()))
        var viewerDisconnected = false

        /// Read on the network queue. The witness can be checked after any actor hop or await.
        func pickerForeground() -> (@Sendable () -> Bool)? {
            guard !backgroundPaused, !viewerDisconnected else { return nil }
            let foreground = viewerForeground
            guard let stamp = foreground.withLock({ $0 }) else { return nil }
            return { foreground.withLock { $0 == stamp } }
        }

        /// Its hello said it shows a Mac's off-console view (`Hello.offConsoleView`; docs/off-console-plan.md):
        /// it is sent the view's window list (`broadcastList`), every other device the plain one.
        var viewsOffConsole = false
        /// Its clipboard subscription takes images while this Mac's Include images is on (HostClipboard's
        /// word, `setClipboardImages`): only then may its kind 32 be up to 12 MiB
        /// (StreamMessage.maxClientPayload(for:clipboardImages:)).
        var clipboardImages = false
        /// The clipboard's image path (`sendClipboardImage`): the newest image waiting for its connection to
        /// be idle, and the bytes of the one crossing it (handed over, not taken yet). While either is
        /// there its frames are withheld (`imageBusy`).
        var pendingImage: Data?
        var imageBytesInFlight = 0
        var imageBusy: Bool { pendingImage != nil || imageBytesInFlight > 0 }
        /// Since when an image has waited for it or crossed it without a break (ClipboardPolicy.imageStalls).
        var imageSince: TimeInterval?
        init(_ c: NWConnection) { connection = c }
    }

    /// The network queue: both doors, their connections, the verify blocks and the timers.
    let queue: DispatchQueue
    private var clients: [ObjectIdentifier: Client] = [:]
    // Only transport lifetime, revocation and uploads span both registries. In particular,
    // pointer/tick/media fast paths write directly to the sockets in `clients`.
    private var fileLinks: [ObjectIdentifier: Client] = [:]
    private var sessions: some Sequence<Client> { [clients.values, fileLinks.values].joined() }
    var onFilesConnected: ((NWConnection, ClientRoute, Double) -> Void)?
    var onFilesEnded: ((NWConnection) -> Void)?
    /// Connections that sent an explicit client `Goodbye("disconnect")` before closing, recorded
    /// synchronously on the network queue so disconnect handling never races `onMessage`.
    private let explicitDisconnects = OSAllocatedUnfairLock(initialState: Set<ObjectIdentifier>())

    func hasExplicitDisconnect(_ id: ObjectIdentifier) -> Bool {
        explicitDisconnects.withLock { $0.contains(id) }
    }

    func takeExplicitDisconnect(_ id: ObjectIdentifier) -> Bool {
        explicitDisconnects.withLock { $0.remove(id) != nil }
    }
    private var lastParameterSets: Data?
    // Set once, before opening listeners.
    var scopedPublication: ScopedPublication?

    /// A client was admitted (home door at `.ready`, remote door once paired and checked), with
    /// its route (which door, from where) and, for a home client, its link (ClientLink.route; nil
    /// when its connection does not say, and always for a remote session). Called on the network
    /// queue.
    var onClientConnected: ((NWConnection, ClientRoute, ClientLink.Route?, Double?) -> Void)?
    /// The Mac no longer serves this client (`closeSessions`), in the same queue turn as its receive
    /// loop stops handing on its input, before any message of it read later: the coordinator then
    /// drops whatever of it still waits (RevokedInput). Called on the network queue.
    var onClientRevoked: ((NWConnection) -> Void)?
    /// A connected home client's link changed with its connection's path. Only reported, never
    /// acted on: the menu card shows it. Called on the network queue.
    var onClientRouteChanged: ((NWConnection, ClientLink.Route?) -> Void)?
    /// A message from a client (selectSource, launchApp), with the lock's reading as it arrived (the
    /// gate's, LockPolicy.restrictive). Called on the network queue.
    var onUpload: ((UploadWire.Frame, NWConnection, UUID, LockGate.Snapshot, UploadForeground, @escaping () -> Void) -> Void)?
    var onUploadForegroundEnded: ((NWConnection, UUID) -> Void)?

    struct UploadGrant: Equatable, Sendable {
        let id: UUID
        // Legacy senders have no wire token and keep their existing per-frame lock checks.
        let issuance: LockGate.Snapshot?

        func admits(_ offer: FileTransfer.Offer) -> Bool {
            offer.uploadGrant == (issuance == nil ? nil : id)
        }
    }

    // Main changes consent; the network queue admits frames and dispatches replies.
    // nil permanently closes admission, including late advertisements during deferred Quit.
    private let uploadGrants = OSAllocatedUnfairLock(initialState: Optional([ObjectIdentifier: UploadGrant]()))
    var uploadAdmissionOpen: Bool { uploadGrants.withLock { $0 != nil } }
    func revokeUploadGrant(for id: ObjectIdentifier) { uploadGrants.withLock { $0?[id] = nil } }
    func closeUploadAdmission() { uploadGrants.withLock { $0 = nil } }

    func issueUploadGrant(for id: ObjectIdentifier, at lock: LockGate.Snapshot,
                          bindsGrant: Bool) -> (grant: UploadGrant, replaced: Bool)? {
        uploadGrants.withLock { grants in
            guard grants != nil else { return nil }
            return lockGate.whileUnlocked(at: lock) {
                let issuance = bindsGrant ? lock : nil
                let previous = grants?[id]
                if let previous, previous.issuance == issuance { return (previous, false) }
                let grant = UploadGrant(id: UUID(), issuance: issuance)
                grants?[id] = grant
                return (grant, previous != nil)
            }
        }
    }

    private func withUploadGrant<T>(for id: ObjectIdentifier, at lock: LockGate.Snapshot?,
                                    _ body: (UploadGrant) -> T) -> T? {
        uploadGrants.withLock { grants in
            guard let grant = grants?[id] else { return nil }
            // At header read, a legacy grant is captured before the payload's lock check.
            guard let lock = lock ?? grant.issuance else { return body(grant) }
            guard grant.issuance == nil || grant.issuance == lock else { return nil }
            return lockGate.whileUnlocked(at: lock) { body(grant) }
        }
    }

    func uploadGrant(for id: ObjectIdentifier, at lock: LockGate.Snapshot) -> UploadGrant? {
        withUploadGrant(for: id, at: lock) { $0 }
    }

    func whileUploadAuthorized<T>(_ token: UUID, for id: ObjectIdentifier, at lock: LockGate.Snapshot,
                                  _ body: () -> T) -> T? {
        withUploadGrant(for: id, at: lock) { $0.id == token ? body() : nil } ?? nil
    }

    func replyUpload(_ frame: UploadWire.Frame, to connection: NWConnection, grant: UUID,
                     lock: LockGate.Snapshot, foreground: UploadForeground, remaining: UInt64 = 0) {
        guard let payload = frame.encoded() else { return }
        let bytes = StreamMessage(kind: .fileTransfer, timestamp: Date().timeIntervalSince1970,
                                  isKeyframe: false, payload: payload).serialized()
        queue.async { [self] in
            let id = ObjectIdentifier(connection)
            guard let client = fileLinks[id] ?? clients[id], client.connection === connection, client.fileSend,
                  !client.revoked, !client.evicted, !client.backgroundPaused, !client.viewerDisconnected,
                  client.viewerForeground.withLock({ $0 == foreground.stamp }) else { return }
            // Foreground changes on this same queue. Do not hold its lock across send:
            // pacing may evict the client and invalidate its foreground.
            _ = whileUploadAuthorized(grant, for: id, at: lock) {
                if remaining > 0 {
                    let offset: UInt64
                    switch frame {
                    case .accept: offset = 0
                    case .ack(let ack): offset = ack.received
                    default: return
                    }
                    client.uploadWindow = (frame.id, offset, Int(min(remaining, UInt64(FileTransfer.chunkSize))),
                                           grant, foreground.stamp, lock)
                }
                send(bytes, to: client)
            }
        }
    }

    var onMessage: ((StreamMessage, NWConnection, LockGate.Snapshot) -> Void)?
    var onScopedPicker: ((StreamMessage, NWConnection, LockGate.Snapshot, HostViewerModeSession.Selection?, (@Sendable () -> Bool)?) -> Void)?
    /// AppShare's Mac Dock (kind 218): only from a pinned session with a viewer mode, never while locked, with the
    /// selection it arrived under and its foreground witness. The coordinator checks pairing, mode and grants.
    var onMacDock: ((StreamMessage, NWConnection, LockGate.Snapshot, HostViewerModeSession.Selection, @escaping @Sendable () -> Bool) -> Void)?
    var onViewerMode: ((ViewerModeRequest, HostViewerModeSession, NWConnection, LockGate.Snapshot, Bool,
                        @escaping @Sendable () -> Bool, @escaping @Sendable () -> Void) -> Void)?
    var onViewerMirrorBackground: ((NWConnection, HostViewerModeSession.Selection) -> Void)?
    var onScopedGrantMessage: ((StreamMessage, NWConnection, LockGate.Snapshot, UUID) -> Void)?
    var onMirrorMessage: ((StreamMessage, NWConnection, LockGate.Snapshot, UUID, (@Sendable () -> Bool)?) -> Void)?
    var onMirrorLimits: ((NWConnection, UUID, Int?, Int, Bool?) -> Void)?
    /// One fresh reading per active Mirror viewer on each network-queue sweep.
    var onMirrorPressure: ((NWConnection, UUID, MirrorPressure.Reading) -> Void)?
    var onMacTerminalFrame: ((MacTerminal.Frame, NWConnection, LockGate.Snapshot,
                              @escaping @Sendable () -> Bool, @escaping @Sendable () -> Void) -> Void)?
    /// A locked Mac (LockPolicy, docs/locked-mac-plan.md): SessionLock's gate, set before `start()`. From
    /// the moment it reads locked, the server sends no picture of the Mac but its placeholder, no thumbnail,
    /// icon, app list, sound, clipboard, pointer or cursor shape (`LockPolicy.withheld`), whatever the main
    /// actor is doing; and the Mac's pointer is not even read. The default never locks (the harnesses).
    var lockGate = LockGate()
    /// An icon or the installed apps the gate withheld: a send that left the coordinator just before the
    /// Mac read locked. The connection it was for, nil for a broadcast's (every device): the unlock sends
    /// that device every icon and the apps again. Called on the network queue.
    var onCatalogWithheld: ((ObjectIdentifier?) -> Void)?
    /// A sudo challenge this host is handing to a paired phone. Called on the network queue.
    var onPhoneApproval: ((Data) -> Void)?
    /// A viewer needs a recovery keyframe. Called on the network queue.
    var onKeyframeNeeded: (() -> Void)?
    var onIndependentMirrorKeyframeNeeded: ((NWConnection, UUID) -> Void)?
    /// Number of connected clients changed. Called on the network queue. Zero means the host can idle.
    var onClientCountChanged: ((Int) -> Void)?
    /// One connection ended (before `onClientCountChanged`), for per-client state such as its rate.
    var onClientDisconnected: ((NWConnection) -> Void)?
    /// The listener failed. Called on the network queue after "Listener failed: …" is printed.
    /// Unset, the process exits(1) as it always has (the CLI); the menu bar app sets it and keeps
    /// running with the failure in its menu. Set it only before `start()`.
    var onListenerFailed: ((NWError) -> Void)?
    /// Every listener state change (ready, waiting, failed…). Called on the network queue.
    var onListenerState: ((NWListener.State) -> Void)?
    /// The name Bonjour actually registered, which differs from the Mac's name after a clash
    /// ("… (2)"); nil when that registration went away. Called on the network queue.
    var onServiceRegistered: ((String?) -> Void)?
    /// Every ClientStats report, about once a second per device (the log prints every other one).
    /// Called on the network queue.
    var onClientStats: ((NWConnection, ClientStats) -> Void)?
    /// A device's hello (kind 23), the first of its connection, once it is registered. Called on the
    /// network queue.
    var onClientHello: ((NWConnection, Hello, HostViewerModeSession?) -> Void)?
    /// Kind 48 from a client (MicrophoneReceiver, docs/microphone-plan.md §6), with the lock's reading as it
    /// arrived, in arrival order, after the revoked check and never through `onMessage` or the main actor. Nil
    /// (the CLI, which takes no microphone, and the harnesses): kind 48 goes to `onMessage`, which ignores it.
    /// Called on the network queue.
    var onMicrophoneMessage: ((StreamMessage, NWConnection, LockPolicy.Reading, @escaping () -> Bool) -> Void)?
    /// A device's link changed (LinkJudge, docs/remote-bundle-plan.md §6): behind, stalled, fine again,
    /// fine because the stream restarted at another quality (`reset`), or the same state once its
    /// carried rate is first measured. Called on the network queue, from the once-a-second sweep and
    /// `resetLinks`.
    var onClientLinkChanged: ((NWConnection, LinkJudge.Verdict) -> Void)?
    /// The Mac's pointer (PointerWatch): who moves it, sampled at each tick and, while it moves over
    /// the source and a device is sent it, at the stream's frame rate; every device that is not
    /// moving it is sent where it is (kind 26). Set before `start()`.
    var pointerWatch: PointerWatch?
    /// How many registered devices play the Mac's sound (their hello lists a codec this host makes),
    /// whenever that changes: a hello, a device leaving. Called on the network queue.
    var onAudioListenersChanged: ((Int) -> Void)?
    /// The last count reported. On `queue`.
    private var audioListeners = 0
    /// The current epoch's format message, for a device whose first packet of the epoch is next. On
    /// `queue`.
    private var audioFormat: (epoch: Int, data: Data)?

    /// The oldest device version served (DeviceGate): the shipped "0" admits every device and
    /// nothing waits for a hello. TEST ONLY: SILL_TEST_MIN_DEVICE_VERSION on a host that does not
    /// advertise.
    let deviceFloor: SillVersion
    /// The Mac's name, for the update goodbye's message. Set by the coordinator before `start()`.
    var macName = "Mac"
    /// TEST ONLY: SILL_TEST_GOODBYE's payload, sent by a refusal instead of the update goodbye.
    private let testGoodbye: Data?

    // MARK: Link keepalive
    //
    // Measured 2026-09-22: with nothing streaming, the iPad's ping round trip climbs 5 → 100 → 200 →
    // 300 ms in a sawtooth every few seconds while a simulator on the same Mac stays at 0 ms. That is
    // the device's Wi-Fi radio dozing whenever the downlink goes quiet; every next packet waits for a
    // wake window. During a steady video stream it never happens. A trackpad stroke over a static
    // window starts from a quiet link, so its first frames arrive 100–300 ms late and then bunch up:
    // the stutter. While a session is live we keep the downlink lightly busy with an empty 14-byte
    // tick every 30 ms (~0.5 KB/s). "Live" = the coordinator says a source is streaming, or a client
    // sent input in the last 3 s. Idle sessions tick nothing and let the radio sleep.
    //
    // The tick also samples the Mac's pointer (PointerWatch) and sends where it is (kind 26) to every
    // device that is not moving it, when that changed; a kind 26 stands in for that device's tick.
    // While the pointer moves over the source and a device is sent it, the frame-rate sampler
    // samples it at the stream's rate instead (docs/pointer-visibility-plan.md Q4, decided
    // 2026-09-26), so the device draws it as smoothly as the picture, and the tick only keeps the
    // link awake; at 33 fps and below the tick samples as often, and no sampler runs
    // (PointerWatch.samplerInterval). Without a geometry (nothing streams, or a synthetic host
    // without its scripted pointer) nothing is read.
    private var tickTimer: DispatchSourceTimer?
    private var lastInputAt: TimeInterval = 0
    private var streaming = false
    private static let tickInterval = 0.030
    private static let inputRecency = 3.0

    /// The coordinator flips this when a source starts or stops. Thread-safe.
    func setStreaming(_ on: Bool) {
        queue.async { [self] in
            let started = !streaming && on
            let stopped = streaming && !on
            streaming = on
            updateTicking()
            if started {
                for client in clients.values where client.waitsForCatalogRelease {
                    scheduleCatalogRelease(for: client)
                }
            } else if stopped {
                // A stop ends any request wait: nothing in flight from this stream can hold the next one.
                homeRequests.reset()
                let now = Date().timeIntervalSince1970
                for client in clients.values {
                    if client.deferredCatalog != nil { releaseCatalog(for: client) }
                    else { drainBulk(for: client) }
                    drainFileTransfers(for: client, now: now)
                }
            }
        }
    }

    /// On the network queue.
    private func updateTicking() {
        let wanted = !clients.isEmpty && (streaming || Date().timeIntervalSince1970 - lastInputAt < Self.inputRecency)
        if wanted, tickTimer == nil {
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: Self.tickInterval, leeway: .milliseconds(5))
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            tickTimer = t
        } else if !wanted, let t = tickTimer {
            t.cancel(); tickTimer = nil
            setPointerSampler(interval: nil)
        }
    }

    /// On the network queue. Re-evaluates the recency rule so the timer stops itself after a quiet spell.
    private func tick() {
        let live = streaming || Date().timeIntervalSince1970 - lastInputAt < Self.inputRecency
        guard live, !clients.isEmpty else { updateTicking(); return }
        let now = Date().timeIntervalSince1970
        // The Mac's pointer, unless the frame-rate sampler has it while it moves.
        let reported = pointerSampler == nil ? samplePointer(now: now) : []
        let data = StreamMessage(kind: .tick, timestamp: now, isKeyframe: false, payload: Data()).serialized()
        for (id, client) in clients where client.connection.state == .ready && !client.evicted {
            if let scopedPublication, lockGate.locked || scopedPublication.grant?.recipient != id { continue }
            // A kind 26 just sent keeps its link awake this turn.
            if reported.contains(id) { continue }
            // Over TLS every record costs CPU (the remote plan's H20): skip a tick right after
            // anything else went out. The link is busy anyway, so the device's radio stays awake
            // exactly as before. The plain door keeps every tick.
            if client.encrypted, now - client.lastSentAt < Self.tickInterval { continue }
            // The USB cable has no radio to keep awake.
            if client.encrypted, client.onCable { continue }
            if let credit = client.credit {
                if client.backgroundPaused || (credit.confirmed && !credit.fits(data.count, bitrate: streamCreditBitrate(client))) { continue }
                send(data, to: client)
            }
            else { client.connection.send(content: data, completion: .contentProcessed { _ in }) }
        }
        Stats.shared.bump("net.tick")
    }

    // MARK: The Mac's pointer (kind 26)

    /// The frame-rate sampler: while the pointer moves over the source and a device is sent it, the
    /// pointer is sampled every frame interval of the stream instead of at the tick, when that is
    /// more often (PointerWatch.samplerInterval). On `queue`.
    private var pointerSampler: DispatchSourceTimer?
    private var pointerSamplerInterval = 0.0

    /// On `queue`: one sample of the Mac's pointer, and to every ready device that is not moving it a
    /// kind 26 when its report differs from the last one it was sent: at most one a sample, only on
    /// a change, sent as the tick is (not counted in `inflight`, so it can never make a slow link
    /// drop frames). A device that moves it is sent nothing and its last report is forgotten, so
    /// the next one goes out once it stops. Starts the frame-rate sampler while the pointer moves
    /// over the source and a device is sent it, faster than the tick, and stops it otherwise
    /// (PointerWatch.samplerInterval). Returns the devices sent one.
    @discardableResult
    private func samplePointer(now: TimeInterval) -> Set<ObjectIdentifier> {
        if scopedPublication != nil { return [] }
        // A locked Mac's pointer is never read, nor sent (LockPolicy): off console it is the console's.
        if lockGate.locked {
            for client in clients.values { client.lastPointer = nil }
            setPointerSampler(interval: nil)
            return []
        }
        let ready = clients.compactMap { $0.value.connection.state == .ready ? $0.key : nil }
        guard let watch = pointerWatch, let reading = watch.sample(devices: ready) else {
            setPointerSampler(interval: nil)
            return []
        }
        var sent = Set<ObjectIdentifier>()
        var watched = false
        for (id, client) in clients where client.connection.state == .ready && !client.evicted {
            guard let report = reading.report(for: id, seen: client.inputsRead) else {
                client.lastPointer = nil
                continue
            }
            watched = true
            guard report != client.lastPointer else { continue }
            client.lastPointer = report
            let data = StreamMessage(kind: .macPointer, timestamp: now, isKeyframe: false, payload: Wire.encode(report)).serialized()
            if client.credit != nil { send(data, to: client) }
            else { client.connection.send(content: data, completion: .contentProcessed { _ in }) }
            client.lastSentAt = now
            Stats.shared.bump("ptr.sent")
            sent.insert(id)
        }
        let every = PointerWatch.samplerInterval(moving: reading.moving, inside: reading.inside, watched: watched,
                                                 frameInterval: watch.frameInterval, tickInterval: Self.tickInterval)
        setPointerSampler(interval: every)
        return sent
    }

    /// On `queue`: runs the frame-rate sampler every `interval` seconds, or stops it (nil). A new
    /// interval (the stream restarted at another rate) restarts it.
    private func setPointerSampler(interval: Double?) {
        guard let interval else {
            pointerSampler?.cancel()
            pointerSampler = nil
            return
        }
        if pointerSampler != nil, pointerSamplerInterval == interval { return }
        pointerSampler?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in
            guard let self, self.tickTimer != nil, !self.clients.isEmpty else { self?.setPointerSampler(interval: nil); return }
            self.samplePointer(now: Date().timeIntervalSince1970)
        }
        t.resume()
        pointerSampler = t
        pointerSamplerInterval = interval
    }

    // MARK: The listener, and Direct Wireless (peer-to-peer Wi-Fi)
    //
    // includePeerToPeer on the listener makes its Bonjour registration include AWDL, which is what
    // turns the Mac's AWDL on: the kernel counts that registration as an AWDL service ("Enabling AWDL
    // due to Mdns"); a peer-to-peer listener without a service counts as none. Off by default (Direct
    // Wireless Connection, HostConfig): AWDL takes the Mac's one radio off its Wi-Fi channel up to
    // ~97 ms every 524 ms, and on a shared network it carries none of Sill's data.
    //
    // NWListener fixes its parameters at creation, so a change replaces the listener. Measured
    // 2026-09-24: connections the old listener accepted are independent of it and keep streaming;
    // `.cancelled` follows `cancel()` within 2 ms, and a new listener binds the same port right after
    // it even while accepted connections hold the port (binding before it fails with EADDRINUSE);
    // re-registering the same name within milliseconds of dropping an AWDL registration orphaned the
    // awdl0 record for minutes (5 of 5), while 0.25 s and more removed it cleanly (6 of 6). So:
    // cancel, wait for `.cancelled`, bind the same port at once without a service (a device
    // connecting in those milliseconds is refused and retries), and advertise `advertiseDelay` later.
    // The only connections a change ends: once a replacement with it off is advertised, those of
    // the devices still on peer-to-peer Wi-Fi (`disconnectPeerToPeerClients`).
    //
    // From `start()` on, the listener's whole life is the network queue's: its creation, start,
    // handlers and replacement, and `readyPort`, which the main actor reads through `portLock`.

    /// How the home door speaks (docs/home-pairing-plan.md §4.5).
    enum HomeDoorMode {
        /// Plain TCP, byte for byte as before: the CLI without --pairing.
        case plain
        /// TLS 1.3, both keys pinned, admission by `Door(.home)`: Sill.app, SillHost --pairing.
        case tls(HomeTLS)
        /// Identity unavailable. The app binds TCP without advertising or admitting connections.
        case closed(String)
    }
    /// What a TLS home door needs: the Mac's identity and the trust list's snapshot, both the
    /// remote door's (one identity, one trust list).
    struct HomeTLS {
        let identity: HostIdentity
        let trust: TrustBox
    }
    let homeMode: HomeDoorMode
    /// The TLS home door's admission; nil for a plain or closed one. RemoteAccess wires its outputs.
    let homeDoor: Door?
    /// The home door speaks TLS: its TXT record carries `p`, and kind 21 comes only from an
    /// unpaired session.
    var homeTLS: Bool { homeDoor != nil }

    private var listener: NWListener                 // replaced whole, never reconfigured
    /// The Mac's name and `_appshare._tcp`, a test registration (SILL_TEST_SERVICE_TYPE), or nil (the
    /// synthetic hosts, which devices must never find).
    private let serviceNameAndType: (name: String, type: String)?
    /// The TXT record for each registration (a host with an identity: a fresh recognition tag each
    /// time, RecognitionTag); nil registers none, as before. Set before `start()`; called on the
    /// network queue.
    var txtRecord: (() -> NWTXTRecord?)?
    /// The service to attach: built anew at init, in `start()` and after a Direct Wireless
    /// replacement, so every registration carries a fresh tag. On `queue` (or before `start()`).
    private func makeService() -> NWListener.Service? {
        if case .closed = homeMode { return nil }
        guard let s = serviceNameAndType else { return nil }
        if let txt = txtRecord?() { return NWListener.Service(name: s.name, type: s.type, domain: nil, txtRecord: txt) }
        return NWListener.Service(name: s.name, type: s.type)
    }
    /// A test registration is announced once in the log and never reaches `onServiceRegistered`.
    private let serviceIsTest: Bool
    /// A test host (DoorPolicy.isTestHost: it does not advertise and is not Sill.app's own
    /// executable): the only kind the TEST ONLY hooks touch.
    private let testHost: Bool
    private var peerToPeer = false                   // what `listener` was built with
    private var wantedPeerToPeer = false             // the newest request
    /// A replacement under way, numbered so a late callback or timer of an earlier one is a no-op:
    /// the old listener cancelling, then the new one bound and waiting to be advertised.
    private enum Swap: Equatable { case idle, cancelling(Int), settling(Int) }
    private var swap = Swap.idle
    private var swapCount = 0
    private var replacementPort: NWEndpoint.Port?    // the port the current replacement tried; nil = any port
    private var started = false
    private let portLock = NSLock()                  // `port` is read on the main actor
    private var readyPort: UInt16?
    /// 6× the shortest clean pause measured, and past the ~1 s the old record's removal takes to show.
    private static let advertiseDelay: TimeInterval = 1.5
    /// `.cancelled` came within 2 ms in every measurement; without it the replacement takes any port.
    private static let cancelTimeout: TimeInterval = 1.0

    /// `advertise: false` keeps the host off Bonjour (the synthetic test mode), unless a test asks
    /// for its test registration (SILL_TEST_SERVICE_TYPE, above). `home`: how the home door speaks.
    /// `testHooks`: false for Sill.app's own executable, which honours no TEST ONLY hook that bears
    /// on who gets in (docs/home-pairing-plan.md §4.3).
    init(serviceType: String = "_appshare._tcp", advertise: Bool = true, home: HomeDoorMode = .plain, testHooks: Bool = true,
         serviceName: String? = nil) throws {
        let queue = DispatchQueue(label: "sill.net", qos: .userInteractive)
        self.queue = queue
        let test = DoorPolicy.isTestHost(advertises: advertise, bundled: !testHooks)
        // The synthetic test host does not advertise: a device would otherwise find it, connect,
        // and show the test pattern (Noah saw "a white moving wall", 2026-09-23). Test clients
        // connect to it by port.
        if advertise {
            serviceNameAndType = (serviceName ?? Host.current().localizedName ?? "Mac", serviceType)
            serviceIsTest = false
        } else if test, let type = Self.testServiceType {
            serviceNameAndType = ("AppShare test \(getpid())", type)
            serviceIsTest = true
        } else {
            serviceNameAndType = nil
            serviceIsTest = false
        }
        testHost = test
        (deviceFloor, testGoodbye) = Self.gateSettings(testHost: test)
        homeMode = home
        var door: Door?
        if case .tls(let t) = home { door = Door(.home, queue: queue, identity: t.identity, trust: t.trust, testHost: test) }
        homeDoor = door
        // TEST ONLY: SILL_TEST_LOOPBACK, on a test host alone (anywhere else TestHooks says it is ignored).
        if test, Self.testLoopback { print("Test listener: loopback only (SILL_TEST_LOOPBACK); reach this host at 127.0.0.1.") }
        listener = try Self.makeListener(peerToPeer: false, port: nil, tls: door?.tlsOptions(), loopback: test && Self.testLoopback)
        listener.service = makeService()
        wire(listener)
        door?.server = self
        ApprovalRelay.shared.attach { [weak self] payload, pin in
            self?.deliverApproval(payload, pin: pin)
        }
    }

    /// TEST ONLY: SILL_TEST_SERVICE_TYPE (see the type's doc comment). Read once. Only a
    /// `_name._tcp` other than Sill's own is taken, so a device can never find a test host; anything
    /// else is ignored with one line.
    private static let testServiceType: String? = {
        guard let type = ProcessInfo.processInfo.environment["SILL_TEST_SERVICE_TYPE"], !type.isEmpty else { return nil }
        let name = type.hasPrefix("_") && type.hasSuffix("._tcp") ? type.dropFirst().dropLast(5) : ""
        let valid = (1...15).contains(name.count) && type != "_appshare._tcp"
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        if !valid { print("SILL_TEST_SERVICE_TYPE=\(type) ignored: a test type is _name._tcp, and never _appshare._tcp.") }
        return valid ? type : nil
    }()

    /// The device floor, and a test goodbye: DeviceGate's constant, except on a test host where
    /// SILL_TEST_MIN_DEVICE_VERSION replaces it and SILL_TEST_GOODBYE (a JSON Goodbye, sent as
    /// written) replaces the refusal's payload. A value that does not parse is ignored with one line.
    /// Neither is read on any other host (one that advertises, or Sill.app's own executable), which
    /// says so once (TestHooks).
    private static func gateSettings(testHost: Bool) -> (SillVersion, Data?) {
        guard testHost else { return (DeviceGate.floor, nil) }
        let env = ProcessInfo.processInfo.environment
        var floor = DeviceGate.floor
        if let raw = env["SILL_TEST_MIN_DEVICE_VERSION"], !raw.isEmpty {
            if let v = SillVersion(raw) { floor = v } else { print("SILL_TEST_MIN_DEVICE_VERSION=\(raw) ignored: not a version.") }
        }
        var goodbye: Data?
        if let raw = env["SILL_TEST_GOODBYE"], !raw.isEmpty {
            if Wire.decode(Goodbye.self, from: Data(raw.utf8)) != nil { goodbye = Data(raw.utf8) } else { print("SILL_TEST_GOODBYE ignored: not a Goodbye.") }
        }
        return (floor, goodbye)
    }

    /// TEST ONLY: SILL_TEST_LOOPBACK (see the type's doc comment). Read once; "1", anything else
    /// ignored with one line. Honoured only by a test host (`loopbackOnly`).
    static let testLoopback: Bool = {
        guard let value = ProcessInfo.processInfo.environment["SILL_TEST_LOOPBACK"], !value.isEmpty else { return false }
        guard value == "1" else {
            print("SILL_TEST_LOOPBACK=\(value) ignored: 1 turns it on.")
            return false
        }
        return true
    }()

    /// Both doors listen on 127.0.0.1 alone: a test host with SILL_TEST_LOOPBACK=1.
    var loopbackOnly: Bool { testHost && Self.testLoopback }

    /// TEST ONLY: SILL_TEST_SWAP_FAIL (see the type's doc comment). Read once; "port" or "all".
    private static let testSwapFail: String? = ProcessInfo.processInfo.environment["SILL_TEST_SWAP_FAIL"]

    /// TEST ONLY: SILL_TEST_PEER_TO_PEER_INTERFACE (see the type's doc comment). Read once, and only
    /// by a host that does not advertise; an interface name (a letter, then letters or digits),
    /// anything else ignored with one line.
    private static let testPeerToPeerInterface: String? = {
        guard let name = ProcessInfo.processInfo.environment["SILL_TEST_PEER_TO_PEER_INTERFACE"], !name.isEmpty else { return nil }
        let valid = name.count <= 15 && name.first!.isLetter && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        if !valid { print("SILL_TEST_PEER_TO_PEER_INTERFACE=\(name) ignored: an interface name such as en0.") }
        return valid ? name : nil
    }()

    /// TEST ONLY: SILL_TEST_ORIGIN (see the type's doc comment). Read once, and only by a host that
    /// does not advertise; "vpn" or "internet", anything else ignored with one line.
    static let testOrigin: OriginPolicy.Origin? = {
        guard let value = ProcessInfo.processInfo.environment["SILL_TEST_ORIGIN"], !value.isEmpty else { return nil }
        guard value == "vpn" || value == "internet" else {
            print("SILL_TEST_ORIGIN=\(value) ignored: vpn or internet.")
            return nil
        }
        return OriginPolicy.Origin(rawValue: value)
    }()

    /// TEST ONLY: SILL_TEST_REMOTE_ORIGIN (see the type's doc comment), SILL_TEST_ORIGIN's twin for
    /// the remote door alone, which also takes "lan": a loopback client there is then this network, at
    /// home, rather than a relay on this Mac. Read once, and only by a host that does not advertise.
    static let testRemoteOrigin: OriginPolicy.Origin? = {
        guard let value = ProcessInfo.processInfo.environment["SILL_TEST_REMOTE_ORIGIN"], !value.isEmpty else { return nil }
        guard value == "vpn" || value == "internet" || value == "lan" else {
            print("SILL_TEST_REMOTE_ORIGIN=\(value) ignored: vpn, internet or lan.")
            return nil
        }
        return OriginPolicy.Origin(rawValue: value)
    }()

    /// Where `c` comes from: its endpoint's address (and the interface a link-local one is scoped
    /// to), the local address it arrived at (`currentPath.localEndpoint`, which names the
    /// interface through `InterfaceSnapshot`; `availableInterfaces` listed en0 and lo0 for one
    /// loopback connection, so it is not used), classified by OriginPolicy; at the remote door
    /// (`remoteDoor`) a source that is this Mac itself is a relay on it (`atRemoteDoor`). On a test
    /// host, SILL_TEST_ORIGIN turns a loopback source into that origin (and SILL_TEST_REMOTE_ORIGIN,
    /// at the remote door), in place of the relay. On `queue`, at `.preparing` or later (the path
    /// exists from then on).
    func origin(of c: NWConnection) -> OriginPolicy.Origin { arrival(of: c).origin }

    /// `origin(of:)` with the interface it arrived on (the scope, else the owner of the local
    /// address), which names a VPN route ("through Tailscale").
    func arrival(of c: NWConnection, remoteDoor: Bool = false) -> (origin: OriginPolicy.Origin, interface: String?) {
        guard case .hostPort(let host, _) = c.endpoint else { return (.internet, nil) }
        let (remote, scope) = Self.addressText(host)
        return arrival(remote: remote, scope: scope ?? OriginPolicy.scope(ofEndpoint: "\(c.endpoint)"), local: Self.pathLocal(c),
                       remoteDoor: remoteDoor)
    }

    /// The same before `c` starts: the remote door's check, because a started TLS connection
    /// answers a ClientHello that is already waiting with the whole server flight, the Mac's
    /// certificate included, before any state callback runs (review, 2026-09-24: refused hellos
    /// got about 660 bytes back while the check waited for `.preparing`). An accepted connection
    /// has its path already in `newConnectionHandler` (measured on loopback the same day); should
    /// one not, the local address is the one the kernel's route back to the peer sends from. Nil
    /// when neither is known: `.preparing` judges it then, as before.
    func arrivalBeforeStart(of c: NWConnection, remoteDoor: Bool = false) -> (origin: OriginPolicy.Origin, interface: String?)? {
        guard case .hostPort(let host, _) = c.endpoint else { return (.internet, nil) }
        let (remote, endpointScope) = Self.addressText(host)
        let scope = endpointScope ?? OriginPolicy.scope(ofEndpoint: "\(c.endpoint)")
        var local = Self.pathLocal(c)
        if local == nil, scope == nil, let source = IPBytes.parse(remote), !IPBytes.isLoopback(source) {
            guard let routed = InterfaceSnapshot.routeSource(to: source) else { return nil }
            local = IPBytes.text(routed)
        }
        return arrival(remote: remote, scope: scope, local: local, remoteDoor: remoteDoor)
    }

    /// The local address of `c`'s path, where it arrived; nil while it has no path.
    private static func pathLocal(_ c: NWConnection) -> String? {
        guard case .hostPort(let host, _)? = c.currentPath?.localEndpoint else { return nil }
        return addressText(host).text
    }

    private func arrival(remote: String, scope: String?, local: String?, remoteDoor: Bool) -> (origin: OriginPolicy.Origin, interface: String?) {
        let interfaces = InterfaceSnapshot.shared.interfaces()
        var o = OriginPolicy.classify(remote: remote, localAddress: local, scope: scope, interfaces: interfaces)
        if testHost, o == .loopback, let t = (remoteDoor ? Self.testRemoteOrigin : nil) ?? Self.testOrigin {
            o = t
        } else if remoteDoor {
            o = OriginPolicy.atRemoteDoor(o, remote: remote, interfaces: interfaces)
        }
        return (o, OriginPolicy.arrivalInterface(localAddress: local, scope: scope, interfaces: interfaces))
    }

    /// A test host (it does not advertise): the only kind that honours TEST ONLY variables.
    var isTestHost: Bool { testHost }

    /// An endpoint host as an address string without its zone, and the interface a scoped
    /// (link-local) IPv6 address names.
    static func addressText(_ host: NWEndpoint.Host) -> (text: String, scope: String?) {
        switch host {
        case .ipv4(let a): return (IPBytes.text([UInt8](a.rawValue)), a.interface?.name)
        case .ipv6(let a): return (IPBytes.text([UInt8](a.rawValue)), a.interface?.name)
        case .name(let n, let i): return (n, i?.name)
        @unknown default: return ("\(host)", nil)
        }
    }

    /// Home door refusals, reported at most once a minute.
    private lazy var homeRefusals = RefusalSummary(queue: queue, categories: ["vpn", "internet"]) { c in
        let n = c["vpn", default: 0] + c["internet", default: 0]
        return "Home listener refused \(n) connection\(n == 1 ? "" : "s") in the last minute (\(c["vpn", default: 0]) through a VPN, "
            + "\(c["internet", default: 0]) from the internet): only this Mac's own networks reach it."
    }

    /// A listener with Sill's TCP options and service class, peer-to-peer or not, on `port` when
    /// given (a replacement keeps the port that test clients and resolved devices know), speaking
    /// TLS when `tls` is given (a TLS home door: the Door's options with its verify block), plain
    /// TCP otherwise, exactly as before; on 127.0.0.1 alone with `loopback` (a test host's
    /// SILL_TEST_LOOPBACK).
    private static func makeListener(peerToPeer: Bool, port: NWEndpoint.Port?, tls: NWProtocolTLS.Options?,
                                     loopback: Bool) throws -> NWListener {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        // A client that vanishes without closing (app killed, Wi-Fi gone) would otherwise stay
        // "ready" until TCP gives up minutes later, eating a keyframe per drop. Probe it instead.
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 3
        let params: NWParameters
        if let tls {
            // The remote door's TLS over the home door's own TCP (no connectionDropTime: home
            // clients keep their 4 s drain rule), the same service class and peer-to-peer flag.
            params = RemoteTLS.parameters(tls: tls, tcp: tcp, peerToPeer: peerToPeer)
        } else {
            params = NWParameters(tls: nil, tcp: tcp)
            params.serviceClass = .interactiveVideo   // WMM video class on Wi-Fi: shorter queues, higher priority
            params.includePeerToPeer = peerToPeer     // Direct Wireless Connection only (see the MARK above)
        }
        if loopback { Self.bindToLoopback(params, port: port); return try NWListener(using: params) }
        if let port { return try NWListener(using: params, on: port) }
        return try NWListener(using: params)
    }

    /// The same, in this door's mode: a replacement speaks as the listener it replaces, on 127.0.0.1
    /// alone when that one was (SILL_TEST_LOOPBACK).
    private func makeListener(peerToPeer: Bool, port: NWEndpoint.Port?) throws -> NWListener {
        try Self.makeListener(peerToPeer: peerToPeer, port: port, tls: homeDoor?.tlsOptions(), loopback: loopbackOnly)
    }

    /// Only IPv4 loopback, including a private backend for the embedded Tailscale node.
    static func bindToLoopback(_ params: NWParameters, port: NWEndpoint.Port?) {
        params.requiredInterfaceType = .loopback
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port ?? .any)
    }

    /// The listener's handlers. Each first checks that `l` is still the listener, so the callbacks
    /// of one that has been replaced change nothing.
    private func wire(_ l: NWListener) {
        l.stateUpdateHandler = { [weak self, weak l] state in
            guard let self, let l, l === self.listener else { return }
            switch state {
            case .ready:
                portLock.lock(); readyPort = l.port?.rawValue; portLock.unlock()
            case .failed(let e):
                if case .settling(let n) = swap {
                    // A replacement failed after binding: its own fallback (another port, else the
                    // rule below), reported from there.
                    l.cancel()
                    replacementFailed(e, swap: n)
                    return
                }
                print("Listener failed: \(e)")
                guard let handler = onListenerFailed else { exit(1) }   // the CLI, as always
                handler(e)
            default:
                break
            }
            onListenerState?(state)
        }
        l.serviceRegistrationUpdateHandler = { [weak self, weak l] change in
            guard let self, let l, l === self.listener else { return }
            if serviceIsTest {
                // TEST ONLY: one line a test can read, from the listener's own parameters. Never
                // forwarded, so the app keeps its "Test Pattern Mode … port N" status.
                if case .add(let endpoint) = change, case .service(let name, _, _, _) = endpoint {
                    let p2p = l.parameters.includePeerToPeer ? "on" : "off"
                    print("Test service registered as \"\(name)\" (\(serviceNameAndType?.type ?? "?"), peer-to-peer \(p2p)); no device browses this type.")
                }
                return
            }
            if case .add(let endpoint) = change, case .service(let name, _, _, _) = endpoint {
                onServiceRegistered?(name)
            } else if case .remove = change {
                onServiceRegistered?(nil)
            }
        }
        // A connection no longer depends on the listener that accepted it, so it is served
        // whichever listener it came from.
        let acceptsPeerToPeer = l.parameters.includePeerToPeer
        l.newConnectionHandler = { [weak self] c in self?.accept(c, peerToPeer: acceptsPeerToPeer) }
    }

    /// Direct Wireless Connection, from the coordinator. Before `start()` the listener is built with
    /// it; after, the listener is replaced (see the MARK above). Thread-safe; returns at once.
    /// Requests during a replacement coalesce, and the newest wins.
    func setPeerToPeer(_ on: Bool) {
        queue.async { [self] in
            wantedPeerToPeer = on
            if case .closed = homeMode { return }
            if started { beginSwap() }
        }
    }

    /// On `queue`. Starts replacing the listener when the wanted flag differs from the one it was
    /// built with, unless a replacement is under way: that one looks again when it settles.
    private func beginSwap() {
        guard started, swap == .idle, wantedPeerToPeer != peerToPeer else { return }
        swapCount += 1
        let n = swapCount
        swap = .cancelling(n)
        let old = listener
        let oldPort = old.port   // nil for a listener that failed or was never ready: any port then
        // Its registration ending is not the Mac leaving: the status keeps the name through the
        // replacement, whose own registration brings it back.
        old.serviceRegistrationUpdateHandler = nil
        old.stateUpdateHandler = { [weak self] state in
            guard let self, case .cancelled = state, swap == .cancelling(n) else { return }
            bindReplacement(on: oldPort, swap: n)
        }
        old.cancel()
        queue.asyncAfter(deadline: .now() + Self.cancelTimeout) { [weak self] in
            guard let self, swap == .cancelling(n) else { return }
            bindReplacement(on: nil, swap: n)   // no `.cancelled`: the old socket may still hold the port
        }
    }

    /// On `queue`, once the old listener is gone (or said nothing for `cancelTimeout`): binds the
    /// replacement at once, on `port` when given, with the newest wanted flag and no service. It is
    /// advertised `advertiseDelay` later (`settled`).
    private func bindReplacement(on port: NWEndpoint.Port?, swap n: Int) {
        swap = .settling(n)
        replacementPort = port
        // TEST ONLY: the fallbacks without a real port conflict (SILL_TEST_SWAP_FAIL).
        if testHost, Self.testSwapFail == "all" || (Self.testSwapFail == "port" && port != nil) {
            replacementFailed(.posix(.EADDRINUSE), swap: n)
            return
        }
        let l: NWListener
        do {
            l = try makeListener(peerToPeer: wantedPeerToPeer, port: port)
        } catch {
            replacementFailed(error as? NWError ?? .posix(.EINVAL), swap: n)
            return
        }
        wire(l)
        listener = l
        peerToPeer = wantedPeerToPeer
        l.start(queue: queue)
        queue.asyncAfter(deadline: .now() + Self.advertiseDelay) { [weak self, weak l] in
            guard let self, let l else { return }
            settled(l, swap: n)
        }
    }

    /// On `queue`, `advertiseDelay` after the replacement was bound: advertise it, or, when the
    /// setting moved again meanwhile, replace it once more (it was never advertised, so the last
    /// registration dropped is already that old). A retry or a newer replacement makes it a no-op.
    /// Settled off, it disconnects the devices still on peer-to-peer Wi-Fi; a burst that ends on,
    /// where it started, never gets here with off and disconnects nobody.
    private func settled(_ l: NWListener, swap n: Int) {
        guard swap == .settling(n), l === listener else { return }
        swap = .idle
        if wantedPeerToPeer != peerToPeer { beginSwap(); return }
        l.service = makeService()
        let at = l.port.map { " on port \($0.rawValue)" } ?? ""
        print("Direct wireless \(peerToPeer ? "on" : "off"): listening\(at) again" + (serviceNameAndType == nil ? "." : ", advertised again."))
        if !peerToPeer { disconnectPeerToPeerClients() }
    }

    /// On `queue`, once the listener runs without peer-to-peer: disconnects every client that still
    /// reaches the Mac over peer-to-peer Wi-Fi, one line each. Such a connection outlives the
    /// listener that accepted it (see the MARK above), and while one is open the kernel keeps AWDL
    /// up: on 2026-09-24 the iPad stayed connected over awdl0 after Direct Wireless was turned off,
    /// twice, with the stream as slow as before and no "Disabling AWDL" from the kernel, so the
    /// setting changed nothing anyone could see. The replacement refuses peer-to-peer, so a device
    /// that shares a network with the Mac comes back over it (the kernel then drops AWDL about half
    /// a minute later, as it did when no socket held it); one that shares none cannot, which is
    /// what off means. Clients on any other interface are untouched, and so is every remote
    /// session: the remote door never listens on peer-to-peer Wi-Fi (RemoteTLS), and who reaches it
    /// is Remote Access's to say, not Direct Wireless's. A home connection the device gate still
    /// reads (the floor above "0") is not a client yet: it is judged the same way as the gate admits
    /// it (`droppedForDirectWireless`, from the plain door's `accept` or the TLS home door's Door).
    private func disconnectPeerToPeerClients() {
        // An ask or a proof in flight over peer-to-peer Wi-Fi goes too (a TLS home door).
        homeDoor?.cancelPending { runsPeerToPeer($0) }
        for client in sessions where !client.route.isRemote && runsPeerToPeer(client.connection) {
            disconnectOverPeerToPeer(client.connection, device: client.device)
        }
    }

    /// One line, then the close: a client's state handler then prints "Client left" and forgets
    /// it; a connection the gate held was never registered and prints nothing more. On `queue`.
    private func disconnectOverPeerToPeer(_ c: NWConnection, device: String?) {
        let endpoint = "\(c.endpoint)"
        let who = device.map { "\($0) at \(endpoint)" } ?? endpoint
        if let client = clients[ObjectIdentifier(c)], client.departure == nil {
            client.departure = .rejected("Direct Wireless turned off")
        }
        print("Direct wireless off: disconnecting \(who), which was connected over peer-to-peer Wi-Fi; it can reconnect over the network.")
        c.cancel()
    }

    /// Direct Wireless turned off while the device gate read this home connection's hello (up to
    /// 2 s): the replacement, once advertised, disconnected the clients on peer-to-peer Wi-Fi without
    /// it, so it goes now, as it would have gone then (its line, the close), and true. False when it
    /// may be admitted. `acceptedPeerToPeer`: the listener that accepted it included peer-to-peer
    /// Wi-Fi. At either kind of home door (the plain one's `accept`, a TLS one's Door). On `queue`.
    func droppedForDirectWireless(_ c: NWConnection, acceptedPeerToPeer: Bool, hello: Hello?) -> Bool {
        guard acceptedPeerToPeer, swap == .idle, !peerToPeer, runsPeerToPeer(c) else { return false }
        let name = SafeText.label(hello?.device ?? "")
        disconnectOverPeerToPeer(c, device: name.isEmpty ? nil : name)
        return true
    }

    /// Whether a client reaches this Mac over peer-to-peer Wi-Fi (ClientLink), with the TEST ONLY
    /// stand-in interface counted as such on a host that does not advertise. On `queue`.
    private func runsPeerToPeer(_ c: NWConnection) -> Bool {
        ClientLink.runsPeerToPeer(endpoint: "\(c.endpoint)",
                                  pathInterfaces: c.currentPath?.availableInterfaces.map(\.name) ?? [],
                                  peerToPeer: peerToPeerRule)
    }

    /// A home client's link (ClientLink.route) over `path`: the interface its address is scoped to,
    /// as the address itself types it, then the path's interfaces. The same stand-in counts as
    /// peer-to-peer, so a test client this host would disconnect is shown as Direct. On `queue`.
    private func link(_ c: NWConnection, path: NWPath?) -> ClientLink.Route? {
        var interfaces: [NWInterface] = []
        if case .hostPort(let host, _) = c.endpoint, case .ipv6(let address) = host, let scoped = address.interface {
            interfaces.append(scoped)
        }
        interfaces += path?.availableInterfaces ?? []
        return ClientLink.route(endpoint: "\(c.endpoint)", interfaces: interfaces.map(Self.linkInterface),
                                peerToPeer: peerToPeerRule)
    }

    /// ClientLink's peer-to-peer rule, with the TEST ONLY stand-in interface on a host that does not
    /// advertise.
    private var peerToPeerRule: (String) -> Bool {
        let standIn = testHost ? Self.testPeerToPeerInterface : nil
        return { ClientLink.isPeerToPeer(interface: $0) || $0 == standIn }
    }

    /// An interface as ClientLink spells it, case for case.
    private static func linkInterface(_ interface: NWInterface) -> ClientLink.Interface {
        let type: ClientLink.Interface.Kind
        switch interface.type {
        case .wifi: type = .wifi
        case .wiredEthernet: type = .wiredEthernet
        case .cellular: type = .cellular
        case .loopback: type = .loopback
        case .other: type = .other
        @unknown default: type = .other   // a type newer than this code: no word rather than a wrong one
        }
        return ClientLink.Interface(name: interface.name, type: type)
    }

    /// On `queue`: a replacement could not be bound, or failed once bound. Refused on its old port,
    /// it takes any port. Refused there too, the listener has failed and the existing rule applies
    /// (the app shows it and keeps running; the CLI exits). It never goes back to the old flag: the
    /// listener runs what the setting says, or has visibly failed. `peerToPeer` takes the wanted
    /// value, so the next change either way replaces the dead listener: a toggle is also a retry.
    /// Failed while turning it off, the devices on peer-to-peer Wi-Fi are still disconnected (the
    /// app keeps running): off means no AWDL, listener or not.
    private func replacementFailed(_ e: NWError, swap n: Int) {
        guard swap == .settling(n) else { return }
        if let port = replacementPort {
            print("Direct wireless \(wantedPeerToPeer ? "on" : "off"): port \(port.rawValue) unavailable (\(e)); trying another port.")
            bindReplacement(on: nil, swap: n)
            return
        }
        swap = .idle
        peerToPeer = wantedPeerToPeer
        print("Listener failed: \(e)")
        guard let handler = onListenerFailed else { exit(1) }   // the CLI, as always
        handler(e)
        onListenerState?(.failed(e))
        if !peerToPeer { disconnectPeerToPeerClients() }
    }

    /// Starts listening and advertising. Thread-safe: from here on the listener lives on `queue`.
    /// With a closed home door the app binds TCP and rejects every connection. The CLI exits
    /// as when its listener fails.
    func start() {
        queue.async { [self] in
            if case .closed(let why) = homeMode {
                print("Home door unavailable: \(why).")
                if onListenerFailed == nil { exit(1) }   // the CLI, as when its listener fails
            }
            // Set before start (the setting at launch): build the listener with it, nothing to replace.
            if wantedPeerToPeer != peerToPeer {
                do {
                    let l = try makeListener(peerToPeer: wantedPeerToPeer, port: nil)
                    l.service = makeService()
                    wire(l)
                    listener = l
                    peerToPeer = wantedPeerToPeer
                } catch {
                    print("Direct wireless \(wantedPeerToPeer ? "on" : "off"): the listener could not be built (\(error)); listening with it \(peerToPeer ? "on" : "off").")
                }
            }
            started = true
            // The browser view (BrowserViewServer), off unless its setting is on. Its keyframe
            // requests go where a device's do.
            BrowserViewServer.startIfEnabled { [weak self] in
                guard let self else { return }
                self.queue.async { self.onKeyframeNeeded?() }
            }
            // The TXT record is set by now (the coordinator sets it before start): a fresh tag.
            if txtRecord != nil { listener.service = makeService() }
            listener.start(queue: queue)
        }
    }

    /// Retire the closed listener before a newly authenticated coordinator starts.
    func stopClosedListener() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async(execute: DispatchWorkItem { [self] in
                started = false
                listener.serviceRegistrationUpdateHandler = nil
                listener.newConnectionHandler = nil
                guard listener.state != .cancelled else { done.resume(); return }
                listener.stateUpdateHandler = { state in
                    if case .cancelled = state { done.resume() }
                }
                listener.cancel()
            })
        }
    }

    /// Require pairing changed: the TXT record's `p` again. Setting the running listener's service
    /// with the same name and type updates the record in place (H0's P1: no removal, no "(2)", and
    /// no registration callback, so the status keeps its name). During a Direct Wireless
    /// replacement it does nothing: the replacement's advertising step reads the current value.
    /// Thread-safe.
    func updateService() {
        queue.async { [self] in
            guard started, swap == .idle, serviceNameAndType != nil, txtRecord != nil else { return }
            listener.service = makeService()
        }
    }

    /// The port the listener got, once it is ready: how test clients reach the synthetic host.
    var port: UInt16? {
        portLock.lock(); defer { portLock.unlock() }
        return readyPort
    }

    /// The home door. A TLS door hands the connection to its Door, which admits it, runs the device
    /// gate and registers it through `serve`. A plain one registers it only once it is ready, its
    /// origin is one the home door admits and, with the device floor above "0", its first message is
    /// a hello the floor admits: until then it gets nothing, counts for nothing, and prints nothing.
    /// `peerToPeer`: the accepting listener included peer-to-peer Wi-Fi.
    private func accept(_ connection: NWConnection, peerToPeer: Bool) {
        if case .closed = homeMode { connection.cancel(); return }
        if let homeDoor { homeDoor.accept(connection, peerToPeer: peerToPeer); return }
        let client = Client(connection)
        client.acceptedPeerToPeer = peerToPeer
        let id = ObjectIdentifier(connection)
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                // Once: a second .ready changes nothing, also while the gate reads the first message.
                guard self.clients[id] == nil, !client.judging else { return }
                let origin = self.origin(of: connection)
                guard OriginPolicy.homeAdmits(origin) else {
                    // Through a tunnel or from the internet: never registered, zero bytes sent.
                    connection.cancel()
                    self.homeRefusals.count(origin == .vpn ? "vpn" : "internet")
                    return
                }
                client.route = .home(origin, peer: nil)
                let admit = { (hello: Hello?) in
                    guard hello?.filesOnly == nil else { connection.cancel(); return }
                    client.link = self.link(connection, path: connection.currentPath)
                    guard self.register(client) else { return }
                    print("Client connected: \(connection.endpoint)")
                    self.receiveLoop(client)
                    self.onClientConnected?(connection, client.route, client.link, nil)
                    if let hello { self.took(hello, from: client) }
                }
                // The floor at "0": registered at once, as always. Above it: by the first message.
                client.judging = true
                self.gate(connection) { hello, _ in
                    if let hello, self.droppedForDirectWireless(connection, acceptedPeerToPeer: client.acceptedPeerToPeer, hello: hello) { return }
                    admit(hello)
                }
            case .failed:
                // Cancelled at once: a failed connection that is only forgotten keeps its socket.
                // It was not the Mac that ended it, so its departure is the device's side.
                if client.departure == nil { client.departure = .closedByClient }
                connection.cancel()
                self.unregister(id)
            case .cancelled:
                self.unregister(id)
            default: break
            }
        }
        // The link follows the path: reported once the client is registered, then on every change.
        // An established connection keeps its interface (TCP does not move), so a change is rare; a
        // cable pulled mid-session ends the connection instead, and the device's reconnect is a new
        // client with its own link.
        connection.pathUpdateHandler = { [weak self] path in
            guard let self, self.clients[id] === client else { return }
            let link = self.link(connection, path: path)
            guard link != client.link else { return }
            client.link = link
            self.onClientRouteChanged?(connection, link)
        }
        connection.start(queue: queue)
    }

    /// While set (`holdNewSessions`): a session that would be registered gets this goodbye instead and is
    /// closed. The automatic update's install (Sill.app's AppUpdater), which must never disconnect anyone:
    /// it holds new sessions, then looks at how many are connected, in one step on `queue`, so no device
    /// can connect between its look and its quit. On `queue`.
    private var heldGoodbye: Goodbye?

    /// Holds every new session from now on (each answered with the "restarting" goodbye: its message names
    /// this Mac, and the device reconnects by itself), or releases the hold (`hold` false), and says how
    /// many sessions are registered at this moment. Zero with the hold on: none is, and none can be until
    /// it is released. Waits for `queue`: never from `queue` itself.
    func holdNewSessions(_ hold: Bool) -> Int {
        dispatchPrecondition(condition: .notOnQueue(queue))
        let goodbye = hold ? Goodbye(reason: Goodbye.restarting,
                                     message: "\(macName) is restarting AppShare to install an update. It reconnects in a moment.",
                                     reconnect: true) : nil
        return queue.sync {
            heldGoodbye = goodbye
            return clients.count + fileLinks.count
        }
    }

    /// On `queue`: from now on `client` gets broadcasts, ticks and the catalog. False, and the connection
    /// closed with the hold's goodbye, while new sessions are held.
    @discardableResult
    private func register(_ client: Client) -> Bool {
        if let goodbye = heldGoodbye {
            print("Held \(client.connection.endpoint): AppShare is restarting to install an update.")
            Self.closeWithGoodbye(goodbye, on: client.connection, queue: queue)
            return false
        }
        client.connectedAt = Date().timeIntervalSince1970
        client.lastHeardAt = client.connectedAt
        if client.filesOnly {
            fileLinks[ObjectIdentifier(client.connection)] = client
            updateSweep()
            return true
        }
        heard(ObjectIdentifier(client.connection))
        clients[ObjectIdentifier(client.connection)] = client
        onClientCountChanged?(clients.count)
        updateTicking()
        updateSweep()
        return true
    }

    /// A session a TLS door admitted, already `.ready` and pinned, once the device gate has let it
    /// in (its Door runs `gate` first, and judges again what changed meanwhile): registered like a
    /// plain home client, with its route, then `admitted` (the door's "Client connected" or "Remote
    /// client connected" line), then its hello, when the gate read one (`took`). A remote session has
    /// no link (its card names the route, "through Tailscale"); a home one's link is read at
    /// registration and then follows the path, as the plain door's does. On `queue`.
    func serve(_ connection: NWConnection, route: ClientRoute, hello: Hello?, first: FirstHeader? = nil, pairedAt: Double?,
               admitted: () -> Void = {}) {
        let client = Client(connection)
        client.route = route
        client.firstHeader = first
        // As its route says: every session a Door admits is TLS (a remote one, or a home one with its
        // peer's key); a home route without a peer is a plain connection and keeps the plain door's
        // tick rule (the pacing harness's home client, Scripts/pacing).
        client.encrypted = route.encrypted
        client.onCable = route.cableDevice != nil
        let id = ObjectIdentifier(connection)
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .failed:
                // The connection failed under it (the device's side or the network): not a
                // refusal this Mac made, so the departure says so.
                if client.departure == nil { client.departure = .closedByClient }
                connection.cancel()
                self.unregister(id)
            case .cancelled:
                self.unregister(id)
            default: break
            }
        }
        if hello?.filesOnly != nil {
            guard hello?.isExactFilesOnly == true, route.admitsNewViewerProfile, route.encrypted,
                  route.pairedName != nil, route.fingerprint != nil, let pairedAt else {
                connection.cancel()
                return
            }
            client.filesOnly = true
            client.fileSend = true
            guard register(client) else { return }
            onFilesConnected?(connection, route, pairedAt)
            receiveLoop(client)
            return
        }
        if !route.isRemote {
            client.link = link(connection, path: connection.currentPath)
            connection.pathUpdateHandler = { [weak self] path in
                guard let self, self.clients[id] === client else { return }
                let link = self.link(connection, path: path)
                guard link != client.link else { return }
                client.link = link
                self.onClientRouteChanged?(connection, link)
            }
        }
        guard register(client) else { return }
        if route.isAway, scopedPublication == nil {
            client.deferredCatalog = []
            if streaming {
                scheduleCatalogRelease(for: client)
            } else {
                // The picker gets its grace from the window list, with a fallback if no list arrives.
                scheduleIdleCatalog(for: client, at: .now() + 5.5, waitingForList: true)
            }
        }
        receiveLoop(client)
        onClientConnected?(connection, route, client.link, pairedAt)
        admitted()
        if let hello { took(hello, from: client) }
    }

    /// Called off the network queue when a new scoped share starts.
    func configureAwayVideo(for connection: NWConnection, ceiling: AwayVideoQuality.Target,
                            compact: Bool, scope: UUID? = nil) -> AwayVideoQuality.Target? {
        queue.sync {
            guard let client = clients[ObjectIdentifier(connection)], client.route.isAway, client.credit != nil,
                  !client.revoked, !client.evicted else { return nil }
            let quality = AwayVideoQuality(ceiling: ceiling, compact: compact)
            client.awayVideo = quality
            client.awayVideoScope = scope
            client.awayProbeNeedsCadence = false
            return quality.target
        }
    }

    func clearAwayVideo(for connection: NWConnection, scope: UUID) {
        queue.async { [self] in
            guard let client = clients[ObjectIdentifier(connection)], client.awayVideoScope == scope else { return }
            client.awayVideo = nil
            client.awayVideoScope = nil
            client.awayProbeNeedsCadence = false
        }
    }

    /// A link trial needs full permitted cadence so quiet content cannot starve it.
    var onAwayProbeCadence: ((NWConnection, UUID?, Bool) -> Void)?

    private func publishAwayProbeCadence(_ client: Client) {
        let needsFull = client.awayVideo?.armed == true || client.awayVideo?.probingUpward == true
        guard needsFull != client.awayProbeNeedsCadence else { return }
        client.awayProbeNeedsCadence = needsFull
        onAwayProbeCadence?(client.connection, client.awayVideoScope, needsFull)
    }

    var onAwayVideoTargets: ((NWConnection, UUID?, AwayVideoQuality.Target) -> Void)?

    /// Read from the coordinator only, off the network queue. Nil means the peer did not opt in.
    func compactPath(for connection: NWConnection) -> CompactQuality.Path? {
        dispatchPrecondition(condition: .notOnQueue(queue))
        return queue.sync {
            guard let client = clients[ObjectIdentifier(connection)], !client.revoked, !client.evicted,
                  let probe = client.compactProbe else { return nil }
            if probe.path == .standard { return .standard }
            if let credit = client.credit, credit.confirmed {
                if credit.minimumRTT < 0.20 { return .standard }
                let elapsed = Date().timeIntervalSince1970 - credit.openedAt
                if elapsed >= 0.75 { return credit.minimumRTT >= 0.225 ? .relayed : .standard }
            }
            if probe.path != .probing { return probe.path }
            if client.firstPictureQueued || ProcessInfo.processInfo.systemUptime >= client.compactProbeUntil {
                return .standard
            }
            return .probing
        }
    }

    /// Admitted remote sessions: how many. On `queue`.
    var remoteSessionCount: Int { sessions.filter { $0.route.isRemote }.count }

    /// Every admitted session, of either door, whose route matches gets goodbye `reason` and is
    /// closed; `line` names one (its paired name, else the device's own, and its endpoint) for the
    /// log, and `done` gets how many there were. Each is marked revoked first (`Client.revoked`,
    /// `onClientRevoked`): from that queue turn on nothing it sends reaches the Mac but the up of a
    /// key or a button it holds down (RevokedInput), though its connection lasts until the goodbye is
    /// handed to the network, or 0.25 s. Thread-safe.
    func closeSessions(_ reason: String, matching: @escaping @Sendable (ClientRoute) -> Bool,
                       line: (@Sendable (String, String) -> String)? = nil, done: (@Sendable (Int) -> Void)? = nil) {
        closeSessions(Goodbye(reason: reason), matching: matching, line: line, done: done)
    }

    /// The same, with the Mac's own goodbye (its message, and whether the device reconnects).
    func closeSessions(_ goodbye: Goodbye, matching: @escaping @Sendable (ClientRoute) -> Bool,
                       line: (@Sendable (String, String) -> String)? = nil, done: (@Sendable (Int) -> Void)? = nil) {
        queue.async { [self] in
            let list = sessions.filter { matching($0.route) }
            for client in list {
                client.revoked = true
                client.viewerForeground.withLock { $0 = nil }
                failPendingFileTransfers(for: client, result: .revoked)
                if client.filesOnly {
                    revokeUploadGrant(for: ObjectIdentifier(client.connection))
                    onFilesEnded?(client.connection)
                } else {
                    onClientRevoked?(client.connection)
                }
                if let line { print(line(client.route.pairedName ?? client.device ?? "a device", "\(client.connection.endpoint)")) }
                self.goodbye(goodbye, to: client.connection)
            }
            done?(list.count)
        }
    }

    // MARK: Goodbye (kind 22)

    func retireForWindowSwitch(_ connection: NWConnection, followingSibling: Bool = false) {
        let reason = followingSibling
            ? Goodbye(reason: Goodbye.siblingFollow, message: "Switching to another window of the shared app…")
            : Goodbye.switchingWindow()
        retireScopedRecipient(connection, goodbye: reason, within: 0.5)
    }

    /// Fence the exact recipient on the network queue before sending the final goodbye. Thread-safe.
    func retireScopedRecipient(_ connection: NWConnection, goodbye reason: Goodbye, within: TimeInterval = 0.25) {
        let id = ObjectIdentifier(connection)
        queue.async { [self] in
            guard let client = clients[id], client.connection === connection, connection.state == .ready else {
                connection.cancel()
                return
            }
            if reason == .windowClosed, client.revoked || client.evicted { return }
            client.revoked = true
            if client.departure == nil { client.departure = .rejected(reason.message ?? reason.reason) }
            client.viewerForeground.withLock { $0 = nil }
            failPendingFileTransfers(for: client, result: .revoked)
            onClientRevoked?(connection)
            if reason == .windowClosed {
                // The registered receive loop already drains the revoked client's writes.
                Self.closeWithGoodbye(Wire.encode(reason), on: connection, queue: queue, alreadyReceiving: true)
            } else {
                goodbye(reason, to: connection, within: within)
            }
        }
    }

    /// Tells one admitted client why it is about to be closed, then closes it once the message is
    /// handed to the network or `within` has passed, whichever comes first: a registered client,
    /// whose connection the stream and the catalog share. A connection that was never registered
    /// closes with `closeWithGoodbye`. On `queue`.
    func goodbye(_ goodbye: Goodbye, to connection: NWConnection, within: TimeInterval = 0.25) {
        if let client = clients[ObjectIdentifier(connection)], client.departure == nil {
            client.departure = .rejected(goodbye.message ?? goodbye.reason)
        }
        Self.sayGoodbye(payload: Wire.encode(goodbye), on: connection, queue: queue, within: within)
    }

    /// Refuses a registered device with an explicit goodbye (a second device while another holds the
    /// Mac's one shared window): its departure is logged as rejected, it is told why, and it is
    /// closed. Nothing of the session that holds the window changes. Thread-safe.
    func refuseClient(_ connection: NWConnection, goodbye: Goodbye) {
        queue.async { [self] in
            guard let client = clients[ObjectIdentifier(connection)], client.connection === connection else {
                connection.cancel()
                return
            }
            if client.departure == nil { client.departure = .rejected(goodbye.message ?? goodbye.reason) }
            self.goodbye(goodbye, to: connection)
        }
    }

    /// Marks the older connection a newer one from the same device takes over from, so its
    /// "Client left" line says replaced, before the caller cancels it. Thread-safe.
    func markReplaced(_ connection: NWConnection, by successor: NWConnection) {
        let successor = "\(successor.endpoint)"
        queue.async { [self] in
            guard let client = clients[ObjectIdentifier(connection)], client.connection === connection,
                  client.departure == nil else { return }
            client.departure = .replaced("by the newer connection from this device (\(successor))")
        }
    }

    /// A kind 22 with this payload, then the close. On `queue`.
    private static func sayGoodbye(payload: Data, on connection: NWConnection, queue: DispatchQueue, within: TimeInterval) {
        let data = StreamMessage(kind: .goodbye, timestamp: Date().timeIntervalSince1970, isKeyframe: false,
                                 payload: payload).serialized()
        connection.send(content: data, completion: .contentProcessed { _ in connection.cancel() })
        queue.asyncAfter(deadline: .now() + within) { connection.cancel() }
    }

    /// Every admitted client, home and remote, gets `goodbye` (the app's Quit and the signal path:
    /// "quit"); returns once each message was handed to the network or after `within`. Call from
    /// any thread but the network queue.
    func goodbyeAll(_ goodbye: Goodbye, within: TimeInterval) {
        let group = DispatchGroup()
        group.enter()
        queue.async { [self] in
            let data = StreamMessage(kind: .goodbye, timestamp: Date().timeIntervalSince1970, isKeyframe: false,
                                     payload: Wire.encode(goodbye)).serialized()
            for client in sessions where client.connection.state == .ready && !client.evicted {
                group.enter()
                client.connection.send(content: data, completion: .contentProcessed { _ in group.leave() })
            }
            group.leave()
        }
        _ = group.wait(timeout: .now() + within)
    }

    // MARK: The device gate (DeviceGate)
    //
    // With the floor above "0", a ready session is held unregistered (no broadcast, tick, catalog,
    // device row, "Client connected" line or count) while its first message is read: a hello the
    // floor admits is served (`admit`); anything else is refused with the update goodbye and
    // closed, never registered, so neither "Client connected" nor "Client left" is printed for it.
    // One gate for every door: a TLS door's Door runs it once the key is admitted (the hello is the
    // first message inside TLS, and never comes on a pairing connection), the plain home door at
    // `.ready`; the refusals, their lines and the loop slowdown are counted per source across both.

    /// Each source's refusals within the last `DeviceGate.loopWindow` (the loop slowdown), and the
    /// sources whose Refused line was printed within the last minute, with how many more came since.
    /// On `queue`.
    private var gateRefusals: [String: [CFAbsoluteTime]] = [:]
    private var gateLog: [String: Int] = [:]

    /// The header the gate was reading when it stopped waiting for a hello: the session's receive
    /// loop starts with it, so a device that says nothing first, or something else, loses no byte.
    /// On the network queue.
    final class FirstHeader {
        typealias Read = (data: Data?, isComplete: Bool, error: NWError?)
        private var read: Read?
        private var waiter: ((Read) -> Void)?

        func arrived(_ read: Read) {
            if let waiter { self.waiter = nil; waiter(read) } else { self.read = read }
        }

        func take(_ body: @escaping (Read) -> Void) {
            if let read { self.read = nil; body(read) } else { waiter = body }
        }
    }

    /// The floor at "0" (every build that ships so far): `admit(nil)` at once, as always, and nothing
    /// is read ahead, unless `classify` (a paired session at the Home or Network door, where a files
    /// link must be known before anything is published to it: `classifyFirst`). Above it: reads `c`'s
    /// first message, within `DeviceGate.firstMessageDeadline`
    /// of now (`.ready`, or a TLS door's admission): a hello the floor admits calls `admit` with it;
    /// a lower version, a hello that does not decode, any other kind first, the end of the
    /// connection or nothing in time is refused (`refuse`), and `admit` is never called. On `queue`.
    func gate(_ c: NWConnection, classify: Bool = false, admit: @escaping (Hello?, FirstHeader?) -> Void) {
        guard deviceFloor != .zero else {
            if classify { classifyFirst(c, admit: admit) } else { admit(nil, nil) }
            return
        }
        var decided = false          // on `queue`, like every closure here
        let refuse = { [weak self] (hello: Hello?) in
            guard let self, !decided else { return }
            decided = true
            self.refuse(c, hello: hello)
        }
        let deadline = DispatchWorkItem { refuse(nil) }
        queue.asyncAfter(deadline: .now() + DeviceGate.firstMessageDeadline, execute: deadline)
        c.receive(minimumIncompleteLength: StreamMessage.headerLength, maximumLength: StreamMessage.headerLength) { [weak self] data, _, _, _ in
            guard let self, !decided else { return }
            // An older device's viewport, pick or ping, a header no Sill sends, or the end: refused
            // at once, its payload unread.
            guard let data, let header = StreamMessage.parseHeader(data), header.kind == .hello,
                  header.payloadLength <= StreamMessage.maxClientPayload else {
                deadline.cancel()
                refuse(nil)
                return
            }
            let judge = { (payload: Data) in
                guard !decided else { return }
                deadline.cancel()
                let hello = Wire.decode(Hello.self, from: payload)
                // The dedicated Terminal Hello is judged on the raw JSON here too, before the
                // typed decode hides a null or a mixed capability.
                if TerminalHello.judge(payload) == .invalid {
                    decided = true
                    self.refuse(c, hello: hello)
                    return
                }
                if let hello, DeviceGate.admits(hello, floor: self.deviceFloor) {
                    decided = true
                    admit(hello, nil)
                } else {
                    refuse(hello)
                }
            }
            if header.payloadLength == 0 { judge(Data()); return }
            c.receive(minimumIncompleteLength: header.payloadLength, maximumLength: header.payloadLength) { data, _, _, _ in
                guard let data, data.count == header.payloadLength else {
                    deadline.cancel()
                    refuse(nil)
                    return
                }
                judge(data)
            }
        }
    }

    /// The gate with no floor: it refuses no device for its age or its silence, only for a hello that
    /// contradicts itself. A device that sends something else first, or nothing within
    /// `firstMessageDeadline`, is served as it always was, its first header handed on; a files hello
    /// after that is too late (`took`). Once a hello's header is in, its payload is waited for as long
    /// as a silent session would be. On `queue`.
    private func classifyFirst(_ c: NWConnection, admit: @escaping (Hello?, FirstHeader?) -> Void) {
        var decided = false
        let first = FirstHeader()
        let unnamed = DispatchWorkItem {
            guard !decided else { return }
            decided = true
            admit(nil, first)
        }
        queue.asyncAfter(deadline: .now() + DeviceGate.firstMessageDeadline, execute: unnamed)
        c.receive(minimumIncompleteLength: StreamMessage.headerLength, maximumLength: StreamMessage.headerLength) { [weak self] data, _, isComplete, error in
            guard !decided else { first.arrived((data, isComplete, error)); return }
            unnamed.cancel()
            guard let self, let data else { decided = true; c.cancel(); return }
            guard let header = StreamMessage.parseHeader(data), header.kind == .hello,
                  header.payloadLength <= StreamMessage.maxClientPayload else {
                decided = true
                first.arrived((data, isComplete, error))
                admit(nil, first)
                return
            }
            let stalled = DispatchWorkItem {
                guard !decided else { return }
                decided = true
                c.cancel()
            }
            let judge = { (payload: Data) in
                guard !decided else { return }
                decided = true
                stalled.cancel()
                let hello = Wire.decode(Hello.self, from: payload)
                if TerminalHello.judge(payload) == .invalid { self.refuse(c, hello: hello) } else { admit(hello, nil) }
            }
            if header.payloadLength == 0 { judge(Data()); return }
            self.queue.asyncAfter(deadline: .now() + Self.remoteSilence, execute: stalled)
            c.receive(minimumIncompleteLength: header.payloadLength, maximumLength: header.payloadLength) { data, _, _, _ in
                guard let data, data.count == header.payloadLength else { stalled.cancel(); decided = true; c.cancel(); return }
                judge(data)
            }
        }
    }

    /// A device the gate did not admit: the update goodbye (or SILL_TEST_GOODBYE's payload), then
    /// the close (`closeWithGoodbye`); one Refused line per source a minute, the rest counted. A
    /// source refused `DeviceGate.loopRefusals` times within the window hears it
    /// `DeviceGate.loopDelay` later. On `queue`.
    private func refuse(_ c: NWConnection, hello: Hello?) {
        let source: String
        if case .hostPort(let host, _) = c.endpoint { source = Self.addressText(host).text } else { source = "\(c.endpoint)" }
        let now = CFAbsoluteTimeGetCurrent()
        if gateRefusals.count > 256 { gateRefusals = gateRefusals.filter { $0.value.contains { now - $0 < DeviceGate.loopWindow } } }
        var times = (gateRefusals[source] ?? []).filter { now - $0 < DeviceGate.loopWindow }
        let slowed = DeviceGate.slows(refusedInWindow: times.count)
        times.append(now)
        gateRefusals[source] = times
        logRefusal(DeviceGate.refusedLine(hello, endpoint: "\(c.endpoint)", floor: deviceFloor), source: source)
        let payload = testGoodbye ?? Wire.encode(DeviceGate.refusal(hello, floor: deviceFloor, macName: macName))
        let queue = queue
        if slowed {
            queue.asyncAfter(deadline: .now() + DeviceGate.loopDelay) { Self.closeWithGoodbye(payload, on: c, queue: queue) }
        } else {
            Self.closeWithGoodbye(payload, on: c, queue: queue)
        }
    }

    /// The goodbye and close of a connection that was never registered, so nothing else sends to
    /// it: the gate's refusals, a session the gate held and its Door then refused (DoorPolicy's
    /// `afterGate`), and a TLS door's goodbyes at `.ready` (Remote Access off, the session limit).
    /// The message, then this side's end (FIN; over TLS its close_notify first), then whatever the
    /// device still sends read and dropped until it closes too (at most `DeviceGate.closeWait`),
    /// then the connection cancelled. Cancelling at once, with what the device sent still unread,
    /// makes TCP answer with a reset, which can reach the device before it has read the goodbye
    /// (sillclient, sending on after its hello, got the goodbye and then ECONNRESET), and a device
    /// from 2026-09-25 on sends its hello as soon as its connection is ready; a device that loses
    /// the goodbye reads the reset instead and redials. On `queue`.
    static func closeWithGoodbye(_ goodbye: Goodbye, on c: NWConnection, queue: DispatchQueue) {
        closeWithGoodbye(Wire.encode(goodbye), on: c, queue: queue)
    }

    /// The same with this kind 22 payload (the gate's refusal, or SILL_TEST_GOODBYE's). On `queue`.
    private static func closeWithGoodbye(_ payload: Data, on c: NWConnection, queue: DispatchQueue,
                                         alreadyReceiving: Bool = false) {
        let data = StreamMessage(kind: .goodbye, timestamp: Date().timeIntervalSince1970, isKeyframe: false,
                                 payload: payload).serialized()
        c.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
        func drain() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, isComplete, error in
                if isComplete || error != nil { c.cancel(); return }
                drain()
            }
        }
        if !alreadyReceiving { drain() }
        queue.asyncAfter(deadline: .now() + DeviceGate.closeWait) { c.cancel() }
    }

    /// The first refusal of a source in a minute prints its line; the rest of that minute's are
    /// counted and printed in one line when it is up, and so on while they keep coming. On `queue`.
    private func logRefusal(_ line: String, source: String) {
        if let n = gateLog[source] {
            gateLog[source] = n + 1
            return
        }
        print(line)
        gateLog[source] = 0
        armRefusalLog(source)
    }

    private func armRefusalLog(_ source: String) {
        queue.asyncAfter(deadline: .now() + RefusalSummary.interval) { [weak self] in
            guard let self, let n = self.gateLog[source] else { return }
            guard n > 0 else { self.gateLog[source] = nil; return }
            print(DeviceGate.countLine(n, source: source, floor: self.deviceFloor))
            self.gateLog[source] = 0
            self.armRefusalLog(source)
        }
    }

    /// A device's hello, the first of its connection (after the gate, or in the receive loop): its
    /// name for the log until its stats name it, one line, and the callback. It refuses only a
    /// marked control Hello that is not exactly the Home shape, or singleWindow it cannot serve;
    /// with the floor at "0" every other device is served, and above it the gate has judged it
    /// already. On `queue`.
    private func took(_ hello: Hello, from client: Client) {
        guard hello.filesOnly == nil else {
            // Too late for a files link: this connection was already served as a viewer. Say so
            // with a reason a phone already knows (the Mac cannot serve this link now; reconnect)
            // rather than an EOF it can only read as a lost connection.
            client.revoked = true
            goodbye(Goodbye(reason: Goodbye.busy), to: client.connection)
            return
        }
        let exactPairedMirror = hello.isExactMirrorControlHome || hello.isExactMirrorControlHomeV2
        if hello.mirrorControlConsent != nil || hello.singleWindow == 2 {
            // A marked control Hello is exactly the Home shape or it is refused here, before any
            // registration: never a silent fallback to legacy viewing, a picker, a Terminal, files
            // or a mixed session. The v2 window picker requires this same marked profile.
            guard scopedPublication != nil, exactPairedMirror,
                  client.route.admitsNewViewerProfile, client.route.pairedName != nil,
                  client.route.encrypted else {
                client.revoked = true
                client.connection.cancel()
                return
            }
        }
        // The dedicated Terminal channel: exactly the marker, the viewer-modes version and the
        // four ordinary Hello values on an authenticated, encrypted, paired link from this Mac's
        // Home door or its verified Tailscale ingress. A mixed Hello is refused before any session
        // exists, so no other capability can ride it.
        if hello.terminalConsent != nil {
            guard scopedPublication != nil,
                  HostViewerModeSession.negotiatesTerminalConsent(version: hello.viewerModes,
                                                                  terminal: hello.terminalConsent,
                                                                  encrypted: client.route.encrypted,
                                                                  paired: client.route.pairedName != nil,
                                                                  local: client.route.admitsNewViewerProfile),
                  HostViewerModeSession.terminalConsentHello(hello) else {
                client.revoked = true
                client.connection.cancel()
                return
            }
            client.viewerModes = HostViewerModeSession(terminalConsent: hello.terminalConsent)
        } else if scopedPublication != nil,
                  HostViewerModeSession.negotiates(version: hello.viewerModes, encrypted: client.route.encrypted,
                                                   paired: client.route.pairedName != nil,
                                                   local: client.route.isLocalHome
                                                       || (exactPairedMirror
                                                           && client.route.admitsNewViewerProfile)) {
            // A mixed legacy Hello cannot silently turn a view-only request into a picker,
            // automatic control, terminal, file or sign-in session.
            let mixed = hello.scopedSiblingFollow == 1 || hello.scopedWindowSwitch == 1
                || hello.mirrorAutomaticControl == 1 || hello.fileSend == 1 || hello.fileReceive == 1
                || hello.macTerminal == 1 || hello.virtualDesktop == 1 || hello.approval == 1
                || hello.screenSignIn == 1 || hello.scopedAudio == 1
            // Consent is negotiated only by the exact supported paired Hello: viewerModes and
            // singleWindow at version 1 or 2, and no mixed feature. A marked Hello that is not
            // exact was refused above; an unmarked one keeps its ordinary viewing, never control.
            let exactHome = hello.viewerModes == ViewerModeState.version
                && (hello.singleWindow == 1 || hello.singleWindow == 2) && !mixed
            let consent = hello.mirrorControlConsent == MirrorControl.generation && exactHome
            if hello.singleWindow == nil || !mixed {
                client.viewerModes = HostViewerModeSession(automaticMirrorControl: hello.mirrorAutomaticControl == 1,
                                                           singleWindow: hello.singleWindow,
                                                           mirrorControlConsent: consent)
            }
        }
        if scopedPublication != nil, hello.singleWindow != nil, client.viewerModes?.supportsSingleWindow != true {
            client.revoked = true
            client.connection.cancel()
            return
        }
        if hello.terminalConsent != nil, client.viewerModes?.supportsTerminalConsent != true {
            client.revoked = true
            client.connection.cancel()
            return
        }
        client.helloSeen = true
        client.reportsPiPOwner = hello.pipPictureOwner == 1 && client.route.pairedName != nil
        if hello.compactQuality == 1, client.route.isAway, client.route.fingerprint != nil {
            client.compactProbe = CompactQuality.Probe()
            client.compactProbeUntil = ProcessInfo.processInfo.systemUptime + 3.5
        }
        let c = client.connection
        if hello.viewerCredit == 1, client.route.pairedName != nil, !client.stampsCreditPongs {
            let now = Date().timeIntervalSince1970
            let offer = StreamMessage(kind: .viewerCredit, timestamp: now, isKeyframe: false, payload: Data())
            send(offer.serialized(), to: client)
            client.stampsCreditPongs = true
            client.credit = ViewerCredit(now: now, away: client.route.isAway)
            // A late hello can arrive after the first keyframe already went out.
            client.pacing.clearEarlyRecovery()
            client.pacing.wantsKeyframe = client.pacing.needsKeyframe
        }
        let name = SafeText.label(hello.device ?? "")
        if client.device == nil, !name.isEmpty { client.device = name }
        print(DeviceGate.helloLine(hello, endpoint: "\(c.endpoint)"))
        // The Mac's sound goes only to a device that said it plays a codec this host makes.
        if client.viewerModes?.supportsSingleWindow == true {
            onClientHello?(c, hello, client.viewerModes)
            return
        }
        // The dedicated Terminal channel has no other capability to register, and never the
        // legacy Terminal one: its PTY is admitted only through the consent grant.
        if client.viewerModes?.supportsTerminalConsent == true {
            client.macTerminal = false
            client.macTerminalResume = false
            client.macTerminalPersistence = false
            onClientHello?(c, hello, client.viewerModes)
            return
        }
        client.audioCodec = AudioCodec.choose(offered: hello.audio)
        client.scopedAudio = hello.scopedAudio ?? 0
        client.fileSend = client.route.fingerprint != nil && client.route.encrypted && hello.fileSend == UploadWire.generation
        client.fileReceive = (client.route.fingerprint != nil && client.route.encrypted && hello.fileReceive == FileTransfer.generation)
            ? FileTransfer.generation : 0
        client.macTerminal = client.route.fingerprint != nil && client.route.encrypted
            && hello.macTerminal == MacTerminal.generation
        client.macTerminalResume = client.macTerminal && hello.macTerminalResume == MacTerminal.resumeGeneration
        client.macTerminalPersistence = client.macTerminalResume
            && hello.macTerminalPersistence == MacTerminal.persistenceGeneration
        client.approval = (client.route.fingerprint != nil && client.route.encrypted && hello.approval == 1) ? 1 : 0
        client.viewsOffConsole = (hello.offConsoleView ?? 0) >= LockedMac.viewGeneration
        updateAudioListeners()
        onClientHello?(c, hello, client.viewerModes)
    }

    /// Mirror Control admits exactly one stamped kind 8 event of the four families the injector
    /// applies: pointer, scroll, text or key. A gesture, an auxiliary family, an unstamped or an
    /// extra-keyed payload is dropped here, before the main actor, and the delivery check stays.
    private static func admitsMirrorInput(_ payload: Data, scope: String) -> Bool {
        guard payload.count <= 65_536, ScopedWindowSwitch.matches(payload, scope: scope),
              let event = Wire.decode(InputEvent.self, from: payload),
              let object = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] else { return false }
        let family: String
        switch event {
        case .pointer: family = "pointer"
        case .scroll: family = "scroll"
        case .text: family = "text"
        case .key: family = "key"
        default: return false
        }
        return Set(object.keys) == [family, ScopedWindowSwitch.scopeKey]
    }

    /// A generation 2 exact window's kind 8: bounded, stamped with the grant's own picture scope,
    /// one of the four families the window can take, and still the window its session granted at
    /// this lock revision with control published and the granted list already sent.
    private static func admitsSingleWindowInput(_ payload: Data, grant: ScopedPublication.Grant,
                                                modes: HostViewerModeSession?, revision: UInt64,
                                                picturePublished: Bool) -> Bool {
        guard let window = grant.singleWindowID, grant.control, modes?.isSingleWindowV2 == true,
              picturePublished, payload.count <= 65_536,
              let scope = modes?.windowInputScope(window, generation: grant.generation, at: revision),
              ScopedWindowSwitch.matches(payload, scope: scope),
              let event = Wire.decode(InputEvent.self, from: payload),
              let object = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] else { return false }
        let family: String
        switch event {
        case .pointer: family = "pointer"
        case .scroll: family = "scroll"
        case .text: family = "text"
        case .key: family = "key"
        default: return false
        }
        return Set(object.keys) == [family, ScopedWindowSwitch.scopeKey]
    }

    // MARK: The sweep: each device's link, and remote clients' silence and slow uplink
    //
    // Once a second while any client is registered, each client's second is closed into its link
    // judge (LinkJudge; every client, at home too: the home branch only counts), and a change is
    // reported (`onClientLinkChanged`).
    //
    // Check the drain and backlog limits even when no new frame comes.
    private var sweepTimer: DispatchSourceTimer?
    /// When the sweep last closed the clients' seconds: a client heard since then was heard in it.
    private var lastSweepAt: TimeInterval = 0
    static let remoteSilence: TimeInterval = 18

    /// On `queue`: a 1 s sweep while any client exists.
    private func updateSweep() {
        let wanted = !clients.isEmpty || !fileLinks.isEmpty
        if wanted, sweepTimer == nil {
            lastSweepAt = Date().timeIntervalSince1970
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(100))
            t.setEventHandler { [weak self] in self?.sweep() }
            t.resume()
            sweepTimer = t
        } else if !wanted, let t = sweepTimer {
            t.cancel(); sweepTimer = nil
        }
    }

    private func sweep() {
        let now = Date().timeIntervalSince1970
        let since = lastSweepAt
        lastSweepAt = now
        var request = false
        for client in fileLinks.values where !client.revoked && !client.evicted {
            if client.route.isRemote, now - client.lastHeardAt > Self.remoteSilence {
                evict(client, reason: "Files client silent")
            } else {
                _ = exceedsPacingLimits(client, now: now)
            }
        }
        for client in clients.values {
            guard !client.evicted else { continue }
            if !client.revoked, let credit = client.credit, !credit.confirmed,
               now - credit.openedAt >= ViewerCredit.confirmationTimeout {
                client.credit = nil
                requireFreshPicture(client)
                // Legacy recovery treats startup separately. Ask explicitly after the timeout.
                if !client.backgroundPaused, !lockGate.locked,
                   scopedPublication == nil || scopedPublication?.grant?.recipient == ObjectIdentifier(client.connection) {
                    request = true
                }
                if !client.bulk.isEmpty, !client.pacedIdleCatalog {
                    client.deferredCatalog = (client.deferredCatalog ?? []) + client.bulk
                    client.deferredCatalogBytes += client.bulkBytes
                    client.bulk.removeAll(keepingCapacity: true)
                    client.bulkBytes = 0
                }
                if scopedPublication == nil && client.deferredCatalog != nil {
                    if streaming { scheduleCatalogRelease(for: client) }
                    else if !client.route.isAway { releaseCatalog(for: client) }
                }
            }
            if client.pacedIdleCatalog { drainBulk(for: client) }
            updateAwayProbe(client, now: now)
            if var credit = client.credit {
                let carried = credit.acknowledgedThisSecond * 8
                let queuedFor = credit.video.oldest.map { now - $0 } ?? 0
                let uptime = ProcessInfo.processInfo.systemUptime
                let stale = credit.staleVideo(now: now, allowance: client.awayVideo?.trialDrainAllowance(uptime: uptime) ?? 0)
                // A live link can turn over bytes while it is still draining old video.
                let sampling = credit.shouldSample(backgroundPaused: client.backgroundPaused, now: now)
                let offered = sampling ? client.sentThisSecond + client.withheldThisSecond : 0
                credit.observeThroughput(carried: carried, offered: offered, withheld: client.withheldThisSecond)
                if !client.backgroundPaused, stale { requireFreshPicture(client) }
                if var quality = client.awayVideo {
                    let target = quality.sample(offered: client.pacing.awaitingFirst ? 0 : offered,
                                                withheld: client.withheldThisSecond,
                                                carried: carried, queuedFor: queuedFor, rtt: credit.rtt, staleDelivery: stale,
                                                rttFloor: credit.minimumRTT, now: now, uptime: uptime,
                                                keyframeInFlight: probeKeyframeBlocks(client, credit: credit, now: now), sent: credit.sent)
                    client.awayVideo = quality
                    publishAwayProbeCadence(client)
                    if let target {
                        credit.resetThroughputEstimate()
                        onAwayVideoTargets?(client.connection, client.awayVideoScope, target)
                        if quality.probingUpward { scheduleAwayProbeCheck(client) }
                    }
                }
                credit.acknowledgedThisSecond = 0
                client.credit = credit
                if let oldest = client.waitingFrames.first, now - oldest.queuedAt > 0.15 {
                    requireFreshPicture(client)
                }
            }
            sampleMirrorPressure(client, now: now)
            let second = LinkJudge.Second(sent: client.sentThisSecond, withheld: client.withheldThisSecond, taken: client.takenThisSecond,
                                          waiting: client.pendingBytes, heard: client.lastHeardAt > since)
            client.sentThisSecond = 0
            client.withheldThisSecond = 0
            client.takenThisSecond = 0
            if let verdict = client.judge.close(second) { onClientLinkChanged?(client.connection, verdict) }
            let silent = now - client.lastHeardAt
            if client.pendingImage != nil { pumpImage(client) }      // a backstop: each message taken also looks
            // An image that neither starts nor crosses (a device that pings and takes nothing): dropped as not
            // draining, at either door (ClipboardPolicy.imageStalls).
            if client.imageBusy, let since = client.imageSince,
               ClipboardPolicy.imageStalls(busyFor: now - since, bytes: client.imageBytesInFlight + (client.pendingImage?.count ?? 0)) {
                evict(client, reason: "Client not taking a clipboard image for \(Int(now - since)) s")
                continue
            }
            // A clipboard image waits for it or crosses it: its frames are withheld, so the drain eviction never
            // meets it; silence does (ClipboardPolicy.dropsSilentWhileImage).
            if client.imageBusy, !client.route.isRemote,
               ClipboardPolicy.dropsSilentWhileImage(silentFor: silent, connectedFor: now - client.connectedAt) {
                evict(client, reason: "Client silent for \(Int(silent)) s while a clipboard image was on its way")
                continue
            }
            // Paired mobile Mirror and Terminal do not send legacy viewer pings.
            // Their bridge closes on disconnect and is revoked with the ingress.
            let pairedMobile = client.route.tailscaleIngress != nil &&
                (client.viewerModes?.mirrorControlConsent == true || client.viewerModes?.supportsTerminalConsent == true)
            if client.route.isRemote, !pairedMobile, !client.backgroundPaused,
               now - client.connectedAt >= Self.remoteSilence, silent > Self.remoteSilence {
                evict(client, reason: "Client silent for \(Int(silent)) s")
                continue
            }
            if exceedsPacingLimits(client, now: now) { continue }
            drainFileTransfers(for: client, now: now)
            if client.connection.state == .ready, !client.backgroundPaused, !client.imageBusy,
               requestRecovery(for: client, backlog: backlog(of: client, now: now), now: now) {
                request = true
            }
        }
        if request { onKeyframeNeeded?() }
    }

    /// When each registered client was last heard from (the header of any message, a ping included),
    /// by the repeat's clock (InputInjector.clock, seconds of system uptime): a held key repeats only
    /// while its device is heard (KeyRepeat.silence). Written on `queue`, read from the main actor.
    private let heardLock = NSLock()
    private var heardAt: [ObjectIdentifier: Double] = [:]

    /// On `queue`: `id` was heard from now.
    private func heard(_ id: ObjectIdentifier) {
        let now = ProcessInfo.processInfo.systemUptime
        heardLock.lock(); heardAt[id] = now; heardLock.unlock()
    }

    /// When the registered client `id` was last heard from, by the repeat's clock; nil for one that
    /// is not registered (it left, or is not admitted yet). From any thread.
    func lastHeard(from id: ObjectIdentifier) -> Double? {
        heardLock.lock(); defer { heardLock.unlock() }
        return heardAt[id]
    }

    /// On `queue`: forgets a registered client, once ("Client left" and the callbacks). A
    /// connection that was never registered (refused, or failed before it was ready) leaves no line.
    private func unregister(_ id: ObjectIdentifier) {
        if let client = fileLinks.removeValue(forKey: id) {
            revokeUploadGrant(for: id)
            client.viewerForeground.withLock { $0 = nil }
            if !client.revoked { onFilesEnded?(client.connection) }
            updateSweep()
            return
        }
        guard let client = clients.removeValue(forKey: id) else { return }
        revokeUploadGrant(for: id)
        client.viewerForeground.withLock { $0 = nil }
        failPendingFileTransfers(for: client, result: client.revoked ? .revoked : .disconnected)
        heardLock.lock(); heardAt[id] = nil; heardLock.unlock()
        pointerWatch?.clientLeft(id)
        print("Client left: \(client.connection.endpoint) (\((client.departure ?? .rejected("the Mac closed it")).text))")
        onClientDisconnected?(client.connection)
        onClientCountChanged?(clients.count)
        updateTicking()
        updateSweep()
        if client.audioCodec != nil { updateAudioListeners() }
    }

    /// A scoped client's media pause belongs to this connection, even between window grants.
    private func setBackgroundPaused(_ paused: Bool, for client: Client) {
        guard client.backgroundPaused != paused else { return }
        client.backgroundPaused = paused
        if paused {
            client.credit?.wasStalled = true
            failPendingFileTransfers(for: client, result: .backgroundPaused)
        } else {
            client.lastHeardAt = Date().timeIntervalSince1970
        }
        if client.credit != nil { requireFreshPicture(client) }
    }

    private var scopedCaptureEpoch: UUID?

    func resetForNewStream(scopedCaptureEpoch: UUID? = nil) {
        queue.async { [self] in
            self.scopedCaptureEpoch = scopedCaptureEpoch
            lastParameterSets = nil
            for client in clients.values where client.independentMirror == nil {
                client.pacing.restart()
                client.waitingFrames.removeAll(keepingCapacity: true)
                client.sentThisSecond = 0
                client.withheldThisSecond = 0
                client.takenThisSecond = 0
                client.credit?.acknowledgedThisSecond = 0
                client.credit?.congestedSeconds = 0
                client.mirrorPressure = MirrorPressure(credit: client.credit)
                if client.credit != nil { client.pacing.wantsKeyframe = true }
            }
        }
    }

    /// The stream runs at another quality, or stopped (LinkJudge.judgedAfresh): each client's link is
    /// judged afresh (LinkJudge.reset), and one that was not fine is reported fine, marked as a
    /// reset. A restart that keeps the quality never calls it. Thread-safe.
    func resetLinks() {
        queue.async { [self] in
            for client in clients.values {
                client.sentThisSecond = 0
                client.withheldThisSecond = 0
                if let verdict = client.judge.reset() { onClientLinkChanged?(client.connection, verdict) }
            }
        }
    }

    /// Each connection its own message (the devices' settings states, kind 16, one per connection):
    /// a registered, ready connection gets its own; any other is skipped without a word, as
    /// `broadcast` skips it, where `send(_:to:)` would print "send: no client for …" (a state can be
    /// built for a connection the server has just forgotten, before the coordinator hears it left).
    /// Thread-safe.
    func send(each messages: [(NWConnection, StreamMessage)]) {
        let items = messages.map { (ObjectIdentifier($0.0), $0.1.kind, $0.1.serialized()) }
        queue.async { [self] in
            for (id, kind, data) in items {
                guard let client = clients[id], client.connection.state == .ready else { continue }
                if let scopedPublication,
                   lockGate.locked || !scopedPublication.allows(kind, to: id) { continue }
                if lockGate.withholds(kind) { withheld(kind, for: id); continue }   // a locked Mac (LockPolicy)
                sendCatalogAware(data, kind: kind, to: client)
            }
        }
    }

    /// One message to one client (catalog on connect). Thread-safe.
    func send(_ message: StreamMessage, to connection: NWConnection) {
        let data = message.serialized()
        let kind = message.kind
        queue.async { [self] in
            if let scopedPublication, kind != .macInfo,
               lockGate.locked || !scopedPublication.allows(kind, to: ObjectIdentifier(connection)) { return }
            guard let client = clients[ObjectIdentifier(connection)] else {
                print("send: no client for \(connection.endpoint) (\(clients.count) known)")
                return
            }
            if kind == .macInfo, client.route.tailscaleIngress != nil || client.viewerModes?.isDedicated == true { return }
            if lockGate.withholds(kind) { withheld(kind, for: ObjectIdentifier(connection)); return }   // a locked Mac (LockPolicy)
            sendCatalogAware(data, kind: kind, to: client)
        }
    }

    enum TerminalSend { case sent, deferred, closed }

    /// The pump holds one chunk at a time. Leave it in the PTY under network pressure so the
    /// terminal cannot queue behind stalled video or consume the connection's whole credit window.
    func sendMacTerminal(_ frame: MacTerminal.Frame, to connection: NWConnection,
                         live: @escaping @Sendable () -> Bool) async -> TerminalSend {
        guard let payload = frame.encoded() else { return .closed }
        let data = StreamMessage(kind: .terminalSession, timestamp: Date().timeIntervalSince1970,
                                 isKeyframe: false, payload: payload).serialized()
        return await withCheckedContinuation { continuation in
            queue.async(execute: DispatchWorkItem { [self] in
                guard let client = clients[ObjectIdentifier(connection)], terminalClientIsCurrent(client),
                      !lockGate.locked, !client.backgroundPaused, live() else {
                    continuation.resume(returning: .closed)
                    return
                }
                if case .output = frame.command {
                    let hasQueuedVideo = streaming && !client.waitingFrames.isEmpty
                    let fitsCredit = client.credit?.fits(data.count, bitrate: creditBitrate(client),
                                                         reservingAudio: true) ?? true
                    if hasQueuedVideo || !fitsCredit || client.pendingBytes + data.count > 64 * 1024 {
                        continuation.resume(returning: .deferred)
                        return
                    }
                }
                let now = Date().timeIntervalSince1970
                guard live(), !exceedsPacingLimits(client, now: now, adding: data.count) else {
                    continuation.resume(returning: .closed)
                    return
                }
                if case .opened = frame.command, let modes = client.viewerModes, modes.supportsTerminalConsent {
                    guard modes.markTerminalOpen(frame.id) else {
                        client.revoked = true
                        connection.cancel()
                        continuation.resume(returning: .closed)
                        return
                    }
                }
                send(data, to: client)
                continuation.resume(returning: .sent)
            })
        }
    }

    /// An end reason contains no terminal contents and can follow a lock or a foreground change.
    func sendMacTerminalEnded(_ reason: MacTerminal.EndReason, id: UUID, to connection: NWConnection) {
        guard let payload = MacTerminal.Frame(id: id, command: .ended(reason)).encoded() else { return }
        let data = StreamMessage(kind: .terminalSession, timestamp: Date().timeIntervalSince1970,
                                 isKeyframe: false, payload: payload).serialized()
        queue.async { [self] in
            guard let client = clients[ObjectIdentifier(connection)], terminalClientIsCurrent(client) else { return }
            send(data, to: client)
        }
    }

    private func terminalClientIsCurrent(_ client: Client) -> Bool {
        guard client.connection.state == .ready, !client.revoked, !client.evicted,
              client.route.fingerprint != nil, client.route.encrypted else { return false }
        // The consent link is this Mac's own Home route or its verified Tailscale ingress
        // throughout; the legacy flow keeps its rules.
        if client.viewerModes?.supportsTerminalConsent == true { return client.route.admitsNewViewerProfile }
        return client.macTerminal
    }

    /// AppShare's screen sign-in (kind 206) to one session, fenced here on the network queue: `ready`, `data`,
    /// `picture` and `ack` only while the gate still reads this user's locked screen at `stamp`'s revision and the raw fence is still
    /// locked at `stamp`'s epoch; `close` and `error`, which carry nothing of the Mac, to the same unrevoked, ready
    /// connection whatever the lock. `live`: the attempt's own liveness (ScreenSignInRelay.live), read again here, so a
    /// `picture`, `data`, `ready` or `ack` queued before its attempt ended (cancel, stop, revoke, a new `open` on the same
    /// socket and stamp) never goes after it. Thread-safe.
    func sendScreenSignIn(_ frame: ScreenSignIn.Frame, to connection: NWConnection, stamp: ScreenSignInPolicy.Stamp,
                          live: @escaping @Sendable () -> Bool = { true }) {
        let id = ObjectIdentifier(connection)
        let data = StreamMessage(kind: .screenSignIn, timestamp: Date().timeIntervalSince1970, isKeyframe: false,
                                 payload: frame.encoded()).serialized()
        // `handoff` (the sign-in's own end at this user's verified unlock) carries nothing of the Mac either.
        let final = frame.op == .close || frame.op == .error || frame.op == .handoff
        queue.async { [self] in
            guard let client = clients[id], client.connection === connection, !client.revoked,
                  client.connection.state == .ready, client.route.fingerprint != nil, client.route.encrypted else { return }
            if !final {
                let gate = lockGate.snapshot, fence = ScreenSignInFence.shared.snapshot
                guard gate.reading == .screenLocked, gate.revision == stamp.revision,
                      fence.rawLocked, fence.epoch == stamp.fence, live() else {
                    Stats.shared.bump("signin.withheld")
                    return
                }
            }
            send(data, to: client)
        }
    }

    /// Current credit-bounded file-transfer window and chunk payload cap for `connection`.
    /// Read from the main actor before slicing the next chunk so credit peers never queue 256 KiB
    /// into a smaller media window.
    func fileTransferAllowance(for connection: NWConnection) -> FileTransferCreditPolicy.Allowance {
        dispatchPrecondition(condition: .notOnQueue(queue))
        let id = ObjectIdentifier(connection)
        return queue.sync {
            guard let client = clients[id], client.connection === connection else {
                return FileTransferCreditPolicy.allowance(credit: nil, bitrate: 15_000_000, streaming: streaming)
            }
            let clientStreaming = FileTransferCreditPolicy.isStreaming(
                streaming: streaming, scoped: scopedPublication != nil,
                isRecipient: scopedPublication?.grant?.recipient == id)
            return FileTransferCreditPolicy.allowance(
                credit: client.credit,
                bitrate: creditBitrate(client),
                streaming: clientStreaming
            )
        }
    }

    /// The Apple installer can start only for the live session that requested it.
    func viewerUpdateForeground(on connection: NWConnection) -> UUID? {
        queue.sync {
            let id = ObjectIdentifier(connection)
            guard let client = clients[id], client.connection === connection, !client.revoked,
                  !client.evicted, !client.backgroundPaused, !lockGate.locked, client.connection.state == .ready,
                  client.route.encrypted, client.route.fingerprint != nil,
                  client.fileReceive == FileTransfer.generation else { return nil }
            return client.viewerForeground.withLock { $0 }
        }
    }

    /// AppShare's explicit Mac → device file transfer (kind 209) to one paired, capable connection.
    /// Fenced on the network queue: requires the exact registered, unrevoked, ready, encrypted,
    /// paired connection that advertised `Hello.fileReceive == 1`. Non-cancel messages also require
    /// an unlocked Mac (`!lockGate.locked`), no background pause, and `live() == true`.
    /// Chunks on `ViewerCredit` peers wait behind live media and stay within credit headroom
    /// (`FileTransferCreditPolicy`), calling `ViewerCredit.handed` only when bytes are handed to
    /// the connection so byte offsets stay exact.
    func sendFileTransfer(_ message: FileTransfer.Message, to connection: NWConnection,
                          live: @escaping @Sendable () -> Bool = { true },
                          completion: (@Sendable (FileTransferSendResult) -> Void)? = nil) {
        guard let payload = message.encoded() else { completion?(.policyRefused); return }
        let isCancel: Bool
        let isChunk: Bool
        switch message {
        case .cancel: isCancel = true; isChunk = false
        case .chunk: isCancel = false; isChunk = true
        default: isCancel = false; isChunk = false
        }
        let id = ObjectIdentifier(connection)
        let data = StreamMessage(kind: .fileTransfer, timestamp: Date().timeIntervalSince1970,
                                 isKeyframe: false, payload: payload).serialized()
        queue.async { [self] in
            guard let client = clients[id], client.connection === connection else {
                completion?(.disconnected)
                return
            }
            guard !client.revoked else {
                completion?(.revoked)
                return
            }
            guard !client.evicted, client.connection.state == .ready else {
                completion?(.disconnected)
                return
            }
            guard client.route.fingerprint != nil, client.route.encrypted,
                  client.fileReceive == FileTransfer.generation else {
                completion?(.policyRefused)
                return
            }
            let now = Date().timeIntervalSince1970
            if isCancel {
                purgeDeadFileTransfers(for: client)
                sendFileTransferBytes(data, to: client, now: now, completion: completion)
                return
            }
            guard live() else {
                completion?(.cancelled)
                return
            }
            guard !lockGate.locked else {
                completion?(.locked)
                return
            }
            guard !client.backgroundPaused else {
                completion?(.backgroundPaused)
                return
            }
            if !isChunk {
                guard !exceedsPacingLimits(client, now: now, adding: data.count) else {
                    completion?(client.evicted ? .disconnected : .policyRefused)
                    return
                }
                sendFileTransferBytes(data, to: client, now: now, completion: completion)
                return
            }
            guard client.pendingFileTransferBytes + data.count <= FileTransferCreditPolicy.maxQueuedBytes else {
                completion?(.policyRefused)
                return
            }
            client.pendingFileTransfers.append(.init(data: data, live: live, completion: completion))
            client.pendingFileTransferBytes += data.count
            drainFileTransfers(for: client, now: now)
        }
    }

    /// On `queue`: drops queued file chunks whose transfer is no longer live.
    private func purgeDeadFileTransfers(for client: Client) {
        guard !client.pendingFileTransfers.isEmpty else { return }
        var kept: [Client.PendingFileTransfer] = []
        kept.reserveCapacity(client.pendingFileTransfers.count)
        var keptBytes = 0
        for item in client.pendingFileTransfers {
            if item.live() {
                kept.append(item)
                keptBytes += item.data.count
            } else {
                item.completion?(.cancelled)
            }
        }
        client.pendingFileTransfers = kept
        client.pendingFileTransferBytes = keptBytes
    }

    /// On `queue`: fails and clears all queued file chunks for `client`.
    private func failPendingFileTransfers(for client: Client, result: FileTransferSendResult) {
        guard !client.pendingFileTransfers.isEmpty else { return }
        let items = client.pendingFileTransfers
        client.pendingFileTransfers.removeAll(keepingCapacity: false)
        client.pendingFileTransferBytes = 0
        for item in items {
            item.completion?(item.live() ? result : .cancelled)
        }
    }

    /// On `queue`: hands queued file chunks to `client.connection` in FIFO order whenever live media
    /// has priority headroom and `ViewerCredit` allows it.
    private func drainFileTransfers(for client: Client, now: TimeInterval) {
        guard !client.pendingFileTransfers.isEmpty else { return }
        if client.revoked {
            failPendingFileTransfers(for: client, result: .revoked)
            return
        }
        if client.evicted || client.connection.state != .ready {
            failPendingFileTransfers(for: client, result: .disconnected)
            return
        }
        if client.route.fingerprint == nil || !client.route.encrypted || client.fileReceive != FileTransfer.generation {
            failPendingFileTransfers(for: client, result: .policyRefused)
            return
        }
        if lockGate.locked {
            failPendingFileTransfers(for: client, result: .locked)
            return
        }
        if client.backgroundPaused {
            failPendingFileTransfers(for: client, result: .backgroundPaused)
            return
        }
        let clientStreaming = FileTransferCreditPolicy.isStreaming(
            streaming: streaming, scoped: scopedPublication != nil,
            isRecipient: scopedPublication?.grant?.recipient == ObjectIdentifier(client.connection))
        let mediaBusy = clientStreaming
            && !(client.catalogFallback && !client.firstPictureQueued && client.waitingFrames.isEmpty)
            && (!client.waitingFrames.isEmpty || client.pacing.wantsKeyframe
                || !client.firstPictureQueued || client.pacing.needsKeyframe)
        while let item = client.pendingFileTransfers.first {
            guard item.live() else {
                client.pendingFileTransfers.removeFirst()
                client.pendingFileTransferBytes -= item.data.count
                item.completion?(.cancelled)
                continue
            }
            let gate = FileTransferCreditPolicy.gate(
                wireBytes: item.data.count,
                credit: client.credit,
                bitrate: creditBitrate(client),
                streaming: clientStreaming,
                mediaPriorityBusy: mediaBusy
            )
            guard gate == .sendNow else { return }
            guard !exceedsPacingLimits(client, now: now, adding: item.data.count) else {
                failPendingFileTransfers(for: client, result: client.evicted ? .disconnected : .policyRefused)
                return
            }
            client.pendingFileTransfers.removeFirst()
            client.pendingFileTransferBytes -= item.data.count
            sendFileTransferBytes(item.data, to: client, now: now, completion: item.completion)
        }
    }

    /// On `queue`: hands one serialized kind-209 message to `client.connection` and accounts its
    /// exact bytes in `ViewerCredit` and link pacing.
    private func sendFileTransferBytes(_ data: Data, to client: Client, now: TimeInterval,
                                       completion: (@Sendable (FileTransferSendResult) -> Void)?) {
        client.credit?.handed(data.count)
        client.lastSentAt = now
        client.pendingBytes += data.count
        client.connection.send(content: data, completion: .contentProcessed { [weak client] error in
            if let client {
                client.pendingBytes -= data.count
                client.takenThisSecond += data.count
                if !client.route.isRemote, client.credit == nil {
                    client.homeFollowerHold.bytesTaken(pendingBytes: client.pendingBytes)
                }
            }
            completion?(error == nil ? .sent : .disconnected)
        })
    }

    /// A window list in two forms (StreamCoordinator.listMessages; docs/off-console-plan.md): the off-console
    /// view's to each device whose hello said it shows it (`Client.viewsOffConsole`), the plain one, as Sill for
    /// Mac 0.6.0 sends it, to every other. Thread-safe.
    /// AppShare one-window mode. With `generation`, only under that live grant to its recipient. Without, only
    /// a window list to a session that is not the recipient. `offer`: the kind 202 offer whose titles the list
    /// carries, judged here, on the network queue, against the gate, the same connection and the offer still
    /// being live (ScopedPublication.admitsWaitingList). Every list belongs to the lock reading it was built under.
    /// `deadline`: a Mirror tap's kind 207 hint is dropped if it reaches the send point after its tap expired
    /// (ScopedTapDeadline), and then `dropped` runs on this queue.
    func sendScoped(_ message: StreamMessage, to connection: NWConnection, generation: UUID?, offer: UUID? = nil,
                    listLock: LockGate.Snapshot? = nil, uploadGrant: UUID? = nil,
                    signInFence: ScreenSignInFence.Snapshot? = nil, modeState: ViewerModeState? = nil,
                    viewerForeground: (@Sendable () -> Bool)? = nil, deadline: TimeInterval? = nil,
                    dropped: (@Sendable () -> Void)? = nil) {
        let id = ObjectIdentifier(connection)
        let data = message.serialized()
        queue.async { [self] in
            // A picker refresh (including another viewer leaving) can repeat a one-shot
            // Terminal offer, pending or grant. A duplicate is neither a new send nor a drop.
            if let modeState, modeState.terminalConsent != nil,
               clients[id]?.sentTerminalGeneration == modeState.generation { return }
            var published = false
            defer {
                // A Terminal list the peer never got is reported to its exact session: a dropped
                // pending or granted publication cannot leave the one viewer slot held.
                if !published, let modeState, modeState.terminalConsent != nil {
                    clients[id]?.viewerModes?.publicationDropped(modeState)
                }
            }
            guard let scopedPublication, let client = clients[id], !client.revoked,
                  client.connection.state == .ready, viewerForeground?() != false else { return }
            let currentLock = lockGate.snapshot
            if let modeState, client.viewerModes?.publishes(modeState) != true { return }
            if let note = modeState?.note,
               note == HostViewerModeSession.recordingDenied || note == HostViewerModeSession.accessibilityDenied {
                guard !client.evicted, client.route.encrypted, client.route.fingerprint != nil,
                      currentLock.reading == .unlocked, let foreground = client.pickerForeground(), foreground() else { return }
            }
            // From the Hello on, a consent link carries only its dedicated Terminal list: a general
            // list queued before the negotiation is discarded here.
            if client.viewerModes?.supportsTerminalConsent == true {
                guard message.kind == .windowList, modeState?.terminalConsent != nil else { return }
            }
            if client.viewerModes?.isDedicated == true || modeState?.singleWindow != nil
                || modeState?.terminalConsent != nil {
                guard message.kind == .windowList, let modeState,
                      !client.evicted, currentLock.reading == .unlocked, client.pickerForeground() != nil,
                      client.route.encrypted, client.route.fingerprint != nil, client.route.admitsNewViewerProfile,
                      client.viewerModes?.publishes(modeState) == true, offer == nil, uploadGrant == nil else { return }
                if modeState.terminalConsent != nil, !client.route.admitsNewViewerProfile { return }
                if let single = modeState.singleWindow {
                    if single.phase == .granted {
                        // Waiting still publishes: the list carries no picture, names only this
                        // device's window, and is what sets its picture generation. Only an end refuses.
                        guard let generation, let window = single.windowId,
                              scopedPublication.grant?.singleWindowID == window,
                              (client.viewerModes?.sourceStillLive(for: generation) ?? .ended) != .ended,
                              client.viewerModes?.admitsWindow(window, generation: generation, at: currentLock.revision) == true
                        else { return }
                    } else if generation != nil { return }
                } else if let terminal = modeState.terminalConsent {
                    // The dedicated Terminal list carries no picture and no other grant.
                    guard modeState.offered == [.terminal], modeState.mirror == nil, modeState.note == nil,
                          terminal.valid, generation == nil else { return }
                    if terminal.phase == .granted {
                        guard modeState.active == .terminal else { return }
                    } else if modeState.active != nil { return }
                } else { return }
            }
            if message.kind == .windowList || message.kind == .sessionThumbnail, listLock != currentLock { return }
            if let signInFence {
                guard currentLock.reading == .screenLocked, signInFence.rawLocked,
                      ScreenSignInFence.shared.snapshot == signInFence,
                      client.route.encrypted, client.route.fingerprint != nil else { return }
            }
            let independent = scopedPublication.independentMirror(for: id)
            // A promoted Mirror is the owner now: its picture runs from its own capture, but its
            // list is judged by the normal owner state (control consent included), not as a spectator's.
            if let independent, !scopedPublication.isPromoted(id) {
                guard message.kind == .windowList, generation == independent.generation,
                      let mirror = modeState?.mirror, !mirror.canControl, mirror.controlScope == nil,
                      mirror.controlConsent == nil, mirror.pictureScope == independent.generation.uuidString.lowercased(),
                      admitsMirror(display: independent.display, generation: independent.generation,
                                   epoch: independent.epoch, client: client) else { return }
            }
            if message.kind == .pickerPreview {
                let mirror = client.viewerModes?.selected
                guard let offer, listLock == currentLock, viewerForeground?() == true,
                      client.viewerModes == nil || (mirror?.mode == .mirror && client.viewerModes?.activeMode == .mirror),
                      client.route.encrypted, client.route.fingerprint != nil, !currentLock.reading.locked,
                      scopedPublication.allowsPickerPreview(offer, to: id, mirrorGeneration: mirror?.id) else { return }
            } else if let generation {
                guard !currentLock.reading.locked,
                      scopedPublication.allows(message.kind, to: id, generation: generation) else { return }
                if message.kind == .hostSettings, let grant = scopedPublication.grant, grant.mirrorDisplay != nil {
                    guard let state = Wire.decode(HostSettingsState.self, from: message.payload),
                          state.scopedMic == grant.mirrorMic else { return }
                }
                if message.kind == .scopedFieldFocus, scopedPublication.grant?.mirrorDisplay != nil {
                    guard let hint = ScopedFieldFocus.decode(message.payload),
                          scopedPublication.mirrorInputScope(for: id, generation: generation) == hint.scope,
                          client.scopedPictureGeneration == generation,
                          client.viewerModes?.admitsMirror(generation: generation, at: currentLock.revision) == true,
                          client.pickerForeground() != nil else { return }
                }
            } else {
                guard message.kind == .windowList,
                      VirtualDesktopMode.waitingListAdmitted(recipientIsGrant: scopedPublication.grant?.recipient == id) else { return }
            }
            guard scopedPublication.admitsWaitingList(offer: offer, to: id, sameConnection: client.connection === connection,
                                                      revoked: client.revoked, locked: currentLock.reading.locked) else {
                Stats.shared.bump("picker.withheld")
                return
            }
            guard ScopedTapDeadline.admits(deadline, dropped: dropped) else { return }
            if let modeState, modeState.singleWindow != nil || modeState.terminalConsent != nil {
                guard lockGate.snapshot == currentLock, client.viewerModes?.publishes(modeState) == true else { return }
            }
            // A Mirror list carrying control state is rechecked at the send point, not only where it
            // was built: the exact consent phase and request are still current, C is live only for a
            // grant, a pending question was committed, the viewer is in the foreground and the
            // picture is unpaused. P alone may outlive Stop; the consent never does.
            if let modeState, let mirror = modeState.mirror,
               mirror.controlConsent != nil || mirror.controlScope != nil {
                guard lockGate.snapshot == currentLock,
                      client.viewerModes?.publishes(modeState) == true,
                      mirror.inputPaused == nil,
                      let foreground = client.pickerForeground(), foreground() else { return }
                let scope = generation.flatMap {
                    scopedPublication.mirrorInputScope(for: id, generation: $0)
                }
                if let consent = mirror.controlConsent {
                    guard consent.valid else { return }
                    switch consent.phase {
                    case .offered:
                        // The offered phase is synthesized per list (nothing is stored in the
                        // session), so it is judged by absence: no held consent and no scope.
                        guard client.viewerModes?.mirrorControlState == nil,
                              mirror.controlScope == nil, scope == nil else { return }
                    case .pending:
                        // The list being sent is the one that commits the pending generation:
                        // `sentMirrorControlPending` marks it after this send, so it cannot be
                        // required here. The session's exact pending consent is.
                        guard client.viewerModes?.mirrorControlState == consent,
                              mirror.controlScope == nil, scope == nil,
                              consent.request != nil else { return }
                    case .granted:
                        guard client.viewerModes?.mirrorControlState == consent,
                              let scope, mirror.controlScope == scope,
                              client.viewerModes?.mirrorControlGranted == true else { return }
                    }
                } else {
                    guard mirror.controlScope == nil else { return }
                }
            }
            if let uploadGrant {
                guard whileUploadAuthorized(uploadGrant, for: id, at: currentLock, { send(data, to: client) }) != nil else { return }
            } else {
                let sent = send(data, to: client)
                if modeState?.singleWindow?.choices != nil, !sent { return }
                if sent, let modeState, modeState.mirror != nil { client.viewerModes?.sentPictureOffer(modeState) }
            }
            published = true
            if message.kind == .windowList, !client.evicted {
                if client.independentMirror != independent {
                    client.independentMirror = independent
                    client.independentParameterSets = nil
                    client.pacing.restart()
                    requireFreshPicture(client)
                }
                if client.scopedPictureGeneration != generation {
                    client.mirrorPressure = MirrorPressure(credit: client.credit, withheld: client.withheldThisSecond)
                }
                client.scopedPictureGeneration = generation
                if let modeState, modeState.terminalConsent != nil {
                    client.sentTerminalGeneration = modeState.generation
                }
                if let modeState, modeState.singleWindow?.phase == .pending
                    || modeState.terminalConsent?.phase == .pending {
                    client.viewerModes?.sentPending(modeState)
                }
                if let modeState, modeState.mirror?.controlConsent?.phase == .pending {
                    client.viewerModes?.sentMirrorControlPending(modeState)
                }
            }
        }
    }

    /// The shared window's wait (kind 226, #390) to its exact recipient: only under that reserved
    /// grant (live, or suspended by a recoverable loss), unlocked, on a ready connection. It
    /// carries no picture and changes no grant state, and a dedicated link admits it beside its
    /// list (DedicatedLinkPolicy).
    func sendSharedWindowWait(_ message: StreamMessage, to connection: NWConnection, generation: UUID) {
        let id = ObjectIdentifier(connection)
        let data = message.serialized()
        queue.async { [self] in
            guard message.kind == .sharedWindowWait, let client = clients[id],
                  client.connection === connection, !client.revoked, !client.evicted,
                  client.connection.state == .ready, !lockGate.locked,
                  scopedPublication?.allowsWindowWait(to: id, generation: generation) == true else { return }
            send(data, to: client)
        }
    }

    /// Kind 202's one-shot open reply: the answer to the asking session's own installed-row press.
    /// It carries no picture, grant or list and goes nowhere else, so the installed page and the
    /// exact window choices are unchanged. Only a parsed InstalledChooserReply takes this path; a
    /// dedicated single-window session, which refuses every other kind, may receive it.
    func sendInstalledOpenReply(_ reply: InstalledChooserReply, to connection: NWConnection,
                                lock: LockGate.Snapshot, session: HostViewerModeSession,
                                foreground: @escaping @Sendable () -> Bool) {
        let data = StreamMessage(kind: .windowPicker, timestamp: Date().timeIntervalSince1970,
                                 isKeyframe: false, payload: Wire.encode(reply)).serialized()
        let id = ObjectIdentifier(connection)
        queue.async { [self] in
            guard let client = clients[id], client.connection === connection, !client.revoked, !client.evicted,
                  connection.state == .ready, lockGate.snapshot == lock, !lock.reading.locked,
                  client.viewerModes === session, client.route.encrypted, client.route.fingerprint != nil,
                  foreground() else { return }
            let now = Date().timeIntervalSince1970
            guard !exceedsPacingLimits(client, now: now, adding: data.count) else { return }
            handOff(data, to: client, isKeyframe: false, frameAt: nil, indivisible: false, now: now)
        }
    }

    /// AppShare's Mac Dock (kind 218) to one viewer-mode session: only while it is still the same pinned, encrypted
    /// session under the selection and lock it asked under, unlocked, in the foreground. The share grant's per-kind
    /// gate does not apply: a catalog names no window, and a result answers this session's own tap.
    func sendMacDock(_ message: StreamMessage, to connection: NWConnection, lock: LockGate.Snapshot,
                     selection: HostViewerModeSession.Selection, foreground: @escaping @Sendable () -> Bool) {
        let id = ObjectIdentifier(connection)
        let data = message.serialized()
        queue.async { [self] in
            guard message.kind == .macDock, scopedPublication != nil, let client = clients[id],
                  client.connection === connection, !client.revoked, !client.evicted, client.connection.state == .ready,
                  client.route.encrypted, client.route.fingerprint != nil, lockGate.snapshot == lock,
                  !lock.reading.locked, client.viewerModes?.selected == selection, foreground() else { return }
            send(data, to: client)
        }
    }

    func broadcastList(view: StreamMessage, plain: StreamMessage) {
        guard scopedPublication == nil else { return }
        let viewData = view.serialized(), plainData = plain.serialized()
        queue.async { [self] in
            for client in clients.values where client.connection.state == .ready && !client.evicted {
                send(client.viewsOffConsole ? viewData : plainData, to: client)
            }
        }
    }

    /// The same to one device (the catalog on connect). Thread-safe.
    func sendList(view: StreamMessage, plain: StreamMessage, to connection: NWConnection) {
        guard scopedPublication == nil else { return }
        let viewData = view.serialized(), plainData = plain.serialized()
        queue.async { [self] in
            guard let client = clients[ObjectIdentifier(connection)] else {
                print("send: no client for \(connection.endpoint) (\(clients.count) known)")
                return
            }
            send(client.viewsOffConsole ? viewData : plainData, to: client)
        }
    }

    /// Whole-Mac lists carrying a negotiated upload token keep their issuance fence through dispatch.
    func sendUploadList(_ message: StreamMessage, to connection: NWConnection, grant: UUID, at lock: LockGate.Snapshot) {
        let data = message.serialized()
        let id = ObjectIdentifier(connection)
        queue.async { [self] in
            guard scopedPublication == nil, let client = clients[id], client.connection === connection,
                  !client.revoked, !client.evicted, client.connection.state == .ready else { return }
            if whileUploadAuthorized(grant, for: id, at: lock, {
                sendCatalogAware(data, kind: .windowList, to: client)
            }) != nil { return }
            // Send the safe status if the Mac is locked now. After a coalesced unlock,
            // a fresh list will carry the new grant.
            let reading = lockGate.reading
            guard reading.locked, let list = Wire.decode(WindowList.self, from: message.payload) else { return }
            let safe = StreamMessage(kind: .windowList, timestamp: message.timestamp, isKeyframe: false,
                                     payload: Wire.encode(LockPolicy.list(list, reading: reading)))
            sendCatalogAware(safe.serialized(), kind: .windowList, to: client)
        }
    }

    func sendFilesStatus(to connection: NWConnection, at lock: LockGate.Snapshot, grant: UUID?) {
        queue.async { [self] in
            let id = ObjectIdentifier(connection)
            guard let client = fileLinks[id], !client.revoked, !client.evicted, lockGate.snapshot == lock else { return }
            let status = UploadWire.Status(locked: lock.reading.locked, grant: grant)
            let bytes = StreamMessage(kind: .windowList, timestamp: Date().timeIntervalSince1970,
                                      isKeyframe: false, payload: Wire.encode(status)).serialized()
            if let grant {
                _ = whileUploadAuthorized(grant, for: id, at: lock) { send(bytes, to: client) }
            } else {
                send(bytes, to: client)
            }
        }
    }

    /// A message the gate withheld (LockPolicy): counted, and an icon's or the apps' reported
    /// (`onCatalogWithheld`). On the network queue.
    private func withheld(_ kind: StreamMessageKind, for id: ObjectIdentifier?) {
        Stats.shared.bump("lock.withheld")
        if kind == .appIcon || kind == .appList { onCatalogWithheld?(id) }
    }

    /// Client → host messages share the same framing. Small and rare, so read them one at a time.
    private func receiveLoop(_ client: Client) {
        let c = client.connection
        let received = { [weak self] (data: Data?, isComplete: Bool, error: NWError?) in
            guard let self else { return }
            guard let data, let header = StreamMessage.parseHeader(data) else {
                // EOF or a read error: the client closed (or was killed). Nothing else would notice
                // while no frames are being sent, so cancel here; the state handler prints and forgets it.
                if isComplete || error != nil {
                    if client.departure == nil { client.departure = .closedByClient }
                    c.cancel()
                }
                return
            }
            client.lastHeardAt = Date().timeIntervalSince1970
            if self.clients[ObjectIdentifier(c)] === client { self.heard(ObjectIdentifier(c)) }
            // A header can announce up to 4 GiB and the read below would wait for all of it. No
            // client message comes near a megabyte but a clipboard image (12 MiB at most, and only from a
            // connection whose clipboard subscription takes them), so a bigger one is a broken or hostile peer.
            let uploadWindow = header.kind == .fileTransfer ? client.uploadWindow : nil
            let id = ObjectIdentifier(c)
            let headerGrant = header.kind == .fileTransfer ? self.withUploadGrant(for: id, at: nil) { $0 } : nil
            let limit = header.kind == .scopedFieldEdit ? ScopedFieldEdit.maxPayloadBytes
                : header.kind == .inlineFieldEdit ? InlineFieldEdit.maxPayloadBytes
                : header.kind == .windowPicker ? WindowPickerMessage.maxPayloadBytes
                : header.kind == .scopedAudioListen ? ScopedAudioListen.maxPayloadBytes
                : header.kind == .sessionThumbnailPreference ? SessionThumbnailPreference.maxBytes
                : header.kind == .sessionCheck ? SessionCheck.maxBytes
                : header.kind == .scopedDividerDrag ? ScopedDividerDrag.maxPayloadBytes
                : header.kind == .scopedSlider ? ScopedSlider.maxPayloadBytes
                : header.kind == .scopedSelectDrag ? ScopedSelectDrag.maxPayloadBytes
                : header.kind == .screenSignIn ? ScreenSignIn.maxDevicePayloadBytes
                : header.kind == .fileTransfer ? max(FileTransfer.maxDevicePayloadBytes, FileTransfer.chunkHeaderBytes + (uploadWindow?.bytes ?? 0))
                : header.kind == .viewerMode || header.kind == .mirrorAudio ? 256
                : header.kind == .approval ? 12288
                : header.kind == .macDock ? MacDock.maxRequestBytes
                : header.kind == .terminalSession ? MacTerminal.maxPayloadBytes
                : StreamMessage.maxClientPayload(for: header.kind, clipboardImages: client.clipboardImages)
            if header.payloadLength > limit {
                if client.filesOnly { Stats.shared.bump("in.filesOnly") }
                print("Closing \(c.endpoint): it announced a \(header.payloadLength)-byte message (the limit is \(limit) bytes).")
                c.cancel()
                return
            }
            let deliver = { (payload: Data) in
                if client.filesOnly {
                    guard !client.revoked, !client.evicted, self.fileLinks[id] === client else { return }
                    guard UploadWire.admitsFilesOnly(header.kind, payload: payload) else {
                        Stats.shared.bump("in.filesOnly")
                        self.receiveLoop(client)
                        return
                    }
                    if header.kind == .ping {
                        self.send(StreamMessage(kind: .pong, timestamp: header.timestamp, isKeyframe: false,
                                                payload: payload).serialized(), to: client)
                        self.receiveLoop(client)
                        return
                    }
                }
                // The lock's reading as this message arrived (LockPolicy): the coordinator judges it by the
                // more restrictive of this and the reading when it handles it.
                let lockAtArrival = self.lockGate.snapshot
                let arrived = lockAtArrival.reading
                if header.kind == .fileTransfer {
                    if payload.first == UploadWire.Op.chunk.rawValue {
                        client.uploadWindow = nil
                    } else if payload.count > FileTransfer.maxDevicePayloadBytes {
                        c.cancel()
                        return
                    }
                }
                if client.revoked {
                    // The Mac no longer serves it (`closeSessions`): until its connection closes, only a
                    // key's or a button's up goes on, which the coordinator posts only if it lets go of
                    // something this device holds down (RevokedInput), and an Apple Pencil's up, cancel or
                    // leave, which it posts only while that device's pen has its tip down or is in range
                    // (PenTablet.stillGoes). No pong, no stats line, no pointer handed to it; the rest of
                    // its input is counted (`in.revoked`).
                    if header.kind == .input, let event = Wire.decode(InputEvent.self, from: payload), RevokedInput.mayLetGo(event) {
                        self.onMessage?(StreamMessage(kind: header.kind, timestamp: header.timestamp, isKeyframe: header.isKeyframe, payload: payload), c, lockAtArrival)
                    } else if header.kind == .pen, let pen = Wire.decode(PenInput.self, from: payload)?.checked(),
                              PenTablet.mayLetGo(pen) {
                        self.onMessage?(StreamMessage(kind: header.kind, timestamp: header.timestamp, isKeyframe: header.isKeyframe, payload: payload), c, lockAtArrival)
                    } else if header.kind == .input || header.kind == .gesture || header.kind == .pen {
                        Stats.shared.bump("in.revoked")
                    }
                    self.receiveLoop(client)
                    return
                }
                if let modes = client.viewerModes, modes.isDedicated || modes.supportsTerminalConsent {
                    if modes.supportsTerminalConsent {
                        // The dedicated Terminal link's own receive allowlist: its one initial
                        // request, its granted attachment's frames and goodbye. It shares none of
                        // the general switch's ping, stats, credit or keyframe traffic.
                        switch header.kind {
                        case .terminalSession:
                            break   // the consent grant admits it below
                        case .viewerMode where modes.terminalRequestIsLive:
                            break   // the one exact request, parsed and judged below
                        case .goodbye, .viewerMode:
                            // No repeat, replacement, downgrade or foreground resume.
                            client.viewerForeground.withLock { $0 = nil }
                            c.cancel()
                            return
                        default:
                            client.revoked = true
                            c.cancel()
                            return
                        }
                    } else {
                        switch header.kind {
                        case .ping, .clientStats, .viewerCredit, .keyframeRequest:
                            break
                        case .windowPicker where modes.isSingleWindowV2,
                             .input where modes.isSingleWindowV2:
                            // The scoped handlers below check the pending choice
                            // or the exact active window and its input stamp.
                            break
                        case .goodbye, .viewerMode:
                            // No foreground resume, replacement or downgrade on this connection.
                            client.viewerForeground.withLock { $0 = nil }
                            if let selected = modes.selected {
                                self.scopedPublication?.revoke(selected.id)
                                self.onViewerMirrorBackground?(c, selected)
                            }
                            self.requireFreshPicture(client)
                            c.cancel()
                            return
                        default:
                            self.receiveLoop(client)
                            return
                        }
                    }
                }
                if header.kind == .approval {
                    if client.approval == 1, client.route.encrypted, client.route.fingerprint != nil, !arrived.locked {
                        ApprovalRelay.shared.acceptPhone(payload)
                    }
                    self.receiveLoop(client)
                    return
                }
                if header.kind == .goodbye,
                   (client.fileSend || client.macTerminal || client.fileReceive == FileTransfer.generation
                    || (self.scopedPublication != nil && client.route.encrypted && client.route.fingerprint != nil)),
                   payload.count <= 1024,
                   let goodbye = Wire.decode(Goodbye.self, from: payload) {
                    switch goodbye.reason {
                    case "disconnect", "background":
                        if goodbye.reason == "disconnect" {
                            if !client.filesOnly, self.scopedPublication != nil, client.route.encrypted, client.route.fingerprint != nil,
                               !client.evicted, self.clients[ObjectIdentifier(c)] === client {
                                self.explicitDisconnects.withLock { _ = $0.insert(ObjectIdentifier(c)) }
                            }
                            client.viewerDisconnected = true
                        }
                        let ended = client.viewerForeground.withLock { stamp in
                            let previous = stamp
                            stamp = nil
                            return previous
                        }
                        if client.fileSend, let ended { self.onUploadForegroundEnded?(c, ended) }
                        if let selected = client.viewerModes?.selected, selected.mode == .mirror {
                            self.scopedPublication?.removeIndependentMirror(id, generation: selected.id)
                            self.scopedPublication?.revoke(selected.id)
                            self.onViewerMirrorBackground?(c, selected)
                        }
                    case "foreground" where !client.viewerDisconnected:
                        client.viewerForeground.withLock { if $0 == nil { $0 = UUID() } }
                    default:
                        break
                    }
                }
                if client.filesOnly && header.kind == .goodbye { self.receiveLoop(client); return }
                if header.kind == .fileTransfer, let op = payload.first, op >= UploadWire.Op.offer.rawValue {
                    defer { self.receiveLoop(client) }
                    guard client.fileSend, let grant = headerGrant, self.uploadGrant(for: id, at: lockAtArrival) == grant,
                          !client.evicted, (self.fileLinks[id] ?? self.clients[id]) === client,
                          arrived == .unlocked, !client.backgroundPaused, !client.viewerDisconnected,
                          let foreground = UploadForeground(client.viewerForeground), let callback = self.onUpload,
                          let frame = UploadWire.Frame.parse(payload, fromDevice: true) else { return }
                    if case .chunk(let chunk) = frame {
                        guard let window = uploadWindow, window.grant == grant.id, window.lock == lockAtArrival,
                              window.foreground == foreground.stamp, chunk.id == window.id, chunk.offset == window.offset,
                              chunk.data.count <= window.bytes else { return }
                    }
                    if case .offer(let offer) = frame {
                        guard grant.admits(offer) else { return }
                        let now = ProcessInfo.processInfo.systemUptime
                        client.uploadOffers.removeAll { $0 <= now - 1 }
                        guard client.uploadOffers.count < 2 else {
                            if now - client.lastRateReply >= 1 {
                                client.lastRateReply = now
                                self.replyUpload(.cancel(.init(id: frame.id, reason: "rateLimited")), to: c, grant: grant.id, lock: lockAtArrival, foreground: foreground)
                            }
                            return
                        }
                        client.uploadOffers.append(now)
                    }
                    let slots = client.uploadSlots
                    if slots.wait(timeout: .now()) == .success {
                        callback(frame, c, grant.id, lockAtArrival, foreground, { slots.signal() })
                    } else if client.uploadOverflow.wait(timeout: .now()) == .success {
                        callback(.cancel(.init(id: frame.id, reason: "busy")), c, grant.id, lockAtArrival, foreground,
                                 { client.uploadOverflow.signal() })
                    }
                    return
                }
                if header.kind == .fileTransfer && payload.count > FileTransfer.maxDevicePayloadBytes {
                    self.receiveLoop(client); return
                }
                if header.kind == .viewerMode {
                    guard let modes = client.viewerModes, !client.evicted, self.clients[id] === client,
                          arrived == .unlocked, let foreground = client.pickerForeground(),
                          let request = ViewerModeRequest.parse(payload), let handle = self.onViewerMode else {
                        // A malformed request on the one-use Terminal link retires it, never a retry.
                        if client.viewerModes?.supportsTerminalConsent == true {
                            client.revoked = true
                            c.cancel()
                            return
                        }
                        self.receiveLoop(client)
                        return
                    }
                    // A consent-marked ask is read only after this connection was sent the list of the
                    // live picture. The Mac cannot attest a drawn frame; the receiver proves that. A
                    // marker never opens a route that has no mirror grant.
                    let pictureCommitted = (request.mirrorControlConsent == nil && request.onlyDisplay == nil) || (self.scopedPublication?.grant.map {
                        $0.recipient == id && $0.mirrorDisplay != nil && client.scopedPictureGeneration == $0.generation
                    } ?? false)
                    // Retire the previous mode before reading this socket's next picker or PTY command.
                    let resume = DispatchWorkItem {
                        guard self.clients[id] === client, c.state == .ready else { return }
                        self.receiveLoop(client)
                    }
                    handle(request, modes, c, lockAtArrival, pictureCommitted, foreground, { self.queue.async(execute: resume) })
                    return
                }
                if header.kind == .terminalSession {
                    self.handleTerminalSession(client, payload: payload, lockAtArrival: lockAtArrival,
                                               watches: true)
                    return
                }
                if header.kind == .viewerCredit {
                    if payload.count == 8, !client.evicted, client.credit != nil {
                        let offset = payload.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                        let now = Date().timeIntervalSince1970
                        let allowance = client.awayVideo?.trialDrainAllowance(uptime: ProcessInfo.processInfo.systemUptime) ?? 0
                        if client.credit?.staleVideo(now: now, allowance: allowance) == true {
                            self.requireFreshPicture(client)
                        }
                        let confirming = client.credit?.confirmed == false
                        if client.credit?.acknowledge(offset, now: now) == true {
                            if confirming { self.scheduleMeasuredIdleCatalog(for: client) }
                            if let credit = client.credit { client.mirrorPressure.acknowledged(credit) }
                            if client.awayVideo != nil, let credit = client.credit {
                                client.awayVideo?.observeAcked(credit.justAcked, now: now)
                                self.observeKeyframeDelivery(client, credit: credit, now: now)
                                // A trial's verdict and an armed trial's start follow the acknowledgements,
                                // not the one-second sample.
                                self.updateAwayProbe(client, now: now)
                                self.startArmedAwayProbe(client, now: now)
                            }
                            self.drainCreditFrames(for: client, now: now)
                            if !client.backgroundPaused, !self.lockGate.locked,
                               self.requestRecovery(for: client, backlog: self.backlog(of: client, now: now), now: now) {
                                self.onKeyframeNeeded?()
                            }
                            self.drainBulk(for: client)
                            self.drainFileTransfers(for: client, now: now)
                        }
                    }
                    self.receiveLoop(client)
                    return
                }
                if self.scopedPublication == nil, header.kind == .goodbye,
                   client.route.fingerprint != nil, client.route.encrypted, !client.evicted,
                   payload.count <= 1024, Wire.decode(Goodbye.self, from: payload)?.reason == "disconnect" {
                    let id = ObjectIdentifier(c)
                    if self.clients[id] === client { self.explicitDisconnects.withLock { _ = $0.insert(id) } }
                }
                if let publication = self.scopedPublication,
                   header.kind != .ping, header.kind != .clientStats, header.kind != .hello,
                   header.kind != .pairingWanted {
                    let id = ObjectIdentifier(c)
                    if header.kind == .selectSource {
                        if !arrived.locked, client.route.fingerprint != nil, let grant = publication.grant,
                           grant.recipient == id, payload.count <= 512 {
                            self.onScopedGrantMessage?(StreamMessage(kind: header.kind, timestamp: header.timestamp,
                                                          isKeyframe: header.isKeyframe, payload: payload), c, lockAtArrival, grant.generation)
                        }
                    } else if header.kind == .macDock {
                        if client.route.fingerprint != nil, !arrived.locked, let modes = client.viewerModes,
                           let foreground = client.pickerForeground(), let selected = modes.selected,
                           selected.lockRevision == lockAtArrival.revision, let onMacDock = self.onMacDock {
                            onMacDock(StreamMessage(kind: header.kind, timestamp: header.timestamp,
                                                    isKeyframe: header.isKeyframe, payload: payload),
                                      c, lockAtArrival, selected, foreground)
                        }
                    } else if header.kind == .viewport, client.route.fingerprint != nil, arrived == .unlocked,
                              let viewport = Wire.decode(Viewport.self, from: payload),
                              viewport.mirrorPictureScope != nil || viewport.maxStreamLongEdge != nil {
                        // A late Mirror command must never become a window resize or a window FPS change.
                        self.receiveMirrorLimits(viewport, from: client, at: lockAtArrival)
                    } else if header.kind == .windowPicker || header.kind == .viewport {
                        // AppShare's device-side pick, and a device's usable area for the shared window's fit
                        // (`Viewport.fitSharedWindow`, waiting or active): only a pinned session, never while
                        // locked; the coordinator checks pairing, the advertisement and the Mac's consent.
                        if client.route.fingerprint != nil, !arrived.locked {
                            let message = StreamMessage(kind: header.kind, timestamp: header.timestamp,
                                                        isKeyframe: header.isKeyframe, payload: payload)
                            // Witness, then selection, then permission. A permission read before the witness
                            // misses a selection the main actor activates during that read, and a read the
                            // old branch skipped (no modes, no witness, no callback) is not done at all.
                            if header.kind == .windowPicker || client.viewerModes != nil, let onScopedPicker = self.onScopedPicker {
                                if let modes = client.viewerModes {
                                    if let foreground = client.pickerForeground(), let selected = modes.selected,
                                       selected.lockRevision == lockAtArrival.revision {
                                        // Generation 2 takes only its exact choose and optional icon ask;
                                        // generation 1 keeps the existing request/choose/preview rules.
                                        let permitted: Bool
                                        if header.kind == .viewport {
                                            permitted = modes.activeMode == .windows
                                        } else if modes.isSingleWindowV2 {
                                            // The installed section's catalog and open asks are
                                            // this session's own, admitted without being a window
                                            // choice; the exact choose, icon and still keep their
                                            // permission.
                                            permitted = InstalledChooser.parseRequest(payload) != nil
                                                || (modes.permitsPicker(.choose, under: selected)
                                                    && (WindowPickerMessage.parseExactChoice(payload) != nil
                                                        || WindowPickerMessage.parseExactIcons(payload) != nil
                                                        || WindowPickerMessage.parseExactStill(payload) != nil))
                                        } else {
                                            permitted = WindowPickerMessage.parse(payload)
                                                .map { modes.permitsPicker($0.action, under: selected) } == true
                                        }
                                        let route = VirtualDesktopMode.scopedPickerRoute(.init(
                                            windowPicker: header.kind == .windowPicker,
                                            viewport: header.kind == .viewport,
                                            pinned: true,
                                            locked: false,
                                            hasModes: true,
                                            hasCallback: true,
                                            hasWitness: true,
                                            hasSelection: true,
                                            lockMatches: true,
                                            windowsMode: header.kind == .viewport && permitted,
                                            permits: header.kind != .viewport && permitted))
                                        switch route {
                                        case .drop:
                                            if header.kind == .windowPicker,
                                               WindowPickerMessage.parseExactChoice(payload) != nil {
                                                print("Choose App: exact choose dropped: not permitted.")
                                            }
                                        case .scoped(let passSelection, let passWitness):
                                            let witness = passWitness ? foreground : nil
                                            if passSelection {
                                                if let witness {
                                                    onScopedPicker(message, c, lockAtArrival, selected, witness)
                                                }
                                            } else {
                                                onScopedPicker(message, c, lockAtArrival, nil, witness)
                                            }
                                        case .message:
                                            self.onMessage?(message, c, lockAtArrival)
                                        }
                                    } else if header.kind == .windowPicker,
                                              WindowPickerMessage.parseExactChoice(payload) != nil {
                                        let why = client.pickerForeground() == nil ? "no foreground"
                                            : modes.selected == nil ? "no selection" : "the lock changed"
                                        print("Choose App: exact choose dropped: \(why).")
                                    }
                                } else {
                                    let foreground = client.pickerForeground()
                                    let route = VirtualDesktopMode.scopedPickerRoute(.init(
                                        windowPicker: header.kind == .windowPicker,
                                        viewport: header.kind == .viewport,
                                        pinned: true,
                                        locked: false,
                                        hasModes: false,
                                        hasCallback: true,
                                        hasWitness: foreground != nil,
                                        hasSelection: false,
                                        lockMatches: false,
                                        windowsMode: false,
                                        permits: false))
                                    switch route {
                                    case .drop:
                                        break
                                    case .scoped(_, let passWitness):
                                        onScopedPicker(message, c, lockAtArrival, nil, passWitness ? foreground : nil)
                                    case .message:
                                        self.onMessage?(message, c, lockAtArrival)
                                    }
                                }
                            } else {
                                self.onMessage?(message, c, lockAtArrival)
                            }
                        }
                    } else if header.kind == .screenSignIn {
                        // AppShare's screen sign-in (ScreenSignIn): only a pinned, encrypted session, only at this
                        // user's own locked screen with no raw unlock heard; the coordinator matches the offer's token,
                        // connection and stamp.
                        // A `release` or `renew` (empty) also passes outside the lock: the coordinator takes it only for
                        // the exact held or pending handoff of this connection and token (ScreenSignInPolicy.Handoff).
                        let control = payload.count == 1 + ScreenSignIn.tokenLength
                            && (payload.first == ScreenSignIn.Op.release.rawValue || payload.first == ScreenSignIn.Op.renew.rawValue)
                        if client.route.fingerprint != nil, client.route.encrypted,
                           control || (arrived == .screenLocked && ScreenSignInFence.shared.snapshot.rawLocked) {
                            self.onMessage?(StreamMessage(kind: header.kind, timestamp: header.timestamp,
                                                          isKeyframe: header.isKeyframe, payload: payload), c, lockAtArrival)
                        }
                    } else if header.kind == .keyframeRequest, client.independentMirror != nil {
                        self.requestIndependentKeyframe(for: client)
                    } else if let grant = publication.grant, !arrived.locked,
                       client.viewerModes == nil || client.viewerModes?.activeMode == (grant.mirrorDisplay == nil ? .windows : .mirror),
                       grant.permits(header.kind, from: id) ||
                       (header.kind == .mirrorAudio && grant.recipient == id && grant.mirrorDisplay != nil
                        && client.viewerModes?.mirrorControlConsent == true && client.firstPictureQueued) ||
                       (grant.mirrorDisplay != nil && header.kind == .input
                        && payload.count <= 65_536
                        && publication.mirrorInputScope(for: id, generation: grant.generation).map({
                            Self.admitsMirrorInput(payload, scope: $0)
                        }) == true) ||
                       // The approved phone's Space switch is one kind 28 stamped with the live
                       // Mirror input scope; the coordinator parses its exact keys.
                       (grant.mirrorDisplay != nil && header.kind == .gesture && payload.count <= 512
                        && publication.mirrorInputScope(for: id, generation: grant.generation).map({
                            ScopedWindowSwitch.matches(payload, scope: $0)
                        }) == true) {
                        let message = StreamMessage(kind: header.kind, timestamp: header.timestamp,
                                                    isKeyframe: header.isKeyframe, payload: payload)
                        // A generation 2 exact window admits kind 8 only when the payload is
                        // stamped with its picture scope and its session still grants that window.
                        if grant.singleWindowID != nil, header.kind == .input,
                           !Self.admitsSingleWindowInput(payload, grant: grant, modes: client.viewerModes,
                                                         revision: lockAtArrival.revision,
                                                         picturePublished: client.scopedPictureGeneration == grant.generation
                                                             && client.firstPictureQueued) {
                            self.receiveLoop(client)
                            return
                        }
                        if let display = grant.mirrorDisplay,
                           header.kind == .input || header.kind == .gesture || header.kind == .scopedAudioListen || header.kind == .mirrorAudio {
                            if payload.count <= 65_536, client.scopedPictureGeneration == grant.generation,
                               CGDisplayIsOnline(display) > 0, CGDisplayIsActive(display) > 0,
                               client.viewerModes?.admitsMirror(generation: grant.generation, at: lockAtArrival.revision) == true,
                               let foreground = client.pickerForeground() {
                                self.onMirrorMessage?(message, c, lockAtArrival, grant.generation, foreground)
                            }
                        } else if header.kind == .microphone {
                            if grant.mirrorDisplay != nil {
                                if let request = grant.mirrorMic, let foreground = client.pickerForeground(),
                                   client.scopedPictureGeneration == grant.generation,
                                   client.viewerModes?.admitsMirror(generation: grant.generation, at: lockAtArrival.revision) == true,
                                   payload.count <= 36 + MicrophoneMessage.maxPacketsPayload, payload.starts(with: request.utf8) {
                                    var mic = message
                                    mic.payload = Data(payload.dropFirst(36))
                                    self.onMicrophoneMessage?(mic, c, arrived, {
                                        guard foreground(), let live = publication.grant else { return false }
                                        return live.generation == grant.generation && live.recipient == id && live.mirrorMic == request
                                    })
                                }
                            } else {
                                self.onMicrophoneMessage?(message, c, arrived, { publication.grant == grant })
                            }
                        } else if header.kind == .input, grant.verifiedSurface, let onVerifiedInput = self.onVerifiedInput {
                            // The capture, window and frame proof are read here, on the queue that admitted the
                            // event. A retarget that runs before the main actor takes it does not lend it the new
                            // window, and a binding no frame has proven admits it under nothing.
                            let bound = client.backgroundPaused ? nil : self.currentVerifiedCapture()
                            onVerifiedInput(message, c, lockAtArrival,
                                            VirtualDesktopMode.InputAdmission(
                                                grant: grant.generation, recipient: UInt64(UInt(bitPattern: id)),
                                                epoch: bound?.epoch, window: bound?.window ?? 0,
                                                proof: bound?.proof ?? 0))
                        } else {
                            self.onScopedGrantMessage?(message, c, lockAtArrival, grant.generation)
                        }
                    } else if header.kind == .fetchMenu, client.route.fingerprint != nil, payload.count <= 4096 {
                        // AppShare asks to subscribe before the Mac's approval. The coordinator only
                        // remembers supported clients here; it cannot look up or publish menu data yet.
                        self.onMessage?(StreamMessage(kind: header.kind, timestamp: header.timestamp,
                                                      isKeyframe: header.isKeyframe, payload: payload), c, lockAtArrival)
                    } else if header.kind == .fileTransfer {
                        // Explicit Mac → device file transfer control messages (accept, ack, complete, cancel):
                        // only from a paired, encrypted, unrevoked session that advertised Hello.fileReceive == 1,
                        // never while the Mac reads locked.
                        if client.route.fingerprint != nil, client.route.encrypted,
                           client.fileReceive == FileTransfer.generation, !arrived.locked {
                            self.onMessage?(StreamMessage(kind: header.kind, timestamp: header.timestamp,
                                                          isKeyframe: header.isKeyframe, payload: payload), c, lockAtArrival)
                        }
                    } else if header.kind == .goodbye, client.route.fingerprint != nil, client.route.encrypted,
                              !client.evicted, self.clients[id] === client, payload.count <= 1024,
                              let bye = Wire.decode(Goodbye.self, from: payload) {
                        // Keep lifecycle order on the connection's queue even through a lock. This
                        // changes transport pause only. The coordinator still gates capture and input.
                        switch bye.reason {
                        case "disconnect":
                            client.viewerDisconnected = true
                            self.setBackgroundPaused(true, for: client)
                        case "background" where !client.viewerDisconnected:
                            self.setBackgroundPaused(true, for: client)
                        case "foreground" where !client.viewerDisconnected:
                            self.setBackgroundPaused(false, for: client)
                        default:
                            break
                        }
                        self.onMessage?(StreamMessage(kind: header.kind, timestamp: header.timestamp,
                                                      isKeyframe: header.isKeyframe, payload: payload), c, lockAtArrival)
                    }
                    self.receiveLoop(client)
                    return
                }
                // An Apple Pencil's message (kind 45) is input as kind 8 is: the ticks, the count
                // kind 26's `seen` carries (the device counts both, SessionLink) and the pointer.
                if header.kind == .input || header.kind == .pen {
                    self.lastInputAt = Date().timeIntervalSince1970
                    if self.tickTimer == nil { self.updateTicking() }
                    // This device moves the Mac's pointer now. The count and the controller change
                    // in the same queue turn as every sample, so no kind 26 carries the new count
                    // with the old controller (docs/pointer-visibility-plan.md §3.3).
                    client.inputsRead += 1
                    let moves = header.kind == .pen ? PenTablet.movesPointer(payload: payload)
                                                    : PointerControl.movesPointer(payload: payload)
                    self.pointerWatch?.inputArrived(from: ObjectIdentifier(c), movesPointer: moves)
                }
                if header.kind == .ping {
                    // Echo straight back from the network queue: the round trip should measure the
                    // network and nothing else.
                    let stamp = client.stampsCreditPongs && payload.count == 8 ? Date().timeIntervalSince1970 : header.timestamp
                    self.send(StreamMessage(kind: .pong, timestamp: stamp, isKeyframe: false, payload: payload).serialized(), to: client)
                } else if header.kind == .clientStats {
                    // What the device sees, printed here so the latency number is in the Mac's log.
                    // The client reports every second; every other report (~2 s) is enough. The gate
                    // is 1.5 s, not 2, so arrival jitter on a 1 s cadence cannot stretch it to 3 s.
                    // A skipped report's maxima still reach the next line.
                    // Every report goes to `onClientStats` (the app's menu shows it live).
                    if let stats = Wire.decode(ClientStats.self, from: payload) {
                        client.credit?.observeRTT(milliseconds: stats.rttMs, now: Date().timeIntervalSince1970)
                        if client.deferredCatalog != nil, (1...1000).contains(stats.rttMs) {
                            if client.credit == nil {
                                let rtt = Double(stats.rttMs) / 1000
                                client.legacyCatalogRTT = min(client.legacyCatalogRTT ?? rtt, rtt)
                            }
                            self.scheduleMeasuredIdleCatalog(for: client)
                        }
                        // The device names itself: one clean line of at most 64 characters, never
                        // its raw text (a newline would forge a log line).
                        let name = SafeText.label(stats.device)
                        client.device = name.isEmpty ? nil : name
                        client.worstFrameAgeSincePrint = max(client.worstFrameAgeSincePrint, stats.frameAgeMaxMs ?? -1)
                        client.worstRttSincePrint = max(client.worstRttSincePrint, stats.rttMaxMs ?? -1)
                        // The device's own count, added without overflow (ClientStats.lateSince): two
                        // reports of Int.max within a line's 1.5 s trapped here and ended Sill.
                        client.audioLateSincePrint = ClientStats.lateSince(client.audioLateSincePrint, adding: stats.audioLate)
                        let now = CFAbsoluteTimeGetCurrent()
                        if now - client.lastStatsPrint >= 1.5 {
                            client.lastStatsPrint = now
                            let age = Self.medianAndWorst(stats.frameAgeMs, worst: stats.frameAgeMaxMs.map { _ in client.worstFrameAgeSincePrint })
                            let rtt = Self.medianAndWorst(stats.rttMs, worst: stats.rttMaxMs.map { _ in client.worstRttSincePrint })
                            // The Mac's sound, from a device that plays it: how far it trailed the picture
                            // that second, and the packets too late to play since the line before
                            // (docs/audio-plan.md §4.10).
                            var sound = ""
                            if let behind = stats.audioBehindMs, behind >= 0 {
                                sound = ", sound \(behind) ms behind" + (client.audioLateSincePrint > 0 ? ", \(client.audioLateSincePrint) late" : "")
                            }
                            client.audioLateSincePrint = 0
                            print("client \(client.device ?? "\(c.endpoint)"): \(stats.fps) fps, frame age \(age), rtt \(rtt)\(sound)")
                            client.worstFrameAgeSincePrint = -1
                            client.worstRttSincePrint = -1
                        }
                        if !client.firstPictureQueued, !client.backgroundPaused,
                           ProcessInfo.processInfo.systemUptime < client.compactProbeUntil {
                            client.compactProbe?.observe(rttMs: stats.rttMs, now: ProcessInfo.processInfo.systemUptime)
                        }
                        self.onClientStats?(c, stats)
                    }
                } else if header.kind == .hello {
                    // The device's hello: the first of this connection counts, a second is skipped
                    // without a line. Never a refusal here (see `took`), except a dedicated Terminal
                    // Hello that is invalid on its raw wire form: a null marker is not legacy.
                    if !client.helloSeen {
                        client.helloSeen = true
                        let verdict = TerminalHello.judge(payload)
                        if verdict == .invalid {
                            client.revoked = true
                            c.cancel()
                            return
                        }
                        if let hello = Wire.decode(Hello.self, from: payload) {
                            self.took(hello, from: client)
                        } else if verdict == .valid {
                            // The raw form named the dedicated marker but the typed Hello did not
                            // decode: never let it continue as an unmarked session.
                            client.revoked = true
                            c.cancel()
                            return
                        }
                    }
                } else if header.kind == .pairingWanted && client.route.isRemote {
                    // "Show your pairing code" comes only from a device near the Mac: ignored here.
                } else if header.kind == .fileTransfer {
                    if client.route.fingerprint != nil, client.route.encrypted,
                       client.fileReceive == FileTransfer.generation, !arrived.locked {
                        self.onMessage?(StreamMessage(kind: header.kind, timestamp: header.timestamp,
                                                      isKeyframe: header.isKeyframe, payload: payload), c, lockAtArrival)
                    }
                } else if header.kind == .microphone, let onMicrophone = self.onMicrophoneMessage {
                    // A device's microphone (MicrophoneReceiver): off this queue at once, in order; it drops packets
                    // rather than queue too much of them, so this loop never waits for it.
                    onMicrophone(StreamMessage(kind: header.kind, timestamp: header.timestamp, isKeyframe: header.isKeyframe, payload: payload), c, arrived, { true })
                } else {
                    self.onMessage?(StreamMessage(kind: header.kind, timestamp: header.timestamp, isKeyframe: header.isKeyframe, payload: payload), c, lockAtArrival)
                }
                self.receiveLoop(client)
            }
            if header.payloadLength == 0 { deliver(Data()); return }
            self.readPayload(client, length: header.payloadLength, into: nil, deliver: deliver)
        }
        if let first = client.firstHeader {
            client.firstHeader = nil
            first.take { received($0.data, $0.isComplete, $0.error) }
            return
        }
        c.receive(minimumIncompleteLength: StreamMessage.headerLength, maximumLength: StreamMessage.headerLength) { data, _, isComplete, error in
            received(data, isComplete, error)
        }
    }

    /// One kind 210 frame from a viewer. The next read resumes only after its callback is done.
    /// On the dedicated Terminal link an open also keeps one bounded read active (`watches`), so
    /// a withdrawal or failure that arrives while capacity is pending is seen before a PTY is
    /// made. The frame that watch took is handled here with `watches` false: never a second open.
    private func handleTerminalSession(_ client: Client, payload: Data, lockAtArrival: LockGate.Snapshot,
                                       watches: Bool) {
        let c = client.connection
        let id = ObjectIdentifier(c)
        let modes = client.viewerModes
        let selection = modes?.selected
        let consent = modes?.supportsTerminalConsent == true
        guard self.terminalClientIsCurrent(client), !client.backgroundPaused,
              modes == nil || (selection?.mode == .terminal && selection?.lockRevision == lockAtArrival.revision
                  && modes?.activeMode == .terminal),
              lockAtArrival.reading == .unlocked, self.clients[id] === client,
              let frame = MacTerminal.Frame.decode(payload, from: .viewer),
              frame.command != .detach || client.macTerminalResume,
              !frame.command.requiresPersistence || client.macTerminalPersistence,
              let callback = self.onMacTerminalFrame else {
            if consent {
                // A malformed, premature or unsupported frame on the one-use link retires it:
                // no resumed reader, no second try.
                client.revoked = true
                c.cancel()
                return
            }
            self.receiveLoop(client)
            return
        }
        let foreground = client.viewerForeground
        guard let stamp = foreground.withLock({ $0 }) else {
            if consent { c.cancel(); return }
            self.receiveLoop(client)
            return
        }
        let opening: TerminalOpening?
        if watches, consent, case .open = frame.command {
            let watch = TerminalOpening(attachment: frame.id, stamp: stamp)
            client.terminalOpening = watch
            opening = watch
        } else {
            opening = nil
        }
        // Read the next message only after this terminal operation is handled. This bounds and
        // orders each peer's input without delaying other connections.
        let resumeQueue = self.queue
        let resumeRead = DispatchWorkItem {
            guard client.connection.state == .ready,
                  self.clients[ObjectIdentifier(client.connection)] === client else { return }
            if let opening {
                self.terminalOpeningDone(client, opening)
            } else {
                self.receiveLoop(client)
            }
        }
        callback(frame, c, lockAtArrival, {
            // The witness is exact: this stamp, this selection and a live socket.
            foreground.withLock { $0 == stamp } && modes?.selected == selection
                && client.connection.state == .ready
        }, {
            resumeQueue.async(execute: resumeRead)
        })
        // While the open awaits capacity, keep exactly one bounded read active so a withdrawal,
        // EOF or protocol failure is seen before a process is made.
        if watches, let opening { self.readTerminalOpening(client, opening) }
    }

    /// The one bounded read of a dedicated Terminal open awaiting capacity. It takes one message
    /// (header and payload) and dispatches none of it: input waits for the open, and a withdrawal
    /// (close, detach, goodbye, a second request or open), EOF or protocol failure clears the
    /// exact foreground stamp the open's witness reads. The open's completion then resumes the
    /// one reader, so there is never a second concurrent read.
    private func readTerminalOpening(_ client: Client, _ opening: TerminalOpening) {
        let c = client.connection
        c.receive(minimumIncompleteLength: StreamMessage.headerLength, maximumLength: StreamMessage.headerLength) {
            [weak self] data, _, _, _ in
            guard let self else { return }
            guard let data, let header = StreamMessage.parseHeader(data) else {
                // No header: the peer ended or the stream is unreadable. Either way this link is.
                self.invalidateTerminalOpening(client, opening)
                self.terminalOpeningReadFinished(client, opening)
                return
            }
            // Ordered stream: a valid client waits for opened before sending
            // anything else. Even a partial premature frame revokes the handoff.
            guard client.viewerModes?.terminalAttachmentIsOpen == true else {
                self.invalidateTerminalOpening(client, opening)
                self.terminalOpeningReadFinished(client, opening)
                return
            }
            let limit: Int
            switch header.kind {
            case .terminalSession: limit = MacTerminal.maxPayloadBytes
            case .viewerMode: limit = 256
            case .goodbye: limit = 1024
            default:
                // Strict allowlist: anything else retires the marked link.
                self.invalidateTerminalOpening(client, opening)
                self.terminalOpeningReadFinished(client, opening)
                return
            }
            guard header.payloadLength <= limit else {
                self.invalidateTerminalOpening(client, opening)
                self.terminalOpeningReadFinished(client, opening)
                return
            }
            let take = { (payload: Data) in
                opening.message = (header: header, payload: payload, lock: self.lockGate.snapshot)
                if self.terminalOpeningWithdraws(header, payload, attachment: opening.attachment) {
                    self.invalidateTerminalOpening(client, opening)
                }
                self.terminalOpeningReadFinished(client, opening)
            }
            if header.payloadLength == 0 { take(Data()); return }
            c.receive(minimumIncompleteLength: header.payloadLength, maximumLength: header.payloadLength) {
                [weak self] data, _, _, _ in
                guard let self else { return }
                guard let data, data.count == header.payloadLength else {
                    self.invalidateTerminalOpening(client, opening)
                    self.terminalOpeningReadFinished(client, opening)
                    return
                }
                take(data)
            }
        }
    }

    /// Whether a message taken during the open ends it: a goodbye or another request, any frame
    /// but this attachment's input or resize, or one that does not decode.
    private func terminalOpeningWithdraws(_ header: StreamHeader, _ payload: Data,
                                          attachment: UUID) -> Bool {
        guard header.kind == .terminalSession else { return true }
        guard let frame = MacTerminal.Frame.decode(payload, from: .viewer) else { return true }
        switch frame.command {
        case .input, .resize: return frame.id != attachment
        default: return true
        }
    }

    private func invalidateTerminalOpening(_ client: Client, _ opening: TerminalOpening) {
        guard client.terminalOpening === opening else { return }
        client.viewerForeground.withLock { if $0 == opening.stamp { $0 = nil } }
        // A peer can close while capacity is still pending. Unregister the
        // dedicated link without waiting for the callback that it cancelled.
        opening.peerEnded = true
        client.connection.cancel()
    }

    private func terminalOpeningReadFinished(_ client: Client, _ opening: TerminalOpening) {
        opening.readFinished = true
        if opening.done { finishTerminalOpening(client, opening) }
    }

    /// The open callback is done; resume only once its one watch read is done too.
    private func terminalOpeningDone(_ client: Client, _ opening: TerminalOpening) {
        opening.done = true
        if opening.readFinished { finishTerminalOpening(client, opening) }
    }

    private func finishTerminalOpening(_ client: Client, _ opening: TerminalOpening) {
        guard client.terminalOpening === opening else { return }
        client.terminalOpening = nil
        if opening.peerEnded {
            client.connection.cancel()
            return
        }
        if let message = opening.message {
            if message.header.kind == .terminalSession {
                // The frame the watch took: handled now, after the open, with no second watch.
                self.handleTerminalSession(client, payload: message.payload, lockAtArrival: message.lock,
                                           watches: false)
            } else {
                // A goodbye, a repeated request or unlisted traffic: this link is over.
                client.connection.cancel()
            }
            return
        }
        self.receiveLoop(client)
    }

    /// The most of a client's payload one read asks for: every message but a clipboard image is one read,
    /// as before; an image's is many, each a sign of life.
    static let payloadPiece = 256 * 1024

    /// A message's payload that grows over reads (`readPayload`).
    private final class PayloadBuffer {
        var data = Data()
        init(capacity: Int) { data.reserveCapacity(capacity) }
    }

    /// On `queue`: the payload of a message from `client`, `length` bytes, in reads of at most
    /// `payloadPiece`, then `deliver`. Each read is a sign of life as a header is (`lastHeardAt`, `heard`):
    /// read whole, an image of 11 MB from a device on a slow uplink was one read of more than 8 s while
    /// its pings waited behind it, and the remote door dropped the device as silent in the middle of its
    /// Paste (#300's D3). The device reads the Mac's messages the same way (MessageReader). The end or an
    /// error in the middle of a payload closes the connection, as between messages.
    private func readPayload(_ client: Client, length: Int, into buffer: PayloadBuffer?, deliver: @escaping (Data) -> Void) {
        let c = client.connection
        let want = min(length - (buffer?.data.count ?? 0), Self.payloadPiece)
        c.receive(minimumIncompleteLength: want, maximumLength: want) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            guard let data, !data.isEmpty else {
                if isComplete || error != nil { c.cancel() }
                return
            }
            // The whole payload in one read (every message but an image): delivered as it came, no copy.
            if buffer == nil, data.count == length { deliver(data); return }
            client.lastHeardAt = Date().timeIntervalSince1970
            if self.clients[ObjectIdentifier(c)] === client { self.heard(ObjectIdentifier(c)) }
            let into = buffer ?? PayloadBuffer(capacity: length)
            into.data.append(data)
            if into.data.count >= length {
                let payload = into.data
                into.data = Data()
                deliver(payload)
            } else if isComplete || error != nil {
                c.cancel()
            } else {
                self.readPayload(client, length: length, into: into, deliver: deliver)
            }
        }
    }

    /// One number of a client stats line. A current client reports each second's median and max:
    /// "7/80 ms" is the last second's median over the worst since the previous line, "–" a second
    /// without a sample (no frame arrived, no pong came back), "–/80 ms" such a second after one
    /// that had samples. An older client sends one sample and no max (`worst` nil): "7 ms", as the
    /// line always read.
    private static func medianAndWorst(_ median: Int, worst: Int?) -> String {
        guard let worst else { return "\(median) ms" }
        if median < 0 { return worst < 0 ? "–" : "–/\(worst) ms" }
        return "\(median)/\(max(worst, median)) ms"
    }

    private func admitsMirror(display: UInt32, generation: UUID?, epoch: UUID?, client: Client) -> Bool {
        let id = ObjectIdentifier(client.connection)
        let console = lockGate.snapshot
        guard console.reading == .unlocked, !client.revoked, !client.evicted, client.pickerForeground() != nil,
              clients[id] === client, client.connection.state == .ready,
              client.route.encrypted, client.route.fingerprint != nil, client.route.admitsNewViewerProfile,
              client.viewerModes?.admitsMirror(generation: generation, at: console.revision) == true,
              CGDisplayIsOnline(display) > 0, CGDisplayIsActive(display) > 0 else { return false }
        return scopedPublication?.allowsMirror(display: display, generation: generation, epoch: epoch, to: id) == true
    }

    private func receiveMirrorLimits(_ viewport: Viewport, from client: Client, at lock: LockGate.Snapshot) {
        guard client.route.pairedName != nil, let generation = client.scopedPictureGeneration,
              viewport.mirrorPictureScope == generation.uuidString.lowercased(),
              client.viewerModes?.admitsMirror(generation: generation, at: lock.revision) == true,
              viewport.scopedFrameRate == nil, ViewportBounds.refusal(viewport) == nil,
              let fps = viewport.fps, (24...120).contains(fps) else { return }
        if let edge = viewport.maxStreamLongEdge, ![1280, 1920, 2560, 3840].contains(edge) { return }
        let mirror = client.independentMirror
        guard let display = mirror?.display ?? scopedPublication?.grant?.mirrorDisplay,
              admitsMirror(display: display, generation: generation, epoch: mirror?.epoch ?? scopedCaptureEpoch,
                           client: client) else { return }
        onMirrorLimits?(client.connection, generation, viewport.maxStreamLongEdge, fps, viewport.autoFPS)
    }

    private func requestIndependentKeyframe(for client: Client) {
        guard let mirror = client.independentMirror, client.scopedPictureGeneration == mirror.generation,
              admitsMirror(display: mirror.display, generation: mirror.generation, epoch: mirror.epoch, client: client)
        else { return }
        onIndependentMirrorKeyframeNeeded?(client.connection, mirror.generation)
    }

    /// Independent encoders never enter the broadcast path or share its parameter sets.
    func sendIndependentMirror(_ message: StreamMessage, to connection: NWConnection, display: UInt32,
                               generation: UUID, epoch: UUID) {
        guard message.kind == .frame || message.kind == .parameterSets else { return }
        let data = message.serialized()
        queue.async { [self] in
            guard let client = clients[ObjectIdentifier(connection)], client.connection === connection,
                  client.scopedPictureGeneration == generation,
                  client.independentMirror == .init(display: display, generation: generation, epoch: epoch),
                  admitsMirror(display: display, generation: generation, epoch: epoch, client: client) else { return }
            if message.kind == .parameterSets {
                client.independentParameterSets = data
                if client.credit == nil { send(data, to: client) }
                return
            }
            guard !client.imageBusy else { requireFreshPicture(client); return }
            if pace(client, message: message, data: data, now: Date().timeIntervalSince1970,
                    picture: .mirror(display: display), generation: generation, captureEpoch: epoch,
                    sample: nil, cropOwner: nil, parameterSets: client.independentParameterSets) {
                requestIndependentKeyframe(for: client)
            }
        }
    }

    private func admitsSingleWindow(_ client: Client, generation: UUID?, epoch: UUID?,
                                    picture: LockPolicy.Picture?) -> Bool {
        let console = lockGate.snapshot
        guard let grant = scopedPublication?.grant, let window = grant.singleWindowID,
              grant.recipient == ObjectIdentifier(client.connection), grant.generation == generation,
              client.scopedPictureGeneration == generation, epoch != nil, epoch == scopedCaptureEpoch,
              picture == .window, console.reading == .unlocked, client.pickerForeground() != nil,
              !client.revoked, !client.evicted, client.connection.state == .ready, client.route.encrypted,
              client.route.fingerprint != nil, client.route.admitsNewViewerProfile else { return false }
        return client.viewerModes?.admitsWindow(window, generation: grant.generation, at: console.revision) == true
    }

    /// Thread-safe: hops onto the network queue. `picture`: what a frame or its parameter sets show
    /// (LockPolicy.Picture; nil counts as a window's), for the gate: from the moment the Mac reads locked
    /// nothing of it goes out but the placeholder (a frame withheld here is never counted against a link).
    func broadcast(_ message: StreamMessage, picture: LockPolicy.Picture? = nil, scopedGeneration: UUID? = nil,
                   captureEpoch: UUID? = nil, sample: VirtualDesktopMode.Sample? = nil,
                   cropOwner: PiPPictureOwner? = nil) {
        let data = message.serialized()
        queue.async { [self] in
            let restricted: ScopedPublication.Grant?
            if let scopedPublication {
                guard !lockGate.locked, captureEpoch == scopedCaptureEpoch, let grant = scopedPublication.grant,
                      scopedPublication.allows(message.kind, to: grant.recipient, generation: scopedGeneration) else { return }
                if grant.singleWindowID != nil {
                    guard let client = clients[grant.recipient],
                          admitsSingleWindow(client, generation: scopedGeneration, epoch: captureEpoch, picture: picture) else { return }
                }
                if case .mirror(let display) = picture {
                    guard let client = clients[grant.recipient],
                          admitsMirror(display: display, generation: scopedGeneration, epoch: captureEpoch, client: client) else { return }
                } else {
                    guard grant.mirrorDisplay == nil, VirtualDesktopMode.delivers(picture: {
                        switch picture {
                        case .verifiedSurface: return VirtualDesktopMode.PictureKind.verifiedSurface
                        case .display, .mirror: return .display
                        case .placeholder: return .placeholder
                        case .window, nil: return .window
                        }
                      }(),
                                                  surfaceGrant: grant.verifiedSurface, locked: false,
                                                  epochMatches: true, catalogMatches: true,
                                                  recipientMatches: true, grantAllows: true) else { return }
                }
                restricted = grant
            } else {
                if case .mirror = picture { return }
                restricted = nil
            }
            if lockGate.withholds(message.kind, picture: picture) { withheld(message.kind, for: nil); return }
            // Parameter sets of a verified surface waited on this queue like a frame. The binding their
            // sample was encoded under is read again here, before they are kept or sent to anyone.
            if message.kind == .parameterSets,
               !VirtualDesktopMode.parameterSetsAdmitted(verifiedSurface: picture == .verifiedSurface,
                                                         sampleAdmitted: sample.map(admitsVerifiedSurface)) { return }
            if message.kind == .parameterSets { lastParameterSets = data }
            // The browser view gets the picture only past the lock gate and when no scoped share
            // restricts it to one device.
            if restricted == nil, message.kind == .frame || message.kind == .parameterSets,
               BrowserViewServer.admits(picture) {
                // Read again on this queue as the frame leaves the browser's queue, like drainCreditFrames.
                BrowserViewServer.shared?.offer(message) { [weak self] send in
                    guard let self else { return false }
                    return BrowserViewWire.releaseFrame(on: self.queue, admits: {
                        BrowserViewWire.stillAdmitted(withheld: self.lockGate.withholds(.frame, picture: picture),
                                                      scopedShare: self.scopedPublication != nil)
                    }, send: send)
                }
            }
            let now = Date().timeIntervalSince1970
            if message.kind == .frame, message.isKeyframe {
                let uptime = ProcessInfo.processInfo.systemUptime
                lastKeyframeUptime = uptime
                homeRequests.recordKeyframe(now: uptime)
            }
            var wantKeyframe = false
            defer { if wantKeyframe { onKeyframeNeeded?() } }
            for client in clients.values where client.connection.state == .ready && !client.evicted {
                if message.kind == .macInfo, client.route.tailscaleIngress != nil { continue }
                let clientID = ObjectIdentifier(client.connection)
                if let restricted, (client.revoked
                                     || clientID != restricted.recipient
                                     || client.scopedPictureGeneration != restricted.generation
                                     || scopedPublication?.grant != restricted) { continue }
                if let restricted, let modes = client.viewerModes,
                   modes.activeMode != (restricted.mirrorDisplay == nil ? .windows : .mirror) { continue }
                if message.kind == .parameterSets, client.credit != nil { continue }
                guard message.kind == .frame else { sendCatalogAware(data, kind: message.kind, to: client); continue }
                guard !client.backgroundPaused else { continue }
                if client.imageBusy {
                    // A clipboard image waits for this connection or crosses it: the picture waits for it, not
                    // counted against its link, and comes back through a keyframe (`imageCrossed`).
                    Stats.shared.bump("net.waitKey")
                    if !client.pacing.needsKeyframe { requireFreshPicture(client) }
                    continue
                }
                if pace(client, message: message, data: data, now: now, picture: picture,
                        generation: scopedGeneration, captureEpoch: captureEpoch, sample: sample, cropOwner: cropOwner,
                        parameterSets: lastParameterSets) { wantKeyframe = true }
            }
        }
    }

    // MARK: The clipboard's images (kind 32; HostClipboard, docs/clipboard-plan.md "Generation 2")
    //
    // An image copied on the Mac (or sent by another device) is one message of up to 11 MB of JSON, and
    // nothing else reaches the device while it crosses. Sent like any message it held every frame behind
    // it, and the device was dropped as not draining, at home within 4 s (#300's D4). So it goes on a path
    // of its own, as the sound's: never counted in `inflight`, `inflightFrames` or the drain eviction, its
    // bytes counted in `pendingBytes` and, once taken, `takenThisSecond`, so the link judge and remote
    // pacing see the link carry it. It waits for the connection to be idle
    // (ClipboardPolicy.hostMaySendImage); from the moment it waits until it has been taken, the device's
    // frames are withheld (not counted against its link: the picture waits for the image, as for a first
    // keyframe), and a keyframe brings the picture back after. Only the newest image waits: a newer copy
    // replaces one not yet started. Meanwhile the home drain eviction never meets a device that has gone,
    // so the sweep drops one of either door that has been silent (`dropsSilentWhileImage`).

    /// Whether `connection`'s clipboard subscription takes images while the Mac's Include images is on
    /// (HostClipboard): its kind 32 may then be up to 12 MiB. Off, an image still waiting for it is dropped
    /// at once and never starts, even behind one still crossing (ClipboardPolicy.waitingImage); the one
    /// crossing finishes. Thread-safe.
    func setClipboardImages(_ connection: NWConnection, _ on: Bool) {
        let id = ObjectIdentifier(connection)
        queue.async { [self] in
            guard let client = clients[id] else { return }
            client.clipboardImages = on
            if !on { pumpImage(client) }
        }
    }

    /// A clipboard image (a whole kind 32) to each of `connections`, on the path above: withheld from all
    /// while the Mac reads locked (LockPolicy), as `send(each:)` withholds a kind 32. Thread-safe.
    func sendClipboardImage(_ message: StreamMessage, to connections: [NWConnection]) {
        let data = message.serialized()
        let ids = connections.map(ObjectIdentifier.init)
        queue.async { [self] in
            for id in ids {
                guard let client = clients[id], client.connection.state == .ready, !client.evicted else { continue }
                // AppShare: a scoped share sends kind 32 on its own path (HostClipboard.send), never here.
                if let scopedPublication, lockGate.locked || !scopedPublication.allows(.clipboard, to: id) { continue }
                if lockGate.withholds(.clipboard) { withheld(.clipboard, for: id); continue }
                // One that no longer takes images (Include Images turned off since the image was fitted): none.
                guard client.clipboardImages else { Stats.shared.bump("clip.imageOff"); continue }
                if !client.imageBusy { client.imageSince = Date().timeIntervalSince1970 }
                client.pendingImage = data
                // Its frames wait from now on (`imageBusy`) and come back through a keyframe.
                if !client.pacing.needsKeyframe { requireFreshPicture(client) }
                pumpImage(client)
            }
        }
    }

    /// On `queue`: starts `client`'s waiting image once its connection is idle (ClipboardPolicy
    /// .hostMaySendImage) and none crosses; once that one is taken, the picture's keyframe is asked for
    /// (at once at home; away as remote pacing asks, `keyframeWanted`) and the next waiting image, if any,
    /// is looked at. Called when one is queued, after every message the connection takes, and by the sweep.
    private func pumpImage(_ client: Client) {
        guard let data = client.pendingImage else { return }
        let withholds = lockGate.withholds(.clipboard)
        // Include Images off drops the waiting image even while another crosses, so turning it back on
        // before that one is taken never brings the waiting one back (`waitingImage`'s `crossing`).
        let fate = ClipboardPolicy.waitingImage(takesImages: client.clipboardImages, crossing: client.imageBytesInFlight > 0,
                                                withheld: withholds, pendingBytes: client.pendingBytes,
                                                keyframesInFlight: client.keyframesInFlight.count)
        if fate == .waits { return }
        client.pendingImage = nil
        let id = ObjectIdentifier(client.connection)
        // Include Images turned off (or the subscription no longer takes images) while it waited: dropped,
        // never started, and the picture comes back (once the one crossing, if any, is taken: `imageBusy`).
        if !client.clipboardImages {
            Stats.shared.bump("clip.imageOff")
            imageCrossed(client)
            return
        }
        // Locked since it was queued: dropped, as the gate drops every kind 32 then.
        if fate == .dropped {
            withheld(.clipboard, for: id)
            imageCrossed(client)
            return
        }
        // AppShare: the image's bytes stay out of `pendingBytes`, so FramePacing's backlog eviction never takes
        // an image crossing for a device that is behind; `imageStalls` and `dropsSilentWhileImage` watch it.
        client.imageBytesInFlight = data.count
        client.lastSentAt = Date().timeIntervalSince1970
        client.connection.send(content: data, completion: .contentProcessed { [weak self, weak client] _ in
            guard let self, let client else { return }
            client.imageBytesInFlight = 0
            client.takenThisSecond += data.count
            self.imageCrossed(client)
        })
        Stats.shared.bump("clip.sent")
    }

    /// On `queue`: `client`'s image has crossed (or was dropped): the next one if one waits, else its picture
    /// back through a keyframe.
    private func imageCrossed(_ client: Client) {
        if client.pendingImage != nil {
            // Progress: the next one is timed from now, so images copied one after another never add up to a
            // stall (`imageStalls`).
            client.imageSince = Date().timeIntervalSince1970
            pumpImage(client)
            return
        }
        guard !client.imageBusy, clients[ObjectIdentifier(client.connection)] === client else { return }
        client.imageSince = nil
        // The picture comes back through a keyframe: at once at home, away as the sweep's recovery asks for one.
        if !client.pacing.needsKeyframe { requireFreshPicture(client) }
        if client.independentMirror != nil { requestIndependentKeyframe(for: client) }
        else if !client.route.isRemote { onKeyframeNeeded?() }
    }

    // MARK: The Mac's sound (kind 43; docs/audio-plan.md §4.6)
    //
    // A send path of its own, as the tick and kind 26 have: never counted in `inflight`,
    // the frame queue or its drain clock, so a hundred small messages a
    // second never make the picture drop a frame at home. Its bytes count in `pendingBytes` and, once
    // taken, in `takenThisSecond`, as every message's do, because the link carries them: each
    // client's link judge sees them (what waits, what the link carried), and away from home the
    // budget, the slack, the hold behind a keyframe and the idle mark see them too. FramePacing
    // decides for frames only, so it drops frames and never the sound, and never touches
    // `keyframesInFlight` or `backlogFloor` for it (the floor follows `pendingBytes` down by itself).
    // Each message sets `lastSentAt`, so a TLS client (every remote one, and a TLS home one) skips its
    // tick while sound flows (the sound keeps the radio awake instead). Only a cap on what a device
    // has not taken (`audioCap`) skips a packet: a stalled link's safety valve, not pacing.

    /// Sound messages a device may leave untaken before a packet is skipped (`aud.drop`). At home a
    /// second: the picture never queues there (the delta-drop rule), so a longer queue of sound is a
    /// link that no longer carries it. Away up to 15 seconds of sound:
    /// remote pacing lets the picture's own queue hold a keyframe, the hold behind it and the budget,
    /// which on a link that cannot carry the stream is seconds of it (the harness: 2.8 s behind at 8
    /// Mbit/s and 5 s at 4 with 1.5 MB keyframes, where 3 s of sound skipped a fifth of its packets at
    /// 4), and the sound waits with the picture rather than be cut; past that the device is dropped
    /// anyway. 100 messages a second, about 190 bytes each.
    static let audioCapHome = 100
    static let audioCapRemote = 1500

    /// On `queue`: the count of devices that play the sound, reported when it changed.
    private func updateAudioListeners() {
        let n = clients.values.filter { $0.audioCodec == AudioCodec.aacELD }.count
        guard n != audioListeners else { return }
        audioListeners = n
        onAudioListenersChanged?(n)
    }

    /// The format message of a new epoch (a whole kind 43): kept, and sent to each device before its
    /// first packet of that epoch, never skipped. Thread-safe.
    func broadcastAudio(format: Data, epoch: Int) {
        guard scopedPublication == nil else { return }
        queue.async { [self] in audioFormat = (epoch, format) }
    }

    /// One packets message (a whole kind 43) of `epoch`, to every ready device that plays the sound:
    /// the epoch's format first to a device that has not had it, then the packet, unless the device
    /// has `audioCap` messages untaken. None while the Mac reads locked (LockPolicy). Thread-safe.
    func broadcastAudio(packets: Data, epoch: Int) {
        guard scopedPublication == nil else { return }
        queue.async { [self] in
            if lockGate.withholds(.audio) { withheld(.audio, for: nil); return }
            for client in clients.values where client.audioCodec == AudioCodec.aacELD && client.connection.state == .ready {
                if client.audioEpochSent != epoch {
                    guard let format = audioFormat, format.epoch == epoch else { continue }
                    sendAudio(format.data, to: client)
                    client.audioEpochSent = epoch
                }
                if client.audioUnsent >= (client.route.isRemote ? Self.audioCapRemote : Self.audioCapHome)
                    || !audioFitsCredit(packets, for: client) {
                    Stats.shared.bump("aud.drop")
                    continue
                }
                sendAudio(packets, to: client)
            }
        }
    }

    // MARK: AppShare's one-window share: the approved app's sound (kind 43, `AudioFormat.grant`)
    //
    // Only to the live grant's recipient, only while that grant includes the app's sound, the recipient's
    // hello said `scopedAudio` and AAC-ELD, and the Mac reads unlocked; each message is checked against the
    // grant it was made for, on this queue, so what was queued before a stop, a revoke, a switch or a lock
    // goes nowhere. The format of the grant's epoch goes before its first packet to the recipient.

    /// On `queue`: the newest scoped format, for the grant and epoch it was made in.
    private var scopedAudioFormat: (stamp: ScopedAudioStamp, epoch: Int, data: Data)?

    /// A scoped epoch's format message (a whole kind 43, `grant` set). Thread-safe.
    func sendScopedAudio(format: Data, epoch: Int, stamp: ScopedAudioStamp) {
        queue.async { [self] in scopedAudioFormat = (stamp, epoch, format) }
    }

    /// One scoped packets message of `epoch`, made for `stamp`. Thread-safe.
    func sendScopedAudio(packets: Data, epoch: Int, stamp: ScopedAudioStamp) {
        let grant = stamp.grant
        queue.async { [self] in
            guard let scopedPublication, !lockGate.locked, let live = scopedPublication.grant,
                  live.generation == grant, live.appAudio,
                  scopedPublication.allows(.audio, to: live.recipient, generation: grant),
                  let client = clients[live.recipient], !client.revoked, client.connection.state == .ready,
                  (client.audioCodec == AudioCodec.aacELD && client.scopedAudio >= AudioFormat.scopedGeneration)
                    || (live.mirrorDisplay != nil && live.mirrorSound == stamp.subscription.uuidString.lowercased()),
                  scopedPublication.subscription(for: grant) == stamp.subscription else {
                Stats.shared.bump("aud.scopedFenced")
                return
            }
            if lockGate.withholds(.audio) { withheld(.audio, for: live.recipient); return }
            if live.mirrorDisplay != nil, client.pickerForeground() == nil || client.scopedPictureGeneration != grant { return }
            if client.scopedAudioSent.map({ $0.stamp != stamp || $0.epoch != epoch }) ?? true {
                guard let format = scopedAudioFormat, format.stamp == stamp, format.epoch == epoch else { return }
                sendAudio(format.data, to: client)
                client.scopedAudioSent = (stamp, epoch)
            }
            if client.audioUnsent >= (client.route.isRemote ? Self.audioCapRemote : Self.audioCapHome)
                || !audioFitsCredit(packets, for: client) {
                Stats.shared.bump("aud.drop")
                return
            }
            sendAudio(packets, to: client)
        }
    }

    private func audioFitsCredit(_ packets: Data, for client: Client) -> Bool {
        guard let credit = client.credit else { return true }
        return !client.backgroundPaused
            && credit.fits(packets.count, bitrate: streamCreditBitrate(client), followingKeyframe: true)
    }

    /// On `queue`: one sound message to one device, counted as the section above says.
    private func sendAudio(_ data: Data, to client: Client) {
        let now = Date().timeIntervalSince1970
        guard !exceedsPacingLimits(client, now: now, adding: data.count) else { return }
        client.credit?.handed(data.count)
        client.audioUnsent += 1
        client.lastAudioSentAt = now
        client.lastSentAt = now
        client.pendingBytes += data.count
        client.connection.send(content: data, completion: .contentProcessed { [weak self, weak client] _ in
            guard let client else { return }
            client.audioUnsent -= 1
            client.pendingBytes -= data.count
            client.takenThisSecond += data.count
            if !client.route.isRemote, client.credit == nil {
                client.homeFollowerHold.bytesTaken(pendingBytes: client.pendingBytes)
            }
            if client.pendingImage != nil { self?.pumpImage(client) }
        })
        Stats.shared.bump("aud.sent")
    }

    private var lastRemoteKeyframeRequest: TimeInterval = 0
    private var homeRequests = FramePacing.Requests()
    private var lastKeyframeUptime: TimeInterval = 0

    private func backlog(of client: Client, now: TimeInterval) -> FramePacing.Backlog {
        FramePacing.Backlog(bytes: client.pendingBytes, messages: client.inflight,
                            frames: client.frameTimes.count,
                            oldestWait: client.frameTimes.oldest.map { max(0, now - $0) } ?? 0,
                            keyframeBytes: client.keyframeBytesInFlight,
                            homeKeyframeBytes: client.homeKeyframe.outstandingBytes,
                            framesBeforeHomeKeyframe: client.homeKeyframe.hasOlderFrames,
                            sinceKeyframe: client.homeKeyframe.takenAt.map { max(0, now - $0) },
                            takenKeyframeBytes: client.homeKeyframe.takenBytes, keyframeTook: client.homeKeyframe.took,
                            homeFollowerHold: client.homeFollowerHold,
                            lateWait: client.frameTimes.lateWait(now: now))
    }

    private func sampleMirrorPressure(_ client: Client, now: TimeInterval) {
        let mirror = client.independentMirror
        guard !client.backgroundPaused, let generation = client.scopedPictureGeneration,
              let display = mirror?.display ?? scopedPublication?.grant?.mirrorDisplay,
              admitsMirror(display: display, generation: generation, epoch: mirror?.epoch ?? scopedCaptureEpoch,
                           client: client) else {
            // Keep the sampler: a second that is not admitted (a flicker of the lock, the
            // foreground or the publication) must not throw away an ACK that belongs to this
            // picture generation. A new generation resets it where the generation is set.
            return
        }
        let reading = client.mirrorPressure.sample(
            pacing: client.pacing, withheld: client.withheldThisSecond, backlog: backlog(of: client, now: now),
            credit: client.credit, waiting: !client.waitingFrames.isEmpty, bitrate: streamCreditBitrate(client),
            allowance: client.awayVideo?.trialDrainAllowance(uptime: ProcessInfo.processInfo.systemUptime) ?? 0,
            now: now)
        onMirrorPressure?(client.connection, generation, reading)
    }

    private func requireFreshPicture(_ client: Client) {
        if !client.pacing.awaitingFirst { client.withheldThisSecond += client.waitingFrames.count }
        client.waitingFrames.removeAll(keepingCapacity: true)
        client.pacing.needsKeyframe = true
        client.pacing.wantsKeyframe = true
    }

    private func drainCreditFrames(for client: Client, now: TimeInterval) {
        guard !client.revoked, !client.evicted, !client.backgroundPaused else { return }
        while let frame = client.waitingFrames.first, let credit = client.credit {
            let expectedMode: ViewerMode
            if case .mirror = frame.picture { expectedMode = .mirror } else { expectedMode = .windows }
            if let modes = client.viewerModes, let generation = frame.generation,
               (modes.activeMode != expectedMode || client.scopedPictureGeneration != generation) {
                requireFreshPicture(client)
                return
            }
            if client.viewerModes?.isDedicated == true,
               !admitsSingleWindow(client, generation: frame.generation, epoch: frame.captureEpoch, picture: frame.picture) {
                requireFreshPicture(client)
                return
            }
            if case .mirror(let display) = frame.picture,
               frame.captureEpoch != (client.independentMirror?.epoch ?? scopedCaptureEpoch) ||
                client.scopedPictureGeneration != frame.generation ||
                !admitsMirror(display: display, generation: frame.generation, epoch: frame.captureEpoch, client: client) {
                requireFreshPicture(client)
                return
            }
            if lockGate.withholds(.frame, picture: frame.picture)
                || scopedPublication?.allows(.frame, to: ObjectIdentifier(client.connection), generation: frame.generation) == false {
                requireFreshPicture(client)
                return
            }
            if frame.picture == .verifiedSurface {
                let live = currentVerifiedCapture()
                let queued = VirtualDesktopMode.QueuedFrame(
                    epoch: frame.captureEpoch ?? UUID(), liveEpoch: live?.epoch ?? UUID(),
                    window: frame.window, liveWindow: live?.window ?? 0,
                    display: frame.display, liveDisplay: live?.display ?? 0,
                    displayActive: live?.displayActive == true,
                    topology: frame.topology, liveTopology: live?.topology ?? 0,
                    crop: frame.crop, liveCrop: live?.crop ?? .zero,
                    stream: frame.stream, liveStream: live?.stream ?? 0)
                if frame.captureEpoch != scopedCaptureEpoch || !VirtualDesktopMode.queuedFrameAdmitted(queued) {
                    requireFreshPicture(client)
                    return
                }
            }
            if now - frame.queuedAt > 0.15 {
                // Its dependents cannot be decoded after this frame is discarded.
                requireFreshPicture(client)
                return
            }
            let packetBytes = frame.bytes.count + (frame.format?.count ?? 0)
            guard FramePacing.creditRecoveryFits(away: client.route.isRemote, recovering: frame.recovery,
                                                 credit: credit) else { return }
            if let limit = client.awayVideo?.probeFlightLimit, credit.pending + packetBytes > limit {
                // No indivisible-frame allowance during a pulse. A frame held at its flight limit
                // means the link did not take the pulse: the trial fails, and the frame goes on
                // within the ordinary window.
                guard packetBytes > limit || now - frame.queuedAt >= 0.08 else { return }
                updateAwayProbe(client, now: now, creditBlocked: true)
                if client.awayVideo?.probeFlightLimit != nil { return }
                continue
            }
            let isDelta = frame.format == nil
            let startBeforeConfirmation = !client.firstPictureQueued
                && (!client.route.isAway || client.compactProbe?.path == .standard)
            let bitrate = streamCreditBitrate(client)
            let emptyVideo = credit.video.oldest == nil && (credit.confirmed || startBeforeConfirmation)
            let separateKeyframe = frame.format != nil && credit.canSendKeyframe(packetBytes, bitrate: bitrate, now: now)
            let indivisible = frame.format != nil && emptyVideo
            guard indivisible || separateKeyframe || credit.fits(packetBytes, bitrate: bitrate,
                                                                 followingKeyframe: isDelta,
                                                                 reservingAudio: isDelta && now - client.lastAudioSentAt < 1) else { return }
            client.waitingFrames.removeFirst()
            sendPiPOwner(frame.cropOwner, to: client)
            // Format and frame form one packet: if either is not handed over, nothing is counted
            // as sent and the next picture must be a fresh keyframe with its format.
            if let format = frame.format, !send(format, to: client) {
                requireFreshPicture(client)
                return
            }
            client.pacing.awaitingFirst = false
            // A drain-first key can consume most of a thin link's window even when it fits.
            // Give it the same accounting as a separate keyframe so its deltas can follow.
            let keyframeAllowance = separateKeyframe || (indivisible && packetBytes > credit.budget(bitrate: bitrate) / 2)
            guard send(frame.bytes, to: client, isKeyframe: frame.format != nil,
                       frameAt: frame.encodedAt, indivisible: keyframeAllowance) else {
                requireFreshPicture(client)
                return
            }
            client.sentThisSecond += 1
            Stats.shared.bump("net.sent")
            if frame.format != nil { client.pacing.admittedKeyframe() }
        }
    }

    private func creditBitrate(_ client: Client) -> Int {
        // A short startup allowance also covers the control and catalog traffic at Compact.
        max(650_000, client.awayVideo?.stableBitrate ?? 15_000_000)
    }

    /// The window for what streams (frames, sound, ticks): an upward trial's pulse rate while it runs.
    /// Anything else keeps `creditBitrate`, so a pulse never lets queued catalog bytes out with it.
    private func streamCreditBitrate(_ client: Client) -> Int {
        max(650_000, client.awayVideo?.windowBitrate ?? 15_000_000)
    }

    private func updateAwayProbe(_ client: Client, now: TimeInterval, creditBlocked: Bool = false) {
        guard client.awayVideo?.probingUpward == true, let credit = client.credit else { return }
        let step = client.awayVideo?.observeProbe(now: now, uptime: ProcessInfo.processInfo.systemUptime,
                                                  sent: credit.sent, acknowledged: credit.acknowledged,
                                                  interrupted: client.backgroundPaused || client.revoked || lockGate.locked,
                                                  creditBlocked: creditBlocked)
        applyAwayProbe(step, to: client)
    }

    /// An armed long-path trial starts at the first acknowledgement with no keyframe in flight.
    private func startArmedAwayProbe(_ client: Client, now: TimeInterval) {
        guard client.awayVideo?.armed == true, let credit = client.credit, credit.confirmed,
              !client.backgroundPaused, !client.revoked, !lockGate.locked,
              let target = client.awayVideo?.startProbe(now: now, uptime: ProcessInfo.processInfo.systemUptime,
                                                        sent: credit.sent,
                                                        keyframeInFlight: probeKeyframeBlocks(client, credit: credit, now: now))
        else { return }
        client.credit?.resetThroughputEstimate()
        publishAwayProbeCadence(client)
        onAwayVideoTargets?(client.connection, client.awayVideoScope, target)
        scheduleAwayProbeCheck(client)
    }

    /// A keyframe in flight, or the encoder's next periodic one due within the pulse or its drain.
    private func probeKeyframeBlocks(_ client: Client, credit: ViewerCredit, now: TimeInterval) -> Bool {
        AwayVideoQuality.keyframeBlocksProbe(inFlight: credit.acknowledged < client.videoKeyframeEnd,
                                             sinceKeyframe: client.videoKeyframeAt.map { now - $0 })
    }

    /// A keyframe's acknowledgement: its size over the time from handing it over, less the RTT floor, is a
    /// rate the link carried (lower when other bytes were queued ahead of it), for the trial's bound.
    private func observeKeyframeDelivery(_ client: Client, credit: ViewerCredit, now: TimeInterval) {
        guard client.videoKeyframeBytes > 0, credit.acknowledged >= client.videoKeyframeEnd,
              let sentAt = client.videoKeyframeAt else { return }
        client.awayVideo?.observeKeyframe(bits: client.videoKeyframeBytes * 8, transit: now - sentAt - credit.minimumRTT,
                                          uptime: ProcessInfo.processInfo.systemUptime)
        client.videoKeyframeBytes = 0
    }

    private func applyAwayProbe(_ step: AwayVideoQuality.ProbeStep?, to client: Client) {
        publishAwayProbeCadence(client)
        guard let step else { return }
        // The pulse's bytes leave no congestion estimate or count behind them (the drain cooldown is
        // AwayVideoQuality's). A failed pulse's waiting frames are sent within the ordinary window.
        if step.result != nil { client.credit?.resetThroughputEstimate() }
        if let target = step.target { onAwayVideoTargets?(client.connection, client.awayVideoScope, target) }
        if client.awayVideo?.probingUpward == true { scheduleAwayProbeCheck(client) }
    }

    /// The trial's next deadline (the pulse's end, then the verdict's), when no frame or
    /// acknowledgement comes first.
    private func scheduleAwayProbeCheck(_ client: Client) {
        guard let deadline = client.awayVideo?.probeDeadline else { return }
        // The trial's timers are on the monotonic clock, so a wall clock step cannot hold a verdict back.
        let delay = max(0, deadline - ProcessInfo.processInfo.systemUptime) + 0.005
        queue.asyncAfter(deadline: .now() + delay) { [weak self, weak client] in
            guard let self, let client, self.clients[ObjectIdentifier(client.connection)] === client else { return }
            self.updateAwayProbe(client, now: Date().timeIntervalSince1970)
        }
    }

    private func requestRecovery(for client: Client, backlog: FramePacing.Backlog, now: TimeInterval) -> Bool {
        let uptime = ProcessInfo.processInfo.systemUptime
        let remote = client.route.isRemote
        let early = client.pacing.canRepeatEarly(legacyHome: !remote && client.credit == nil, backlog: backlog)
        guard !client.evicted, !client.revoked, !client.backgroundPaused,
              client.pacing.recoveryRequestDue(uptime: uptime, early: early) else { return false }
        if client.independentMirror != nil {
            if let credit = client.credit {
                guard credit.confirmed, credit.video.oldest == nil, client.waitingFrames.isEmpty else { return false }
            } else if !client.pacing.awaitingFirst && !FramePacing.readyToAsk(client.pacing, backlog: backlog) {
                return false
            }
            client.pacing.requestedRecovery(uptime: uptime)
            requestIndependentKeyframe(for: client)
            return false
        }
        guard streaming else { return false }
        let id = ObjectIdentifier(client.connection)
        if let scopedPublication, scopedPublication.grant?.recipient != id { return false }
        if let credit = client.credit {
            guard credit.confirmed, credit.video.oldest == nil, client.waitingFrames.isEmpty else { return false }
            let lastRequest = max(lastRemoteKeyframeRequest, homeRequests.lastRequestAt ?? 0)
            let anotherViewer = scopedPublication == nil && clients.values.contains {
                $0 !== client && !$0.evicted && !$0.revoked && !$0.backgroundPaused && $0.firstPictureQueued
                    && !$0.route.isRemote && $0.connection.state == .ready && now - $0.lastHeardAt < 2
                    && !$0.pacing.needsKeyframe && FramePacing.calm($0.pacing, now: now)
                    && $0.credit?.staleVideo(now: now) != true && self.backlog(of: $0, now: now).oldestWait < 1
            }
            if anotherViewer {
                guard FramePacing.requestDue(now: uptime, lastRequest: lastRequest, lastKeyframe: lastKeyframeUptime,
                                             besideHealthyHome: true) else { return false }
            } else if uptime - lastRequest < 0.25 { return false }
            noteRecoveryRequest(for: client, uptime: uptime)
            return true
        }
        guard FramePacing.readyToAsk(client.pacing, backlog: backlog) else { return false }
        let beside = scopedPublication == nil && clients.values.contains {
            $0 !== client && !$0.evicted && !$0.backgroundPaused && !$0.route.isRemote
                && $0.connection.state == .ready && (remote || FramePacing.calm($0.pacing, now: now))
        }
        if remote {
            guard FramePacing.requestDue(now: uptime, lastRequest: lastRemoteKeyframeRequest,
                                         lastKeyframe: lastKeyframeUptime,
                                         besideHealthyHome: beside, early: early) else { return false }
        } else {
            // A home request waits for any keyframe another home viewer is still taking, up to 4 s,
            // and never comes within 0.25 s of the last one (Sill's `HomePacing.Requests.due`).
            guard homeRequests.due(now: uptime, otherHomeKeyframeInFlight: homeKeyframeInFlight(),
                                   besideCalm: beside, oneOff: early) else { return false }
        }
        noteRecoveryRequest(for: client, uptime: uptime)
        return true
    }

    /// Whether any home viewer is still taking a keyframe: a home request waits for it
    /// (`FramePacing.Requests.due`), but not more than `inFlightKeyframeWait`.
    private func homeKeyframeInFlight() -> Bool {
        clients.values.contains { client in
            guard client.independentMirror == nil, !client.route.isRemote, !client.evicted else { return false }
            if client.homeKeyframe.outstandingBytes > 0 { return true }
            return client.credit.map { $0.acknowledged < client.videoKeyframeEnd } ?? false
        }
    }

    private func noteRecoveryRequest(for client: Client, uptime: TimeInterval) {
        client.pacing.requestedRecovery(uptime: uptime)
        guard client.independentMirror == nil else { return }
        if client.route.isRemote { lastRemoteKeyframeRequest = uptime } else { homeRequests.recordRequest(now: uptime) }
    }

    // Keep the marker next to the admitted frame, including frames delayed by viewer credit.
    private func sendPiPOwner(_ producer: PiPPictureOwner?, to client: Client) {
        guard client.reportsPiPOwner else { return }
        let owner = lockGate.locked || client.revoked || scopedPublication != nil ? nil : producer
        guard client.lastPiPOwner != owner else { return }
        client.lastPiPOwner = owner
        let payload = owner.map { Wire.encode($0) } ?? Data()
        send(StreamMessage(kind: .pipPictureOwner, timestamp: Date().timeIntervalSince1970,
                           isKeyframe: false, payload: payload).serialized(), to: client)
    }

    private func pace(_ client: Client, message: StreamMessage, data: Data, now: TimeInterval,
                      picture: LockPolicy.Picture?, generation: UUID?, captureEpoch: UUID?,
                      sample: VirtualDesktopMode.Sample?, cropOwner: PiPPictureOwner?, parameterSets: Data?) -> Bool {
        updateAwayProbe(client, now: now)
        if let credit = client.credit, client.awayVideo?.probingUpward == true {
            let step = client.awayVideo?.recordProbeFrame(bytes: data.count, keyframe: message.isKeyframe,
                                                          at: message.timestamp, now: now,
                                                          uptime: ProcessInfo.processInfo.systemUptime, sent: credit.sent)
            applyAwayProbe(step, to: client)
        }
        guard !exceedsPacingLimits(client, now: now) else { return false }
        let queue = backlog(of: client, now: now)
        if let credit = client.credit {
            let allowance = client.awayVideo?.trialDrainAllowance(uptime: ProcessInfo.processInfo.systemUptime) ?? 0
            if credit.staleVideo(now: now, allowance: allowance) {
                if !client.pacing.needsKeyframe { requireFreshPicture(client) }
                if !client.pacing.awaitingFirst { client.withheldThisSecond += 1 }
                return false
            }
            drainCreditFrames(for: client, now: now)
            let sets = message.isKeyframe ? parameterSets : nil
            if sets != nil || (credit.confirmed && !message.isKeyframe && !client.pacing.needsKeyframe) {
                let queuedBytes = client.waitingFrames.reduce(0) { $0 + $1.bytes.count }
                if client.waitingFrames.count >= 12 || (queuedBytes > 0 && queuedBytes + data.count > 1 << 20) {
                    requireFreshPicture(client)
                }
                if sets != nil || !client.pacing.needsKeyframe {
                    let recovery = sets != nil && client.pacing.recovering
                    if picture == .verifiedSurface, sample == nil || sample.map(admitsVerifiedSurface) != true {
                        if !client.pacing.awaitingFirst { client.withheldThisSecond += 1 }
                        Stats.shared.bump("net.dropped")
                        return false
                    }
                    client.waitingFrames.append(CreditFrame(bytes: data, format: sets, recovery: recovery,
                                                            queuedAt: now, encodedAt: message.timestamp, cropOwner: cropOwner,
                                                            picture: picture, generation: generation,
                                                            captureEpoch: captureEpoch,
                                                            window: sample?.window ?? 0, display: sample?.display ?? 0,
                                                            topology: sample?.topology ?? 0, crop: sample?.crop ?? .zero,
                                                            stream: sample?.stream ?? 0))
                    // Dependents can queue now, but an expired keyframe must not reset the retry delay.
                    if sets != nil { client.pacing.needsKeyframe = false }
                    drainCreditFrames(for: client, now: now)
                    return false
                }
            }
            if !client.pacing.awaitingFirst { client.withheldThisSecond += 1 }
            Stats.shared.bump("net.waitKey")
            return requestRecovery(for: client, backlog: queue, now: now)
        }
        let decision = FramePacing.frame(away: client.route.isRemote, keyframe: message.isKeyframe,
                                         hasFormat: parameterSets != nil, frameBytes: data.count,
                                         backlog: queue, now: now, state: &client.pacing)
        switch decision {
        case .send(let format):
            if picture == .verifiedSurface, sample == nil || sample.map(admitsVerifiedSurface) != true {
                if !client.pacing.awaitingFirst { client.withheldThisSecond += 1 }
                Stats.shared.bump("net.dropped")
                return false
            }
            sendPiPOwner(cropOwner, to: client)
            if format, let sets = parameterSets, !send(sets, to: client) {
                requireFreshPicture(client)
                return false
            }
            guard send(data, to: client, isKeyframe: message.isKeyframe, frameAt: message.timestamp) else {
                requireFreshPicture(client)
                return false
            }
            Stats.shared.bump("net.sent")
            client.sentThisSecond += 1
            return false
        case .wait(let counted):
            if counted { client.withheldThisSecond += 1 }
            Stats.shared.bump("net.waitKey")
            return !message.isKeyframe && requestRecovery(for: client, backlog: queue, now: now)
        case .drop(let askNow):
            client.withheldThisSecond += 1
            Stats.shared.bump("net.dropped")
            if askNow { noteRecoveryRequest(for: client, uptime: ProcessInfo.processInfo.systemUptime) }
            return askNow
        }
    }

    private func evict(_ client: Client, reason: String) {
        guard !client.evicted else { return }
        client.evicted = true
        client.viewerForeground.withLock { $0 = nil }
        failPendingFileTransfers(for: client, result: .disconnected)
        if client.departure == nil { client.departure = .rejected(reason) }
        print("\(reason), dropping: \(client.connection.endpoint)")
        client.connection.cancel()
    }

    private func exceedsPacingLimits(_ client: Client, now: TimeInterval, adding bytes: Int = 0) -> Bool {
        if client.evicted { return true }
        var pending = backlog(of: client, now: now)
        pending.bytes += bytes
        if let oldest = client.credit?.video.oldest {
            pending.oldestWait = max(pending.oldestWait, now - oldest)
        }
        let sinceDrain = client.lastFrameDrainAt.map { now - $0 }
        switch FramePacing.eviction(awayOrBackground: client.route.isRemote || client.backgroundPaused,
                                    connectedFor: now - client.connectedAt, backlog: pending, sinceDrain: sinceDrain) {
        case .none:
            return false
        case .drain:
            evict(client, reason: "Client not draining for \(Int(sinceDrain ?? 0)) s")
        case .backlog:
            evict(client, reason: "Client too far behind (\(pending.bytes) bytes queued, oldest frame \(Int(pending.oldestWait)) s)")
        }
        return true
    }

    private func sendCatalogAware(_ data: Data, kind: StreamMessageKind, to client: Client) {
        // A consent link carries only its dedicated Terminal list: general broadcasts are
        // discarded from the Hello on (its terminal frames go through send's own filter).
        if client.viewerModes?.supportsTerminalConsent == true {
            guard kind == .windowList || kind == .pong || kind == .tick else { return }
        }
        if kind == .windowList, client.deferredCatalog != nil, !streaming, client.idleCatalogListSentAt == nil {
            let sentAt = DispatchTime.now()
            client.idleCatalogListSentAt = sentAt
            scheduleMeasuredIdleCatalog(for: client)
            scheduleIdleCatalog(for: client, at: sentAt + FramePacing.defaultIdleCatalogGrace)
        }
        if client.deferredCatalog != nil, kind == .appIcon || kind == .appList || kind == .thumbnail {
            guard catalogFits(data, for: client) else { return }
            client.deferredCatalog?.append((kind, data))
            client.deferredCatalogBytes += data.count
        } else if client.credit != nil || client.pacedIdleCatalog, kind == .appIcon || kind == .appList || kind == .thumbnail {
            enqueueBulk(data, kind: kind, for: client)
            drainBulk(for: client)
        } else {
            send(data, to: client)
        }
    }

    private func catalogFits(_ data: Data, for client: Client) -> Bool {
        guard !client.evicted else { return false }
        guard client.deferredCatalogBytes + client.bulkBytes + data.count <= FramePacing.ceiling else {
            evict(client, reason: "Client catalog exceeded the send limit")
            return false
        }
        return true
    }

    private func enqueueBulk(_ data: Data, kind: StreamMessageKind, for client: Client) {
        guard catalogFits(data, for: client) else { return }
        client.bulk.append((kind, data))
        client.bulkBytes += data.count
    }

    private func drainBulk(for client: Client) {
        guard !client.revoked, !client.evicted, !client.backgroundPaused, !lockGate.locked else { return }
        if client.credit == nil, client.pacedIdleCatalog {
            drainLegacyCatalog(for: client)
            return
        }
        guard client.credit?.confirmed == true else { return }
        if streaming && !(client.catalogFallback && !client.firstPictureQueued && client.waitingFrames.isEmpty) {
            guard client.waitingFrames.isEmpty, !client.pacing.wantsKeyframe,
                  client.firstPictureQueued, !client.pacing.needsKeyframe else { return }
        }
        while let (kind, data) = client.bulk.first, let credit = client.credit {
            let budget = credit.budget(bitrate: creditBitrate(client))
            // A confirmed idle LAN can finish the catalog in fewer ACK rounds. Keep the
            // smaller allowance when video shares the window or the RTT makes it costly.
            let limit = !streaming && credit.minimumRTT <= 0.035 ? budget : budget / 3
            guard credit.pending == 0 || credit.pending + data.count <= limit else { return }
            client.bulk.removeFirst()
            client.bulkBytes -= data.count
            let id = ObjectIdentifier(client.connection)
            if lockGate.withholds(kind) || scopedPublication?.allows(kind, to: id) == false { withheld(kind, for: id) }
            else { send(data, to: client) }
        }
    }

    private func drainLegacyCatalog(for client: Client) {
        guard !client.bulk.isEmpty, !streaming || client.firstPictureQueued || client.catalogFallback else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= client.nextIdleCatalogBatch else { return }
        let limit = 64 * 1024
        var sent = 0
        while let (kind, data) = client.bulk.first, sent == 0 || sent + data.count <= limit {
            client.bulk.removeFirst()
            client.bulkBytes -= data.count
            let id = ObjectIdentifier(client.connection)
            if lockGate.withholds(kind) || scopedPublication?.allows(kind, to: id) == false { withheld(kind, for: id) }
            else { send(data, to: client) }
            sent += data.count
        }
        // Allow one batch's worth of serialization at 2 Mbit/s. An individual wire
        // message can exceed the batch allowance and has to cross in full.
        client.nextIdleCatalogBatch = now + Double(max(sent, limit)) / 250_000
        if !client.bulk.isEmpty {
            queue.asyncAfter(deadline: .now() + (client.nextIdleCatalogBatch - now)) { [weak self, weak client] in
                guard let client else { return }
                self?.drainBulk(for: client)
            }
        }
    }

    private func scheduleMeasuredIdleCatalog(for client: Client) {
        guard !streaming, client.deferredCatalog != nil, let sentAt = client.idleCatalogListSentAt else { return }
        let measuredRTT = client.credit.flatMap { $0.confirmed ? $0.minimumRTT : nil } ?? client.legacyCatalogRTT
        let grace = FramePacing.idleCatalogGrace(rtt: measuredRTT)
        guard grace < FramePacing.defaultIdleCatalogGrace else { return }
        scheduleIdleCatalog(for: client, at: sentAt + grace)
    }

    private func scheduleIdleCatalog(for client: Client, at deadline: DispatchTime, waitingForList: Bool = false) {
        queue.asyncAfter(deadline: deadline) { [weak self, weak client] in
            guard let self, let client, !self.streaming, !client.firstPictureQueued,
                  client.deferredCatalog != nil, !waitingForList || client.idleCatalogListSentAt == nil else { return }
            client.pacedIdleCatalog = true
            self.releaseCatalog(for: client)
        }
    }

    private func scheduleCatalogRelease(for client: Client) {
        queue.asyncAfter(deadline: .now() + 3) { [weak self, weak client] in
            guard let self, let client, self.streaming, client.waitsForCatalogRelease else { return }
            if !client.firstPictureQueued {
                // Capture has produced no picture for this viewer. Give it the catalog in
                // bounded batches until video becomes available.
                client.catalogFallback = true
                client.pacedIdleCatalog = true
            }
            if client.deferredCatalog != nil { self.releaseCatalog(for: client) }
            else { self.drainBulk(for: client) }
        }
    }

    /// Thumbnails, app icons and the app list can wait behind the first picture. The window list, settings
    /// and picker protocol still go out immediately. Recheck the lock when releasing the assets.
    private func releaseCatalog(for client: Client) {
        guard let items = client.deferredCatalog else { return }
        client.deferredCatalog = nil
        client.deferredCatalogBytes = 0
        guard !client.revoked, !client.evicted, client.connection.state == .ready else { return }
        let id = ObjectIdentifier(client.connection)
        for (kind, data) in items {
            if lockGate.withholds(kind) || scopedPublication?.allows(kind, to: id) == false { withheld(kind, for: id) }
            else if client.credit != nil || client.pacedIdleCatalog { enqueueBulk(data, kind: kind, for: client) }
            else { send(data, to: client) }
        }
        drainBulk(for: client)
    }

    /// A request from the daemon, sent only to the enrolled phone while this Mac is unlocked.
    func deliverApproval(_ payload: Data, pin: Data) {
        queue.async { [self] in
            guard !lockGate.snapshot.reading.locked else { return }
            onPhoneApproval?(payload)
            let message = StreamMessage(kind: .approval, timestamp: Date().timeIntervalSince1970, isKeyframe: false, payload: payload)
            let data = message.serialized()
            for client in clients.values {
                guard client.approval == 1, client.route.encrypted, client.route.fingerprint == pin, !client.revoked else { continue }
                send(data, to: client)
            }
        }
    }

    /// This dedicated writer accepts no prebuilt message. Only the socket's own pending session
    /// can construct a 215 here; generic previews still fail the dedicated send allowlist.
    func sendWindowIcon(_ png: Data, choice: String, to connection: NWConnection, pin: Data,
                        session: HostViewerModeSession, lock: LockGate.Snapshot,
                        foreground: @escaping @Sendable () -> Bool) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async(execute: DispatchWorkItem { [self] in
                defer { done.resume() }
                let id = ObjectIdentifier(connection)
                guard let client = clients[id], client.viewerModes === session, !client.evicted,
                      connection.state == .ready, client.route.encrypted, client.route.fingerprint == pin,
                      client.route.pairedName != nil, client.route.admitsNewViewerProfile else { return }
                _ = lockGate.whileUnlocked(at: lock) {
                    session.writeIcon(png, choice: choice, to: id, at: lock.revision, revoked: client.revoked,
                                      foreground: foreground(), pendingBytes: client.pendingBytes) { data in
                        handOff(data, to: client, isKeyframe: false, frameAt: nil, indivisible: false,
                                now: Date().timeIntervalSince1970)
                    }
                }
            })
        }
    }

    /// The still's writer, beside the icon's: the same socket, session and lock checks, then the
    /// session's own last check. JPEG, so the phone stores it as a still, not an icon.
    func sendWindowStill(_ jpeg: Data, choice: String, to connection: NWConnection, pin: Data,
                         session: HostViewerModeSession, lock: LockGate.Snapshot,
                         foreground: @escaping @Sendable () -> Bool) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async(execute: DispatchWorkItem { [self] in
                defer { done.resume() }
                let id = ObjectIdentifier(connection)
                guard let client = clients[id], client.viewerModes === session, !client.evicted,
                      connection.state == .ready, client.route.encrypted, client.route.fingerprint == pin,
                      client.route.pairedName != nil, client.route.admitsNewViewerProfile else { return }
                _ = lockGate.whileUnlocked(at: lock) {
                    session.writeStill(jpeg, choice: choice, to: id, at: lock.revision, revoked: client.revoked,
                                       foreground: foreground(), pendingBytes: client.pendingBytes) { data in
                        handOff(data, to: client, isKeyframe: false, frameAt: nil, indivisible: false,
                                now: Date().timeIntervalSince1970)
                    }
                }
            })
        }
    }

    /// Hands one message to a client. The Bool is whether it was handed over: a picture for a
    /// window that is temporarily off screen is not, and neither is one pacing refuses. Only a
    /// confirmed end cancels the connection.
    @discardableResult
    private func send(_ data: Data, to client: Client, isKeyframe: Bool = false, frameAt: TimeInterval? = nil,
                      indivisible: Bool = false) -> Bool {
        if let modes = client.viewerModes, modes.isDedicated || modes.supportsTerminalConsent {
            guard let kind = data.first.flatMap(StreamMessageKind.init(rawValue:)) else { return false }
            switch kind {
            case .frame, .parameterSets:
                guard let scope = client.scopedPictureGeneration else {
                    client.connection.cancel()
                    return false
                }
                switch modes.sourceStillLive(for: scope) {
                case .windowClosed:
                    return false
                case .ended:
                    client.connection.cancel()
                    return false
                case .waiting:
                    // Kept, not cancelled: no picture passes while the window is off screen or
                    // not yet judged, and the recovery asks for a fresh one when it returns.
                    return false
                case .live:
                    break
                }
                guard admitsSingleWindow(client, generation: client.scopedPictureGeneration,
                                         epoch: scopedCaptureEpoch, picture: .window) else { return false }
            case .terminalSession where client.viewerModes?.supportsTerminalConsent == true:
                break
            default:
                let consent = client.viewerModes?.supportsTerminalConsent == true
                guard DedicatedLinkPolicy.admits(kind, terminalConsent: consent) else { return false }
            }
        }
        let now = Date().timeIntervalSince1970
        guard !exceedsPacingLimits(client, now: now, adding: data.count) else { return false }
        handOff(data, to: client, isKeyframe: isKeyframe, frameAt: frameAt, indivisible: indivisible, now: now)
        return true
    }

    private func handOff(_ data: Data, to client: Client, isKeyframe: Bool, frameAt: TimeInterval?,
                         indivisible: Bool, now: TimeInterval) {
        let isFrame = frameAt != nil
        let legacyGeneration = isFrame && client.credit == nil ? client.scopedPictureGeneration : nil
        let remote = client.route.isRemote
        let legacyHome = !remote && client.credit == nil
        client.credit?.handed(data.count, frameAt: frameAt, indivisibleAt: indivisible ? now : nil,
                              keyframe: isKeyframe)
        if isFrame, isKeyframe, let credit = client.credit {
            client.videoKeyframeEnd = credit.sent
            client.videoKeyframeAt = now
            client.videoKeyframeBytes = data.count
        }
        client.inflight += 1
        client.lastSentAt = now
        client.pendingBytes += data.count
        var keyframeSeq: Int?
        if remote, isKeyframe {
            client.keyframeSeq += 1
            keyframeSeq = client.keyframeSeq
            client.keyframesInFlight.append((client.keyframeSeq, data.count))
            client.keyframeBytesInFlight += data.count
        }
        let firstPicture = isFrame && isKeyframe && !client.firstPictureQueued
        if firstPicture { client.firstPictureQueued = true }
        if isFrame {
            if legacyHome, isKeyframe {
                client.homeKeyframe.sent(bytes: data.count, framesAhead: client.frameTimes.count, at: now)
                client.homeFollowerHold.sentKeyframe(bytes: data.count)
            }
            if client.frameTimes.oldest == nil { client.lastFrameDrainAt = now }
            client.frameTimes.append(now, keyframe: isKeyframe)
        }
        client.connection.send(content: data, completion: .contentProcessed { [weak self, weak client] error in
            guard let client else { return }
            client.inflight -= 1
            client.pendingBytes -= data.count
            client.takenThisSecond += data.count
            if let seq = keyframeSeq, let i = client.keyframesInFlight.firstIndex(where: { $0.seq == seq }) {
                client.keyframeBytesInFlight -= client.keyframesInFlight.remove(at: i).bytes
                if client.keyframesInFlight.isEmpty { client.pacing.backlogFloor = client.pendingBytes }
            }
            if legacyHome {
                client.homeFollowerHold.bytesTaken(pendingBytes: client.pendingBytes,
                                                  keyframeBytes: isFrame && isKeyframe ? data.count : 0)
            }
            if isFrame {
                if error == nil, let legacyGeneration, legacyGeneration == client.scopedPictureGeneration {
                    client.mirrorPressure.drainedLegacyFrame()
                }
                let takenAt = Date().timeIntervalSince1970
                if !remote { client.homeKeyframe.frameTaken(at: takenAt) }
                client.frameTimes.removeOldest(at: takenAt)
                client.lastFrameDrainAt = client.frameTimes.oldest == nil ? nil : takenAt
            }
            if isKeyframe, client.deferredCatalog != nil, error == nil { self?.releaseCatalog(for: client) }
            // A clipboard image waiting for the connection to be idle looks again (`pumpImage`), once this
            // message's bytes and keyframe are off the books.
            if client.pendingImage != nil { self?.pumpImage(client) }
        })
    }
}

/// Which door admitted a client and from where. The home door's origin is decided at `.ready`,
/// with the peer's key when the door speaks TLS; a remote session carries the paired device's
/// fingerprint and name and the route's label ("through Tailscale", "over the internet", "by
/// address").
enum ClientRoute: Equatable {
    /// A TLS home session's key: its fingerprint, its paired name (nil for an unpaired key while
    /// Require pairing is off), and the iPhone or iPad it runs over by the USB cable
    /// (CableLink.deviceID, never the serial; nil off the cable).
    struct Peer: Equatable {
        var fingerprint: Data
        var name: String?
        var cableDevice: String?
    }
    /// `peer` nil: the plain door, which sees no key.
    case home(OriginPolicy.Origin, peer: Peer?)
    case remote(origin: OriginPolicy.Origin, label: String, fingerprint: Data, name: String)
    case tailscale(ingress: UUID, fingerprint: Data, name: String)

    var isRemote: Bool { if case .home = self { return false }; return true }

    /// This Mac's own Home door with a local origin (loopback, Direct Wireless or this Mac's
    /// network). A remote session is never Home, even from a LAN address the remote listener also
    /// admits. New viewer profiles ask `admitsNewViewerProfile` instead, which also takes the
    /// verified Tailscale ingress.
    var isLocalHome: Bool {
        guard case .home(let origin, _) = self else { return false }
        return !origin.awayFromLocalNetwork
    }

    /// The route a new viewer profile may run on: this Mac's own Home door, or the AppShare-owned
    /// Tailscale ingress this session was admitted through. The `.tailscale` case is minted only by
    /// that verified ingress (`Door.accept`/`checkOrigin`), never from an address or a generic
    /// remote route, and RemoteAccess clears the witness and revokes these sessions on Stop, Sign
    /// Out or before any queued grant. `isLocalHome` keeps its narrower meaning for everything else.
    /// A later paired-window extension adds its own predicate (`admitsPairedWindowProfile`) here.
    var admitsNewViewerProfile: Bool { isLocalHome || tailscaleIngress != nil }

    var isAway: Bool {
        isRemote && origin.awayFromLocalNetwork
    }
    var tailscaleIngress: UUID? { if case .tailscale(let id, _, _) = self { return id }; return nil }
    var origin: OriginPolicy.Origin {
        switch self {
        case .home(let o, _): return o
        case .remote(let o, _, _, _): return o
        case .tailscale: return .tailscale
        }
    }
    /// The label a remote route shows on the Mac's card; nil at home.
    var label: String? {
        switch self {
        case .home: return nil
        case .remote(_, let label, _, _): return label
        case .tailscale: return OriginPolicy.label(.tailscale, interface: nil, serviceName: nil)
        }
    }
    /// The peer's key, at either door; nil on the plain home door.
    var fingerprint: Data? {
        switch self {
        case .home(_, let peer): return peer?.fingerprint
        case .remote(_, _, let f, _): return f
        case .tailscale(_, let f, _): return f
        }
    }
    /// The paired name, at either door; nil on the plain home door and for an unpaired key.
    var pairedName: String? {
        switch self {
        case .home(_, let peer): return peer?.name
        case .remote(_, _, _, let n): return n
        case .tailscale(_, _, let n): return n
        }
    }
    /// A home session over the USB cable: the device's CableLink.deviceID.
    var cableDevice: String? { if case .home(_, let peer) = self { return peer?.cableDevice }; return nil }
    /// The session is TLS: every remote one, and every home one with a peer.
    var encrypted: Bool {
        switch self {
        case .home(_, let peer): return peer != nil
        case .remote, .tailscale: return true
        }
    }
}
