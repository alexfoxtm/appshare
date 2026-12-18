import Foundation
import Network
import Security
import StreamProtocol

/// Pairing and remote access on one host (docs/remote-access-plan.md §4.10; pairing at home,
/// docs/home-pairing-plan.md §4.6): the Mac's identity and trust list, Require pairing, the pairing
/// window, the asks at the home door (the cable, the limits), the addresses (Reachability,
/// RouterAddress, AddressList), the remote door (RemoteServer) and kind 18. The coordinator owns
/// one: Sill.app always, SillHost only with --remote or --pairing. Main actor; both doors run on
/// the network queue and read only `trust`, a lock-protected snapshot replaced whole on every
/// change, so nothing there waits on this actor. (The name stays: it owns pairing for both doors.)
///
/// Only the Mac widens exposure: Remote Access, the port, internet access and Require pairing
/// come from HostConfig (the app's settings, the identity store, the CLI's flags), never from a
/// device. A pairing never turns Remote Access on by itself, and a window a device opened by
/// asking never runs the remote door.
///
/// Secrets: the pairing code and the QR secret leave this type only through `onPairingOffer` (the
/// app shows its window, the CLI prints). They are never in the status, a log line, kind 16 or 18,
/// or a TXT record.
///
/// TEST ONLY, on a test host (DoorPolicy.isTestHost): SILL_TEST_PAIRING_TTL=<s> shortens the
/// window, SILL_TEST_NO_ROUTER=1 skips the router query, SILL_TEST_ASK_FROM_THIS_MAC=1 judges an
/// ask from this Mac as one from another device, SILL_TEST_ASK_QUIET=<s> replaces the ask limits'
/// 600 s, and the address list starts with 127.0.0.1.
@MainActor
package final class RemoteAccess {
    /// What the Mac shows to pair a device: the QR link, the typed code, until when, and why.
    package struct PairingOffer: Sendable {
        /// sill://pair?v=1&… (PairLink).
        package let url: String
        /// 6 digits; `groupedCode` shows them as "482 913".
        package let code: String
        package var groupedCode: String { PairingCode.grouped(code) }
        package let expiresAt: Date
        /// A device's name when a device asked (kind 21, or an ask at the home door); nil when
        /// opened on the Mac.
        package let requestedBy: String?
        /// The remote door's port, as devices dial it.
        package let port: Int
        /// This window's offer shown again (a second request while it is open).
        package let again: Bool
        /// A device opened this window by asking at a TLS home door, and it is still the home
        /// door's alone: the app shows it in front without taking the keyboard, and its link
        /// carries no address. False again once the Mac's user opens a window over it.
        package let byDevice: Bool
        package let tailscaleOnly: Bool
        package let tailscaleDeviceName: String?
        package let localNetworkOnly: Bool
        /// Where that device asked from, as the window says it: "on this network", "nearby" (over
        /// peer-to-peer Wi-Fi) or "on this Mac" (test hosts only); nil when opened on the Mac.
        package let askedFrom: String?
        /// This offer answers an ask from this device while the window was already open (the CLI
        /// prints "Pairing: ‹device› asked; code …"); nil otherwise.
        package let askedBy: String?

        /// Also for the app's previews, which draw the pairing window without a host.
        package init(url: String, code: String, expiresAt: Date, requestedBy: String?, port: Int, again: Bool,
                     byDevice: Bool = false, askedFrom: String? = nil, askedBy: String? = nil, tailscaleOnly: Bool = false,
                     tailscaleDeviceName: String? = nil, localNetworkOnly: Bool = false) {
            self.url = url; self.code = code; self.expiresAt = expiresAt; self.requestedBy = requestedBy
            self.port = port; self.again = again
            self.byDevice = byDevice; self.askedFrom = askedFrom; self.askedBy = askedBy
            self.tailscaleOnly = tailscaleOnly
            self.tailscaleDeviceName = tailscaleDeviceName
            self.localNetworkOnly = localNetworkOnly
        }
    }

    package let identity: HostIdentity?
    /// Why there is no identity (the keychain failed); remote access, and a TLS home door, are
    /// then unavailable.
    package private(set) var identityProblem: String?
    /// Where the key lives, as the home door's unavailable line names it: "in the keychain" (the
    /// app), "in memory", "in the test directory …".
    package let keyPlace: String
    private let store: IdentityStore?
    package private(set) var fileFolder: String?
    package var defaultFileFolder: String { HostFileStore.defaultPath }
    var onFilesChanged: ((_ fingerprint: Data?, _ invalidateLegacyGrant: Bool) -> Void)?
    var canChangeFileFolder: (() -> Bool)?

    package func setFileFolder(_ path: String) -> String? {
        if path == fileFolder, HostFileStore.validate(path) { return nil }
        guard canChangeFileFolder?() != false else { return "Wait for the current file to finish or cancel it before changing the folder." }
        guard let store, HostFileStore.validate(path) else { return "Choose a writable folder outside system and Library folders." }
        do { try store.saveFileFolder(path) } catch { return "AppShare couldn’t save the destination." }
        let hadValidFolder = fileFolder.map { HostFileStore.validate($0) } == true
        if let fileFolder { HostFileStore.sweep(fileFolder) }
        fileFolder = path
        // Legacy offers already on the main queue take their destination when the receiver admits them.
        onFilesChanged?(nil, !hadValidFolder)
        HostFileStore.sweep(path)
        return nil
    }

    /// Whether the chosen folder can still take a file: it may have been deleted, unmounted or
    /// made read-only since it was chosen. Received Files shows this; every upload grant is
    /// checked against the folder again anyway.
    package func fileFolderUsable() -> Bool {
        guard let fileFolder else { return true }
        return HostFileStore.validate(fileFolder)
    }

    package func allowFiles(_ allowed: Bool, device: PairedDeviceSummary) -> String? {
        guard let store, let index = paired.firstIndex(where: {
            $0.fingerprint == device.id && Date(timeIntervalSince1970: $0.pairedAt) == device.pairedAt
        }) else { return "The pairing changed. Select the current device." }
        if allowed, fileFolder.map({ HostFileStore.validate($0) }) != true {
            return "Choose a writable destination in Received Files first."
        }
        guard let saved = try? store.readPaired(), saved == paired else {
            return "AppShare couldn’t save this permission."
        }
        var next = paired
        next[index].allowFileReceive = allowed
        do { try store.savePaired(next, createIfMissing: false) } catch { return "AppShare couldn’t save this permission." }
        paired = next
        onFilesChanged?(next[index].fingerprintData, true)
        publish()
        return nil
    }

    /// Allow for a phone's microphone, the same way as `allowFiles`: the stored list must still be
    /// this one, the whole list is saved first, and only then does this Mac's list change. Nil when
    /// saved; otherwise why not, and nothing changed. The device stays paired.
    package func allowMicrophone(fingerprint: String) -> String? {
        guard let store else { return "The paired devices store is unavailable." }
        guard let saved = try? store.readPaired(), saved == paired else {
            return "AppShare couldn’t save this permission."
        }
        var next = paired
        guard let problem = MicrophoneGrant.allow(fingerprint, devices: &next, store: store) else {
            paired = next
            publish()
            return nil
        }
        return problem
    }

    private let addressRoutingAllowed: Bool
    private(set) var paired: [PairedDevice] = []

    private var window = PairingWindow()
    private var tailscalePairingTarget: (node: String?, name: String)?
    private var tailscaleOnlyWindow: Bool { tailscalePairingTarget != nil }
    let trust = TrustBox()
    private var remoteAccess = false
    private var remotePort = HostConfig.defaultRemotePort
    private var internetAccess = false
    private var requirePairing = true
    private var addressName: ParsedAddress?
    private var addressNameText = ""

    private weak var server: StreamServer?
    private weak var status: HostStatus?
    private var door: RemoteServer?
    private var tailscaleDoor: (id: UUID, server: RemoteServer)?
    private var tailscaleIngress: UUID?
    private var macName = "Mac"
    private var testHost = false
    /// The home door speaks TLS (Sill.app, SillHost --pairing): its asks and proofs come here, its
    /// TXT record carries `p`, and a window a device opens there is its alone.
    private var homeTLS = false
    /// Why the home door is closed to connections.
    private var homeUnavailable: String?
    private var announcedHomeDoor = false
    private var reachability: Reachability?
    private var reach: Reachability.Snapshot?
    private var router: RouterAddress?
    private var routerInterface: String?
    private var routerState = RemoteStatus.Router.off
    private var listenerState = RemoteStatus.Listener.off
    private var pairingState = RemoteStatus.Pairing.closed
    /// A device whose proof held and that asked for the comparison (PairRequest.compare): its kind
    /// 20 waits here, and its key is not trusted or saved, until both the Mac's person and the
    /// device's accept the six digits for this very connection (`votes`). `id` is made once here
    /// and carried to the window and back with each answer: an answer naming another one (removed
    /// or replaced) changes nothing, and `expiresAt` is the only deadline a yes is judged by.
    private struct PendingComparison {
        let id = UUID()
        let attempt: Door.PairAttempt
        let device: PairedDevice
        let proofM: Data
        let code: String
        let expiresAt: Date
        let asker: PairingWindow.DeviceAsk?
        let reply: @Sendable (PairResult) -> Void
        let answer: Door.DeviceAnswer?
        var votes = PairingComparisonVotes()
    }
    private var comparison: PendingComparison?
    private var comparisonExpiry: Task<Void, Never>?
    /// A typed exchange between the device's first message and its proof: the Mac answered Yb,
    /// but shows no comparison yet. Only a device that can produce proof_D reaches the digits, so
    /// a bare first message cannot put them up or push aside a real device's. Its try was spent
    /// when the challenge went out (PairingWindow.beginCode).
    private struct WaitingCode {
        let attempt: Door.PairAttempt
        let device: PairedDevice
        let proofM: Data
        let code: String
        let asker: PairingWindow.DeviceAsk?
        let reply: @Sendable (PairResult) -> Void
        let answer: Door.DeviceAnswer?
    }
    private var waitingCode: WaitingCode?
    private var codeWaitExpiry: Task<Void, Never>?
    /// How long the Mac waits for its person to compare. The device waits a little longer
    /// (RemoteDialPolicy.comparisonReplyDeadline).
    static let comparisonLifetime: TimeInterval = 60
    private var lastBroadcast: MacInfo?
    /// When each paired device last connected, and how ("through Tailscale", "over the USB
    /// cable"), by its key prefix (`RemoteIdentity.shortName`): display only, for the pane's "last
    /// connected". The app keeps it in its defaults (`restoreSeen`, `onSeen`); trust never rests on it.
    private var lastSeen: [String: (at: Date, route: String)] = [:]
    /// An offer waiting for the door's port and the first address list (at most `offerWait`).
    private var offerPending: (requestedBy: String?, again: Bool, askedBy: String?)?
    private var offerDeadline: Task<Void, Never>?
    private var expiryTask: Task<Void, Never>?
    static let offerWait: TimeInterval = 3

    /// The asks' limits (AskLimits): a monotonic clock, so a clock change moves nothing.
    private var askLimits = AskLimits()
    /// The device whose ask opened the window that is up; nil when the Mac's user opened it.
    private var windowAsk: PairingWindow.DeviceAsk?
    /// When each source address last logged an ask line (one a minute at most).
    private var askLineAt: [String: Double] = [:]
    static let askLineSpacing: Double = 60
    private var pairingRequest: RemoteStatus.PairingRequest?
    /// The key that asked for `pairingRequest`: its pairing, by any path, ends the request.
    private var requestKey: Data?
    private var requestExpiry: Task<Void, Never>?
    private var olderDeviceAt: Date?

    /// The app shows its pairing window; the CLI prints the link and the code.
    package var onPairingOffer: ((PairingOffer) -> Void)?
    /// The CLI: a fresh window after each use or expiry, for the whole run (not after five wrong
    /// codes, and not after Cancel). An expiry is then noticed at the next attempt, which is
    /// answered "expired" before the fresh window opens.
    package var reopensPairing = false
    /// The core's "Pairing window open …" line (the CLI prints its own from `onPairingOffer`).
    package var logsPairingWindows = true
    /// A device's proof held and it shows the comparison's six digits (PairRequest.compare): the
    /// app's pairing window shows them with Trust and Don’t Trust from the status; the CLI prints
    /// them here and takes its person's y or n (`answerComparison`). Device name, digits.
    package var onComparison: ((_ device: String, _ code: String) -> Void)?
    /// Whether a window the Mac's user opens runs the remote door and lets it take proofs, on a
    /// TLS home door: Sill.app (true), the CLI only with --remote. On a plain home door every
    /// window does, as the plain door takes no proof.
    package var userWindowsOpenRemoteDoor = true
    /// A paired device's session started (its key prefix, when, its route label): the app saves it
    /// for the next launch's "last connected".
    package var onSeen: ((_ keyPrefix: String, _ at: Date, _ route: String) -> Void)?
    /// A device paired by itself over the USB cable (its paired name and fingerprint): the app's
    /// notice. The core prints the line.
    package var onCablePaired: ((_ name: String, _ fingerprint: String) -> Void)?
    /// The sessions a change cuts off (Remove, Require pairing turned on, Remote Access or internet
    /// access turned off), named as `closeSessions` names them: the coordinator marks them revoked at
    /// once, on the main actor as the change is decided (security scan finding 10, the review of
    /// PR #254). Its messages still waiting for the main actor, read off the network while this Mac
    /// saved the change (the keychain's write), then land nothing either: the server's own mark, as it
    /// says goodbye, reaches the coordinator only behind them. A session admitted meanwhile, not yet
    /// registered there, is cut off as it registers (`stillServes`).
    var onCutOff: (((ClientRoute) -> Bool) -> Void)?
    /// A paired device was removed or replaced by a new pairing (its fingerprint bytes).
    var onPairingInvalidated: ((Data) -> Void)?

    /// TEST ONLY: the file store's directory, where a test hook may leave the current pairing link
    /// and code; nil for every other store.
    package var testDirectory: URL? { store?.testDirectory }

    /// The paired devices' key prefixes (what the app's "last connected" records are keyed by).
    package var pairedPrefixes: [String] { paired.compactMap { $0.fingerprintData.map(RemoteIdentity.shortName) } }

    /// Loads (or creates) the identity and the trust list from `store`. A failure leaves the host
    /// without an identity: no TXT tag, no kind 18, no remote door, no TLS home door;
    /// `identityProblem` says why. That includes a trust list that cannot be read: kept with an
    /// empty list, the store would save the next pairing over it and every earlier pairing would be
    /// gone.
    package convenience init(store: IdentityStore, addressRoutingAllowed: Bool = true) {
        self.init(store: store, loaded: HostIdentityStartup.load(store, readRequirePairing: false),
                  addressRoutingAllowed: addressRoutingAllowed)
    }

    package let launchRequirePairing: Bool

    package init(store: IdentityStore, loaded: HostIdentityStartup.IdentityLoad, addressRoutingAllowed: Bool) {
        self.addressRoutingAllowed = addressRoutingAllowed
        keyPlace = store is KeychainIdentityStore ? "in the keychain" : store.summary
        switch loaded {
        case .success(let value):
            identity = value.identity
            paired = value.paired
            launchRequirePairing = value.requirePairing
            self.store = store
            do { fileFolder = try store.loadFileFolder() ?? HostFileStore.defaultPath } catch { fileFolder = nil }
            if paired.contains(where: { $0.allowFileReceive == true }), let fileFolder { HostFileStore.sweep(fileFolder) }
        case .failure(let error):
            identity = nil
            identityProblem = String(describing: error)
            launchRequirePairing = true
            self.store = nil
        }
    }

    package func reportIdentityProblem(_ error: any Error) {
        guard identity == nil else { return }
        let reason = String(describing: error)
        identityProblem = reason
        homeUnavailable = "AppShare couldn’t use its key \(keyPlace) (\(reason))"
        publish()
    }

    /// Called by the coordinator's init, before the server starts: the TXT record (the tag, and
    /// `p` on a TLS home door, from `requirePairing`) goes into the first registration.
    func attach(server: StreamServer, status: HostStatus, macName: String, requirePairing: Bool) {
        self.server = server
        self.status = status
        self.macName = SafeText.label(macName).isEmpty ? "Mac" : SafeText.label(macName)
        testHost = server.isTestHost
        homeTLS = server.homeTLS
        if case .closed(let why) = server.homeMode { homeUnavailable = why }
        self.requirePairing = requirePairing
        askLimits = AskLimits(seconds: AskLimits.testSeconds(testHost: testHost, environment: ProcessInfo.processInfo.environment))
        guard let identity else { publish(); return }
        let tls = homeTLS, box = trust
        server.txtRecord = {
            identity.txtRecord(homeDoor: tls ? HomeDoorTXT.value(requirePairing: box.snapshot.requirePairing) : nil)
        }
        let judgeHere: (Door.PairAttempt, @escaping @Sendable (PairResult) -> Void) -> Void = { [weak self] attempt, reply in
            Task { @MainActor in
                guard let self else { reply(PairResult(ok: false, reason: PairResult.closed)); return }
                if let result = self.judge(attempt, reply: reply) { reply(result) }
            }
        }
        if addressRoutingAllowed {
            let door = RemoteServer(server: server, identity: identity, trust: trust)
            door.onListener = { [weak self] state in Task { @MainActor in self?.listenerChanged(state) } }
            door.onPairAttempt = judgeHere
            self.door = door
        }
        if let home = server.homeDoor {
            home.onPairAttempt = judgeHere
            home.onOlderSill = { [weak self] in Task { @MainActor in self?.olderDeviceSeen() } }
        }
        publishTrust()
        publish()
    }

    // MARK: Settings (the Mac's own)

    /// Owns an independent loopback listener. Only the generation served by the embedded node
    /// may accept TLS, including connections already waiting at the device gate.
    package func startTailscaleIngress(_ id: UUID, claim: @escaping @Sendable (Int, Int, @escaping @Sendable (String?) -> Void) -> Void,
                                       listener: @escaping (RemoteStatus.Listener) -> Void) -> Bool {
        guard let server, let identity else { return false }
        stopTailscaleIngress()
        let door = RemoteServer(server: server, identity: identity, trust: trust, tailscaleIngress: id)
        door.claimIngress = claim
        door.onListener = { [weak self] state in
            Task { @MainActor in
                guard self?.tailscaleDoor?.id == id else { return }
                listener(state)
            }
        }
        door.onPairAttempt = { [weak self] attempt, reply in
            Task { @MainActor in
                guard let self else { reply(PairResult(ok: false, reason: PairResult.closed)); return }
                if let result = self.judge(attempt, reply: reply) { reply(result) }
            }
        }
        tailscaleDoor = (id, door)
        door.set(wanted: true, port: 0)
        return true
    }

    package func activateTailscaleIngress(_ id: UUID) -> Bool {
        guard tailscaleDoor?.id == id else { return false }
        tailscaleIngress = id
        publishTrust()
        return true
    }

    package func stopTailscaleIngress() {
        guard let door = tailscaleDoor else { return }
        tailscaleDoor = nil
        tailscaleIngress = nil
        // A comparison outlives its consumed QR. A different route can already own
        // the next offer, so stopping Network is never a whole-window cancellation.
        if tailscaleOnlyWindow, window.isOpen {
            window.close(.cancelled)
            windowClosed(.cancelled, reopen: false, stoppingIngress: door.id)
        }
        if let pending = comparison, pending.attempt.tailscaleIngress == door.id {
            answerComparison(accept: false, timedOut: false)
        }
        publishTrust()
        let id = door.id
        onCutOff?({ $0.tailscaleIngress == id })
        door.server.set(wanted: false, port: 0)
        door.server.closeSessions(Goodbye.remoteOff, matching: { _ in true })
    }

    /// The knobs from HostConfig: Remote Access, its port, internet access and Require pairing.
    /// Starts or stops the door, the watcher and the router query, and publishes. Turning Remote
    /// Access off closes an open window the remote door runs for and says goodbye to every remote
    /// session; turning the internet switch off, to those from the internet; turning Require
    /// pairing on, to every home session without a paired key. The first call (at start) prints
    /// the TLS home door's line.
    ///
    /// The internet switch counts only while Remote Access is on: the pane hides it and the menu
    /// says "Off" then, yet a pairing window (the Mac's own, or one a device at home asks for)
    /// runs the door, which admitted internet sources, asked the router and put internet
    /// addresses into the link. The saved setting stays as it is, for when Remote Access is back.
    package func apply(_ config: HostConfig) {
        guard identity != nil else { announceHomeDoor(); publish(); return }
        let wasOn = remoteAccess, wasInternet = internetAccess, wasRequired = requirePairing
        remoteAccess = addressRoutingAllowed && config.remoteAccess
        remotePort = addressRoutingAllowed ? config.remotePort : HostConfig.defaultRemotePort
        internetAccess = remoteAccess && config.internetAccess
        requirePairing = config.requirePairing
        if wasOn, !remoteAccess {
            if let w = window.current, w.forRemote { window.close(.cancelled); windowClosed(.cancelled, reopen: false) }
            print("Remote access off.")
        }
        publishTrust()
        if wasOn, !remoteAccess {
            // Every remote session, those from the internet included: one goodbye each.
            onCutOff?({ $0.isRemote && $0.tailscaleIngress == nil })
            door?.closeSessions(Goodbye.remoteOff, matching: { _ in true },
                                line: { name, endpoint in "Remote access off: disconnecting \(name) at \(endpoint)." })
        } else if wasInternet, !internetAccess {
            onCutOff?({ $0.isRemote && $0.origin == .internet })
            door?.closeSessions(Goodbye.internetOff, matching: { $0.origin == .internet },
                                line: { name, endpoint in "Internet access off: disconnecting \(name) at \(endpoint)." })
        }
        if homeTLS, requirePairing != wasRequired {
            server?.updateService()      // `p` in the TXT record, in place
            if requirePairing {
                // The snapshot already refuses unpaired keys at the next handshake; these are the
                // ones admitted while it was off.
                let pairedKeys = Set(paired.compactMap(\.fingerprintData))
                let unpaired: @Sendable (ClientRoute) -> Bool = {
                    !$0.isRemote && $0.encrypted && !($0.fingerprint.map { pairedKeys.contains($0) } ?? false)
                }
                onCutOff?(unpaired)
                server?.closeSessions(Goodbye.pairingRequired, matching: unpaired,
                                      line: { name, endpoint in "Require pairing: disconnecting \(name) at \(endpoint), which isn’t paired." })
            }
        }
        announceHomeDoor()
        updateDoor()
        updateWatchers()
        publish()
        broadcastIfChanged()
    }

    /// The TLS home door's startup line, once.
    private func announceHomeDoor() {
        guard !announcedHomeDoor else { return }
        announcedHomeDoor = true
        guard homeTLS, homeUnavailable == nil else { return }
        if requirePairing {
            print("Home door: TLS, pairing required (\(paired.count) paired).")
        } else {
            print("Home door: TLS, pairing not required.")
        }
    }

    /// Saves Require pairing with the trust list, off signed by this Mac's key. Nil when saved;
    /// otherwise why not, and the caller keeps it as it was.
    package func saveRequirePairing(_ on: Bool) -> String? {
        guard let store, let identity else { return identityProblem ?? "no identity" }
        guard let record = RequirePairingValue.encode(on, macID: identity.macID, sign: { identity.signRecord($0) }) else {
            print("Require pairing: couldn’t sign it with this Mac’s key \(keyPlace).")
            return "this Mac’s key couldn’t sign it"
        }
        do { try store.saveRequirePairing(record); return nil } catch {
            print("Require pairing: couldn’t save it \(keyPlace) (\(error)).")
            return "\(error)"
        }
    }

    /// The address name setting ("home.example.net" or "home.example.net:17455"), checked by the
    /// address parser; anything it refuses counts as none.
    package func setAddressName(_ text: String) {
        guard addressRoutingAllowed else { return }
        addressNameText = text
        if case .success(let a) = AddressParser.parse(text) { addressName = a } else { addressName = nil }
        publish()
        broadcastIfChanged()
    }

    // MARK: Pairing

    /// Opens a pairing window (5 minutes, one device) and offers it: Pair iPhone or iPad… on the
    /// Mac, the CLI's own window, or kind 21 on a plain home door (`requestedBy`). Opening again
    /// while one is open keeps the same code and offers it again (the app brings its window
    /// forward, the CLI prints the code again); when a device opened that one by asking, it
    /// becomes the remote door's too. The remote door runs while a window it takes proofs for is
    /// open, even with Remote Access off.
    package func openPairing(requestedBy: String?) {
        openPairing(requestedBy: requestedBy, byDevice: nil)
        followRequest(named: requestedBy)
    }

    package func openTailscalePairing(node: String?, name: String) {
        guard tailscaleIngress != nil else { return }
        openPairing(requestedBy: nil, byDevice: nil, tailscale: (node: node, name: name))
    }

    /// The Mac's user opened a window from the menu's "‹device› Wants to Pair" (AppModel's
    /// `showPairingRequest`, `requestedBy` that device): the request now follows that window
    /// ("showing": the item brings it forward, and it ends when the window closes), instead of
    /// lasting its 5 minutes beside a code that may be long gone.
    private func followRequest(named name: String?) {
        guard let name, window.isOpen, let r = pairingRequest, r.name == name, r.reason != "showing" else { return }
        requestExpiry?.cancel()
        pairingRequest = RemoteStatus.PairingRequest(name: r.name, at: r.at, reason: "showing")
        publish()
    }

    /// A device paired (a proof, or the cable): the menu's request that key made is answered.
    private func requestAnswered(by key: Data) {
        guard pairingRequest != nil, requestKey == key else { return }
        requestExpiry?.cancel()
        pairingRequest = nil
        requestKey = nil
        publish()
    }

    /// `byDevice`: a device's ask at a TLS home door (or its kind 21) opens this window; it is the
    /// home door's alone (no remote door, no addresses in its link), and when it closes unused its
    /// asker goes quiet (AskLimits).
    private func openPairing(requestedBy: String?, byDevice: PairingWindow.DeviceAsk?,
                             tailscale: (node: String?, name: String)? = nil) {
        guard identity != nil else { return }
        let tailscaleOnly = tailscale != nil
        if byDevice == nil, window.isOpen, tailscaleOnly != tailscaleOnlyWindow {
            cancelPairing()
        }
        if let w = window.current {
            if let tailscale { tailscalePairingTarget = tailscale }
            // The Mac's user opened a window while one a device opened is up: the same code
            // becomes the remote door's too, and its offer goes out again once the addresses are
            // known, so a device away can pair with it.
            if addressRoutingAllowed, byDevice == nil, homeTLS, userWindowsOpenRemoteDoor, !tailscaleOnly, window.makeRemote() {
                // Now the Mac's user's window as much as the device's (its offer says so too).
                if case .open(let r, let e, let t, let l, _) = pairingState {
                    pairingState = .open(requestedBy: r, expiresAt: e, triesLeft: t, lastWrongFrom: l, byDevice: false)
                }
                publishTrust()
                updateDoor()
                updateWatchers()
                publish()
                broadcastIfChanged()
            }
            makeOffer(requestedBy: w.requestedBy, again: true)
            return
        }
        var secret = [UInt8](repeating: 0, count: tailscaleOnly ? 32 : 16)
        // A code that already paired a device in this run is never offered again (PairingWindow.wasUsed).
        var fresh: String?
        for _ in 0..<16 {
            guard let c = PairingCode.generate() else { break }
            if !window.wasUsed(code: c) { fresh = c; break }
        }
        guard SecRandomCopyBytes(kSecRandomDefault, secret.count, &secret) == errSecSuccess, let code = fresh else {
            print("Pairing could not start: the random source failed.")
            return
        }
        var lifetime = PairingWindow.lifetime
        if testHost, let v = ProcessInfo.processInfo.environment["SILL_TEST_PAIRING_TTL"], let s = Double(v), s > 0 { lifetime = s }
        let now = Date().timeIntervalSince1970
        // On a plain home door every window is the remote door's (the plain door takes no proof);
        // on a TLS one only the Mac user's, when this host lets them be.
        let forRemote = addressRoutingAllowed && !tailscaleOnly && (!homeTLS || (byDevice == nil && userWindowsOpenRemoteDoor))
        tailscalePairingTarget = tailscale
        window.open(secret: Data(secret), code: code, now: now, lifetime: lifetime, requestedBy: requestedBy,
                    byDevice: byDevice, forRemote: forRemote)
        windowAsk = byDevice
        if byDevice != nil { askLimits.opened(now: monotonic()) }
        pairingState = .open(requestedBy: requestedBy, expiresAt: Date(timeIntervalSince1970: now + lifetime),
                             triesLeft: PairingWindow.maxFailures, lastWrongFrom: nil, byDevice: byDevice != nil)
        if logsPairingWindows {
            let span = lifetime >= 60 ? "\(Int(lifetime / 60)) minute\(Int(lifetime / 60) == 1 ? "" : "s")" : "\(Int(lifetime)) s"
            let who = requestedBy.map { "asked by \($0)" + (byDevice.map { " \($0.from)" } ?? "") } ?? "opened on this Mac"
            print("Pairing window open for \(span) (\(who)).")
        }
        if !reopensPairing {
            let until = now + lifetime
            expiryTask?.cancel()
            expiryTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(max(0, until - Date().timeIntervalSince1970)))
                guard let self, !Task.isCancelled else { return }
                if self.window.expireIfDue(now: Date().timeIntervalSince1970) { self.windowClosed(.expired, reopen: false) }
            }
        }
        publishTrust()
        updateDoor()
        updateWatchers()
        publish()
        broadcastIfChanged()
        makeOffer(requestedBy: requestedBy, again: false)
    }

    /// Kind 21 from a device near the Mac (the coordinator checked the route). On a plain home
    /// door, as always: a window for it, or, on the CLI, the open window's code printed again; the
    /// app ignores it while one is open. On a TLS home door it comes only from an unpaired session
    /// (Require pairing off) and goes through the ask rule's steps 1 and 3–6 and the ask limits,
    /// never step 2: a session is no pairing connection.
    func pairingWanted(by device: String, session: (fingerprint: Data, source: String, display: String, from: String, fromThisMac: Bool)?) {
        guard identity != nil else { return }
        guard homeTLS, let s = session else {
            if window.isOpen {
                if reopensPairing { makeOffer(requestedBy: window.current?.requestedBy, again: true) }
                return
            }
            openPairing(requestedBy: device)
            return
        }
        let asker = PairingWindow.DeviceAsk(fingerprint: s.fingerprint, source: s.display, from: s.from)
        _ = decideAsk(name: device, display: s.display, asker: asker, fromThisMac: s.fromThisMac, cable: nil, cableClaimed: false)
    }

    /// The Mac's user closed the pairing window: the code dies with it, and a comparison waiting
    /// there is declined.
    package func cancelPairing() {
        answerComparison(accept: false, timedOut: false)
        if let waiting = waitingCode {
            waitingCode = nil
            codeWaitExpiry?.cancel()
            codeWaitExpiry = nil
            window.abandonCode()
            waiting.reply(PairResult(ok: false, reason: PairResult.closed))
        }
        guard window.isOpen else { return }
        window.close(.cancelled)
        windowClosed(.cancelled, reopen: false)
    }

    package struct LinkedPairings: Equatable {
        package let hostFingerprint: Data
        package let grants: [String: Double]
    }

    /// A removal may rewrite the whole trust list. Confirm that the loaded host still has an
    /// authoritative list, including when there are zero cable grants for this UDID.
    package func linkedPairings(matchingAppleUDID udid: String) -> LinkedPairings? {
        guard let identity, let store, let saved = try? store.readPaired(), saved == paired else { return nil }
        var grants: [String: Double] = [:]
        for device in saved {
            guard let cable = device.cableDevice, CableLink.matchesAppleUDID(udid, cableDevice: cable) else { continue }
            guard grants.updateValue(device.pairedAt, forKey: device.fingerprint) == nil else { return nil }
        }
        return LinkedPairings(hostFingerprint: identity.fingerprint, grants: grants)
    }

    /// Removes a paired device: from the store, then the snapshot (its next handshake fails in the
    /// verify block, at either door), then every session of it, home and remote, gets goodbye
    /// `removed`. Nil when done; otherwise why not, and nothing changed: a removal the store did
    /// not keep (a locked login keychain, its prompt cancelled) would trust the device again at the
    /// next launch while the pane said it could no longer connect, so the device stays listed and
    /// connected until a save succeeds. Removing it also frees its iPhone or iPad for a pairing by
    /// itself over the cable.
    @discardableResult
    package func remove(fingerprint: String) -> String? {
        guard let i = paired.firstIndex(where: { $0.fingerprint == fingerprint }) else { return nil }
        var rest = paired
        let device = rest.remove(at: i)
        do { try store?.savePaired(rest, createIfMissing: false) } catch {
            print("Remote access: \(device.displayName) is still paired: the paired devices could not be saved (\(error)).")
            return "\(error)"
        }
        paired = rest
        if let fp = device.fingerprintData { lastSeen[RemoteIdentity.shortName(fp)] = nil }
        publishTrust()
        publish()
        let fp = device.fingerprintData
        if let fp { onPairingInvalidated?(fp) }
        let removed: @Sendable (ClientRoute) -> Bool = { fp != nil && $0.fingerprint == fp }
        onCutOff?(removed)
        server?.closeSessions(Goodbye.removed, matching: removed, done: { n in
            print("Removed \(device.displayName); closed \(n) connection\(n == 1 ? "" : "s").")
        })
        return nil
    }

    /// Disconnects a paired device's sessions at either door, keeping it paired: Settings ›
    /// Devices' Disconnect. The device is told why and does not reconnect by itself; it may
    /// connect again without pairing. One line names it and how many connections ended.
    package func disconnect(fingerprint: String) {
        guard let device = paired.first(where: { $0.fingerprint == fingerprint }) else { return }
        let key = device.fingerprintData
        let matching: @Sendable (ClientRoute) -> Bool = { key != nil && $0.fingerprint == key }
        onCutOff?(matching)
        let goodbye = Goodbye(reason: Goodbye.disconnected,
                              message: "Disconnected from your Mac. Tap it to connect again.", reconnect: false)
        server?.closeSessions(goodbye, matching: matching, done: { n in
            print("Disconnected \(device.displayName); closed \(n) connection\(n == 1 ? "" : "s").")
        })
    }

    /// Whether this Mac still serves a session admitted with `route`, by its settings and paired devices
    /// now (DoorPolicy.stillServes): false for one a change has cut off since its door admitted it. The
    /// coordinator asks as it registers a session, so one admitted while this Mac decided the change
    /// (behind which its registration waited, out of `onCutOff`'s sight) is cut off before any message of
    /// it lands (security scan finding 10, the review of PR #254).
    func stillServes(_ route: ClientRoute) -> Bool {
        let fp = route.fingerprint
        let t = DoorPolicy.Trust(hasKey: fp != nil, paired: fp.map { key in paired.contains { $0.fingerprintData == key } } ?? false,
                                 requirePairing: requirePairing,
                                 remoteAccess: route.tailscaleIngress.map { $0 == tailscaleIngress } ?? remoteAccess,
                                 internetAccess: internetAccess)
        return DoorPolicy.stillServes(route.isRemote ? .remote : .home, encrypted: route.encrypted,
                                      wasPaired: route.pairedName != nil, origin: route.origin, t)
    }

    /// Renames a paired device (the Mac's own label for it). Nil when saved; otherwise why not, with
    /// the stored name and this Mac's list as they were. It saves the candidate list without
    /// creating a missing one, so a pairing removed meanwhile is never trusted again by a stale row.
    @discardableResult
    package func rename(fingerprint: String, to name: String) -> String? {
        if let problem = paired.renaming(fingerprint, to: name, store: store) {
            print("Remote access: a paired device could not be renamed (\(problem)).")
            return problem
        }
        publishTrust()
        publish()
        return nil
    }

    /// A session of this paired device started, at either door: for the pane's "last connected"
    /// (`route`: "through Tailscale", "over the USB cable", "over Wi‑Fi"…). Over the cable
    /// (`cableDevice`, CableLink.deviceID) a key that has no device yet learns it, once: its
    /// iPhone or iPad then pairs no other key by itself over the cable.
    func sessionStarted(fingerprint: Data, route: String, cableDevice: String? = nil) {
        let prefix = RemoteIdentity.shortName(fingerprint), now = Date()
        lastSeen[prefix] = (now, route)
        if let cableDevice, let i = paired.firstIndex(where: { $0.fingerprintData == fingerprint }), paired[i].cableDevice == nil {
            var next = paired
            next[i].cableDevice = cableDevice
            do {
                try store?.savePaired(next)
                paired = next
            } catch {
                print("Pairing: couldn’t note which iPhone or iPad \(next[i].displayName) runs on (\(error)).")
            }
        }
        publish()
        onSeen?(prefix, now, route)
    }

    /// The app's saved "last connected" records, at launch. A newer one of this run wins.
    package func restoreSeen(_ seen: [String: (at: Date, route: String)]) {
        lastSeen.merge(seen) { mine, _ in mine }
        publish()
    }

    /// Whether this key is on the trust list now.
    func isPaired(_ fingerprint: Data) -> Bool {
        paired.contains { $0.fingerprintData == fingerprint }
    }

    /// Current pairing timestamps keyed by base64url device fingerprint.
    var pairedAtByFingerprint: [String: Double] {
        var map: [String: Double] = [:]
        for device in paired where device.fingerprintData != nil {
            map[device.fingerprint] = device.pairedAt
        }
        return map
    }

    func pairedDevice(for fingerprint: Data) -> PairedDevice? {
        paired.first { $0.fingerprintData == fingerprint }
    }

    /// The home door refused plain Sill messages from one source, again and again (an older Sill;
    /// DoorPolicy.olderSillTry): the menu's item, for 10 minutes.
    private func olderDeviceSeen() {
        olderDeviceAt = Date()
        publish()
    }

    /// Judges one kind 19 (a door hands it over; the reply goes back to it). An ask never reaches
    /// the window, whose unknown methods count as wrong codes: at home the ask rule decides, and
    /// the remote door never gets this far with one (it answers `closed` itself). A proof at the
    /// remote door counts only for a window that door runs for. Nil: the answer waits for the
    /// comparison, and `reply` sends it later (`holdForComparison`).
    private func judge(_ attempt: Door.PairAttempt, reply: @escaping @Sendable (PairResult) -> Void) -> PairResult? {
        guard let identity else { return PairResult(ok: false, reason: PairResult.closed) }
        if attempt.request.method == PairRequest.ask {
            guard attempt.door == .home else { return PairResult(ok: false, reason: PairResult.closed) }
            return ask(attempt, identity)
        }
        if attempt.request.method == PairRequest.cancel {
            if attempt.door == .home { withdraw(asker: attempt.deviceFingerprint, name: Self.displayName(attempt.request), display: attempt.display) }
            return PairResult(ok: false, reason: PairResult.closed)
        }
        if let ingress = attempt.tailscaleIngress {
            guard tailscaleIngress == ingress, tailscaleWindowOpen,
                  attempt.request.method == PairRequest.code || attempt.request.method == PairRequest.qr else {
                return PairResult(ok: false, reason: PairResult.closed)
            }
        } else if window.isOpen, tailscaleOnlyWindow || (attempt.door == .remote && !remoteWindowOpen) {
            return PairResult(ok: false, reason: PairResult.closed)
        }
        // A typed code is six digits: it pairs only with the comparison on both screens. A device that
        // does not ask for it (an older build) is told so, with no try counted.
        if PairingCompareCode.isRequired(method: attempt.request.method), attempt.request.compare != true {
            print("Pairing: \(attempt.display) sent the code without the six-digit comparison; refused (update AppShare on that device).")
            return PairResult(ok: false, reason: PairResult.declined,
                              message: "Update AppShare on this device to pair with the code. Nothing was paired.")
        }
        // The QR's proof is one message, so without the comparison there is only one yes and the
        // one-use secret would be spent on it. Refused before the proof spends the offer.
        if attempt.request.method == PairRequest.qr, attempt.request.compare != true {
            print("Pairing: \(attempt.display) scanned the QR code without the six-digit comparison; refused (update AppShare on that device).")
            return PairResult(ok: false, reason: PairResult.declined,
                              message: "Update AppShare on this device to pair with the QR code. Nothing was paired.")
        }
        let wasOpen = window.isOpen
        let now = Date().timeIntervalSince1970
        // A typed code runs the PAKE: the device's first message (Ya), then the Mac's answer, then
        // the device's proof (in its PairCompareAnswer, judged in deviceAnswered). Its old
        // PBKDF2/HMAC proof, which a relay could grind offline, is not accepted.
        if attempt.request.method == PairRequest.code {
            guard let message = attempt.request.pake.flatMap(Base64URL.decode) else {
                print("Pairing: \(attempt.display) sent the code without the PAKE message; refused (update AppShare on that device).")
                return PairResult(ok: false, reason: PairResult.declined,
                                  message: "Update AppShare on this device to pair with the code. Nothing was paired.")
            }
            // A comparison already waiting for the Mac's person keeps the stage: another
            // exchange would overwrite its status and spend tries behind it.
            if comparison != nil { return PairResult(ok: false, reason: PairResult.busy, retryAfter: 1) }
            switch window.beginCode(message, fpDevice: attempt.deviceFingerprint, fpMac: identity.fingerprint,
                                    source: attempt.source, now: now) {
            case .challenge(let macMessage, let proofM, let code):
                let name = SafeText.label(attempt.request.name)
                let model = attempt.request.model.map { SafeText.label($0) }.flatMap { $0.isEmpty ? nil : $0 }
                let device = PairedDevice(fingerprint: Base64URL.encode(attempt.deviceFingerprint), name: name, model: model,
                                          pairedAt: now, method: attempt.request.method)
                awaitCode(attempt, device: device, proofM: proofM, code: code, pake: macMessage, reply: reply)
                return nil
            case .reject(let left):
                return refused(left: left, attempt: attempt)
            case .busy(let after):
                return PairResult(ok: false, reason: PairResult.busy, retryAfter: (after * 10).rounded(.up) / 10)
            case .closed(let reason):
                return closed(reason, wasOpen: wasOpen)
            }
        }
        let proof = Base64URL.decode(attempt.request.proof) ?? Data()
        let verdict = window.tryProof(method: attempt.request.method, proof: proof, fpDevice: attempt.deviceFingerprint,
                                      fpMac: identity.fingerprint, source: attempt.source, now: now)
        switch verdict {
        case .accept(let proofM):
            let name = SafeText.label(attempt.request.name)
            let model = attempt.request.model.map { SafeText.label($0) }.flatMap { $0.isEmpty ? nil : $0 }
            let device = PairedDevice(fingerprint: Base64URL.encode(attempt.deviceFingerprint), name: name, model: model,
                                      pairedAt: now, method: attempt.request.method)
            if attempt.request.compare == true {
                holdForComparison(attempt, device: device, proofM: proofM, code: PairingCompareCode.code(macProof: proofM),
                                  reply: reply)
                return nil
            }
            return grant(device, attempt: attempt, proofM: proofM, identity: identity, compared: false)
        case .reject(let left):
            return refused(left: left, attempt: attempt)
        case .busy(let after):
            return PairResult(ok: false, reason: PairResult.busy, retryAfter: (after * 10).rounded(.up) / 10)
        case .closed(let reason):
            return closed(reason, wasOpen: wasOpen)
        }
    }

    /// A wrong proof: one of the window's five spent, the rest still shown.
    private func refused(left: Int, attempt: Door.PairAttempt) -> PairResult {
        print("Pairing: a wrong code from \(attempt.display) (\(left) tr\(left == 1 ? "y" : "ies") left).")
        if case .open(_, _, _, _, let byDevice) = pairingState, let w = window.current {
            pairingState = .open(requestedBy: w.requestedBy, expiresAt: Date(timeIntervalSince1970: w.expiresAt),
                                 triesLeft: left, lastWrongFrom: attempt.display, byDevice: byDevice)
        }
        publish()
        return PairResult(ok: false, reason: PairResult.code, triesLeft: left)
    }

    /// A proof after its window ended: stopped, expired, used or cancelled.
    private func closed(_ reason: PairingWindow.CloseReason, wasOpen: Bool) -> PairResult {
        if wasOpen && reason == .stopped {
            print("Pairing stopped after \(PairingWindow.maxFailures) wrong codes.")
            windowClosed(.stopped, reopen: true)
        } else if wasOpen && reason == .expired {
            windowClosed(.expired, reopen: true)
        }
        return PairResult(ok: false, reason: PairingWindow.closedReason(reason, stoppedByThisProof: wasOpen))
    }

    /// Trusts a device whose proof held: saved, on the trust list, named in the window. `compared`:
    /// its person and the Mac's both accepted the six digits (the window closed when the proof
    /// held). Otherwise the device did not ask to compare and the window closes now, as it always did.
    private func grant(_ device: PairedDevice, attempt: Door.PairAttempt, proofM: Data, identity: HostIdentity,
                       compared: Bool) -> PairResult {
        do {
            paired = try PairedDevice.savingReplacement(device, in: paired, store: store)
        } catch {
            print("Pairing: the paired devices could not be saved.")
            if compared {
                pairingState = .closed
                comparisonEnded()
            } else {
                windowClosed(.withdrawn, reopen: true)
            }
            return PairResult(ok: false, reason: PairResult.openOnMac)
        }
        publishTrust()
        onPairingInvalidated?(attempt.deviceFingerprint)
        print("Paired \(device.displayName) (key \(RemoteIdentity.shortName(attempt.deviceFingerprint))…) from \(attempt.display), "
              + "with \(attempt.request.method == PairRequest.qr ? "the QR code" : "the code")\(compared ? ", the six digits accepted on this Mac" : "").")
        pairingState = .paired(device.displayName)
        requestAnswered(by: attempt.deviceFingerprint)
        if compared {
            comparisonEnded()
        } else {
            windowClosed(.used, reopen: true)
        }
        return PairResult(ok: true, proof: Base64URL.encode(proofM), macID: identity.macID, name: macName,
                          recognitionKey: Base64URL.encode(identity.recognitionKey), compared: compared ? true : nil)
    }

    // MARK: The comparison

    /// The first half of a typed exchange held: Yb goes to the device (never proof_M, which would
    /// let an attacker who chose its first message as a multiple of a guessed generator test that
    /// guess offline), but no comparison is shown and nothing is trusted. The digits appear only
    /// when the device's proof arrives (`codeProofAnswered`), the step a wrong code costs a try at.
    /// One exchange at a time.
    private func awaitCode(_ attempt: Door.PairAttempt, device: PairedDevice, proofM: Data, code: String,
                           pake: Data, reply: @escaping @Sendable (PairResult) -> Void) {
        if let old = waitingCode {
            waitingCode = nil
            old.reply(PairResult(ok: false, reason: PairResult.closed))
        }
        let answer = attempt.deviceAnswer
        waitingCode = WaitingCode(attempt: attempt, device: device, proofM: proofM, code: code,
                                  asker: windowAsk, reply: reply, answer: answer)
        showTriesLeft()
        reply(PairResult(ok: false, reason: PairResult.pake,
                         message: "Update AppShare on this device to finish pairing with the code.",
                         pake: Base64URL.encode(pake)))
        codeWaitExpiry?.cancel()
        codeWaitExpiry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.comparisonLifetime))
            guard !Task.isCancelled else { return }
            self?.codeWaitTimedOut()
        }
        answer?.listen { [weak self] response in
            Task { @MainActor in self?.codeProofAnswered(answer, response: response) }
        }
    }

    /// The device's second message: its proof_D on Codes Match, or Don't Match (the connection
    /// closed). Judged by the window; only a proof that holds puts the six digits on the Mac.
    private func codeProofAnswered(_ answer: Door.DeviceAnswer?, response: PairCompareAnswer?) {
        guard let waiting = waitingCode, waiting.answer === answer else { return }
        waitingCode = nil
        codeWaitExpiry?.cancel()
        codeWaitExpiry = nil
        guard response?.accepted == true, let text = response?.proof, let proof = Base64URL.decode(text) else {
            // Don't Match, or no answer at all: the try was spent at the start, nothing is trusted.
            window.abandonCode()
            waiting.reply(PairResult(ok: false, reason: PairResult.declined))
            codeAttemptEnded()
            return
        }
        let now = Date().timeIntervalSince1970
        let verdict = window.finishCode(proof, fpDevice: waiting.attempt.deviceFingerprint,
                                        fpMac: identity?.fingerprint ?? Data(), source: waiting.attempt.source, now: now)
        switch verdict {
        case .accept(_):
            revealCodeComparison(waiting)
        case .reject(let left):
            waiting.reply(PairResult(ok: false, reason: PairResult.code, triesLeft: left))
            showTriesLeft()
        case .busy(let after):
            waiting.reply(PairResult(ok: false, reason: PairResult.busy, retryAfter: (after * 10).rounded(.up) / 10))
            showTriesLeft()
        case .closed(let reason):
            // The window is already closed: run the same cleanup as the QR path (the asker quieted,
            // the door off, the status set). The try this proof spent stays spent.
            waiting.reply(closed(reason, wasOpen: true))
        }
    }

    /// The wait for the device's proof took too long (or its connection never answered): drop it.
    /// What the challenge spent stays spent.
    private func codeWaitTimedOut() {
        guard let waiting = waitingCode else { return }
        waitingCode = nil
        codeWaitExpiry = nil
        window.abandonCode()
        waiting.reply(PairResult(ok: false, reason: PairResult.closed))
        codeAttemptEnded()
    }

    /// After a typed exchange ended without a comparison: the status, and the window's close.
    private func codeAttemptEnded() {
        guard !window.isOpen else { showTriesLeft(); return }
        let reason = window.closeReason ?? .stopped
        switch reason {
        case .stopped: pairingState = .stopped
        case .expired: pairingState = .expired
        case .used: break
        default: pairingState = .closed
        }
        windowClosed(reason, reopen: true)
    }

    /// The device's proof held: now the six digits go up, for the Mac's person, with the device's
    /// vote already yes. Nothing is saved or trusted until both accept, at most
    /// `comparisonLifetime`.
    private func revealCodeComparison(_ waiting: WaitingCode) {
        let expiresAt = Date().addingTimeInterval(Self.comparisonLifetime)
        var pending = PendingComparison(attempt: waiting.attempt, device: waiting.device, proofM: waiting.proofM,
                                        code: waiting.code, expiresAt: expiresAt, asker: waiting.asker,
                                        reply: waiting.reply, answer: waiting.answer)
        pending.votes.device = true
        comparison = pending
        pairingState = .comparing(device: waiting.device.displayName, code: waiting.code, expiresAt: expiresAt, trusted: false,
                                  requestID: pending.id)
        print("Pairing: \(waiting.device.displayName) at \(waiting.attempt.display) proved the code; waiting for the six digits to be accepted on this Mac and on the device.")
        onComparison?(waiting.device.displayName, waiting.code)
        requestAnswered(by: waiting.attempt.deviceFingerprint)
        // The proof closed the window as used: run the cleanup the QR path runs, so the door stops
        // when Remote Access is off and the window's ask, target and expiry are cleared.
        windowClosed(.used, reopen: false)
        comparisonExpiry?.cancel()
        comparisonExpiry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.comparisonLifetime))
            guard !Task.isCancelled else { return }
            self?.answerComparison(accept: false, timedOut: true)
            self?.showTriesLeft()
        }
        settleComparison(timedOut: false)
    }

    /// The QR's single proof held and the device shows the six digits: kind 20 waits for both
    /// people, at most `comparisonLifetime`, and the window closes now, as it always did. One at
    /// a time: a second one ends the first, declined.
    private func holdForComparison(_ attempt: Door.PairAttempt, device: PairedDevice, proofM: Data, code: String,
                                   reply: @escaping @Sendable (PairResult) -> Void) {
        answerComparison(accept: false, timedOut: false)
        let asker = windowAsk
        let expiresAt = Date().addingTimeInterval(Self.comparisonLifetime)
        let answer = attempt.deviceAnswer
        let pending = PendingComparison(attempt: attempt, device: device, proofM: proofM, code: code, expiresAt: expiresAt,
                                        asker: asker, reply: reply, answer: answer)
        comparison = pending
        pairingState = .comparing(device: device.displayName, code: code, expiresAt: expiresAt, trusted: false,
                                  requestID: pending.id)
        print("Pairing: \(device.displayName) at \(attempt.display) proved the code; waiting for the six digits to be accepted on this Mac and on the device.")
        onComparison?(device.displayName, code)
        requestAnswered(by: attempt.deviceFingerprint)
        windowClosed(.used, reopen: false)
        comparisonExpiry?.cancel()
        comparisonExpiry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.comparisonLifetime))
            guard !Task.isCancelled else { return }
            self?.answerComparison(accept: false, timedOut: true)
            self?.showTriesLeft()
        }
        answer?.listen { [weak self] response in
            Task { @MainActor in self?.deviceAnswered(answer, response: response) }
        }
    }

    /// The Mac's person answered the comparison (the pairing window's Trust or Don’t Trust, or its
    /// close) for the request it rendered: `id` is that request's own. Trust is one of the two
    /// answers the grant needs; anything else sends `declined`, saves nothing, and keeps a
    /// device-opened window's asker quiet as a Cancel would. An answer for a request that is gone
    /// or was replaced changes no vote, and a yes after its original deadline is no yes.
    package func answerComparison(id: UUID, accept: Bool) {
        guard let pending = comparison,
              let vote = PairingComparisonVotes.macVote(accept: accept, requestID: id, currentRequestID: pending.id,
                                                        expiresAt: pending.expiresAt, now: Date()) else { return }
        // A comparison now appears only after the code's try was spent, so its window is
        // already closed; a stray open one is still ended by Don't Trust.
        if !vote, window.isOpen {
            window.close(.cancelled)
            windowClosed(.cancelled, reopen: false)
        }
        answerComparison(accept: vote, timedOut: false)
    }

    /// The command line's typed answer: it names no rendered request (its prompt prints the one
    /// waiting), so it answers the live comparison. The app's window names its own.
    package func answerComparison(accept: Bool) {
        guard let pending = comparison else { return }
        answerComparison(id: pending.id, accept: accept)
    }

    private func answerComparison(accept: Bool, timedOut: Bool) {
        guard var pending = comparison else { return }
        pending.votes.mac = accept && !timedOut && Date() < pending.expiresAt
        comparison = pending
        settleComparison(timedOut: timedOut)
    }

    /// The QR device's answer to the six digits: Codes Match, or Don't Match (the connection
    /// closed). A typed code's answer is judged in `codeProofAnswered`. Ignored unless it belongs
    /// to the comparison waiting now.
    private func deviceAnswered(_ answer: Door.DeviceAnswer?, response: PairCompareAnswer?) {
        guard var pending = comparison, let answer, pending.answer === answer,
              pending.attempt.request.method != PairRequest.code else { return }
        pending.votes.device = response?.accepted == true
        comparison = pending
        settleComparison(timedOut: false)
    }

    /// The window's status back after a comparison that did not spend the code.
    private func showTriesLeft() {
        guard let w = window.current else { return }
        pairingState = .open(requestedBy: w.requestedBy, expiresAt: Date(timeIntervalSince1970: w.expiresAt),
                             triesLeft: window.triesLeft, lastWrongFrom: w.lastWrongFrom, byDevice: w.byDevice != nil)
        publish()
    }

    /// Grants once both people accepted; ends with nothing saved once either did not; otherwise
    /// keeps waiting (the status shows whether the Mac's person already chose Trust).
    private func settleComparison(timedOut: Bool) {
        guard let pending = comparison else { return }
        switch pending.votes.outcome {
        case .waiting:
            pairingState = .comparing(device: pending.device.displayName, code: pending.code, expiresAt: pending.expiresAt,
                                      trusted: pending.votes.mac == true, requestID: pending.id)
            if pending.votes.mac == true {
                print("Pairing: the six digits were accepted on this Mac; waiting for \(pending.device.displayName) to accept them too.")
            }
            publish()
        case .trust:
            comparison = nil
            comparisonExpiry?.cancel()
            comparisonExpiry = nil
            if let ingress = pending.attempt.tailscaleIngress,
               ingress != tailscaleIngress || ingress != tailscaleDoor?.id {
                decline(pending, expired: false, byDevice: false)
            } else if let identity, Date() < pending.expiresAt {
                pending.reply(grant(pending.device, attempt: pending.attempt, proofM: pending.proofM, identity: identity, compared: true))
            } else {
                decline(pending, expired: true, byDevice: false)
            }
        case .decline:
            comparison = nil
            comparisonExpiry?.cancel()
            comparisonExpiry = nil
            let expired = timedOut || Date() >= pending.expiresAt
            decline(pending, expired: expired, byDevice: !expired && pending.votes.device == false)
        }
    }

    private func decline(_ pending: PendingComparison, expired: Bool, byDevice: Bool) {
        let why = expired ? "the six digits were not accepted in time"
            : byDevice ? "the six digits were declined on the device" : "the six digits were declined on this Mac"
        print("Pairing: \(pending.device.displayName) was not paired: \(why).")
        if !expired, !byDevice, let asker = pending.asker {
            askLimits.closedUnused(fingerprint: asker.fingerprint, source: asker.source, now: monotonic())
        }
        pairingState = expired ? .expired : .closed
        comparisonEnded()
        pending.reply(PairResult(ok: false, reason: PairResult.declined,
                                 message: expired ? "The Mac didn’t confirm the code in time. Nothing was paired. Try again."
                                                  : "The code wasn’t confirmed on the Mac. Nothing was paired."))
    }

    /// After a comparison ended either way: the status, and the CLI's fresh window.
    private func comparisonEnded() {
        if window.isOpen { showTriesLeft() } else { publish() }
        broadcastIfChanged()
        if reopensPairing, !window.isOpen { openPairing(requestedBy: nil) }
    }

    /// Kind 19 "cancel" at the home door: the device no longer needs the code its ask put up. The
    /// window closes, withdrawn (its asker is not kept quiet), only when this very key's ask opened
    /// it and it is still the home door's alone: a window the Mac's user opened, or opened over it,
    /// stays theirs. Whatever happened, the answer is `closed` (the caller's).
    private func withdraw(asker: Data, name: String, display: String) {
        guard let w = window.current, !w.forRemote, windowAsk?.fingerprint == asker else { return }
        window.close(.withdrawn)
        print("Pairing: \(name) at \(display) no longer needs its code; the window closed.")
        windowClosed(.withdrawn, reopen: true)
    }

    // MARK: The ask (docs/home-pairing-plan.md §4.2, §4.6)

    /// An ask at the home door: "pair me, now if you can, else show me your code".
    private func ask(_ a: Door.PairAttempt, _ identity: HostIdentity) -> PairResult {
        let name = Self.displayName(a.request)
        let from = a.origin == .direct ? "nearby" : (a.fromThisMac || a.origin == .loopback ? "on this Mac" : "on this network")
        let asker = PairingWindow.DeviceAsk(fingerprint: a.deviceFingerprint, source: a.display, from: from)
        let verdict = decideAsk(name: name, display: a.display, asker: asker, fromThisMac: a.fromThisMac,
                                cable: a.cable, cableClaimed: a.request.cable == true)
        guard verdict == .pairNow, let cable = a.cable else {
            return PairResult(ok: false, reason: DoorPolicy.reason(verdict))
        }
        return pairOverCable(a, cable, identity)
    }

    /// The ask rule for one ask (or a kind 21 from an unpaired session: no cable), its line, and
    /// what it does: a window opened for it, the open one's code printed again on the CLI, the
    /// menu's request. Returns the rule's verdict; `pairNow` is the caller's to carry out.
    private func decideAsk(name: String, display: String, asker: PairingWindow.DeviceAsk, fromThisMac: Bool,
                           cable: CableLink.Ancestry?, cableClaimed: Bool) -> DoorPolicy.Ask {
        let now = monotonic()
        let deviceID = cable?.serial.map(CableLink.deviceID)
        let fingerprint = Base64URL.encode(asker.fingerprint)
        let otherKey = deviceID.map { id in
            DoorPolicy.otherKeyOfDevice(id, fingerprint: fingerprint, paired: paired.map { ($0.fingerprint, $0.cableDevice) })
        } ?? false
        // An ask from this Mac itself never opens a window or lights the menu (step 4), except on a
        // test host that says to judge it as another device's.
        let asDevice = DoorPolicy.testAsksAsDevice(testHost: testHost, environment: ProcessInfo.processInfo.environment)
        let thisMac = fromThisMac && !asDevice
        let quietSince = askLimits.quietSince(fingerprint: asker.fingerprint, source: asker.source, now: now)
        let verdict = DoorPolicy.ask(unlocked: SessionLock.shared.unlocked, cableSeen: cable != nil,
                                     cableClaimed: cableClaimed, otherKeyOfDevice: otherKey, windowOpen: window.isOpen,
                                     fromThisMac: thisMac, quiet: quietSince != nil,
                                     recentDeviceWindows: askLimits.recentWindows(now: now))
        if tailscaleOnlyWindow, verdict == .shown(opened: false) { return .openOnMac("limit") }
        logAsk(verdict, name: name, display: display, source: asker.source, now: now, cable: cable,
               otherKey: otherKey, cableClaimed: cableClaimed, quietSince: quietSince)
        switch verdict {
        case .pairNow:
            break
        case .shown(opened: true):
            openPairing(requestedBy: name, byDevice: asker)
        case .shown(opened: false):
            if reopensPairing { makeOffer(requestedBy: window.current?.requestedBy, again: true, askedBy: name) }
        case .openOnMac, .locked:
            break
        }
        if let reason = DoorPolicy.menuRequest(verdict, fromThisMac: thisMac) { request(name: name, reason: reason, key: asker.fingerprint) }
        return verdict
    }

    /// Paired by itself over the USB cable: saved first (a save that fails answers `openOnMac` and
    /// says why), then the snapshot, the line, the app's notice, and kind 20 ok with `method`
    /// "cable". A key already on the list gets the same ok with no line and no notice, and nothing
    /// saved but its device if it had none: a device that lost its saved Macs asks once more, and
    /// an app asking in a loop shows nothing.
    private func pairOverCable(_ a: Door.PairAttempt, _ cable: CableLink.Ancestry, _ identity: HostIdentity) -> PairResult {
        let ok = PairResult(ok: true, macID: identity.macID, name: macName, recognitionKey: Base64URL.encode(identity.recognitionKey),
                            method: PairResult.cable)
        let fingerprint = Base64URL.encode(a.deviceFingerprint)
        let deviceID = cable.serial.map(CableLink.deviceID)
        // Paired (again): a window this very key's ask opened earlier (over Wi-Fi, say) has no one
        // to show its code to now, so it goes, withdrawn, neither staying up for its 5 minutes nor
        // quieting anyone; and the menu's request that key made (the Mac was locked, say) is
        // answered. Not after a save that failed: nothing was paired then.
        let pairedNow = { [self] in
            closeWindowOpened(by: a.deviceFingerprint)
            requestAnswered(by: a.deviceFingerprint)
        }
        if let i = paired.firstIndex(where: { $0.fingerprint == fingerprint }) {
            if paired[i].cableDevice == nil, let deviceID {
                var next = paired
                next[i].cableDevice = deviceID
                if (try? store?.savePaired(next)) != nil { paired = next }
            }
            pairedNow()
            return ok
        }
        let model = a.request.model.map { SafeText.label($0) }.flatMap { $0.isEmpty ? nil : $0 }
        let device = PairedDevice(fingerprint: fingerprint, name: SafeText.label(a.request.name), model: model,
                                  pairedAt: Date().timeIntervalSince1970, method: PairResult.cable, cableDevice: deviceID)
        var next = paired
        next.append(device)
        do { try store?.savePaired(next) } catch {
            print("Cable pairing: \(device.displayName) at \(a.display) not paired: the paired devices could not be saved (\(error)).")
            return PairResult(ok: false, reason: PairResult.openOnMac)
        }
        paired = next
        publishTrust()
        publish()
        print("Paired \(device.displayName) (key \(RemoteIdentity.shortName(a.deviceFingerprint))…) over the USB cable (\(a.display)).")
        pairedNow()
        onCablePaired?(device.displayName, fingerprint)
        return ok
    }

    /// A device paired over the cable: the window its own ask opened, if it is still up and the home
    /// door's alone, closes withdrawn (no line: the pairing's own says it all).
    private func closeWindowOpened(by key: Data) {
        guard let w = window.current, !w.forRemote, windowAsk?.fingerprint == key else { return }
        window.close(.withdrawn)
        windowClosed(.withdrawn, reopen: true)
    }

    /// One line per ask (§4.11), at most one a minute per source address: a stranger asking in a
    /// loop would otherwise fill the log. Nothing for a pairing (its own line says so).
    private func logAsk(_ verdict: DoorPolicy.Ask, name: String, display: String, source: String, now: Double,
                        cable: CableLink.Ancestry?, otherKey: Bool, cableClaimed: Bool, quietSince: Double?) {
        if verdict == .pairNow { return }
        if let last = askLineAt[source], now - last < Self.askLineSpacing { return }
        askLineAt = askLineAt.filter { now - $0.value < Self.askLineSpacing }
        askLineAt[source] = now
        let outcome: String
        switch verdict {
        case .pairNow: return
        case .shown(opened: true): outcome = "showing the code"
        case .shown(opened: false): outcome = "the code is already showing"
        case .locked: outcome = "not shown (this Mac is locked)"
        case .openOnMac(let why):
            switch why {
            case "this Mac": outcome = "not shown (it asked from this Mac)"
            case "quiet": outcome = "not shown (its last window was closed \(Self.ago(now - (quietSince ?? now))))"
            default: outcome = "not shown (\(askLimits.recentWindows(now: now)) windows in \(Self.span(askLimits.spanSeconds)))"
            }
        }
        if verdict != .locked, let cable {
            let product = cable.productName ?? "device"
            let why = otherKey ? "another key of this \(product) is paired" : (cableClaimed ? "it couldn’t be paired by itself" : "it didn’t find the cable on its side")
            print("Cable pairing: \(name) at \(display) not paired by itself (\(why)); \(outcome).")
        } else {
            print("Pairing: \(name) at \(display) asked to pair; \(outcome).")
        }
    }

    /// "less than a minute ago", "1 minute ago", "3 minutes ago".
    private static func ago(_ seconds: Double) -> String {
        let m = Int(seconds / 60)
        return m < 1 ? "less than a minute ago" : "\(m) minute\(m == 1 ? "" : "s") ago"
    }

    /// "10 minutes", or "5 s" for a test host's short span.
    private static func span(_ seconds: Double) -> String {
        seconds >= 60 ? "\(Int(seconds / 60)) minute\(Int(seconds / 60) == 1 ? "" : "s")" : "\(Int(seconds)) s"
    }

    /// "iPad (iPad14,1)": the asking device's own name and model, cleaned, as a paired one is shown.
    private static func displayName(_ r: PairRequest) -> String {
        let model = r.model.map { SafeText.label($0) }.flatMap { $0.isEmpty ? nil : $0 }
        return PairedDevice(fingerprint: "", name: SafeText.label(r.name), model: model, pairedAt: 0, method: "").displayName
    }

    /// The menu's "‹device› Wants to Pair" for 5 minutes (a "showing" one also ends with its window,
    /// and any ends once `key`, the device that asked, pairs).
    private func request(name: String, reason: String, key: Data) {
        let r = RemoteStatus.PairingRequest(name: name, at: Date(), reason: reason)
        pairingRequest = r
        requestKey = key
        publish()
        requestExpiry?.cancel()
        requestExpiry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(RemoteStatus.PairingRequest.shownFor))
            guard let self, !Task.isCancelled, self.pairingRequest == r else { return }
            self.pairingRequest = nil
            self.requestKey = nil
            self.publish()
        }
    }

    /// Seconds on a clock that never jumps and runs through sleep: the ask limits' and the ask
    /// lines' clock.
    private func monotonic() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000
    }

    /// After a window closed: the ask limits (a device-opened window cancelled on the Mac or stopped
    /// quiets its asker; one that ran out or was withdrawn does not), the snapshot, the door (it
    /// stops if Remote Access is off), the status. The CLI then opens a fresh one after a use, an
    /// expiry or a withdrawal.
    private func windowClosed(_ reason: PairingWindow.CloseReason, reopen: Bool, stoppingIngress: UUID? = nil) {
        expiryTask?.cancel()
        expiryTask = nil
        offerPending = nil
        tailscalePairingTarget = nil
        if let waiting = waitingCode,
           stoppingIngress == nil || waiting.attempt.tailscaleIngress == stoppingIngress {
            waitingCode = nil
            codeWaitExpiry?.cancel()
            codeWaitExpiry = nil
            waiting.reply(PairResult(ok: false, reason: PairingWindow.closedReason(reason, stoppedByThisProof: false)))
        }
        if let asker = windowAsk, AskLimits.quiets(reason) {
            askLimits.closedUnused(fingerprint: asker.fingerprint, source: asker.source, now: monotonic())
        }
        windowAsk = nil
        if pairingRequest?.reason == "showing" {
            pairingRequest = nil
            requestKey = nil
            requestExpiry?.cancel()
        }
        switch reason {
        case .used: break                       // pairingState already names the device
        case .stopped: pairingState = .stopped
        case .expired: pairingState = .expired
        case .cancelled, .withdrawn, .none: pairingState = .closed
        }
        publishTrust()
        updateDoor()
        updateWatchers()
        publish()
        broadcastIfChanged()
        if reopen, reopensPairing, reason == .used || reason == .expired || reason == .withdrawn {
            openPairing(requestedBy: nil)
        }
    }

    /// The offer of a window the remote door runs for needs the door's port and an address list:
    /// made at once when both are known, else as soon as they are (at most `offerWait` later). A
    /// window the home door alone takes proofs for is offered at once, with no address.
    private func makeOffer(requestedBy: String?, again: Bool, askedBy: String? = nil) {
        offerPending = (requestedBy, again, askedBy)
        deliverOfferIfReady(force: false)
        if offerPending != nil {
            offerDeadline?.cancel()
            offerDeadline = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(Self.offerWait))
                guard !Task.isCancelled else { return }
                self?.deliverOfferIfReady(force: true)
            }
        }
    }

    private func deliverOfferIfReady(force: Bool) {
        guard let pendingOffer = offerPending, let identity, let w = window.current else { offerPending = nil; return }
        let port: Int
        var links: [ParsedAddress] = []
        if w.forRemote {
            guard let p = doorPort, force || reach != nil else { return }
            port = p
            links = addresses().prefix(PairLink.maxAddresses).compactMap { a -> ParsedAddress? in
                guard case .success(var p) = AddressParser.parse(a.host) else { return nil }
                p.port = a.port
                return p
            }
        } else {
            // A home-only window: the device pairs at the door it asked on, so the link names no
            // address; its port is the remote door's as configured (the link needs one).
            port = doorPort ?? HostConfig.defaultRemotePort
        }
        offerPending = nil
        offerDeadline?.cancel()
        let url: String
        if let target = tailscalePairingTarget {
            url = target.node.flatMap { EmbeddedPairLink(node: $0, fingerprint: identity.fingerprint, secret: w.secret)?.url } ?? ""
        } else {
            url = PairLink(fingerprint: identity.fingerprint, secret: w.secret, name: macName, port: port, addresses: links).url
        }
        // A device-opened window the Mac's user has since opened over (`makeRemote`) is offered as
        // theirs: its link has addresses now, and the app shows it as it shows its own.
        onPairingOffer?(PairingOffer(url: url, code: w.code, expiresAt: Date(timeIntervalSince1970: w.expiresAt),
                                     requestedBy: pendingOffer.requestedBy, port: port, again: pendingOffer.again,
                                     byDevice: w.byDevice != nil && !w.forRemote, askedFrom: w.byDevice?.from,
                                     askedBy: pendingOffer.askedBy, tailscaleOnly: tailscaleOnlyWindow,
                                     tailscaleDeviceName: tailscalePairingTarget?.name,
                                     localNetworkOnly: !addressRoutingAllowed && !tailscaleOnlyWindow))
    }

    // MARK: The door, the watchers, the status

    /// The port devices dial: the configured one, or the bound one when any port was asked for.
    private var doorPort: Int? {
        if case .listening(let p) = listenerState { return p }
        return remotePort == 0 ? nil : remotePort
    }

    /// A window is open that the remote door runs for and takes proofs for.
    private var remoteWindowOpen: Bool { window.current?.forRemote ?? false }
    private var tailscaleWindowOpen: Bool { window.isOpen && tailscaleOnlyWindow }

    private func updateDoor() {
        door?.set(wanted: remoteAccess || remoteWindowOpen, port: remotePort)
    }

    /// Reachability runs with the door; the router is asked only with the internet switch on.
    private func updateWatchers() {
        let wanted = identity != nil && (remoteAccess || remoteWindowOpen)
        if wanted, reachability == nil {
            let r = Reachability { [weak self] snapshot in self?.reachabilityChanged(snapshot) }
            reachability = r
            r.start()
        } else if !wanted, let r = reachability {
            r.stop()
            reachability = nil
        }
        let skipRouter = testHost && ProcessInfo.processInfo.environment["SILL_TEST_NO_ROUTER"] == "1"
        let routerWanted = wanted && internetAccess && !skipRouter
        let interface = reach.map { AddressList.routerInterface(Reachability.input($0)) } ?? nil
        if routerWanted, router == nil || interface != routerInterface {
            router?.stop()
            routerInterface = interface
            router = RouterAddress(interface: interface) { [weak self] r in
                self?.routerState = r
                self?.publish()
                self?.broadcastIfChanged()
            }
            routerState = router == nil ? .noAnswer : .asking
        } else if !routerWanted, let r = router {
            r.stop()
            router = nil
            routerState = .off
        } else if !routerWanted {
            routerState = .off
        }
    }

    private func reachabilityChanged(_ snapshot: Reachability.Snapshot) {
        guard reachability != nil else { return }
        let first = reach == nil
        reach = snapshot
        publishTrust()
        door?.retryNow()
        updateWatchers()
        publish()
        broadcastIfChanged()
        if first { deliverOfferIfReady(force: false) }
    }

    private func listenerChanged(_ state: RemoteStatus.Listener) {
        listenerState = state
        publish()
        broadcastIfChanged()
        if case .listening = state { deliverOfferIfReady(force: false) }
    }

    /// In dial order; empty while Remote Access is off and no window the remote door runs for is
    /// open.
    private func addresses() -> [MacAddress] {
        guard addressRoutingAllowed, remoteAccess || remoteWindowOpen else { return [] }
        var input = reach.map(Reachability.input) ?? AddressList.Input()
        input.internet = internetAccess
        input.addressName = addressName
        if case .address(let a) = routerState { input.routerIPv4 = a }
        input.testLoopback = testHost
        return AddressList.build(input)
    }

    private func publishTrust() {
        var map: [Data: String] = [:]
        var pairedAt: [Data: Double] = [:]
        for device in paired {
            guard let fingerprint = device.fingerprintData else { continue }
            map[fingerprint] = device.displayName
            pairedAt[fingerprint] = device.pairedAt
        }
        let open = window.isOpen && !tailscaleOnlyWindow, remoteOpen = remoteWindowOpen, on = remoteAccess, internet = internetAccess
        let ingress = tailscaleIngress, tailscaleOpen = tailscaleWindowOpen
        let required = requirePairing
        let names = reach?.serviceNames ?? [:]
        trust.update {
            $0.paired = map
            $0.pairedAt = pairedAt
            $0.pairingOpen = open
            $0.remotePairingOpen = remoteOpen
            $0.tailscaleIngress = ingress
            $0.tailscalePairingOpen = tailscaleOpen
            $0.remoteAccess = on
            $0.internetAccess = internet
            $0.requirePairing = required
            $0.serviceNames = names
        }
    }

    private func publish() {
        guard let status else { return }
        let summaries = paired.sorted { $0.pairedAt < $1.pairedAt }.map { d -> PairedDeviceSummary in
            let prefix = d.fingerprintData.map(RemoteIdentity.shortName) ?? "?"
            let seen = lastSeen[prefix]
            var summary = PairedDeviceSummary(id: d.fingerprint, keyPrefix: prefix,
                                       name: d.displayName, model: d.model, pairedAt: Date(timeIntervalSince1970: d.pairedAt),
                                       method: d.method, lastSeen: seen?.at, lastRoute: seen?.route)
            summary.fileReceiveAllowed = d.allowFileReceive == true
            return summary
        }
        let input = reach.map(Reachability.input)
        // A comparison waiting for the Mac's person stays in front of any window opened meanwhile.
        let shownPairing = comparison.map {
            RemoteStatus.Pairing.comparing(device: $0.device.displayName, code: $0.code, expiresAt: $0.expiresAt,
                                           trusted: $0.votes.mac == true, requestID: $0.id)
        }
            ?? pairingState
        let homeDoor: RemoteStatus.HomeDoor
        if let why = homeUnavailable { homeDoor = .unavailable(why) } else if homeTLS { homeDoor = requirePairing ? .pairingRequired : .open } else { homeDoor = .plain }
        let remote = RemoteStatus(remoteAccess: remoteAccess, internetAccess: internetAccess, listener: listenerState,
                                  addresses: addresses(),
                                  vpnDown: reach.map { AddressList.vpnDown(setupVPNs: $0.setupVPNs, services: $0.services) } ?? [],
                                  lanAddress: input.flatMap(AddressList.lanAddress), router: routerState,
                                  addressName: addressNameText, pairing: shownPairing, paired: summaries,
                                  identityProblem: identityProblem, homeDoor: homeDoor, pairingRequest: pairingRequest,
                                  olderDeviceAt: olderDeviceAt)
        status.update { $0.remote = remote }
    }

    private func save() {
        do { try store?.savePaired(paired) } catch { print("Remote access: the paired devices could not be saved (\(error)).") }
    }

    // MARK: Kind 18

    /// Who this Mac is and how to reach it, as of now (issuedAt 0: the comparison ignores it). No
    /// addresses before the first look at this Mac's networks (0.5–2.5 s after Remote Access or a
    /// pairing window starts the watcher): a list from nothing but the address name would replace
    /// a device's full one. A device keeps what it has when the list is empty; the first look
    /// broadcasts the real one.
    private func currentInfo() -> MacInfo? {
        guard let identity else { return nil }
        return MacInfo(macID: identity.macID, name: macName, issuedAt: 0, remoteAccess: remoteAccess,
                       remotePort: doorPort ?? remotePort, internet: internetAccess, addresses: reach == nil ? [] : addresses())
    }

    /// Kind 18, signed, issued now: in every catalog right after kind 16.
    func macInfoMessage() -> StreamMessage? {
        guard var info = currentInfo(), let identity else { return nil }
        info.issuedAt = Date().timeIntervalSince1970
        guard let signed = identity.sign(info) else { return nil }
        return StreamMessage(kind: .macInfo, timestamp: Date().timeIntervalSince1970, isKeyframe: false, payload: Wire.encode(signed))
    }

    /// To every device, when anything but the time changed since the last broadcast.
    private func broadcastIfChanged() {
        guard let info = currentInfo(), info != lastBroadcast else { return }
        lastBroadcast = info
        if let m = macInfoMessage() { server?.broadcast(m) }
    }
}
